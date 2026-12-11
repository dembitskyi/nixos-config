import { describe, expect, test } from "bun:test"
import { busy, type CompactContext, type CompactMessage, fill, lastPrompt, setupIdleCompaction } from "./compact"

const usage = (input: number, read: number, write = 0) => ({ input, cache: { read, write } })
const assistant = (tokens: ReturnType<typeof usage>): CompactMessage => ({
	type: "assistant",
	model: { providerID: "acme", id: "opus" },
	tokens,
})

describe("helpers", () => {
	test("lastPrompt sums the latest request's prompt tokens", () => {
		const messages = [assistant(usage(10, 20)), { type: "user" }, assistant(usage(5, 400_000, 100_000)), { type: "user" }]
		expect(lastPrompt(messages)).toEqual({ tokens: 500_005, model: { providerID: "acme", id: "opus" } })
		expect(lastPrompt([{ type: "user" }])).toBeUndefined()
	})

	test("fill uses the input limit when it is below the window", () => {
		expect(fill(500_000, { context: 1_000_000 })).toBe(50)
		expect(fill(461_000, { context: 1_050_000, input: 922_000 })).toBe(50)
		expect(fill(100, { context: 1000, input: 5000 })).toBe(10)
		expect(fill(100, undefined)).toBeUndefined()
		expect(fill(100, { context: 0 })).toBeUndefined()
	})

	test("busy compares the last start with the last end", () => {
		expect(busy(undefined)).toBe(false)
		expect(busy({ busy: 2000, idle: 1000 })).toBe(true)
		expect(busy({ busy: 1000, idle: 2000 })).toBe(false)
		expect(busy({ busy: "2026-12-11T10:00:00Z" })).toBe(true)
		expect(busy({ busy: "2026-12-11T10:00:00Z", idle: "2026-12-11T10:05:00Z" })).toBe(false)
	})
})

type Idle = (event: { sessionID: string; background: readonly { kind: string; sessionID: string }[] }) => Promise<void>

function fakeContext(input: {
	tokens?: number
	threshold?: number
	time?: { busy?: unknown; idle?: unknown }
	wrapped?: boolean
}) {
	let idle: Idle | undefined
	const compacted: string[] = []
	const logs: string[] = []
	const models = [{ providerID: "acme", id: "opus", limit: { context: 1_000_000 } }]
	const ctx: CompactContext = {
		session: {
			get: async ({ sessionID }) => ({
				id: sessionID,
				parentID: sessionID === "child" ? "root" : undefined,
				time: input.time ?? { busy: 1000, idle: 2000 },
			}),
			context: async () => [assistant(usage(0, input.tokens ?? 600_000))],
			compact: async ({ sessionID }) => void compacted.push(sessionID),
			hook: async (_name, callback) => void (idle = callback as Idle),
		},
		model: { list: async () => (input.wrapped ? { data: models } : models) },
	}
	return {
		ctx,
		compacted,
		logs,
		idle: (sessionID: string, background: { kind: string; sessionID: string }[] = []) =>
			idle?.({ sessionID, background }),
		settings: {
			minutes: 0.0005,
			threshold: async () => ("threshold" in input ? input.threshold : 45),
			log: (event: string) => void logs.push(event),
		},
	}
}

const later = () => new Promise((resolve) => setTimeout(resolve, 80))

describe("setupIdleCompaction", () => {
	test("compacts an idle main session over its threshold after the delay", async () => {
		const run = fakeContext({ wrapped: true })
		await setupIdleCompaction(run.ctx, run.settings)
		await run.idle("root")
		expect(run.compacted).toEqual([])
		await later()
		expect(run.compacted).toEqual(["root"])
		expect(run.logs).toEqual(["idle.compact"])
	})

	test("skips a session under its threshold", async () => {
		const run = fakeContext({ tokens: 300_000 })
		await setupIdleCompaction(run.ctx, run.settings)
		await run.idle("root")
		await later()
		expect(run.compacted).toEqual([])
		expect(run.logs).toEqual(["idle.compact.skip"])
	})

	test("leaves subagents, sessions waiting on their own subagents, and sessions with it off alone", async () => {
		const run = fakeContext({})
		await setupIdleCompaction(run.ctx, run.settings)
		await run.idle("child")
		await run.idle("root", [{ kind: "subagent", sessionID: "root" }])
		await later()
		expect(run.compacted).toEqual([])

		const server = fakeContext({})
		await setupIdleCompaction(server.ctx, server.settings)
		await server.idle("root", [{ kind: "shell", sessionID: "root" }])
		await later()
		expect(server.compacted).toEqual(["root"])

		const off = fakeContext({ threshold: undefined })
		await setupIdleCompaction(off.ctx, off.settings)
		await off.idle("root")
		await later()
		expect(off.compacted).toEqual([])
		expect(off.logs).toEqual([])
	})

	test("does not compact a session that is running again", async () => {
		const run = fakeContext({ time: { busy: 3000, idle: 2000 } })
		await setupIdleCompaction(run.ctx, run.settings)
		await run.idle("root")
		await later()
		expect(run.compacted).toEqual([])
	})

	test("a later idle restarts the wait, so it compacts once", async () => {
		const run = fakeContext({})
		await setupIdleCompaction(run.ctx, run.settings)
		await run.idle("root")
		await run.idle("root")
		await later()
		expect(run.compacted).toEqual(["root"])
	})
})
