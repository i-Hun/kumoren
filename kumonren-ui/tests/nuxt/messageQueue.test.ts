import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import ConversationView from '~/components/ConversationView.vue'
import { useChatStore } from '~/stores/chat'
import { conversation, done, hubStandIn, json, refused } from '../hubStandIn'

async function open(team: string | null, routes: Parameters<typeof hubStandIn>[0]) {
  const hub = hubStandIn({
    'GET /api/v1/agents': [json({ model: 'm-1', models: ['m-1'] })],
    'GET /api/v1/written-agents': [json({ agents: [] })],
    ...routes,
  })
  vi.stubGlobal('fetch', hub.fetch)
  const page = await mountSuspended(ConversationView, {
    props: { address: { team, name: 'one' } },
  })
  await flushPromises()
  return { page, hub }
}

afterEach(() => {
  useChatStore().forget()
  vi.unstubAllGlobals()
})

it('lets a person cancel a waiting message but not a correction already offered', async () => {
  const path = '/api/v1/teams/ops/sessions/one'
  const read = conversation(done('Hello'), null, null)
  read.messages[1]!.waiting = false
  const after = structuredClone(read)
  Object.assign(after.messages[2]!, { waiting: false, cancelled: true, correction_read: null })
  const { page, hub } = await open('ops', {
    [`GET ${path}`]: [json(read), json(after)],
    [`DELETE ${path}/messages/3`]: [json({})],
  })
  const actions = page.findAll('article button')
  expect(actions.map((button) => button.text())).toEqual(['Cancel'])
  await actions[0]!.trigger('click')
  await flushPromises()
  expect(hub.to('DELETE', `${path}/messages/3`)).toHaveLength(1)
  expect(page.get('article[id="3"]').text()).toContain('Cancelled, the agent did not get it.')
  expect(page.find('article button').exists()).toBe(false)
  page.unmount()
})

it('moves only between waiting neighbours of one kind in the order the hub gave', async () => {
  const read = conversation(done('Hello'), null, null, null, null)
  read.messages[2]!.correction_read = null
  read.messages[3]!.waiting = false
  read.messages[1]!.sequence = 9
  const moved = [0, 4, 2, 3, 1].map((i) => read.messages[i]!)
  const { page, hub } = await open(null, {
    'GET /api/v1/sessions/one': [json(read), json({ ...read, messages: moved }), json(read)],
    'PUT /api/v1/sessions/one/queue': [json({})],
  })
  const moves = () => page.findAll('article button').filter((b) => b.text().startsWith('Move'))
  expect(moves().map((b) => b.text())).toEqual(['Move down', 'Move up'])
  await moves()[0]!.trigger('click')
  await flushPromises()
  expect(page.findAll('article')[1]!.attributes('id')).toBe('5')
  await moves()[1]!.trigger('click')
  await flushPromises()
  expect(hub.to('PUT', '/api/v1/sessions/one/queue').map((r) => r.body)).toEqual([
    { sequences: [5, 9] },
    { sequences: [9, 5] },
  ])
  page.unmount()
})

it('shows the new turn and explains why a queued message could not move', async () => {
  const path = '/api/v1/teams/ops/sessions/one'
  const read = conversation(null, null)
  for (const message of read.messages) message.correction_read = null
  const { page } = await open('ops', {
    [`GET ${path}`]: [json(read), json(conversation(done('Taken'), null))],
    [`PUT ${path}/queue`]: [refused('message_taken', 409)],
  })
  await page
    .findAll('article button')
    .find((b) => b.text() === 'Move up')!
    .trigger('click')
  await flushPromises()
  expect(page.get('[role="alert"]').text()).toContain('already took')
  expect(page.get('[role="region"]').text()).toContain('Taken')
  expect(page.text()).not.toContain('Move up')
  page.unmount()
})
