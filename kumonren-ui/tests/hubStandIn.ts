import type { ListedConversation, Turn, TurnEvent } from '../app/types/chat'

/** What was asked of the hub, as the tests compare it. */
export interface Asked {
  method: string
  path: string
  query: Record<string, string>
  headers: Headers
  body: unknown
}

type Reply = Response | Promise<Response>

/**
 * A hub of the test. `routes` maps `METHOD /path` to the answers in turn; the
 * last one repeats. A route that is not there fails the test.
 */
export function hubStandIn(routes: Record<string, ((asked: Asked) => Reply)[]>) {
  const asked: Asked[] = []
  const fetch = async (input: string | URL | Request, init?: RequestInit): Promise<Response> => {
    const request = input instanceof Request ? input : null
    const url = new URL(request?.url ?? String(input), 'http://hub.test')
    const path = url.pathname
    const method = request?.method ?? init?.method ?? 'GET'
    const isJson = request?.headers.get('content-type')?.includes('json') ?? false
    const text = request ? await request.text() : ''
    const one: Asked = {
      method,
      path,
      query: Object.fromEntries(url.searchParams),
      headers: request?.headers ?? new Headers(init?.headers),
      body: text === '' ? null : isJson ? JSON.parse(text) : text,
    }
    const answers = routes[`${method} ${path}`]
    // Every reading of a conversation asks for its files too.
    if (!answers && method === 'GET' && path.endsWith('/files')) return json({ files: [] })()
    asked.push(one)
    if (!answers) throw new Error(`no answer for ${method} ${path}`)
    const answer = answers.length > 1 ? answers.shift()! : answers[0]!
    return answer(one)
  }
  const to = (method: string, path: string) =>
    asked.filter((one) => one.method === method && one.path === path)
  return { fetch, asked, to }
}

export function json(body: unknown, status = 200): () => Response {
  return () =>
    new Response(JSON.stringify(body), {
      status,
      headers: { 'content-type': 'application/json' },
    })
}

export const refused = (error: string, status: number) => json({ error }, status)

export function noAnswer(): Response {
  throw new TypeError('network')
}

export function event(
  sequence: number,
  kind = 'usage.sent',
  fields: { text?: string; facts?: Record<string, unknown> } = {},
) {
  return {
    sequence,
    turn_id: 't1',
    kind,
    facts: {},
    created_at: '2026-12-24T08:00:00Z',
    ...fields,
  } as TurnEvent
}

export function part(sequence: number, text: string, request = 't1/model-1') {
  return event(sequence, 'reply.text', { text, facts: { request_id: request, text_part: 1 } })
}

function frame(one: TurnEvent): string {
  return `id: ${one.sequence}\ndata: ${JSON.stringify(one)}\n\n`
}

/** A stream that ends after these events. */
export function streamOf(...events: TurnEvent[]): () => Response {
  return () =>
    new Response(events.map(frame).join(''), { headers: { 'content-type': 'text/event-stream' } })
}

/** A stream that stays open: the test writes to it. */
export function openStream() {
  let out: ReadableStreamDefaultController<Uint8Array>
  const body = new ReadableStream<Uint8Array>({ start: (controller) => void (out = controller) })
  const write = (text: string) => out.enqueue(new TextEncoder().encode(text))
  return {
    answer: () => new Response(body, { headers: { 'content-type': 'text/event-stream' } }),
    send: (one: TurnEvent) => write(frame(one)),
    write,
    end: () => out.close(),
    fail: () => out.error(new Error('broken')),
  }
}

export const ended = () => new Response(null, { status: 204 })

/** One conversation of the list; its title is its name unless a test says more. */
export function listed(name: string, fields: Partial<ListedConversation> = {}) {
  return {
    name,
    team: null,
    title: name,
    last_message_at: '2026-12-24T08:00:00Z',
    agent: null,
    state: 'idle',
    step: null,
    cost: { settled_micro: 0, held_micro: 0 },
    unread: false,
    ...fields,
  } as ListedConversation
}

/** One page of the list. */
export const page = (
  sessions: ListedConversation[],
  next: string | null = null,
  active: ListedConversation[] = [],
) => json({ sessions, active, next_cursor: next })

const cost = { settled_micro: 0, held_micro: 0 }

export function turn(fields: Partial<Turn> = {}): Turn {
  return { turn_id: 't1', cost, models: [], steps: [], state: 'running', ...fields } as Turn
}

export function conversation(...turns: (Turn | null)[]) {
  return {
    session_id: 'one',
    agent: null,
    model: turns.length > 0 ? 'm-1' : null,
    cost: { settled_micro: 2100, held_micro: 0 },
    messages: turns.map((turn, index) => ({
      sequence: index + 1,
      text: `Message ${index + 1}`,
      correction_read: turn ? null : false,
      waiting: !turn,
      cancelled: false,
      turn,
    })),
  }
}

export const done = (text: string, fields: Partial<Turn> = {}) =>
  turn({ state: 'done', answer: JSON.stringify({ text }), private_draft: '', ...fields })
