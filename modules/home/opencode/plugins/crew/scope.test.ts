import { describe, expect, test } from "bun:test"

import { emptyCrew } from "./policy"
import {
	changes,
	ENTRY,
	MAX_NUDGES,
	type Message,
	parseVerdict,
	preview,
	propose,
	recent,
	render,
	SCOPE_TOOL,
	type Scope,
	type ScopeContext,
	setupScope,
	shown,
	SOURCE,
	STORE,
	withRules,
} from "./scope"

const scope: Scope = { goal: "Build the widget", rules: ["Never commit"], done: ["tests pass"], decisions: [], version: 1 }
const user = (text: string): Message => ({ type: "user", text })
const said = (text: string, ...tools: string[]): Message => ({
	type: "assistant",
	content: [...tools.map((name) => ({ type: "tool", name })), { type: "text", text }],
})
const nudged: Message = { type: "synthetic", text: "check", metadata: { source: SOURCE } }

describe("scope text", () => {
	test("a proposal needs a goal and gets the next version", () => {
		expect(propose({ rules: ["x"] })).toBe("A scope needs a goal.")
		expect(propose({ goal: " Ship it ", rules: [" a  b ", ""] }, scope)).toEqual({
			goal: "Ship it",
			rules: ["a b"],
			done: [],
			decisions: [],
			version: 2,
		})
	})

	test("an oversized scope is refused", () => {
		expect(propose({ goal: "x".repeat(7000) })).toContain("limit is 6000")
		expect(propose({ goal: "g", rules: Array.from({ length: 21 }, (_, index) => `rule ${index}`) })).toContain("At most 20 rules")
	})

	test("a change marks added and removed lines", () => {
		const next: Scope = { ...scope, rules: ["Never commit", "Use tabs"], done: [], version: 2 }
		expect(changes(scope, next)).toBe(
			["  Goal: Build the widget", "  Rules:", "  - Never commit", "+ - Use tabs", "- Done when:", "- - tests pass"].join("\n"),
		)
		expect(changes(undefined, scope)).toBe("Goal: Build the widget\nRules:\n- Never commit\nDone when:\n- tests pass")
	})

	test("the form's text fits one screen", () => {
		const rules = Array.from({ length: 20 }, (_, index) => `rule ${index} ${"x".repeat(150)}`)
		const big: Scope = { goal: "g", rules, done: [], decisions: [], version: 1 }
		const first = preview(undefined, big).split("\n")
		expect(first.length).toBe(11)
		expect(Math.max(...first.slice(0, -1).map((line) => line.length))).toBe(72)
		expect(first.at(-1)).toBe("(12 more lines not shown; the full text is in the agent's message)")

		const next: Scope = { ...big, rules: [...rules.slice(1), "new rule"], version: 2 }
		expect(preview(big, next).split("\n")).toEqual([
			"+ - new rule",
			`- - rule 0 ${"x".repeat(60)}…`,
			"(21 unchanged lines not shown; the full text is in the agent's message and in /scope)",
		])
		expect(preview(scope, { ...scope, rules: ["Never commit", "Use tabs"], version: 2 })).toBe(
			changes(scope, { ...scope, rules: ["Never commit", "Use tabs"], version: 2 }),
		)
	})

	test("subagent briefs get the rules only", () => {
		expect(withRules("Do X", scope)).toBe("Do X\n\nStanding rules from the user, which apply to this task:\n- Never commit")
		expect(withRules("Do X", { ...scope, rules: [] })).toBe("Do X")
		expect(withRules("Do X", undefined)).toBe("Do X")
	})

	test("the turn since the user spoke is summarised", () => {
		const turn = recent([user("old"), said("a"), user("build it"), said("working", "edit", "edit"), nudged, said("stopped", "shell")])
		expect(turn).toEqual({ nudges: 1, userID: "", user: "build it", final: "stopped", tools: "edit x2, shell x1" })
	})

	test("verdicts are read from surrounding text", () => {
		expect(parseVerdict('```json\n{"verdict":"continue","reason":"more","next":"do it"}\n```')).toEqual({
			verdict: "continue",
			reason: "more",
			next: "do it",
		})
		expect(parseVerdict('{"verdict":"user","reason":"asked"}')).toEqual({ verdict: "user", reason: "asked" })
		expect(parseVerdict('{"verdict":"maybe","reason":"x"}')).toBeUndefined()
		expect(parseVerdict("no json")).toBeUndefined()
	})
})

interface ToolDef {
	name: string
	execute(input: unknown, context: { sessionID: string }): Promise<{ content: string }>
}

function fake(
	options: {
		away?: boolean
		reply?: string
		cancel?: boolean | string
		pending?: boolean
		askMinutes?: number
		judge?: () => Promise<{ text: string }>
		failStorage?: boolean
		verdict?: string
		messages?: Message[]
		watch?: boolean
	} = {},
) {
	const storage = new Map<string, unknown>()
	const entries = new Map<string, string>()
	const synthetic: string[] = []
	const resumes: unknown[] = []
	const cancelled: string[] = []
	let messages = options.messages ?? [user("build it"), said("Next I will start.")]
	let answered: string | undefined
	let emit: (event: { type: string; data: { id?: string; sessionID?: string } }) => void = () => undefined
	const forms: { title: string; description: string }[] = []
	const judged: { prompt: string; model?: unknown }[] = []
	const hooks: {
		before?: (event: { tool: string; sessionID: string; input: unknown }) => Promise<void>
		idle?: Function
		fork?: Function
	} = {}
	let tool: ToolDef | undefined
	let command: { execute(input: { sessionID: string; prompt: { text: string } }): Promise<void> } | undefined
	const ctx: ScopeContext = {
		agent: { list: async () => ({ data: [{ id: "reviewer", mode: "subagent", model: { providerID: "acme", id: "judge" } }] }) },
		session: {
			get: async ({ sessionID }) =>
				sessionID === "child"
					? { id: "child", parentID: "root" }
					: sessionID === "forked"
						? { id: "forked", fork: { sessionID: "root" } }
						: { id: sessionID },
			context: async () => messages,
			synthetic: async ({ text, resume }) => void (synthetic.push(text), resumes.push(resume)),
			form: {
				create: async ({ title, fields }) => {
					forms.push({ title, description: (fields[0] as { description: string }).description })
					return { id: "form1" }
				},
				get: async () => ({
					id: "form1",
					state: answered
						? { status: "answered" as const, answer: { reply: answered } }
						: options.pending
						? { status: "pending" as const }
						: options.cancel
							? { status: "cancelled" as const, message: typeof options.cancel === "string" ? options.cancel : undefined }
							: { status: "answered" as const, answer: { reply: options.reply ?? "Accept" } },
				}),
				cancel: async ({ formID }) => void cancelled.push(formID),
			},
			instructions: {
				entry: {
					put: async ({ key, value }) => void entries.set(key, value),
					remove: async ({ key }) => void entries.delete(key),
				},
			},
			hook: async (name: string, callback: Function) => void (name === "fork" ? (hooks.fork = callback) : (hooks.idle = callback)),
		},
		storage: {
			get: async (key) => storage.get(key),
			set: async (key, value) => {
				if (options.failStorage) throw new Error("disk full")
				storage.set(key, value)
			},
			remove: async (key) => void storage.delete(key),
		},
		tool: {
			transform: async (callback) => callback({ add: (value) => void (tool = value as ToolDef) }),
			hook: async (_name, callback) => void (hooks.before = callback),
		},
		command: { transform: async (callback) => callback({ add: (value) => void (command = value) }) },
		event: {
			subscribe: () =>
				(async function* () {
					while (true) yield await new Promise<{ type: string; data: { id?: string; sessionID?: string } }>((resolve) => (emit = resolve))
				})(),
		},
		experimental: {
			generate: {
				text: async (input) => {
					judged.push(input)
					if (options.judge) return options.judge()
					return { text: options.verdict ?? '{"verdict":"continue","reason":"work remains","next":"start"}' }
				},
			},
		},
	}
	const ready = setupScope(ctx, {
		watch: options.watch ?? true,
		askMinutes: options.askMinutes,
		pollMs: 20,
		judgeMs: 50,
		rootID: async (sessionID) => (sessionID === "child" ? "root" : sessionID),
		crew: async () => ({ ...emptyCrew(), away: options.away ?? false }),
		log: () => undefined,
	})
	return {
		storage,
		entries,
		synthetic,
		resumes,
		cancelled,
		forms,
		judged,
		setMessages: (next: Message[]) => void (messages = next),
		answer: (reply: string) => void (answered = reply),
		emit: (event: { type: string; data: { id?: string; sessionID?: string } }) => emit(event),
		fork: async (sessionID: string) => (await ready, hooks.fork!({ sessionID })),
		set: async (input: unknown, sessionID = "root", signal?: AbortSignal) =>
			(await ready, tool!.execute(input, { sessionID, signal })),
		brief: async (input: unknown, sessionID = "root") => {
			await ready
			const event = { tool: "subagent", sessionID, input }
			await hooks.before!(event)
			return event.input
		},
		idle: async (background: unknown[] = [], sessionID = "root") => (await ready, hooks.idle!({ sessionID, background })),
		command: async (text: string) => (await ready, command!.execute({ sessionID: "root", prompt: { text } })),
		name: async () => (await ready, tool!.name),
	}
}

describe("scope tool", () => {
	test("an accepted scope is stored and pinned", async () => {
		const host = fake()
		expect(await host.name()).toBe(SCOPE_TOOL)
		const result = await host.set({ goal: "Build the widget", rules: ["Never commit"] })
		expect(result.content).toContain("accepted scope version 1")
		expect(host.forms).toEqual([{ title: "Scope", description: "Goal: Build the widget\nRules:\n- Never commit" }])
		expect(host.storage.get(`${STORE}root`)).toMatchObject({ goal: "Build the widget", version: 1 })
		expect(host.entries.get(ENTRY)).toBe(render({ goal: "Build the widget", rules: ["Never commit"], done: [], decisions: [], version: 1 }))
	})

	test("a client that cannot ask closes the form, and the agent is told not to repeat it", async () => {
		const host = fake({ cancel: "This run cannot ask questions." })
		const result = await host.set({ goal: "g" })
		expect(result.content).toContain("closed without an answer (This run cannot ask questions.)")
		expect(result.content).toContain("do not propose this change again")
		expect(host.storage.size).toBe(0)
	})

	test("an answer is found even when its event is missed", async () => {
		const host = fake({ pending: true })
		const call = host.set({ goal: "g" })
		await new Promise((resolve) => setTimeout(resolve, 5))
		host.answer("Accept")
		expect((await call).content).toContain("accepted scope version 1")
	}, 10_000)

	test("an unanswered form times out and the agent keeps working", async () => {
		const host = fake({ pending: true, askMinutes: 0.0005 })
		const result = await host.set({ goal: "g" })
		expect(result.content).toContain("seems to be away")
		expect(result.content).toContain("Keep working within the current scope")
		expect(host.cancelled).toEqual(["form1"])
		expect(host.storage.size).toBe(0)
	})

	test("after an unanswered form, proposals are refused at once until the user writes", async () => {
		const host = fake({ pending: true, askMinutes: 0.0005, messages: [{ id: "u1", type: "user", text: "go" }] })
		await host.set({ goal: "g" })
		const started = Date.now()
		expect((await host.set({ goal: "g2" })).content).toContain("the user is away")
		expect(Date.now() - started).toBeLessThan(25)
		expect(host.forms.length).toBe(1)
		host.setMessages([{ id: "u2", type: "user", text: "back" }])
		host.answer("Accept")
		expect((await host.set({ goal: "g2" })).content).toContain("accepted scope version 1")
	})

	test("a second proposal while one is open does not open another form", async () => {
		const host = fake({ pending: true })
		const first = host.set({ goal: "g" })
		await new Promise((resolve) => setTimeout(resolve, 5))
		expect((await host.set({ goal: "other" })).content).toContain("still waiting for the user")
		expect(host.forms.length).toBe(1)
		host.answer("accept")
		expect((await first).content).toContain("accepted scope version 1")
	})

	test("a failed save leaves no half-recorded scope", async () => {
		const host = fake({ failStorage: true })
		expect((await host.set({ goal: "g" })).content).toContain("could not be saved")
		expect(host.entries.size).toBe(0)
	})

	test("a deleted session drops its scope and its open form", async () => {
		const host = fake()
		await host.set({ goal: "g" })
		host.emit({ type: "session.deleted", data: { sessionID: "root" } })
		await new Promise((resolve) => setTimeout(resolve, 5))
		expect(host.storage.size).toBe(0)
	})

	test("stopping the agent cancels its open form", async () => {
		const host = fake({ pending: true })
		const stop = new AbortController()
		const call = host.set({ goal: "g" }, "root", stop.signal)
		await new Promise((resolve) => setTimeout(resolve, 5))
		stop.abort()
		expect((await call).content).toContain("stopped before the user answered")
		expect(host.cancelled).toEqual(["form1"])
		expect(host.storage.size).toBe(0)
	})

	test("a fork keeps the scope its copied instructions show", async () => {
		const host = fake()
		await host.set({ goal: "g" })
		await host.fork("forked")
		expect(host.storage.get(`${STORE}forked`)).toEqual(host.storage.get(`${STORE}root`))
	})

	test("a rejection, a correction and a dismissal leave the scope alone", async () => {
		for (const [options, text] of [
			[{ reply: "Reject" }, "the current one stands"],
			[{ reply: "use spaces" }, "answered: use spaces"],
			[{ cancel: true }, "closed without an answer. The current scope stands"],
		] as const) {
			const host = fake(options)
			expect((await host.set({ goal: "g" })).content).toContain(text)
			expect(host.entries.size).toBe(0)
		}
	})

	test("nothing is asked while the user is away, for a repeat, or from a subagent", async () => {
		const away = fake({ away: true })
		expect((await away.set({ goal: "g" })).content).toContain("the user is away")
		expect(away.forms).toEqual([])

		const host = fake()
		await host.set({ goal: "g" })
		expect((await host.set({ goal: "g" })).content).toBe("The scope already says this.")
		expect((await host.set({ goal: "other" }, "child")).content).toContain("Only the main session")
		expect(host.forms.length).toBe(1)
	})

	test("new subagents get the rules, follow-ups do not", async () => {
		const host = fake()
		await host.set({ goal: "g", rules: ["Never commit"] })
		expect(await host.brief({ agent: "x", prompt: "Do X" }, "child")).toEqual({
			agent: "x",
			prompt: "Do X\n\nStanding rules from the user, which apply to this task:\n- Never commit",
		})
		expect(await host.brief({ agent: "x", prompt: "More", sessionID: "s1" })).toEqual({ agent: "x", prompt: "More", sessionID: "s1" })
	})

	test("the clear command forgets the scope, and is harmless without one", async () => {
		const host = fake()
		await host.command("")
		await host.set({ goal: "g" })
		expect(shown(host.entries.get(ENTRY) ?? "")).toEqual(["Goal: g"])
		await host.command("")
		expect(host.entries.size).toBe(0)
		expect(host.storage.size).toBe(0)
	})
})

describe("scope check", () => {
	test("an unfinished stop is nudged once, by the reviewer's model", async () => {
		const host = fake()
		await host.set({ goal: "g" })
		await host.idle()
		expect(host.judged[0]?.model).toEqual({ providerID: "acme", id: "judge" })
		expect(host.judged[0]?.prompt).toContain("Next I will start.")
		expect(host.synthetic.length).toBe(1)
		expect(host.synthetic[0]).toContain("work remains\nNext: start")
		// A nudge must not restart a session the user stopped while the check ran.
		expect(host.resumes).toEqual([false])
	})

	test("a shell left running, such as a server, does not stop the check", async () => {
		const host = fake()
		await host.set({ goal: "g" })
		await host.idle([{ kind: "shell", sessionID: "root", command: "npm run dev" }])
		expect(host.judged[0]?.prompt).toContain("shell npm run dev")
		expect(host.synthetic.length).toBe(1)
	})

	test("nudges are counted across compactions until the user writes again", async () => {
		const host = fake({ messages: [{ id: "u1", type: "user", text: "build it" }, said("x")] })
		await host.set({ goal: "g" })
		await host.idle()
		// The history now starts at a compaction, without the user's message or the nudge.
		host.setMessages([said("after compaction")])
		await host.idle()
		await host.idle()
		await host.idle()
		expect(host.synthetic.length).toBe(MAX_NUDGES)
		host.setMessages([{ id: "u2", type: "user", text: "more" }, said("y")])
		await host.idle()
		expect(host.synthetic.length).toBe(MAX_NUDGES + 1)
	})

	test("a reviewer that never answers does not hold the session", async () => {
		const host = fake({ judge: () => new Promise(() => undefined) })
		await host.set({ goal: "g" })
		await host.idle()
		expect(host.synthetic).toEqual([])
	})

	test("overlapping checks of one session nudge once", async () => {
		const host = fake()
		await host.set({ goal: "g" })
		await Promise.all([host.idle(), host.idle()])
		expect(host.synthetic.length).toBe(1)
	})

	test("clearing the scope also clears its nudge count", async () => {
		const host = fake()
		await host.set({ goal: "g" })
		await host.idle()
		await host.command("clear")
		expect(host.storage.size).toBe(0)
		expect(host.entries.size).toBe(0)
	})

	test("in away mode the reviewer is told the user is away", async () => {
		const host = fake({ away: true })
		host.storage.set(`${STORE}root`, scope)
		await host.idle()
		expect(host.judged[0]?.prompt).toContain("The user is away")
	})

	test("no nudge without a scope, for a subagent, or while own work runs", async () => {
		const bare = fake()
		await bare.idle()
		const host = fake()
		await host.set({ goal: "g" })
		await host.idle([], "child")
		await host.idle([{ kind: "subagent", sessionID: "root", agent: "x" }])
		expect([...bare.judged, ...host.judged]).toEqual([])
	})

	test("no nudge when the reviewer says the user is next, or says nothing usable", async () => {
		for (const verdict of ['{"verdict":"user","reason":"asked a question"}', '{"verdict":"done","reason":"met"}', "?"]) {
			const host = fake({ verdict })
			await host.set({ goal: "g" })
			await host.idle()
			expect(host.synthetic).toEqual([])
		}
	})

	test("nudges stop at the cap until the user speaks", async () => {
		const host = fake({ messages: [user("build it"), ...Array.from({ length: MAX_NUDGES }, () => nudged), said("still here")] })
		await host.set({ goal: "g" })
		await host.idle()
		expect(host.judged).toEqual([])
	})

	test("the check can be turned off", async () => {
		const host = fake({ watch: false })
		await host.set({ goal: "g" })
		expect(host.idle()).rejects.toThrow()
	})
})
