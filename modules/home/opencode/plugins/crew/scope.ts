// Scope: the goal, rules and done criteria the user agreed to, kept outside the
// conversation so compaction cannot lose them, and checked when the session stops.
import { type AgentInfo, type Crew, type ModelRef, modelOf, parseModel, TOOL } from "./policy"

export interface Scope {
	goal: string
	rules: string[]
	done: string[]
	decisions: string[]
	version: number
}

export type Verdict =
	| { verdict: "continue"; reason: string; next?: string }
	| { verdict: "user" | "done" | "blocked"; reason: string }

export interface Message {
	readonly id?: string
	readonly type: string
	readonly text?: string
	readonly metadata?: Readonly<Record<string, unknown>>
	readonly content?: readonly { readonly type: string; readonly text?: string; readonly name?: string }[]
}

export const SCOPE_TOOL = "scope_set"
export const ENTRY = "scope"
export const SOURCE = "crew-scope"
export const STORE = "crew/scope/"
export const NUDGES = "crew/scope-nudges/"
export const MAX_CHARS = 6000
export const MAX_ITEMS = 20
export const MAX_NUDGES = 3
export const REVIEWER = "reviewer"
const ACCEPT = "Accept"
const REJECT = "Reject"
const TAIL_CHARS = 6000

export const DESCRIPTION = [
	"Records the scope agreed with the user for this session: the goal, the standing rules, what done means, and the decisions made.",
	"The user sees the change and accepts or corrects it; only an accepted scope takes effect.",
	"The accepted scope stays in your instructions through context compaction, and its rules are given to every subagent you launch.",
	"Call it once the user's request is clear enough to state, and again whenever the conversation changes the goal, a rule, the done criteria, or settles a decision. Always pass the complete scope, not a delta.",
	"Keep it short: one or two sentences for the goal and one line per item. Drop decisions that no longer matter.",
].join("\n")

const list = (description: string) => ({ type: "array", items: { type: "string" }, description })

export const INPUT = {
	type: "object",
	properties: {
		goal: { type: "string", description: "What the user wants, in one or two sentences." },
		rules: list("Standing rules for all work, one per item (things never to do, conventions to keep)."),
		done: list("How to tell the goal is met, one check per item; name the command to run when there is one."),
		decisions: list("Decisions settled with the user that later work must respect, one per item."),
	},
	required: ["goal"],
	additionalProperties: false,
} as const

const strings = (value: unknown) =>
	Array.isArray(value)
		? value.flatMap((item) => (typeof item === "string" && item.trim() ? [item.trim().replace(/\s+/g, " ")] : []))
		: []

export function readScope(value: unknown): Scope | undefined {
	if (typeof value !== "object" || value === null) return undefined
	const item = value as Record<string, unknown>
	if (typeof item.goal !== "string" || !item.goal.trim()) return undefined
	return {
		goal: item.goal.trim(),
		rules: strings(item.rules),
		done: strings(item.done),
		decisions: strings(item.decisions),
		version: typeof item.version === "number" ? item.version : 0,
	}
}

/** The proposed scope, or the reason it cannot be taken. */
export function propose(input: unknown, current?: Scope): Scope | string {
	const next = readScope(input)
	if (!next) return "A scope needs a goal."
	next.version = (current?.version ?? 0) + 1
	for (const key of ["rules", "done", "decisions"] as const) {
		if (next[key].length > MAX_ITEMS) return `At most ${MAX_ITEMS} ${key}; merge or drop the ones that no longer matter.`
	}
	const size = render(next).length
	if (size > MAX_CHARS) return `The scope is ${size} characters; the limit is ${MAX_CHARS}. Shorten it.`
	return next
}

const section = (title: string, items: readonly string[]) =>
	items.length === 0 ? [] : [`${title}:`, ...items.map((item) => `- ${item}`)]

export function body(scope: Scope) {
	return [
		`Goal: ${scope.goal}`,
		...section("Rules", scope.rules),
		...section("Done when", scope.done),
		...section("Decisions", scope.decisions),
	].join("\n")
}

export function render(scope: Scope) {
	return [
		`Scope agreed with the user (version ${scope.version}). It outranks any summary of earlier conversation.`,
		`Work only toward this goal and within these rules. When the user changes direction, propose the new scope with ${SCOPE_TOOL}; never change it silently.`,
		"",
		body(scope),
	].join("\n")
}

export const same = (a: Scope | undefined, b: Scope) => a !== undefined && body(a) === body(b)

/** What the user reads before accepting: the new scope, with added and removed lines marked. */
export function changes(before: Scope | undefined, after: Scope) {
	const next = body(after).split("\n")
	if (!before) return next.join("\n")
	const old = body(before).split("\n")
	const kept = new Set(old)
	const present = new Set(next)
	return [
		...next.map((line) => (kept.has(line) ? `  ${line}` : `+ ${line}`)),
		...old.filter((line) => !present.has(line)).map((line) => `- ${line}`),
	].join("\n")
}

export function withRules(prompt: string, scope: Scope | undefined) {
	if (!scope || scope.rules.length === 0) return prompt
	return `${prompt}\n\nStanding rules from the user, which apply to this task:\n${scope.rules.map((rule) => `- ${rule}`).join("\n")}`
}

/** The session's work since the user last spoke, and how often it was already nudged since then. */
export function recent(messages: readonly Message[]) {
	const start = messages.findLastIndex((message) => message.type === "user")
	const turn = messages.slice(start + 1)
	const nudges = turn.filter((message) => message.type === "synthetic" && message.metadata?.source === SOURCE).length
	const tools: Record<string, number> = {}
	let text = ""
	for (const message of turn) {
		if (message.type !== "assistant") continue
		for (const part of message.content ?? []) {
			if (part.type === "tool" && part.name) tools[part.name] = (tools[part.name] ?? 0) + 1
			if (part.type === "text" && part.text?.trim()) text = part.text.trim()
		}
	}
	return {
		nudges,
		userID: start === -1 ? "" : (messages[start]?.id ?? ""),
		user: start === -1 ? "" : (messages[start]?.text ?? "").slice(-TAIL_CHARS),
		final: text.slice(-TAIL_CHARS),
		tools: Object.entries(tools)
			.map(([name, count]) => `${name} x${count}`)
			.join(", "),
	}
}

const escape = (text: string) => text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")

export function judgePrompt(scope: Scope, turn: ReturnType<typeof recent>, background: readonly string[], away = false) {
	return [
		"An AI agent working for a user has stopped. Decide whether it should keep working, using only the material below. The agent's own claims are not evidence.",
		...(away
			? [
					"The user is away and told the agent to keep working without them: a stop that asks the user for something the agent could reasonably decide itself means continue.",
				]
			: []),
		"",
		"<scope>",
		escape(body(scope)),
		"</scope>",
		"<last_user_message>",
		escape(turn.user || "(none in view)"),
		"</last_user_message>",
		`<tools_used_since>${escape(turn.tools || "none")}</tools_used_since>`,
		"<agent_final_message>",
		escape(turn.final || "(no text)"),
		"</agent_final_message>",
		`<background_work>${escape(background.join("; ") || "none")}</background_work>`,
		"",
		"Reply with one JSON object on one line and nothing else:",
		'{"verdict":"user","reason":"..."} when the agent is waiting for an answer, decision, approval or review that only the user can give, or answered what the user last asked and nothing in the scope is left to start.',
		'{"verdict":"done","reason":"..."} when the scope\'s done criteria are met.',
		'{"verdict":"blocked","reason":"..."} when it cannot proceed without something it does not have.',
		'{"verdict":"continue","reason":"...","next":"..."} when work within the scope remains that it could do now, or when its last work was outside the scope or broke a rule. "next" is one concrete instruction.',
		'Prefer "user" when unsure.',
	].join("\n")
}

export function parseVerdict(text: string): Verdict | undefined {
	const start = text.indexOf("{")
	const end = text.lastIndexOf("}")
	if (start === -1 || end < start) return undefined
	try {
		const value = JSON.parse(text.slice(start, end + 1)) as Record<string, unknown>
		const reason = typeof value.reason === "string" ? value.reason.trim() : ""
		if (!reason) return undefined
		if (value.verdict === "continue")
			return { verdict: "continue", reason, ...(typeof value.next === "string" && value.next.trim() ? { next: value.next.trim() } : {}) }
		if (value.verdict === "user" || value.verdict === "done" || value.verdict === "blocked")
			return { verdict: value.verdict, reason }
	} catch {}
	return undefined
}

export function nudge(scope: Scope, verdict: Extract<Verdict, { verdict: "continue" }>) {
	return [
		"<scope-check>",
		"You stopped while the scope agreed with the user is unfinished. An independent reviewer read your last message:",
		verdict.reason,
		...(verdict.next ? [`Next: ${verdict.next}`] : []),
		"",
		body(scope),
		"",
		"Continue within the scope. If you are waiting for the user or are blocked, say exactly what you need and stop.",
		"</scope-check>",
	].join("\n")
}

export interface Background {
	readonly kind: string
	readonly sessionID: string
	readonly agent?: string
	readonly command?: string
}

type Reply = { closed: false; text: string } | { closed: true; message?: string }

/** Nudges sent since the user's message `user`, kept in storage across compactions. */
export function readNudges(value: unknown): { user: string; count: number } {
	const record = typeof value === "object" && value !== null ? (value as Record<string, unknown>) : {}
	return {
		user: typeof record.user === "string" ? record.user : "",
		count: typeof record.count === "number" && record.count >= 0 ? record.count : 0,
	}
}

interface Form {
	readonly id: string
	readonly state?: { status: "pending" } | { status: "answered"; answer: Record<string, unknown> } | { status: "cancelled"; message?: string }
}

export interface ScopeContext {
	readonly agent: { list(): Promise<{ data: readonly AgentInfo[] }> }
	readonly session: {
		get(input: { sessionID: string }): Promise<{ id: string; parentID?: string; fork?: { sessionID: string } }>
		context(input: { sessionID: string }): Promise<readonly Message[]>
		synthetic(input: {
			sessionID: string
			text: string
			description?: string
			metadata?: Record<string, unknown>
			resume?: boolean
		}): Promise<unknown>
		form: {
			create(input: { sessionID: string; title: string; metadata?: Record<string, unknown>; fields: unknown[] }): Promise<Form>
			get(input: { sessionID: string; formID: string }): Promise<Form>
			cancel?(input: { sessionID: string; formID: string; message?: string }): Promise<unknown>
		}
		instructions: {
			entry: {
				put(input: { sessionID: string; key: string; value: string }): Promise<unknown>
				remove(input: { sessionID: string; key: string }): Promise<unknown>
			}
		}
		hook(
			name: "experimental.idle",
			callback: (event: { sessionID: string; background: readonly Background[] }) => Promise<void>,
		): Promise<unknown>
		hook(name: "fork", callback: (event: { sessionID: string }) => Promise<void>): Promise<unknown>
	}
	readonly storage: {
		get(key: string): Promise<unknown>
		set(key: string, value: unknown): Promise<void>
		remove(key: string): Promise<void>
	}
	readonly tool: {
		transform(callback: (editor: { add(tool: unknown): void }) => void): Promise<unknown>
		hook(
			name: "execute.before",
			callback: (event: { tool: string; readonly sessionID: string; input: unknown }) => Promise<void>,
		): Promise<unknown>
	}
	readonly command: {
		transform(
			callback: (editor: {
				add(command: {
					name: string
					description: string
					execute(input: { sessionID: string; prompt: { text: string } }): Promise<void>
				}): void
			}) => void,
		): Promise<unknown>
	}
	readonly event: {
		subscribe(options: { types: string[] }): AsyncIterable<{ type: string; data: { id?: string; sessionID?: string } }>
	}
	readonly experimental: {
		generate: { text(input: { prompt: string; model?: ModelRef }): Promise<{ text: string }> }
	}
}

export interface ScopeSettings {
	watch: boolean
	rootID(sessionID: string): Promise<string>
	crew(rootID: string): Promise<Crew>
	log(event: string, fields: Record<string, unknown>): void
}

export async function setupScope(ctx: ScopeContext, settings: ScopeSettings) {
	const { log } = settings
	const read = async (rootID: string) => readScope(await ctx.storage.get(STORE + rootID))

	const save = async (rootID: string, scope: Scope) => {
		await ctx.storage.set(STORE + rootID, scope)
		await ctx.session.instructions.entry.put({ sessionID: rootID, key: ENTRY, value: render(scope) })
	}

	// Resolves with the user's answer (the chosen option or their own words), or as closed when the form was
	// cancelled: dismissed by the user, by a client that cannot ask, or because the agent stopped.
	const waiting = new Map<string, (reply: Reply) => void>()
	const settle = async (sessionID: string, formID: string) => {
		const resolve = waiting.get(formID)
		if (!resolve) return
		const state = (await ctx.session.form.get({ sessionID, formID })).state
		if (!state || state.status === "pending") return
		waiting.delete(formID)
		if (state.status === "cancelled") return resolve({ closed: true, message: state.message })
		const answer = state.answer.reply
		resolve({ closed: false, text: Array.isArray(answer) ? answer.join(", ") : String(answer ?? "") })
	}
	const events = ctx.event.subscribe({ types: ["form.replied", "form.cancelled"] })
	const follow = (async () => {
		for await (const event of events) {
			if (!event.data.id || !event.data.sessionID) continue
			await settle(event.data.sessionID, event.data.id).catch((error) => log("scope.error", { error: String(error) }))
		}
	})()
	void follow.catch((error) => log("scope.error", { error: String(error) }))

	const ask = async (sessionID: string, before: Scope | undefined, after: Scope, signal?: AbortSignal) => {
		const form = await ctx.session.form.create({
			sessionID,
			title: before ? "Scope change" : "Scope",
			metadata: { kind: "question", source: SOURCE },
			fields: [
				{
					key: "reply",
					title: before ? `Scope v${after.version}` : "Scope",
					description: changes(before, after),
					type: "string",
					options: [
						{ value: ACCEPT, label: ACCEPT, description: "Work to this scope" },
						{ value: REJECT, label: REJECT, description: "Keep the current scope" },
					],
					custom: true,
				},
			],
		})
		const reply = new Promise<Reply>((resolve) => waiting.set(form.id, resolve))
		const stop = () => {
			const resolve = waiting.get(form.id)
			if (!resolve) return
			waiting.delete(form.id)
			resolve({ closed: true, message: "the agent stopped" })
			void ctx.session.form
				.cancel?.({ sessionID, formID: form.id, message: "The agent stopped." })
				.catch((error) => log("scope.error", { error: String(error) }))
		}
		if (signal?.aborted) stop()
		else signal?.addEventListener("abort", stop, { once: true })
		await settle(sessionID, form.id)
		return reply.finally(() => signal?.removeEventListener("abort", stop))
	}

	await ctx.tool.transform((editor) =>
		editor.add({
			name: SCOPE_TOOL,
			options: { codemode: false },
			description: DESCRIPTION,
			input: INPUT,
			execute: async (input: unknown, context: { sessionID: string; signal?: AbortSignal }) => {
				const session = await ctx.session.get({ sessionID: context.sessionID })
				if (session.parentID) return { content: "Only the main session keeps a scope. Report this to your parent." }
				const current = await read(session.id)
				const next = propose(input, current)
				if (typeof next === "string") return { content: `Not recorded: ${next}` }
				if (same(current, next)) return { content: "The scope already says this." }
				if ((await settings.crew(session.id)).away)
					return {
						content:
							"Not recorded: the user is away and only they can accept a scope. Keep working within the current scope and raise this change when they are back.",
					}
				const reply = await ask(session.id, current, next, context.signal)
				if (!reply.closed && reply.text === ACCEPT) {
					await save(session.id, next)
					log("scope.accepted", { session: session.id, version: next.version })
					return { content: `The user accepted scope version ${next.version}. It is now in your instructions.` }
				}
				log("scope.rejected", { session: session.id, version: next.version, closed: reply.closed })
				if (reply.closed)
					return {
						content: `Not recorded: the scope form was closed without an answer${reply.message ? ` (${reply.message})` : ""}. The current scope stands; continue within it, and do not propose this change again unless the user asks for it.`,
					}
				if (reply.text === REJECT || !reply.text)
					return { content: "The user did not accept this scope; the current one stands. Ask what they want changed." }
				return { content: `The user did not accept this scope and answered: ${reply.text}\nRevise it and propose it again.` }
			},
		}),
	)

	await ctx.tool.hook("execute.before", async (event) => {
		if (event.tool !== TOOL) return
		const input = event.input as { prompt?: unknown; sessionID?: unknown } | undefined
		if (typeof input?.prompt !== "string" || input.sessionID) return
		const scope = await read(await settings.rootID(event.sessionID))
		event.input = { ...input, prompt: withRules(input.prompt, scope) }
	})

	await ctx.command.transform((editor) =>
		editor.add({
			name: "scope",
			description: "show the agreed scope [clear]",
			execute: async (input) => {
				const rootID = await settings.rootID(input.sessionID)
				const scope = await read(rootID)
				if (input.prompt.text.trim().toLowerCase() !== "clear")
					throw new Error(scope ? `Scope v${scope.version}\n${body(scope)}` : "No scope is set for this session.")
				await ctx.storage.remove(STORE + rootID)
				await ctx.session.instructions.entry.remove({ sessionID: rootID, key: ENTRY })
			},
		}),
	)

	// A fork copies the instruction entries but not plugin storage.
	await ctx.session.hook("fork", async (event) => {
		try {
			const source = (await ctx.session.get({ sessionID: event.sessionID })).fork?.sessionID
			const scope = source ? await read(source) : undefined
			if (scope) await ctx.storage.set(STORE + event.sessionID, scope)
		} catch (error) {
			log("scope.error", { session: event.sessionID, error: String(error) })
		}
	})

	if (!settings.watch) return

	const reviewer = async (rootID: string) => {
		const { data: agents } = await ctx.agent.list()
		const agent = agents.find((item) => item.id === REVIEWER)
		const ref = agent ? modelOf(agent, await settings.crew(rootID)).model : undefined
		return ref ? parseModel(ref) : undefined
	}

	await ctx.session.hook("experimental.idle", async (event) => {
		try {
			const session = await ctx.session.get({ sessionID: event.sessionID })
			if (session.parentID) return
			const scope = await read(session.id)
			if (!scope) return
			// Its own subagents and jobs wake the session when they finish; a shell may run for good, such as a server.
			if (event.background.some((work) => work.sessionID === session.id && work.kind !== "shell")) return
			const turn = recent(await ctx.session.context({ sessionID: session.id }))
			// The history ends at the latest compaction, so the count is kept until the user writes again.
			const stored = readNudges(await ctx.storage.get(NUDGES + session.id))
			const user = turn.userID || stored.user
			const nudges = turn.userID && turn.userID !== stored.user ? turn.nudges : Math.max(stored.count, turn.nudges)
			if (nudges >= MAX_NUDGES) return
			const background = event.background.map((work) => `${work.kind} ${work.agent ?? work.command ?? ""}`.trim())
			const crew = await settings.crew(session.id)
			const model = await reviewer(session.id)
			const result = await ctx.experimental.generate.text({
				prompt: judgePrompt(scope, turn, background, crew.away === true),
				...(model ? { model } : {}),
			})
			const verdict = parseVerdict(result.text)
			log("scope.check", { session: session.id, verdict: verdict?.verdict, reason: verdict?.reason, nudges })
			if (verdict?.verdict !== "continue") return
			await ctx.storage.set(NUDGES + session.id, { user, count: nudges + 1 })
			// Without resume, a nudge sent while the session goes idle still runs, but one that arrives after the user
			// stopped the session waits for their next message instead of restarting it.
			await ctx.session.synthetic({
				sessionID: session.id,
				text: nudge(scope, verdict),
				description: `Scope check: ${verdict.reason.slice(0, 120)}`,
				metadata: { source: SOURCE },
				resume: false,
			})
		} catch (error) {
			log("scope.error", { session: event.sessionID, error: String(error) })
		}
	})
}
