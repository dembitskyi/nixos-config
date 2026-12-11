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
export const CLEAR_COMMAND = "scope-clear"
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
const ASK_MINUTES = 2
const POLL_MS = 5000
const JUDGE_MS = 120_000

export const DESCRIPTION = [
	"Records the scope agreed with the user for this session: the goal, the standing rules, what done means, and the decisions made.",
	"The user sees the change and accepts or corrects it; only an accepted scope takes effect.",
	"The form shows a short view, so state the scope or the change in your message before you call this.",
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

// The terminal client wraps a form's text at about 78 columns.
const FORM_LINES = 10
const FORM_WIDTH = 72

/** The form's text: short enough for one screen, changed lines first when the scope is long. */
export function preview(before: Scope | undefined, after: Scope) {
	const all = changes(before, after).split("\n")
	const changed = before ? all.filter((line) => !line.startsWith("  ")) : all
	const lines = all.length <= FORM_LINES ? all : changed
	const shown = lines.slice(0, FORM_LINES).map((line) => (line.length > FORM_WIDTH ? `${line.slice(0, FORM_WIDTH - 1)}…` : line))
	const hidden = all.length - shown.length
	if (hidden <= 0) return shown.join("\n")
	const what = before && lines === changed && lines.length <= FORM_LINES ? "unchanged lines" : "more lines"
	return [...shown, `(${hidden} ${what} not shown; the full text is in the agent's message${before ? " and in /scope" : ""})`].join("\n")
}

/** The scope's lines as shown to the user, from the text kept in the session's instructions. */
export function shown(entry: string) {
	const lines = entry.split("\n")
	const start = lines.findIndex((line) => line.startsWith("Goal: "))
	return start === -1 ? [] : lines.slice(start)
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

/** How a scope form ended. */
export type Outcome =
	| { kind: "accepted" }
	| { kind: "rejected" }
	| { kind: "corrected"; text: string }
	// Closed without an answer: by the user, or by a client that cannot ask.
	| { kind: "dismissed"; message?: string }
	// Nobody answered in time.
	| { kind: "unanswered" }
	// The agent's call was interrupted.
	| { kind: "stopped" }

type FormState = { status: "pending" } | { status: "answered"; answer: Record<string, unknown> } | { status: "cancelled"; message?: string }

interface Form {
	readonly id: string
	readonly state?: FormState
}

/** The outcome a settled form stands for, or undefined while it is open. */
export function readOutcome(state: FormState | undefined): Outcome | undefined {
	if (!state || state.status === "pending") return undefined
	if (state.status === "cancelled") return { kind: "dismissed", message: state.message }
	const answer = state.answer.reply
	const text = (Array.isArray(answer) ? answer.join(", ") : String(answer ?? "")).trim()
	if (text.toLowerCase() === ACCEPT.toLowerCase()) return { kind: "accepted" }
	if (!text || text.toLowerCase() === REJECT.toLowerCase()) return { kind: "rejected" }
	return { kind: "corrected", text }
}

const KEEP = "Keep working within the current scope"

/** What the agent is told when its proposal was not accepted. */
export function refusal(outcome: Exclude<Outcome, { kind: "accepted" }>) {
	switch (outcome.kind) {
		case "rejected":
			return "The user did not accept this scope; the current one stands. Ask what they want changed."
		case "corrected":
			return `The user did not accept this scope and answered: ${outcome.text}\nRevise it and propose it again.`
		case "unanswered":
			return `Not recorded: the user did not answer the scope form and seems to be away; only they can accept a scope. ${KEEP} and raise this change when they are back.`
		case "stopped":
			return "Not recorded: the call was stopped before the user answered. The current scope stands."
		case "dismissed":
			return `Not recorded: the scope form was closed without an answer${outcome.message ? ` (${outcome.message})` : ""}. The current scope stands; continue within it, and do not propose this change again unless the user asks for it.`
	}
}

const AWAY = `Not recorded: the user is away and only they can accept a scope. ${KEEP} and raise this change when they are back.`

/** Nudges sent since the user's message `user`, kept in storage across compactions. */
export function readNudges(value: unknown): { user: string; count: number } {
	const record = typeof value === "object" && value !== null ? (value as Record<string, unknown>) : {}
	return {
		user: typeof record.user === "string" ? record.user : "",
		count: typeof record.count === "number" && record.count >= 0 ? record.count : 0,
	}
}

/**
 * Nudges since the user last wrote. The history ends at the latest compaction, so the stored count
 * stands until a newer user message is in view.
 */
export function countNudges(stored: ReturnType<typeof readNudges>, turn: ReturnType<typeof recent>) {
	const fresh = turn.userID !== "" && turn.userID !== stored.user
	return { user: turn.userID || stored.user, count: fresh ? turn.nudges : Math.max(stored.count, turn.nudges) }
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
	// Minutes an unanswered scope form stays open before the agent continues without it.
	askMinutes?: number
	// How often an open form is read, and how long the reviewer may take; set by tests.
	pollMs?: number
	judgeMs?: number
	rootID(sessionID: string): Promise<string>
	crew(rootID: string): Promise<Crew>
	log(event: string, fields: Record<string, unknown>): void
}

const timeout = <Value>(work: Promise<Value>, ms: number, what: string) => {
	let timer: ReturnType<typeof setTimeout> | undefined
	const late = new Promise<never>((_, reject) => {
		timer = setTimeout(() => reject(new Error(`${what} took longer than ${Math.round(ms / 1000)}s`)), ms)
	})
	return Promise.race([work, late]).finally(() => clearTimeout(timer))
}

export async function setupScope(ctx: ScopeContext, settings: ScopeSettings) {
	const { log } = settings
	const failed = (sessionID: string | undefined) => (error: unknown) =>
		log("scope.error", { ...(sessionID ? { session: sessionID } : {}), error: String(error) })

	const read = async (rootID: string) => readScope(await ctx.storage.get(STORE + rootID))
	const entry = ctx.session.instructions.entry

	// The instruction entry is what the model sees and storage is what the plugin reads; keep them in step.
	const save = async (rootID: string, before: Scope | undefined, scope: Scope) => {
		await entry.put({ sessionID: rootID, key: ENTRY, value: render(scope) })
		try {
			await ctx.storage.set(STORE + rootID, scope)
		} catch (error) {
			await (before
				? entry.put({ sessionID: rootID, key: ENTRY, value: render(before) })
				: entry.remove({ sessionID: rootID, key: ENTRY })
			).catch(failed(rootID))
			throw error
		}
	}

	// Sessions whose user did not answer a form, with the user's last message then: until they write
	// again, proposals are refused at once, as in away mode.
	const unanswered = new Map<string, string>()

	const forget = async (rootID: string) => {
		unanswered.delete(rootID)
		await Promise.all([ctx.storage.remove(STORE + rootID), ctx.storage.remove(NUDGES + rootID)])
	}

	// Open forms by ID, at most one per session.
	const forms = new Map<string, { sessionID: string; finish(outcome: Outcome): void }>()
	const asking = new Map<string, string>()

	const lastUser = async (sessionID: string) =>
		recent(await ctx.session.context({ sessionID }).catch(() => [] as readonly Message[])).userID

	/** Ends the wait when the form is no longer open. */
	const settle = async (formID: string) => {
		const form = forms.get(formID)
		if (!form) return
		const outcome = readOutcome((await ctx.session.form.get({ sessionID: form.sessionID, formID })).state)
		if (outcome) forms.get(formID)?.finish(outcome)
	}

	const follow = async () => {
		const events = ctx.event.subscribe({ types: ["form.replied", "form.cancelled", "session.deleted"] })
		for await (const event of events) {
			const { id, sessionID } = event.data
			if (event.type === "session.deleted") {
				if (!sessionID) continue
				const open = asking.get(sessionID)
				if (open) forms.get(open)?.finish({ kind: "stopped" })
				await forget(sessionID).catch(failed(sessionID))
			} else if (id) await settle(id).catch(failed(sessionID))
		}
	}
	void follow().catch(failed(undefined))

	const ask = async (sessionID: string, before: Scope | undefined, after: Scope, signal?: AbortSignal) => {
		const form = await ctx.session.form.create({
			sessionID,
			title: before ? "Scope change" : "Scope",
			metadata: { kind: "question", source: SOURCE },
			fields: [
				{
					key: "reply",
					title: before ? `Scope v${after.version}` : "Scope",
					description: preview(before, after),
					type: "string",
					options: [
						{ value: ACCEPT, label: ACCEPT, description: "Work to this scope" },
						{ value: REJECT, label: REJECT, description: "Keep the current scope" },
					],
					custom: true,
				},
			],
		})
		log("scope.asked", { session: sessionID, version: after.version, form: form.id })
		const cancel = (message: string) =>
			void Promise.resolve(ctx.session.form.cancel?.({ sessionID, formID: form.id, message })).catch(failed(sessionID))
		return new Promise<Outcome>((resolve) => {
			const stop = () => finish({ kind: "stopped" })
			// Events can be missed, for example across a plugin reload, so the form is also read now and then.
			const poll = setInterval(() => void settle(form.id).catch(failed(sessionID)), settings.pollMs ?? POLL_MS)
			const expire = setTimeout(() => finish({ kind: "unanswered" }), (settings.askMinutes ?? ASK_MINUTES) * 60_000)
			const finish = (outcome: Outcome) => {
				if (forms.get(form.id)?.finish !== finish) return
				forms.delete(form.id)
				if (asking.get(sessionID) === form.id) asking.delete(sessionID)
				clearInterval(poll)
				clearTimeout(expire)
				signal?.removeEventListener("abort", stop)
				if (outcome.kind === "stopped") cancel("The agent stopped.")
				if (outcome.kind === "unanswered") cancel("Not answered in time.")
				resolve(outcome)
			}
			forms.set(form.id, { sessionID, finish })
			asking.set(sessionID, form.id)
			if (signal?.aborted) return stop()
			signal?.addEventListener("abort", stop, { once: true })
			// It may have been answered before the wait was registered.
			void settle(form.id).catch(failed(sessionID))
		})
	}

	const submit = async (input: unknown, sessionID: string, signal?: AbortSignal) => {
		const session = await ctx.session.get({ sessionID })
		if (session.parentID) return "Only the main session keeps a scope. Report this to your parent."
		const current = await read(session.id)
		const next = propose(input, current)
		if (typeof next === "string") return `Not recorded: ${next}`
		if (same(current, next)) return "The scope already says this."
		if (asking.has(session.id)) return "Not recorded: an earlier scope proposal is still waiting for the user. Wait for its result."
		// Claimed before the next await, so a parallel call cannot open a second form.
		asking.set(session.id, "")
		let outcome: Outcome
		try {
			if ((await settings.crew(session.id)).away) return AWAY
			const silent = unanswered.get(session.id)
			if (silent !== undefined) {
				const user = await lastUser(session.id)
				if (!user || user === silent) return AWAY
				unanswered.delete(session.id)
			}
			outcome = await ask(session.id, current, next, signal)
		} finally {
			if (asking.get(session.id) === "") asking.delete(session.id)
		}
		if (outcome.kind !== "accepted") {
			log("scope.rejected", { session: session.id, version: next.version, outcome: outcome.kind })
			if (outcome.kind === "unanswered") unanswered.set(session.id, await lastUser(session.id))
			return refusal(outcome)
		}
		await save(session.id, current, next)
		log("scope.accepted", { session: session.id, version: next.version })
		return `The user accepted scope version ${next.version}. It is now in your instructions.`
	}

	await ctx.tool.transform((editor) =>
		editor.add({
			name: SCOPE_TOOL,
			options: { codemode: false },
			description: DESCRIPTION,
			input: INPUT,
			execute: async (input: unknown, context: { sessionID: string; signal?: AbortSignal }) => {
				try {
					return { content: await submit(input, context.sessionID, context.signal) }
				} catch (error) {
					failed(context.sessionID)(error)
					return { content: `Not recorded: the scope could not be saved (${String(error)}). ${KEEP}.` }
				}
			},
		}),
	)

	await ctx.tool.hook("execute.before", async (event) => {
		if (event.tool !== TOOL) return
		const input = event.input as { prompt?: unknown; sessionID?: unknown } | undefined
		// A follow-up to a running member already has the rules.
		if (typeof input?.prompt !== "string" || input.sessionID) return
		try {
			const scope = await read(await settings.rootID(event.sessionID))
			event.input = { ...input, prompt: withRules(input.prompt, scope) }
		} catch (error) {
			failed(event.sessionID)(error)
		}
	})

	await ctx.command.transform((editor) =>
		editor.add({
			name: CLEAR_COMMAND,
			description: "forget the agreed scope of this session",
			execute: async (input) => {
				const rootID = await settings.rootID(input.sessionID)
				await entry.remove({ sessionID: rootID, key: ENTRY })
				await forget(rootID)
				log("scope.cleared", { session: rootID })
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
			failed(event.sessionID)(error)
		}
	})

	if (!settings.watch) return

	const reviewer = async (crew: Crew) => {
		const { data: agents } = await ctx.agent.list()
		const agent = agents.find((item) => item.id === REVIEWER)
		const ref = agent ? modelOf(agent, crew).model : undefined
		return ref ? parseModel(ref) : undefined
	}

	// Sessions being checked: the session stays busy during a check, and a second one would double the nudge.
	const checking = new Set<string>()

	const check = async (sessionID: string, work: readonly Background[]) => {
		const scope = await read(sessionID)
		if (!scope) return
		// Its own subagents and jobs wake the session when they finish; a shell may run for good, such as a server.
		if (work.some((item) => item.sessionID === sessionID && item.kind !== "shell")) return
		const turn = recent(await ctx.session.context({ sessionID }))
		const nudges = countNudges(readNudges(await ctx.storage.get(NUDGES + sessionID)), turn)
		if (nudges.count >= MAX_NUDGES) return
		const crew = await settings.crew(sessionID)
		const model = await reviewer(crew)
		const background = work.map((item) => `${item.kind} ${item.agent ?? item.command ?? ""}`.trim())
		const result = await timeout(
			ctx.experimental.generate.text({
				prompt: judgePrompt(scope, turn, background, crew.away === true),
				...(model ? { model } : {}),
			}),
			settings.judgeMs ?? JUDGE_MS,
			"the scope check",
		)
		const verdict = parseVerdict(result.text)
		log("scope.check", { session: sessionID, verdict: verdict?.verdict, reason: verdict?.reason, nudges: nudges.count })
		if (verdict?.verdict !== "continue") return
		await ctx.storage.set(NUDGES + sessionID, { user: nudges.user, count: nudges.count + 1 })
		// Without resume, a nudge sent while the session goes idle still runs, but one that arrives after the user
		// stopped the session waits for their next message instead of restarting it.
		await ctx.session.synthetic({
			sessionID,
			text: nudge(scope, verdict),
			description: `Scope check: ${verdict.reason.slice(0, 120)}`,
			metadata: { source: SOURCE },
			resume: false,
		})
	}

	await ctx.session.hook("experimental.idle", async (event) => {
		if (checking.has(event.sessionID)) return
		checking.add(event.sessionID)
		try {
			const session = await ctx.session.get({ sessionID: event.sessionID })
			if (!session.parentID) await check(session.id, event.background)
		} catch (error) {
			failed(event.sessionID)(error)
		} finally {
			checking.delete(event.sessionID)
		}
	})
}
