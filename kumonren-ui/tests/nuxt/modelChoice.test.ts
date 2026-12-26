import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import ConversationView from '~/components/ConversationView.vue'
import NewConversation from '~/pages/index.vue'
import { useChatStore } from '~/stores/chat'
import {
  conversation,
  done,
  hubStandIn,
  json,
  noAnswer,
  openStream,
  refused,
  turn,
} from '../hubStandIn'

const catalogue = (models: string[]) =>
  json({
    model: 'operator',
    models,
    profile: 'guided',
    teams: ['ops'],
    mattermost: false,
    company_sign_in: false,
    autonomy: 'full',
  })

function modelSelect(page: VueWrapper) {
  return page
    .findAllComponents({ name: 'USelect' })
    .find((item) => item.vm.$attrs['aria-label'] === 'Model')!
}

afterEach(() => {
  useChatStore().forget()
  vi.unstubAllGlobals()
})

it.each([null, 'ops'])(
  'requires a choice before sending to %s and keeps it for a retry',
  async (team) => {
    const chat = useChatStore()
    chat.nextTeam = team
    const path = `/api/v1${team ? `/teams/${team}` : ''}/sessions/${chat.nextName}/messages`
    const hub = hubStandIn({
      'GET /api/v1/agents': [catalogue(['operator', 'small'])],
      [`POST ${path}`]: [noAnswer],
    })
    vi.stubGlobal('fetch', hub.fetch)
    const page = await mountSuspended(NewConversation)
    await flushPromises()
    await page.get('textarea').setValue('Hello')
    expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
    await page.get('form').trigger('submit')
    await flushPromises()
    expect(hub.to('POST', path)).toHaveLength(0)
    expect(page.get('[role="combobox"][aria-label="Model"]').text()).toContain('Choose a model')
    expect(page.text()).not.toContain('operator')
    modelSelect(page).vm.$emit('update:modelValue', 'small')
    await flushPromises()
    await page.get('form').trigger('submit')
    await flushPromises()
    page.unmount()

    const again = await mountSuspended(NewConversation)
    await flushPromises()
    expect(again.get('[aria-label="Model"]').text()).toContain('small')
    await again.get('button[aria-label="Send"]').trigger('click')
    await flushPromises()
    const sent = hub.to('POST', path)
    expect(sent.map(({ body }) => body)).toEqual(Array(2).fill({ text: 'Hello', model: 'small' }))
    expect(sent[1]!.headers.get('idempotency-key')).toBe(sent[0]!.headers.get('idempotency-key'))
    again.unmount()
  },
)

it('shows a profile only for the model it describes, including after changing the choice', async () => {
  const hub = hubStandIn({ 'GET /api/v1/agents': [catalogue(['operator', 'small'])] })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(NewConversation)
  await flushPromises()
  expect(page.get('footer').text()).not.toContain('Profile:')
  const select = modelSelect(page)
  select.vm.$emit('update:modelValue', 'operator')
  await flushPromises()
  expect(page.get('footer').text()).toContain('Profile: guided')
  select.vm.$emit('update:modelValue', 'small')
  await flushPromises()
  expect(page.get('footer').text()).not.toContain('Profile:')
  page.unmount()
})

it.each(['operator', 'small', 'retired'])(
  'does not borrow a different model’s profile for a conversation using %s',
  async (model) => {
    const hub = hubStandIn({
      'GET /api/v1/agents': [catalogue(['operator', 'small'])],
      'GET /api/v1/sessions/one': [json({ ...conversation(done('Hello')), model })],
    })
    vi.stubGlobal('fetch', hub.fetch)
    const page = await mountSuspended(ConversationView, {
      props: { address: { team: null, name: 'one' } },
    })
    await flushPromises()
    const header = page.get('header').text()
    expect(header).toContain(model)
    if (model === 'operator') expect(header).toContain('Profile: guided')
    else expect(header).not.toContain('Profile:')
    page.unmount()
  },
)

it('can read the catalogue again without sending the draft on a guess', async () => {
  const hub = hubStandIn({
    'GET /api/v1/agents': [noAnswer, catalogue(['operator', 'small'])],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(NewConversation)
  await flushPromises()
  await page.get('textarea').setValue('Hello')
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(hub.asked.some(({ method }) => method === 'POST')).toBe(false)
  expect(page.get('[role="alert"]').text()).toContain('Could not load the models')
  await page.get('[role="alert"] button').trigger('click')
  await flushPromises()
  expect(page.get('textarea').element.value).toBe('Hello')
  expect(page.get('[aria-label="Model"]').text()).toContain('Choose a model')
  expect(page.find('[role="alert"]').exists()).toBe(false)
  page.unmount()
})

it('keeps the draft and requires another choice if the only model was replaced', async () => {
  const chat = useChatStore()
  const path = `/api/v1/sessions/${chat.nextName}/messages`
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['operator']), catalogue(['new'])],
    [`POST ${path}`]: [refused('model_unavailable', 409), noAnswer],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(NewConversation)
  await flushPromises()
  await page.get('textarea').setValue('Keep these words')
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(page.get('[role="alert"]').text()).toContain('Choose another model')
  expect(page.get('textarea').element.value).toBe('Keep these words')
  expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(hub.to('POST', path)).toHaveLength(1)

  modelSelect(page).vm.$emit('update:modelValue', 'new')
  await flushPromises()
  await page.get('form').trigger('submit')
  await flushPromises()
  const sent = hub.to('POST', path)
  expect(sent.map(({ body }) => body)).toEqual([
    { text: 'Keep these words', model: 'operator' },
    { text: 'Keep these words', model: 'new' },
  ])
  expect(sent[1]!.headers.get('idempotency-key')).not.toBe(sent[0]!.headers.get('idempotency-key'))
  page.unmount()
})

it('offers a fresh address after losing a reply and a model, without moving the attached file', async () => {
  const chat = useChatStore()
  chat.nextTeam = 'ops'
  const name = chat.nextName
  const path = `/api/v1/teams/ops/sessions/${name}`
  const file = { id: 'a'.repeat(32), name: 'a.csv', bytes: 1, turn_id: null }
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['operator']), catalogue(['new'])],
    [`POST ${path}/files`]: [json(file)],
    [`POST ${path}/messages`]: [noAnswer, refused('model_unavailable', 409)],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(NewConversation)
  await flushPromises()
  await page.get('textarea').setValue('Check this')
  await chat.attach({ team: 'ops', name }, [new File(['a'], 'a.csv')])
  await page.get('form').trigger('submit')
  await flushPromises()
  await page.get('form').trigger('submit')
  await flushPromises()

  const attempts = hub.to('POST', `${path}/messages`)
  expect(attempts.map(({ body }) => body)).toEqual(
    Array(2).fill({ text: 'Check this', model: 'operator', files: [file.id] }),
  )
  expect(attempts[1]!.headers.get('idempotency-key')).toBe(
    attempts[0]!.headers.get('idempotency-key'),
  )
  expect(page.get('[role="alert"]').text()).toContain('may already')
  expect(page.get('footer a').attributes('href')).toContain(`/t/ops/${name}`)
  expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
  expect(page.get('[role="alert"] button').text()).toBe('Start a new conversation')
  await page.get('[role="alert"] button').trigger('click')
  await flushPromises()
  expect(chat.nextName).not.toBe(name)
  expect(page.get('textarea').element.value).toBe('Check this')
  expect(page.get('footer').text()).toContain('Attach the files again')
  expect(page.find('[aria-label="Remove a.csv"]').exists()).toBe(false)
  expect(hub.asked.filter(({ path }) => path.endsWith('/messages'))).toHaveLength(2)

  const fresh = `/api/v1/teams/ops/sessions/${chat.nextName}`
  const next = hubStandIn({ [`POST ${fresh}/messages`]: [noAnswer] })
  vi.stubGlobal('fetch', next.fetch)
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(next.to('POST', `${fresh}/messages`)[0]?.body).toEqual({
    text: 'Check this',
    model: 'new',
  })
  page.unmount()
})

it('does not retry a stale model choice at an address the hub says is already bound', async () => {
  const chat = useChatStore()
  const name = chat.nextName
  const path = `/api/v1/sessions/${name}/messages`
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['operator']), catalogue(['operator', 'small'])],
    [`POST ${path}`]: [refused('other_model', 412)],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(NewConversation)
  await flushPromises()
  await page.get('textarea').setValue('Still needed')
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(page.get('[role="alert"]').text()).toContain('already uses another model')
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(hub.to('POST', path)).toHaveLength(1)
  await page.get('[role="alert"] button').trigger('click')
  await flushPromises()
  expect(chat.nextName).not.toBe(name)
  expect(page.get('[aria-label="Model"]').text()).toContain('Choose a model')
  expect(page.get('textarea').element.value).toBe('Still needed')
  expect(hub.asked.filter(({ method }) => method === 'POST')).toHaveLength(1)
  page.unmount()
})

it('offers a way out when the refreshed catalogue still lists the refused model', async () => {
  const chat = useChatStore()
  const path = `/api/v1/sessions/${chat.nextName}/messages`
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['operator'])],
    [`POST ${path}`]: [refused('model_unavailable', 409)],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(NewConversation)
  await flushPromises()
  await page.get('textarea').setValue('Keep this')
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
  expect(page.get('[role="alert"] button').text()).toBe('Start a new conversation')
  expect(page.get('footer').text()).not.toContain('Profile:')
  page.unmount()
})

it('offers the only replacement model without losing a refused follow-up', async () => {
  const original = { ...conversation(done('Hello')), model: 'operator' }
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['operator']), catalogue(['new'])],
    'GET /api/v1/sessions/one': [
      json(original),
      json(original),
      json({ ...original, model: 'new' }),
    ],
    'POST /api/v1/sessions/one/messages': [refused('model_unavailable', 409), noAnswer],
    'PUT /api/v1/sessions/one/settings': [json({})],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(ConversationView, {
    props: { address: { team: null, name: 'one' } },
  })
  await flushPromises()
  expect(page.get('header').text()).toContain('Profile: guided')
  await page.get('textarea').setValue('Follow up')
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(page.get('header').text()).not.toContain('Profile:')
  expect(page.get('header').text()).toContain('operator')
  expect(page.get('textarea').element.value).toBe('Follow up')
  expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
  expect(page.get('[aria-label="Model"]').text()).toContain('Choose a model')
  modelSelect(page).vm.$emit('update:modelValue', 'new')
  await flushPromises()
  expect(hub.to('PUT', '/api/v1/sessions/one/settings')[0]?.body).toEqual({ model: 'new' })
  expect(page.get('header').text()).toContain('new')
  expect(page.get('summary').text()).not.toContain('Model: new')
  expect(page.get('textarea').element.value).toBe('Follow up')
  expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeUndefined()
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(hub.to('POST', '/api/v1/sessions/one/messages')[1]?.body).toEqual({ text: 'Follow up' })
  page.unmount()
})

it('allows a model choice for unbound history as well as an empty conversation', async () => {
  const old = { ...conversation(done('First', { models: ['historical'] })), model: null }
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['operator', 'small'])],
    'GET /api/v1/sessions/one': [json(old)],
    'POST /api/v1/sessions/one/messages': [noAnswer],
    'GET /api/v1/sessions/upload': [json({ ...conversation(), session_id: 'upload' })],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const open = (name: string) =>
    mountSuspended(ConversationView, { props: { address: { team: null, name } } })
  const page = await open('one')
  await flushPromises()
  expect(page.get('[aria-label="Model"]').text()).toContain('Choose a model')
  expect(page.get('header').text()).not.toContain('operator')
  expect(page.get('header').text()).not.toContain('Profile:')
  expect(page.get('summary').text()).toContain('Model: historical')
  expect(page.get('[role="region"]').text()).toContain('First')
  expect(page.get('footer [role="alert"]').text()).toContain('Choose a model')
  await page.get('textarea').setValue('Follow-up')
  expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
  expect(page.get('button[aria-label="Attach files"]').attributes('disabled')).toBeDefined()
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(hub.to('POST', '/api/v1/sessions/one/messages')).toHaveLength(0)
  page.unmount()

  const empty = await open('upload')
  await flushPromises()
  expect(empty.get('[aria-label="Model"]').text()).toContain('Choose a model')
  await empty.get('textarea').setValue('First message')
  expect(empty.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
  empty.unmount()
})

it('shows the recorded model and exact cost with each answer after removal', async () => {
  const record = conversation(
    done('First', { models: ['earlier'], cost: { settled_micro: 101, held_micro: 0 } }),
    done('Second', { models: ['retired'], cost: { settled_micro: 1999, held_micro: 0 } }),
    turn({ state: 'failed', code: 'model_unavailable' }),
  )
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['operator', 'small'])],
    'GET /api/v1/teams/ops/sessions/one': [json({ ...record, model: 'retired' })],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(ConversationView, {
    props: { address: { team: 'ops', name: 'one' } },
  })
  await flushPromises()
  const [first, second] = page.findAll('details > summary')
  expect(first!.text()).toContain('Model: earlier')
  expect(first!.text()).toContain('$0.000101')
  expect(second!.text()).toContain('Model: retired')
  expect(second!.text()).toContain('$0.001999')
  expect(page.get('header').text()).toContain('retired')
  expect(page.get('header').text()).toContain('$0.0021')
  expect(page.get('footer [role="alert"]').text()).toContain('Choose another model')
  await page.get('textarea').setValue('This cannot be sent')
  expect(page.get('button[aria-label="Send"]').attributes('disabled')).toBeDefined()
  await page.get('form').trigger('submit')
  await flushPromises()
  expect(hub.asked.filter(({ method }) => method === 'POST')).toHaveLength(0)
  expect(page.get('[aria-label="Model"]').text()).toContain('Choose a model')
  expect(page.text()).not.toContain('operator')
  expect(page.get('[role="region"]').text()).toContain('no longer available')
  expect(page.text()).not.toContain('Start a new conversation')
  page.unmount()
})

it('keeps the confirmed model when another tab started a turn before a change', async () => {
  const path = '/api/v1/teams/ops/sessions/one'
  const first = done('Ready')
  const hub = hubStandIn({
    'GET /api/v1/agents': [catalogue(['m-1', 'small'])],
    [`GET ${path}`]: [
      json(conversation(first)),
      json(conversation(first, turn({ state: 'waiting' }))),
    ],
    [`PUT ${path}/settings`]: [refused('turn_running', 409)],
    'GET /api/v1/turns/t1/events': [openStream().answer],
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(ConversationView, {
    props: { address: { team: 'ops', name: 'one' } },
  })
  await flushPromises()
  expect(page.get('[aria-label="Model"]').attributes('disabled')).toBeUndefined()
  modelSelect(page).vm.$emit('update:modelValue', 'small')
  await flushPromises()
  expect(hub.to('PUT', `${path}/settings`)[0]?.body).toEqual({ model: 'small' })
  expect(page.get('[role="alert"]').text()).toContain('turn')
  expect(page.get('[aria-label="Model"]').text()).toContain('m-1')
  expect(page.get('[aria-label="Model"]').attributes('disabled')).toBeDefined()
  page.unmount()
})
