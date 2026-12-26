import { createPinia, setActivePinia } from 'pinia'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useChatStore } from '~/stores/chat'
import { useSessionStore } from '~/stores/session'
import {
  conversation,
  done,
  ended,
  event,
  hubStandIn,
  json,
  noAnswer,
  openStream,
  page,
  part,
  refused,
  turn,
} from '../hubStandIn'

const one = { team: null, name: 'one' }
const read = 'GET /api/v1/sessions/one'
const send = 'POST /api/v1/sessions/one/messages'
const events = 'GET /api/v1/turns/t1/events'
const accepted = json({ sequence: 1, replayed: false }, 202)

function start(routes: Parameters<typeof hubStandIn>[0]) {
  const hub = hubStandIn({ 'GET /api/v1/sessions': [page([])], ...routes })
  vi.stubGlobal('fetch', hub.fetch)
  const session = useSessionStore()
  session.$patch({ status: 'in', person: { id: 'local', name: 'Ada' }, formKey: 'key-1' })
  const chat = useChatStore()
  chat.agents = {
    model: 'm-1',
    models: ['m-1'],
    teams: [],
    profile: 'guided',
    mattermost: false,
    company_sign_in: false,
    autonomy: 'full' as const,
  }
  return { hub, session, chat }
}

const settle = () => vi.advanceTimersByTimeAsync(0)

describe('the conversation', () => {
  beforeEach(() => {
    vi.useFakeTimers()
    setActivePinia(createPinia())
  })
  afterEach(() => {
    useChatStore().close()
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })

  it('shows the reply as it is written, and then the answer of the hub', async () => {
    const stream = openStream()
    const { chat } = start({
      [read]: [json(conversation(turn())), json(conversation(done('Hello, world')))],
      [events]: [stream.answer, ended],
    })
    await chat.open(one)
    await settle()
    stream.send(part(1, 'Hel'))
    stream.send(part(2, 'lo'))
    await settle()
    expect(chat.liveText).toBe('Hello')
    // A second request to the model starts a new text.
    stream.send(part(3, 'Hello, ', 't1/model-2'))
    await settle()
    expect(chat.liveText).toBe('Hello, ')

    stream.send(event(4, 'turn.done'))
    await settle()
    expect(chat.liveTurn).toBeNull()
    expect(chat.liveText).toBe('')
    expect(chat.conversation?.messages[0]?.turn?.state).toBe('done')
  })

  it('reads the conversation once more for many events at once', async () => {
    const stream = openStream()
    let answer = (_: Response) => {}
    const { chat, hub } = start({
      [read]: [
        json(conversation(turn())),
        () => new Promise((resolve) => (answer = resolve)),
        json(conversation(turn())),
      ],
      [events]: [stream.answer],
    })
    await chat.open(one)
    await settle()
    for (let sequence = 1; sequence <= 20; sequence++) stream.send(event(sequence))
    await settle()
    // The first event asked, and the others came before its answer.
    const reads = () => hub.to('GET', '/api/v1/sessions/one').length
    expect(reads()).toBe(2)
    answer(json(conversation(turn()))())
    await settle()

    expect(reads()).toBe(3)
  })

  it('retries a follow-up without pinning the model another tab changed', async () => {
    const original = conversation(done('Hi'))
    const { chat, hub } = start({
      [read]: [json(original), json({ ...original, model: 'm-2' })],
      [send]: [noAnswer, refused('try_again', 503), accepted],
    })
    chat.agents!.models.push('m-2')
    await chat.open(one)
    expect(await chat.send(one, 'Hello')).toBe(false)
    expect(chat.actionProblem).toContain('It is not known')
    expect(await chat.send(one, 'Hello')).toBe(false)
    expect(await chat.send(one, 'Hello')).toBe(true)
    expect(chat.actionProblem).toBeNull()
    expect(await chat.send(one, 'Hello')).toBe(true)

    const sent = hub.to('POST', '/api/v1/sessions/one/messages')
    const keys = sent.map(({ headers }) => headers.get('idempotency-key'))
    expect(new Set(keys.slice(0, 3)).size).toBe(1)
    // Confirmed: the same words again are a new message.
    expect(keys[3]).not.toBe(keys[0])
    expect(sent.map(({ headers }) => headers.get('x-form-key'))).toEqual(Array(4).fill('key-1'))
    expect(sent.map(({ body }) => body)).toEqual(Array(4).fill({ text: 'Hello' }))
  })

  it('keeps the key of a lost message over a message to another conversation', async () => {
    const { chat, hub } = start({
      [send]: [noAnswer, accepted],
      'POST /api/v1/sessions/two/messages': [accepted],
    })
    await chat.send(one, 'Hello')
    expect(await chat.send({ team: null, name: 'two' }, 'Hi')).toBe(true)
    expect(await chat.send(one, 'Hello')).toBe(true)

    const keys = hub
      .to('POST', '/api/v1/sessions/one/messages')
      .map(({ headers }) => headers.get('idempotency-key'))
    expect(keys[1]).toBe(keys[0])
  })

  it('takes a new key when the hub refuses the old one', async () => {
    const { chat, hub } = start({
      [read]: [json(conversation(done('Hi')))],
      [send]: [refused('idempotency_key_reused', 409), accepted],
    })
    await chat.open(one)
    await chat.send(one, 'Hello')
    await chat.send(one, 'Hello')

    const keys = hub
      .to('POST', '/api/v1/sessions/one/messages')
      .map(({ headers }) => headers.get('idempotency-key'))
    expect(keys[0]).not.toBe(keys[1])
  })

  it('sends the files that the hub has kept, and only once', async () => {
    const kept = (name: string) => ({ id: name.repeat(32), name, bytes: 3, turn_id: null })
    const upload = 'POST /api/v1/sessions/one/files'
    const { chat, hub } = start({
      [upload]: [json(kept('a')), json(kept('b')), json(kept('a')), refused('no_sandbox', 409)],
      [send]: [noAnswer, accepted, accepted],
    })
    const file = (name: string) => new File(['a;b'], name)
    await chat.attach(one, [file('a'), file('b'), file('a')])
    expect(chat.attached['/c/one']?.map(({ name }) => name)).toEqual(['b', 'a'])
    chat.detach(one, kept('b').id)
    const [first] = hub.to('POST', '/api/v1/sessions/one/files')
    expect(first?.body).toBe('a;b')
    expect(first?.headers.get('x-form-key')).toBe('key-1')

    expect(await chat.send(one, '')).toBe(false)
    expect(await chat.send(one, '')).toBe(true)
    expect(await chat.send(one, 'Hello')).toBe(true)
    const sent = hub.to('POST', '/api/v1/sessions/one/messages')
    const withFile = { text: '', files: [kept('a').id], model: 'm-1' }
    expect(sent.map(({ body }) => body)).toEqual([
      withFile,
      withFile,
      { text: 'Hello', model: 'm-1' },
    ])
    expect(sent[0]?.headers.get('idempotency-key')).toBe(sent[1]?.headers.get('idempotency-key'))

    await chat.attach(one, [file('c')])
    expect(chat.actionProblem).toContain('no sandboxes')
    expect(chat.attached['/c/one']).toEqual([])
  })

  it('stops attaching when the person signs out', async () => {
    const { chat, hub } = start({
      'POST /api/v1/sessions/one/files': [
        () => {
          useChatStore().forget()
          return json({ id: 'a'.repeat(32), name: 'a', bytes: 1, turn_id: null })()
        },
      ],
    })
    await chat.attach(one, [new File(['a'], 'a'), new File(['b'], 'b')])

    expect(chat.attached).toEqual({})
    expect(hub.asked).toHaveLength(1)
  })

  it('does not even send a file over the limit', async () => {
    const { chat, hub } = start({})
    await chat.attach(one, [new File([new Uint8Array(10_000_001)], 'big')])
    expect(chat.actionProblem).toBe('big: A file may have up to 10 MB.')
    expect(hub.asked).toEqual([])
  })

  it('returns to the sign-in on a 401 and keeps what was written', async () => {
    const { chat, session } = start({
      [read]: [json(conversation(done('Hi')))],
      [send]: [refused('unauthorized', 401)],
      'GET /api/v1/sign-in': [json({ kind: 'token' })],
    })
    await chat.open(one)
    chat.drafts['/c/one'] = 'Hello'
    expect(await chat.send(one, 'Hello')).toBe(false)

    expect(session.status).toBe('out')
    expect(session.formKey).toBeNull()
    expect(chat.drafts['/c/one']).toBe('Hello')
  })

  it('returns to the sign-in when the event stream says 401', async () => {
    const { chat, session } = start({
      [read]: [json(conversation(turn()))],
      [events]: [refused('unauthorized', 401)],
      'GET /api/v1/sign-in': [json({ kind: 'token' })],
    })
    await chat.open(one)
    await settle()

    expect(session.status).toBe('out')
  })

  it('takes the new form key when another tab has signed in again', async () => {
    const { chat, session, hub } = start({
      [read]: [json(conversation(done('Hi')))],
      [send]: [refused('invalid_form_key', 403), accepted],
      'GET /api/v1/me': [json({ person: { id: 'local', name: 'Ada' }, form_key: 'key-2' })],
    })
    await chat.open(one)
    expect(await chat.send(one, 'Hello')).toBe(false)
    expect(session.formKey).toBe('key-2')
    expect(await chat.send(one, 'Hello')).toBe(true)
    const sent = hub.to('POST', '/api/v1/sessions/one/messages')
    expect(sent.map(({ headers }) => headers.get('x-form-key'))).toEqual(['key-1', 'key-2'])
  })

  it('reloads when the agent takes a message before cancellation', async () => {
    const { chat, hub } = start({
      [read]: [json(conversation(null)), json(conversation(done('Taken')))],
      'DELETE /api/v1/sessions/one/messages/1': [refused('message_taken', 409)],
    })
    await chat.open(one)
    await chat.cancel(1)

    expect(hub.to('DELETE', '/api/v1/sessions/one/messages/1')[0]?.headers.get('x-form-key')).toBe(
      'key-1',
    )
    expect(chat.actionProblem).toContain('already took')
    expect(chat.conversation?.messages[0]?.turn?.state).toBe('done')
  })

  it('shows a stop only when the hub says so', async () => {
    const stream = openStream()
    let answer = (_: Response) => {}
    const { chat } = start({
      [read]: [json(conversation(turn())), json(conversation(turn({ state: 'stopping' })))],
      [events]: [stream.answer],
      'POST /api/v1/sessions/one/turns/t1/stop': [
        () => new Promise((resolve) => (answer = resolve)),
      ],
    })
    await chat.open(one)
    const stopping = chat.stop('t1')
    await settle()
    expect(chat.busy).toBe('stop')
    expect(chat.liveTurn?.state).toBe('running')
    answer(json({ state: 'stopping' })())
    await stopping
    expect(chat.liveTurn?.state).toBe('stopping')
    expect(chat.busy).toBeNull()
  })

  it('shows how a turn ended when it was too late to stop it', async () => {
    const { chat } = start({
      [read]: [json(conversation(turn())), json(conversation(done('Ready')))],
      [events]: [openStream().answer],
      'POST /api/v1/sessions/one/turns/t1/stop': [refused('turn_finished', 409)],
    })
    await chat.open(one)
    await chat.stop('t1')

    expect(chat.actionProblem).toBeNull()
    expect(chat.conversation?.messages[0]?.turn?.state).toBe('done')
  })

  it('answers the question that the person saw, and tells a refusal', async () => {
    const { chat, hub } = start({
      [read]: [json(conversation(turn({ state: 'waiting' })))],
      [events]: [openStream().answer],
      'POST /api/v1/sessions/one/turns/t1/approvals/a1': [refused('approval_expired', 409)],
    })
    await chat.open(one)
    await chat.answer({ turnId: 't1', id: 'a1', digest: 'sha256:1', decision: 'approve' })

    expect(hub.to('POST', '/api/v1/sessions/one/turns/t1/approvals/a1')[0]?.body).toEqual({
      decision: 'approve',
      action_digest: 'sha256:1',
    })
    expect(chat.actionProblem).toBe('The time to answer is over.')
  })

  it('answers a question with the words of the person, and tells a refusal', async () => {
    const path = '/api/v1/sessions/one/turns/t1/questions/q1'
    const { chat, hub } = start({
      [read]: [json(conversation(turn({ state: 'waiting' })))],
      [events]: [openStream().answer],
      [`POST ${path}`]: [refused('question_expired', 409)],
    })
    await chat.open(one)
    await chat.answerQuestion({ turnId: 't1', id: 'q1', answer: 'December' })

    expect(hub.to('POST', path)[0]?.body).toEqual({ answer: 'December' })
    expect(chat.actionProblem).toContain('The time to answer is over')
  })

  it('drops an answer that belongs to a conversation left behind', async () => {
    let late = (_: Response) => {}
    const { chat } = start({
      [read]: [() => new Promise((resolve) => (late = resolve))],
      'GET /api/v1/teams/ops/sessions/two': [
        json({ ...conversation(done('Two')), session_id: 'two' }),
      ],
    })
    const first = chat.open(one)
    await chat.open({ team: 'ops', name: 'two' })
    late(json(conversation(turn()))())
    await first

    expect(chat.conversation?.session_id).toBe('two')
    expect(chat.liveTurn).toBeNull()
  })

  it('reads again by itself when the hub did not answer', async () => {
    const { chat } = start({ [read]: [noAnswer, json(conversation(done('Hi')))] })
    await chat.open(one)
    expect(chat.readProblem).not.toBeNull()
    await vi.advanceTimersByTimeAsync(3000)

    expect(chat.readProblem).toBeNull()
    expect(chat.conversation).not.toBeNull()
  })

  it('shows nothing of a conversation that is no longer given', async () => {
    const { chat, hub } = start({
      [read]: [json(conversation(turn())), refused('unknown_session', 404)],
      [events]: [() => new Response(null, { status: 503 })],
    })
    await chat.open(one)
    await chat.refresh()
    expect(chat.missing).toBe(true)
    expect(chat.conversation).toBeNull()
    expect(chat.liveTurn).toBeNull()

    // And nobody follows its turn any more.
    const asked = hub.to('GET', '/api/v1/turns/t1/events').length
    await vi.advanceTimersByTimeAsync(60_000)
    expect(hub.to('GET', '/api/v1/turns/t1/events')).toHaveLength(asked)
  })

  it('says that there is no such conversation', async () => {
    const { chat } = start({ [read]: [refused('unknown_session', 404)] })
    await chat.open(one)

    expect(chat.missing).toBe(true)
  })
})
