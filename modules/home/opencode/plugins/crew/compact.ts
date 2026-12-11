// Idle compaction: when the main session has sat idle for a while and its context
// is fuller than the session's threshold, compact it before the prompt cache
// expires. The summary request then reads the context from the cache, and the
// next request after a long break sends the summary instead of the whole context.
import type { Background } from "./scope"

export interface Usage {
	readonly input: number
	readonly cache: { readonly read: number; readonly write: number }
}

interface ModelID {
	readonly providerID: string
	readonly id: string
}

export interface CompactMessage {
	readonly type: string
	readonly model?: ModelID
	readonly tokens?: Usage
}

export interface ModelLimit {
	readonly context: number
	readonly input?: number
}

interface ModelInfo extends ModelID {
	readonly limit?: ModelLimit
}

interface SessionTimes {
	readonly busy?: unknown
	readonly idle?: unknown
}

export interface CompactContext {
	readonly session: {
		get(input: { sessionID: string }): Promise<{ id: string; parentID?: string; time?: SessionTimes }>
		context(input: { sessionID: string }): Promise<readonly CompactMessage[]>
		compact(input: { sessionID: string }): Promise<unknown>
		hook(
			name: "experimental.idle",
			callback: (event: { sessionID: string; background: readonly Background[] }) => Promise<void>,
		): Promise<unknown>
	}
	readonly model: { list(input?: { types?: string[] }): Promise<readonly ModelInfo[] | { data: readonly ModelInfo[] }> }
}

export interface CompactSettings {
	minutes: number
	// The session's threshold in percent, or undefined when idle compaction is off for it.
	threshold(rootID: string): Promise<number | undefined>
	log(event: string, fields: Record<string, unknown>): void
}

/** The prompt size and model of the latest request, from its assistant message. */
export function lastPrompt(messages: readonly CompactMessage[]) {
	const message = messages.findLast((item) => item.type === "assistant" && item.tokens && item.model)
	if (!message?.tokens || !message.model) return undefined
	const { input, cache } = message.tokens
	return { tokens: input + cache.read + cache.write, model: message.model }
}

/** How full the window is, in percent, or undefined when the window is unknown. */
export function fill(tokens: number, limit?: ModelLimit) {
	if (!limit) return undefined
	const window = Math.min(limit.input || limit.context, limit.context)
	return window > 0 ? (tokens / window) * 100 : undefined
}

const millis = (value: unknown) => {
	if (typeof value === "number") return value
	if (typeof value === "string") return Date.parse(value)
	if (value instanceof Date) return value.getTime()
	return Number.NaN
}

/** A session runs from `time.busy` until a later `time.idle`. */
export function busy(time?: SessionTimes) {
	if (time?.busy === undefined) return false
	return time.idle === undefined || millis(time.busy) > millis(time.idle)
}

export async function setupIdleCompaction(ctx: CompactContext, settings: CompactSettings) {
	const { log } = settings
	const timers = new Map<string, ReturnType<typeof setTimeout>>()

	const check = async (sessionID: string) => {
		timers.delete(sessionID)
		try {
			const session = await ctx.session.get({ sessionID })
			if (busy(session.time)) return
			const threshold = await settings.threshold(sessionID)
			if (threshold === undefined) return
			const prompt = lastPrompt(await ctx.session.context({ sessionID }))
			if (!prompt) return
			const listed = await ctx.model.list({ types: ["chat"] })
			const models = Array.isArray(listed) ? listed : (listed as { data: readonly ModelInfo[] }).data
			const model = models.find((item) => item.providerID === prompt.model.providerID && item.id === prompt.model.id)
			const percent = fill(prompt.tokens, model?.limit)
			const fields = { session: sessionID, tokens: prompt.tokens, fill: percent && Math.round(percent), threshold }
			if (percent === undefined || percent < threshold) return log("idle.compact.skip", fields)
			log("idle.compact", fields)
			await ctx.session.compact({ sessionID })
		} catch (error) {
			log("idle.compact.error", { session: sessionID, error: String(error) })
		}
	}

	await ctx.session.hook("experimental.idle", async (event) => {
		try {
			const session = await ctx.session.get({ sessionID: event.sessionID })
			if (session.parentID) return
			clearTimeout(timers.get(session.id))
			timers.delete(session.id)
			// Its own subagents and jobs wake the session when they finish; a shell may run for good, such as a server.
			if (event.background.some((work) => work.sessionID === session.id && work.kind !== "shell")) return
			if ((await settings.threshold(session.id)) === undefined) return
			timers.set(
				session.id,
				setTimeout(() => void check(session.id), settings.minutes * 60_000),
			)
		} catch (error) {
			log("idle.compact.error", { session: event.sessionID, error: String(error) })
		}
	})
}
