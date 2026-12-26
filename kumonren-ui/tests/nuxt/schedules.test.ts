import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import SchedulesPage from '~/pages/schedules.vue'
import { useChatStore } from '~/stores/chat'
import { useConversationsStore } from '~/stores/conversations'
import { useSessionStore } from '~/stores/session'
import { hubStandIn, json, listed, noAnswer, refused } from '../hubStandIn'

const report = {
  id: 't1',
  name: 'Report',
  prompt: 'Sum up the night',
  team: null,
  conversation: null,
  next_at: '2027-01-04T05:00:00Z',
  paused: false,
  script: null,
  cron: '0 9 * * 1-5',
  zone: 'Europe/Samara',
}
const alarms = {
  ...report,
  id: 't2',
  name: 'Alarms',
  team: 'ops',
  conversation: 'on-call',
  next_at: null,
  cron: undefined,
  zone: undefined,
  script: './check.sh',
  event: { check: 'token', header: 'x-token', path: '/hooks/t2' },
}
const past = {
  ...report,
  id: 't3',
  name: 'Past',
  cron: undefined,
  zone: undefined,
  next_at: null,
}

const nothing = () => new Response(null, { status: 204 })

type Answer = () => Response

/** A hub with these triggers, where Ann is signed in. */
async function hub(
  triggers: object[] = [report, alarms, past],
  more: Record<string, Answer[]> = {},
  away = true,
) {
  const standIn = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: 'p1', name: 'Ann' }, form_key: 'key-1' })],
    'GET /api/v1/triggers': [json({ works_while_away: away, triggers })],
    'GET /api/v1/agents': [json({ teams: ['ops'], models: ['m-1'], model: 'm-1' })],
    'PUT /api/v1/triggers/t1/paused': [nothing],
    'DELETE /api/v1/triggers/t1': [nothing],
    ...more,
  })
  vi.stubGlobal('fetch', standIn.fetch)
  await useSessionStore().load()
  return {
    standIn,
    changes: () => standIn.asked.filter((one) => one.method !== 'GET'),
  }
}

async function open(shows = 'Report') {
  const page = await mountSuspended(SchedulesPage)
  await vi.waitFor(() => expect(page.text()).toContain(shows))
  await flushPromises()
  return page
}

const press = async (page: VueWrapper, label: string) => {
  await page.get(`button[aria-label="${label}"]`).trigger('click')
  await flushPromises()
}

const submit = (page: VueWrapper) => page.findAll('form').at(-1)!.trigger('submit')

async function fill(page: VueWrapper) {
  await page.get('input[placeholder="Morning report"]').setValue(' Nightly ')
  await page.get('textarea[placeholder^="Sum up"]').setValue('Look at the logs')
}

/** A choice of the form, by its value. */
async function choose(page: VueWrapper, value: string) {
  await page.get(`button[role="radio"][value="${value}"]`).trigger('click')
  await flushPromises()
}

afterEach(() => {
  useConversationsStore().forget()
  useChatStore().agents = null
  vi.unstubAllGlobals()
})

describe('schedules and events', () => {
  it('says when each starts and what it asks', async () => {
    await hub()
    const page = await open()
    expect(page.text()).toContain('Repeats at "0 9 * * 1-5" in Europe/Samara. Next on')
    expect(page.text()).toContain('Asks your own agent.')
    expect(page.text()).toContain('Starts on each event of a program.')
    expect(page.text()).toContain('Asks the agent of team ops.')
    expect(page.text()).toContain('/hooks/t2')
    expect(page.text()).toContain('The secret comes in the header x-token.')
    expect(page.find('a[href$="/t/ops/on-call"]').exists()).toBe(true)
    expect(page.text()).toContain('Once. Nothing is left to start.')
    // A time that has started cannot be paused; an event can.
    expect(page.find('button[aria-label="Pause Past"]').exists()).toBe(false)
    expect(page.find('button[aria-label="Pause Alarms"]').exists()).toBe(true)
    expect(page.find('a[href$="/background"]').exists()).toBe(false)
  })

  it('says when they stop with the browser', async () => {
    await hub([report], {}, false)
    const page = await open()
    expect(page.get('[role="status"]').text()).toContain('only while you are signed in')
    expect(page.find('a[href$="/background"]').exists()).toBe(true)
  })

  it('pauses, and lets a paused one go on', async () => {
    const { changes } = await hub([report])
    const page = await open()
    await press(page, 'Pause Report')
    expect(changes()[0]).toMatchObject({
      method: 'PUT',
      path: '/api/v1/triggers/t1/paused',
      body: { paused: true },
    })
    expect(changes()[0]!.headers.get('x-form-key')).toBe('key-1')

    const again = await hub([{ ...report, paused: true }])
    const paused = await open()
    expect(paused.text()).toContain('Paused')
    expect(paused.text()).not.toContain('Next on')
    await press(paused, 'Resume Report')
    expect(again.changes()[0]!.body).toEqual({ paused: false })
  })

  it('removes only after a second word', async () => {
    const { changes } = await hub([report])
    const page = await open()
    await press(page, 'Remove Report')
    expect(changes()).toEqual([])
    const sure = page.findAll('button').find((button) => button.text() === 'Remove for good')
    await sure!.trigger('click')
    await vi.waitFor(() =>
      expect(changes()[0]).toMatchObject({ method: 'DELETE', path: '/api/v1/triggers/t1' }),
    )
  })

  it('shows the past starts and why one was not sent', async () => {
    const at = '2027-01-01T05:00:00Z'
    await hub([report], {
      'GET /api/v1/triggers/t1/runs': [
        json({
          runs: [
            { planned_at: at, state: 'sent', conversation: 'trigger-t1-1' },
            { planned_at: at, state: 'refused', note: 'not_in_team' },
            { planned_at: at, state: 'refused', note: 'message_cancelled' },
            { planned_at: at, state: 'due' },
          ],
        }),
      ],
    })
    const page = await open()
    await press(page, 'Starts of Report')
    await vi.waitFor(() => expect(page.text()).toContain('Waits to be sent.'))
    expect(page.text()).toContain('Not sent. You are not in the team any more.')
    expect(page.text()).toContain('Not sent. The message was cancelled.')
    expect(page.find('a[href$="/c/trigger-t1-1"]').exists()).toBe(true)
  })

  it('says whether the result reached the chat', async () => {
    const at = '2027-01-01T05:00:00Z'
    const sent = { planned_at: at, state: 'sent', conversation: 'trigger-t1-1' }
    await hub([{ ...report, report: 'chat_if_news' }], {
      'GET /api/v1/triggers/t1/runs': [
        json({
          runs: [
            { ...sent, delivery: 'delivered' },
            { ...sent, delivery: 'quiet' },
            { ...sent, delivery: 'waiting', delivery_note: 'not_sent' },
            { ...sent, delivery: 'failed', delivery_note: 'chat_not_linked' },
            { ...sent, delivery: 'failed', delivery_note: 'message_cancelled' },
          ],
        }),
      ],
    })
    const page = await open()
    expect(page.text()).toContain('Results go to your chat when there is something to report.')
    await press(page, 'Starts of Report')
    await vi.waitFor(() => expect(page.text()).toContain('In your chat.'))
    expect(page.text()).toContain('Nothing to report.')
    expect(page.text()).toContain('Not in your chat yet. The chat did not take it.')
    expect(page.text()).toContain('Not sent to your chat. Your chat account is not linked.')
    expect(page.text()).toContain('Not sent to your chat. The message was cancelled.')
  })

  it('asks for the result in the chat', async () => {
    const { changes } = await hub([report], {
      'POST /api/v1/triggers': [refused('chat_not_linked', 409)],
    })
    const page = await open()
    await fill(page)
    await page.get('input[type="datetime-local"]').setValue('2027-03-01T09:30')
    page.findAllComponents({ name: 'USelect' }).at(-1)!.vm.$emit('update:modelValue', 'chat')
    await submit(page)
    await vi.waitFor(() =>
      expect(page.get('[role="alert"]').text()).toContain('Link your chat account first'),
    )
    expect(changes()[0]!.body).toMatchObject({ report: 'chat' })
  })

  it('makes one that repeats', async () => {
    const { changes } = await hub([report], {
      'POST /api/v1/triggers': [json({ id: 't9' })],
    })
    const page = await open()
    await fill(page)
    await choose(page, 'cron')
    await page.get('input[placeholder="0 9 * * 1-5"]').setValue(' 30 8 * * * ')
    await page.get('input[placeholder="Europe/Berlin"]').setValue('Europe/Samara')
    await submit(page)
    await vi.waitFor(() => expect(changes()).toHaveLength(1))
    expect(changes()[0]!.body).toEqual({
      name: 'Nightly',
      prompt: 'Look at the logs',
      team: null,
      conversation: null,
      script: null,
      cron: '30 8 * * *',
      zone: 'Europe/Samara',
    })
    expect(page.find('input[aria-label="Secret for the events"]').exists()).toBe(false)
  })

  it('sends a single time as the instant of the clock here', async () => {
    const { changes } = await hub([report], {
      'POST /api/v1/triggers': [json({ id: 't9' })],
    })
    const page = await open()
    await fill(page)
    await page.get('input[type="datetime-local"]').setValue('2027-03-01T09:30')
    await submit(page)
    await vi.waitFor(() => expect(changes()).toHaveLength(1))
    expect(changes()[0]!.body).toMatchObject({ at: new Date('2027-03-01T09:30').toISOString() })
    expect(changes()[0]!.body).not.toHaveProperty('cron')
  })

  it('shows where a program sends its events, and the secret', async () => {
    const { changes } = await hub([report], {
      'POST /api/v1/triggers': [json({ id: 't9', path: '/hooks/t9', secret: 'shown-once' })],
    })
    const page = await open()
    await fill(page)
    await choose(page, 'event')
    await submit(page)
    const secret = 'input[aria-label="Secret for the events"]'
    await vi.waitFor(() => expect(page.find(secret).exists()).toBe(true))
    expect((page.get(secret).element as HTMLInputElement).value).toBe('shown-once')
    const address = page.get('input[aria-label="Address for the events"]')
    expect((address.element as HTMLInputElement).value).toBe(`${window.location.origin}/hooks/t9`)
    expect(changes()[0]!.body).toMatchObject({ event: { check: 'standard' } })
  })

  it('narrows the events to the values of one field', async () => {
    const { changes } = await hub([report], {
      'POST /api/v1/triggers': [json({ id: 't9', path: '/hooks/t9', secret: 'shown-once' })],
    })
    const page = await open()
    await fill(page)
    await choose(page, 'event')
    await page.get('input[placeholder="action"]').setValue(' action ')
    const create = () => page.findAll('button').find((button) => button.text() === 'Create')!
    // A field without values is half a filter.
    await flushPromises()
    expect(create().attributes('disabled')).toBeDefined()
    await page.get('input[placeholder="opened, synchronize"]').setValue('opened, synchronize,')
    await submit(page)
    await vi.waitFor(() => expect(changes()).toHaveLength(1))
    expect(changes()[0]!.body).toMatchObject({
      event: { only: { field: 'action', values: ['opened', 'synchronize'] } },
    })
  })

  it('offers the conversations of the chosen agent', async () => {
    const { changes } = await hub([report], {
      'POST /api/v1/triggers': [json({ id: 't9' })],
    })
    useConversationsStore().$patch({
      entries: [
        listed('mine', { title: 'My notes' }),
        listed('on-call', { team: 'ops', title: 'On call' }),
      ],
    })
    useChatStore().agents = { teams: ['ops'], models: ['m-1'], model: 'm-1' } as never
    const page = await open()
    // For a single time the form has two choices: the agent, then the conversation.
    const select = (label: 'Agent' | 'Conversation') =>
      page.findAllComponents({ name: 'USelect' })[label === 'Agent' ? 0 : 1]!
    const offered = () =>
      (select('Conversation').props('items') as { label: string }[]).map((item) => item.label)
    expect(offered()).toEqual(['A new one each time', 'My notes'])
    select('Agent').vm.$emit('update:modelValue', 'ops')
    await flushPromises()
    expect(offered()).toEqual(['A new one each time', 'On call'])

    await fill(page)
    // A conversation of one agent is not one of another.
    select('Conversation').vm.$emit('update:modelValue', 'on-call')
    select('Agent').vm.$emit('update:modelValue', 'Personal agent')
    await flushPromises()
    expect(select('Conversation').props('modelValue')).toBe('a new one')
    select('Agent').vm.$emit('update:modelValue', 'ops')
    await flushPromises()
    select('Conversation').vm.$emit('update:modelValue', 'on-call')
    await page.get('input[type="datetime-local"]').setValue('2027-03-01T09:30')
    await submit(page)
    await vi.waitFor(() => expect(changes()).toHaveLength(1))
    expect(changes()[0]!.body).toMatchObject({ team: 'ops', conversation: 'on-call' })
  })

  it('says why one was not made, and keeps what was typed', async () => {
    await hub([report], { 'POST /api/v1/triggers': [refused('never_starts', 422)] })
    const page = await open()
    await fill(page)
    await page.get('input[type="datetime-local"]').setValue('2020-01-01T09:30')
    await submit(page)
    await vi.waitFor(() =>
      expect(page.get('[role="alert"]').text()).toContain('This would never start'),
    )
    expect(page.text()).not.toContain('It is not known if this was made')
    const name = page.get('input[placeholder="Morning report"]').element as HTMLInputElement
    expect(name.value).toBe(' Nightly ')
  })

  it('warns against a second one when no answer came', async () => {
    await hub([report], { 'POST /api/v1/triggers': [noAnswer] })
    const page = await open()
    await fill(page)
    await page.get('input[type="datetime-local"]').setValue('2027-03-01T09:30')
    await submit(page)
    await vi.waitFor(() => expect(page.text()).toContain('It is not known if this was made'))
  })
})
