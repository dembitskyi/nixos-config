// `/crew` terminal side (OpenCode V2 CLI plugin): lists the session's subagents with
// access and model, edits them for this session tree, and offers the Away switch,
// idle compaction of the main session, presets (Nix `crewPresets`) and the
// fallback chain the server follows.
import {
	type Access,
	type AgentInfo,
	access,
	applyPreset,
	type Crew,
	type Extras,
	type Chains,
	emptyCrew,
	fallbackText,
	formatModel,
	IDLE_LEVELS,
	idleThreshold,
	isPercent,
	KEY,
	type ModelRef,
	modelOf,
	type Presets,
	parseModel,
	type Rule,
	readCrew,
	readChainName,
	readChains,
	readExtras,
	readPresets,
	routeText,
	selectedChain,
	toggleExtra,
	withChain,
	withCrew,
	withRules,
} from "./policy"
import { CLEAR_COMMAND, ENTRY, shown } from "./scope"

type LocationRef = Record<string, unknown>

interface SelectOption<Value> {
	title: string
	value: Value
	description?: string
	category?: string
}

interface ModelInfo {
	id: string
	providerID: string
	name: string
	enabled: boolean
	status: string
	capabilities?: { tools: boolean }
	variants: readonly { id: string }[]
}

interface ModelChoice {
	providerID: string
	modelID: string
	variant?: string
}

export interface SessionInfo {
	agent?: string
	model?: ModelRef
	metadata?: Record<string, unknown>
	permissions?: Rule[]
}

interface SessionEvents {
	"session.metadata.updated": { sessionID: string; metadata?: Record<string, unknown> }
	"session.deleted": { sessionID: string }
}

type ScopeEntries = readonly { key: string; value: string }[]

export interface TuiContext {
	readonly options: Readonly<Record<string, unknown>>
	readonly location: LocationRef | undefined
	readonly client: {
		session: {
			get(input: { sessionID: string }): Promise<SessionInfo>
			update(input: { sessionID: string; metadata?: Record<string, unknown>; permissions?: Rule[] }): Promise<unknown>
			switchModel?(input: { sessionID: string; model: ModelRef }): Promise<unknown>
			command?(input: { sessionID: string; name: string; text: string }): Promise<unknown>
		}
		experimental?: {
			session?: {
				instructions?: {
					entry?: { list(input: { sessionID: string }): Promise<ScopeEntries | { data: ScopeEntries }> }
				}
			}
		}
		agent: { list(input: { location: LocationRef }): Promise<{ data: AgentInfo[] }> }
		model: { list(input: { location: LocationRef }): Promise<{ data: ModelInfo[] }> }
	}
	readonly data: {
		location: { default(): LocationRef }
		session: { root(sessionID: string): string }
		on?<Type extends keyof SessionEvents>(
			type: Type,
			handler: (event: { data: SessionEvents[Type] }) => void,
		): () => void
	}
	readonly keymap: {
		layer(
			factory: () => {
				mode?: string
				commands: {
					id: string
					title: string
					description?: string
					group?: string
					palette?: true
					slash?: { name: string }
					run(): void
				}[]
			},
		): void
	}
	readonly ui: {
		router: { current(): { type: string; sessionID?: string } }
		dialog: {
			select<Value>(options: {
				title: string
				placeholder?: string
				options: SelectOption<Value>[]
				current?: Value
			}): Promise<Value | undefined>
		}
		toast: { show(input: { message: string; variant?: "info" | "success" | "warning" | "error" }): void }
		// Selecting the prompt's model needs nixos-config/patches/opencode-plugin-model-set.diff; older clients only read it.
		model?: { set?(model: ModelChoice): boolean }
		slot(input: { append: string; render: () => null }): unknown
	}
}

interface State {
	crew: Crew
	session: SessionInfo
	agents: AgentInfo[]
}

export interface FallbackOptions {
	chains: Chains
	minutes: number
	// The chain of sessions that never chose one.
	defaultChain?: string
}

const NO_FALLBACK: FallbackOptions = { chains: {}, minutes: 30 }

export interface IdleOptions {
	minutes: number
	// The threshold of sessions that never chose one, in percent.
	threshold?: number
}

const NO_IDLE: IdleOptions = { minutes: 4 }

export function readIdleOptions(options: Readonly<Record<string, unknown>>): IdleOptions {
	const minutes = options.idleCompactMinutes
	const threshold = options.idleCompact
	return {
		minutes: typeof minutes === "number" && minutes > 0 ? minutes : NO_IDLE.minutes,
		threshold: isPercent(threshold) ? threshold : undefined,
	}
}

export function readFallbackOptions(options: Readonly<Record<string, unknown>>): FallbackOptions {
	const minutes = options.fallbackMinutes
	return {
		chains: readChains(options.fallback),
		minutes: typeof minutes === "number" && Number.isInteger(minutes) && minutes > 0 ? minutes : 30,
		defaultChain: readChainName(options.fallbackDefault),
	}
}

interface Change {
	crew: Crew
	summary: string
	// The model the root session switches to, from a preset's entry for its agent.
	root?: ModelRef
}

type Choice =
	| { kind: "agent"; id: string }
	| { kind: "all"; delegation: Access }
	| { kind: "preset" }
	| { kind: "away" }
	| { kind: "idle" }
	| { kind: "fallback" }
	| { kind: "extra"; name: string }
	| { kind: "reset" }

function members(agents: readonly AgentInfo[]) {
	return agents
		.filter((agent) => agent.mode !== "primary" && !agent.hidden)
		.toSorted((a, b) => a.id.localeCompare(b.id))
}

function isOn(state: State, agent: AgentInfo) {
	const own = state.agents.find((caller) => caller.id === state.session.agent)?.permissions ?? []
	const rules = [...own, ...withRules(state.session.permissions, state.crew)]
	return access(rules, agent.id) !== "deny"
}

function memberText(state: State, agent: AgentInfo) {
	return isOn(state, agent) ? `on · ${modelText(state, agent)}` : "off"
}

function modelText(state: State, agent: AgentInfo) {
	const inherited = state.session.model && formatModel(state.session.model)
	const { model, source } = modelOf(agent, state.crew, inherited)
	const shown = model ?? "caller's model"
	return source === "configured" ? shown : `${shown} (${source === "user" ? "set" : "inherited"})`
}

async function chooseModel(context: TuiContext, location: LocationRef, agent: string) {
	const { data } = await context.client.model.list({ location })
	const model = await context.ui.dialog.select({
		title: `Model for ${agent}`,
		placeholder: "Search models",
		options: data
			.filter((model) => model.enabled && model.capabilities?.tools !== false && model.status !== "deprecated")
			.map((model) => ({
				title: model.name,
				value: model,
				description: `${model.providerID}/${model.id}`,
				category: model.providerID,
			})),
	})
	if (!model) return undefined
	const ref = `${model.providerID}/${model.id}`
	if (model.variants.length === 0) return ref
	const variant = await context.ui.dialog.select({
		title: `Variant for ${model.name}`,
		options: [
			{ title: "Default", value: "" },
			...model.variants.map((variant) => ({ title: variant.id, value: variant.id })),
		],
	})
	if (variant === undefined) return undefined
	return variant ? `${ref}#${variant}` : ref
}

async function editAgent(context: TuiContext, location: LocationRef, state: State, id: string) {
	const agent = state.agents.find((agent) => agent.id === id)
	if (!agent) return undefined
	const { crew } = state
	const action = await context.ui.dialog.select({
		title: id,
		current: isOn(state, agent) ? "on" : "off",
		options: [
			{ title: "On", value: "on", description: "Allow in this session" },
			{ title: "Off", value: "off", description: "Block in this session" },
			...(crew.access[id]
				? [{ title: "Default access", value: "access", description: "Use the configured access" }]
				: []),
			{ title: "Model", value: "model", description: modelText(state, agent) },
			...(crew.models[id] ? [{ title: "Default model", value: "unset", description: "Use the configured model" }] : []),
		],
	})
	switch (action) {
		case "on":
		case "off": {
			const value: Access = action === "on" ? "allow" : "deny"
			return { crew: { ...crew, access: { ...crew.access, [id]: value } }, summary: `${id} ${action}` } satisfies Change
		}
		case "access": {
			const { [id]: _, ...rest } = crew.access
			return { crew: { ...crew, access: rest }, summary: `${id} access reset` } satisfies Change
		}
		case "model": {
			const model = await chooseModel(context, location, id)
			if (!model) return undefined
			return {
				crew: { ...crew, models: { ...crew.models, [id]: model }, preset: undefined, fallback: undefined },
				summary: `${id} → ${model}`,
			} satisfies Change
		}
		case "unset": {
			const { [id]: _, ...rest } = crew.models
			return {
				crew: { ...crew, models: rest, preset: undefined, fallback: undefined },
				summary: `${id} model reset`,
			} satisfies Change
		}
		default:
			return undefined
	}
}

function presetText(preset: Record<string, string>, main: string | undefined) {
	const entries = Object.entries(preset)
	const root = entries.filter(([agent]) => agent === main).map(([agent, model]) => `${agent} (main)=${model}`)
	const rest = entries.filter(([agent]) => agent !== main).map(([agent, model]) => `${agent}=${model}`)
	return [...root, ...rest].join(", ")
}

function chainRoute(crew: Crew, fallback: FallbackOptions, chain: string) {
	if (!crew.preset) return "pick a preset to fall back from"
	return routeText(fallback.chains[chain] ?? {}, crew.preset) ?? `no fallback from ${crew.preset}`
}

/** The Fallback line: off, the selected chain's route, or a running fallback. */
function fallbackState(crew: Crew, fallback: FallbackOptions, chain: string | undefined) {
	if (!chain) return "Off"
	return fallbackText(crew, fallback.minutes) ?? `${chain}: ${chainRoute(crew, fallback, chain)}`
}

/** Picks the fallback chain; changing it keeps a running fallback, Off ends it where it is. */
function idleState(crew: Crew, idle: IdleOptions) {
	const threshold = idleThreshold(crew, idle.threshold)
	return threshold === undefined ? "Off" : `Over ${threshold}% full, after ${idle.minutes} min idle`
}

async function editIdle(context: TuiContext, crew: Crew, idle: IdleOptions) {
	const levels = [...new Set([...IDLE_LEVELS, ...(idle.threshold ? [idle.threshold] : [])])].sort((a, b) => a - b)
	const picked = await context.ui.dialog.select<number | "off">({
		title: "Idle compaction",
		current: idleThreshold(crew, idle.threshold) ?? "off",
		options: [
			{ title: "Off", value: "off", description: "Keep the whole context through breaks" },
			...levels.map((level) => ({
				title: `Over ${level}% full`,
				value: level,
				description: `Compact the main session after ${idle.minutes} min idle when its context is over ${level}% full`,
			})),
		],
	})
	if (picked === undefined) return undefined
	return {
		crew: { ...crew, idleCompact: picked === "off" ? false : picked },
		summary: picked === "off" ? "idle compaction off" : `idle compaction over ${picked}% full`,
	} satisfies Change
}

async function editFallback(context: TuiContext, crew: Crew, fallback: FallbackOptions, chain: string | undefined) {
	const picked = await context.ui.dialog.select({
		title: "Fallback",
		current: chain ?? "",
		options: [
			{ title: "Off", value: "", description: "Stay on the current preset when a provider refuses" },
			...Object.keys(fallback.chains)
				.sort()
				.map((name) => ({
					title: name,
					value: name,
					description: chainRoute(crew, fallback, name),
				})),
		],
	})
	if (picked === undefined) return undefined
	if (!picked) {
		const next = withChain(crew, undefined, fallback.defaultChain)
		return { crew: { ...next, fallback: undefined }, summary: "fallback off" } satisfies Change
	}
	return {
		crew: withChain(crew, picked, fallback.defaultChain),
		summary: `fallback ${picked}: ${chainRoute(crew, fallback, picked)}`,
	} satisfies Change
}

/** Returns the change to apply, or undefined when the dialog was dismissed. */
async function edit(
	context: TuiContext,
	location: LocationRef,
	state: State,
	presets: Presets,
	fallback: FallbackOptions,
	idle: IdleOptions,
	extras: Extras,
): Promise<Change | undefined> {
	const { crew } = state
	const chain = selectedChain(crew, fallback.chains, fallback.defaultChain)
	const choice = await context.ui.dialog.select<Choice>({
		title: "Crew",
		options: [
			...members(state.agents).map((agent) => ({
				title: agent.id,
				value: { kind: "agent", id: agent.id } as Choice,
				description: memberText(state, agent),
				category: "Subagents",
			})),
			{
				title: "All on",
				value: { kind: "all", delegation: "allow" },
				description: "Allow every subagent",
				category: "Session",
			},
			{
				title: "All off",
				value: { kind: "all", delegation: "deny" },
				description: "Hide the subagent tool",
				category: "Session",
			},
			...(Object.keys(presets).length > 0
				? [
						{
							title: "Preset",
							value: { kind: "preset" } as Choice,
							description: fallbackText(crew, fallback.minutes) ?? crew.preset ?? "None",
							category: "Session",
						},
					]
				: []),
			{
				title: "Away",
				value: { kind: "away" },
				description: crew.away ? "On: no questions, approvals granted" : "Off",
				category: "Session",
			},
			{
				title: "Idle compaction",
				value: { kind: "idle" },
				description: idleState(crew, idle),
				category: "Session",
			},
			...(Object.keys(fallback.chains).length > 0
				? [
						{
							title: "Fallback",
							value: { kind: "fallback" } as Choice,
							description: fallbackState(crew, fallback, chain),
							category: "Session",
						},
					]
				: []),
			...Object.entries(extras).map(([name, extra]) => ({
				title: name,
				value: { kind: "extra", name } as Choice,
				description: [crew.extras?.includes(name) ? "On" : "Off", extra.description].filter(Boolean).join(" · "),
				category: "Extra tools",
			})),
			{
				title: "Reset",
				value: { kind: "reset" },
				description: "Back to the configured defaults; the main session keeps its model",
				category: "Session",
			},
		],
	})

	switch (choice?.kind) {
		case "agent":
			return editAgent(context, location, state, choice.id)
		case "all":
			return {
				crew: { ...crew, delegation: choice.delegation, access: {} },
				summary: choice.delegation === "allow" ? "all on" : "all off",
			} satisfies Change
		case "preset": {
			const main = state.session.agent
			const name = await context.ui.dialog.select({
				title: "Preset",
				current: crew.preset,
				options: Object.entries(presets).map(([name, preset]) => ({
					title: name,
					value: name,
					description: presetText(preset, main),
				})),
			})
			if (!name) return undefined
			const preset = presets[name]
			const root = main ? preset[main] : undefined
			return {
				crew: applyPreset(crew, name, preset),
				summary: root ? `preset ${name}, ${main} → ${root}` : `preset ${name}`,
				root: root ? parseModel(root) : undefined,
			} satisfies Change
		}
		case "away":
			return {
				crew: { ...crew, away: crew.away ? undefined : true },
				summary: crew.away ? "away off" : "away on: no questions, approvals granted",
			} satisfies Change
		case "idle":
			return editIdle(context, crew, idle)
		case "fallback":
			return editFallback(context, crew, fallback, chain)
		case "extra": {
			const next = toggleExtra(crew, choice.name)
			return { crew: next, summary: `${choice.name} ${next.extras?.includes(choice.name) ? "on" : "off"}` } satisfies Change
		}
		case "reset":
			return { crew: emptyCrew(), summary: "reset" } satisfies Change
		default:
			return undefined
	}
}

/** Throws unless the root session can switch to `model`, so nothing is applied in vain. */
async function checkModel(context: TuiContext, location: LocationRef, model: ModelRef) {
	const ref = formatModel(model)
	if (!context.client.session.switchModel) throw new Error(`this OpenCode cannot switch the session to ${ref}`)
	const { data } = await context.client.model.list({ location })
	const info = data.find((item) => item.providerID === model.providerID && item.id === model.id)
	if (!info?.enabled) throw new Error(`${model.providerID}/${model.id} is not available`)
	if (model.variant && !info.variants.some((variant) => variant.id === model.variant))
		throw new Error(`${info.name} has no variant ${model.variant}`)
}

/** Points the prompt at `model` when it shows the root session; returns a warning when it could not follow. */
function followPrompt(context: TuiContext, root: string, model: ModelRef) {
	const ref = formatModel(model)
	const route = context.ui.router.current()
	if (route.type !== "session" || route.sessionID !== root)
		return `open the main session and check that its prompt shows ${ref}`
	if (!context.ui.model?.set) return `this OpenCode cannot update the prompt, so select ${ref} there too`
	const selected = context.ui.model.set({ providerID: model.providerID, modelID: model.id, variant: model.variant })
	return selected ? undefined : `the prompt could not select ${ref}, so select it there too`
}

// Fallback state last seen per root while a fallback runs, so switches are announced once.
const seen = new Map<string, string>()

function remember(sessionID: string, crew: Crew) {
	const previous = seen.get(sessionID)
	const key = crew.fallback ? `${crew.preset}@${crew.fallback.since}` : undefined
	if (key) seen.set(sessionID, key)
	else seen.delete(sessionID)
	return { previous, key }
}

/** Announces the server moving a crew to a fallback preset or back home. */
export function watch(context: TuiContext, minutes: number) {
	const stops = [
		context.data.on?.("session.metadata.updated", (event) => {
			const crew = readCrew(event.data.metadata?.[KEY])
			const { previous, key } = remember(event.data.sessionID, crew)
			if (previous === key) return
			const text = fallbackText(crew, minutes)
			// A root not seen before is only announced when its fallback just started.
			if (text && crew.fallback && (previous || Date.now() - crew.fallback.since < 120_000))
				context.ui.toast.show({ message: `Crew: ${text}`, variant: "warning" })
			else if (!text && previous && crew.preset)
				context.ui.toast.show({ message: `Crew: back on ${crew.preset}`, variant: "info" })
		}),
		context.data.on?.("session.deleted", (event) => void seen.delete(event.data.sessionID)),
	]
	return () => {
		for (const stop of stops) stop?.()
	}
}

export async function open(
	context: TuiContext,
	presets: Presets,
	fallback: FallbackOptions = NO_FALLBACK,
	idle: IdleOptions = NO_IDLE,
	extras: Extras = {},
) {
	const route = context.ui.router.current()
	if (route.type !== "session" || !route.sessionID) {
		context.ui.toast.show({ message: "Open a session first.", variant: "warning" })
		return
	}
	const root = context.data.session.root(route.sessionID)
	const location = context.location ?? context.data.location.default()
	try {
		const [session, { data: agents }] = await Promise.all([
			context.client.session.get({ sessionID: root }),
			context.client.agent.list({ location }),
		])
		const state = { crew: readCrew(session.metadata?.[KEY]), session, agents }
		const change = await edit(context, location, state, presets, fallback, idle, extras)
		if (!change) return
		if (change.root) await checkModel(context, location, change.root)
		remember(root, change.crew)
		await context.client.session.update({
			sessionID: root,
			metadata: withCrew(session.metadata, change.crew),
			permissions: withRules(session.permissions, change.crew, extras),
		})
		if (change.root) {
			try {
				await context.client.session.switchModel?.({ sessionID: root, model: change.root })
			} catch (error) {
				context.ui.toast.show({
					message: `Crew: subagents set, but switching ${session.agent} failed: ${String(error)}`,
					variant: "error",
				})
				return
			}
			const warning = followPrompt(context, root, change.root)
			if (warning) {
				context.ui.toast.show({ message: `Crew: ${change.summary}; ${warning}`, variant: "warning" })
				return
			}
		}
		context.ui.toast.show({ message: `Crew: ${change.summary}`, variant: "success" })
	} catch (error) {
		context.ui.toast.show({ message: `Crew failed: ${String(error)}`, variant: "error" })
	}
}

// The select dialog shows about this many characters of a row.
const ROW = 50

/** A line as dialog rows, broken at spaces, with the following rows indented. */
export function wrap(line: string) {
	const rows: string[] = []
	let row = ""
	for (const word of line.split(" ")) {
		const next = row ? `${row} ${word}` : word
		if (row && next.length > ROW) {
			rows.push(row)
			row = `  ${word}`
		} else row = next
	}
	return [...rows, row]
}

type Copy = (text: string) => Promise<void>

/**
 * The clipboard the app itself copies a selection with: the desktop's and the terminal's.
 * `attach` runs inside a render, where the renderer is in reach.
 */
export async function appClipboard() {
	const core = await import("@opentui/core")
	const { useRenderer } = await import("@opentui/solid")
	let clipboard: ReturnType<typeof core.createClipboard> | undefined
	return {
		attach() {
			clipboard ??= core.createClipboard({
				host: core.createHostClipboard(),
				terminal: core.createRendererClipboardAdapter(useRenderer()),
			})
		},
		async write(text: string) {
			if (!clipboard) throw new Error("the clipboard is not ready")
			const result = await clipboard.writeText(text.replaceAll("\0", ""), {
				destination: "all-available",
				selection: "clipboard",
			})
			if (result.host.status === "written" || result.terminal.status === "attempted") return
			if (result.host.status === "failed") throw result.host.error
			throw new Error(`host: ${result.host.status}, terminal: ${result.terminal.status}`)
		},
		dispose: () => clipboard?.dispose(),
	}
}

/** `/scope`: shows the agreed scope in a list that scrolls, with the ways to copy and forget it. */
export async function openScope(context: TuiContext, copy?: Copy) {
	const route = context.ui.router.current()
	if (route.type !== "session" || !route.sessionID) {
		context.ui.toast.show({ message: "Open a session first.", variant: "warning" })
		return
	}
	const root = context.data.session.root(route.sessionID)
	try {
		const listed = await context.client.experimental?.session?.instructions?.entry?.list({ sessionID: root })
		if (!listed) throw new Error("this OpenCode cannot read the scope")
		const entries = "data" in listed ? listed.data : listed
		const lines = shown(entries.find((item) => item.key === ENTRY)?.value ?? "")
		if (lines.length === 0) {
			context.ui.toast.show({ message: "No scope is set for this session.", variant: "info" })
			return
		}
		let category = "Scope"
		const options = lines.flatMap((line, index) => {
			const heading = !line.startsWith("- ") && !line.startsWith("Goal: ") && line.endsWith(":")
			if (heading) category = line.slice(0, -1)
			return heading ? [] : wrap(line).map((title, part) => ({ title, value: `line${index}.${part}`, category }))
		})
		const picked = await context.ui.dialog.select<string>({
			title: "Scope",
			options: [
				...options,
				...(copy
					? [{ title: "Copy scope", value: "copy", description: "To paste and edit in your next message", category: "Actions" }]
					: []),
				{ title: "Forget this scope", value: "clear", description: "The agent works without one until a new scope is accepted", category: "Actions" },
			],
		})
		if (picked === "copy" && copy) {
			await copy(lines.join("\n"))
			context.ui.toast.show({ message: "Scope copied.", variant: "success" })
			return
		}
		if (picked !== "clear") return
		const sure = await context.ui.dialog.select<boolean>({
			title: "Forget this scope?",
			options: [
				{ title: "Keep it", value: false },
				{ title: "Forget it", value: true },
			],
		})
		if (!sure) return
		if (!context.client.session.command) throw new Error("this OpenCode cannot run commands")
		await context.client.session.command({ sessionID: root, name: CLEAR_COMMAND, text: "" })
		context.ui.toast.show({ message: "Scope forgotten.", variant: "success" })
	} catch (error) {
		context.ui.toast.show({ message: `Scope failed: ${String(error)}`, variant: "error" })
	}
}

export default {
	id: "crew",
	async setup(context: TuiContext) {
		const clipboard = await appClipboard().catch(() => undefined)
		const presets = readPresets(context.options.presets)
		const fallback = readFallbackOptions(context.options)
		const idle = readIdleOptions(context.options)
		const extras = readExtras(context.options.extras)
		const stop = Object.keys(fallback.chains).length > 0 ? watch(context, fallback.minutes) : undefined
		// Keymap layers need the app's keymap provider, so register from an app slot.
		context.ui.slot({
			append: "app",
			render: () => {
				clipboard?.attach()
				context.keymap.layer(() => ({
					mode: "global",
					commands: [
						{
							id: "crew.open",
							title: "Crew",
							description: "Subagents and their models for this session",
							group: "Session",
							palette: true,
							slash: { name: "crew" },
							run: () => void open(context, presets, fallback, idle, extras),
						},
						{
							id: "crew.scope",
							title: "Scope",
							description: "The scope agreed for this session",
							group: "Session",
							palette: true,
							slash: { name: "scope" },
							run: () => void openScope(context, clipboard?.write),
						},
					],
				}))
				return null
			},
		})
		return async () => {
			stop?.()
			await clipboard?.dispose()
		}
	},
}
