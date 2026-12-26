import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import MemoryPage from '~/pages/memory.vue'
import { useChatStore } from '~/stores/chat'
import { useConversationsStore } from '~/stores/conversations'
import { useSessionStore } from '~/stores/session'
import { hubStandIn, json, refused } from '../hubStandIn'

const record = (id: string, text: string, more: object = {}) => ({
  id,
  text,
  origin: { author: 'p1', kind: 'person' },
  author_name: 'Ann',
  may_change: true,
  created_at: '2027-01-04T05:00:00Z',
  updated_at: '2027-01-04T05:00:00Z',
  ...more,
})
const tea = record('m1', 'Ann likes tea.')
const standUp = record('m2', 'Stand-up is at ten.', {
  origin: { author: 'p1', kind: 'agent', turn_id: 'turn-1' },
})
const theirs = record('m3', 'The server is called Volga.', {
  origin: { author: 'p2', kind: 'shared', source_id: 'm9' },
  author_name: 'Ben',
  may_change: false,
})

type Answer = () => Response
const stored = json({ id: 'm1' })

/** A hub with these records, where Ann is signed in and belongs to team ops. */
async function hub(more: Record<string, Answer[]> = {}) {
  const standIn = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: 'p1', name: 'Ann' }, form_key: 'key-1' })],
    'GET /api/v1/agents': [json({ teams: ['ops'], models: ['m-1'], model: 'm-1' })],
    'GET /api/v1/memories': [json({ memories: [tea, standUp] })],
    'GET /api/v1/teams/ops/memories': [json({ memories: [theirs] })],
    'POST /api/v1/memories': [json({ id: 'm4', replayed: false })],
    'PUT /api/v1/memories/m1': [stored],
    'DELETE /api/v1/memories/m1': [stored],
    'POST /api/v1/memories/m1/share': [json({ id: 'm5', replayed: false })],
    ...more,
  })
  vi.stubGlobal('fetch', standIn.fetch)
  await useSessionStore().load()
  return {
    standIn,
    changes: () => standIn.asked.filter((one) => one.method !== 'GET'),
  }
}

async function open(shows = 'Ann likes tea.') {
  const page = await mountSuspended(MemoryPage)
  await vi.waitFor(() => expect(page.text()).toContain(shows))
  await flushPromises()
  return page
}

const button = (page: VueWrapper, label: string) => page.find(`button[aria-label="${label}"]`)

const press = async (page: VueWrapper, label: string) => {
  await button(page, label).trigger('click')
  await flushPromises()
}

const word = async (page: VueWrapper, text: string) => {
  const found = page.findAll('button').find((one) => one.text() === text)
  await found!.trigger('click')
  await flushPromises()
}

afterEach(() => {
  useConversationsStore().forget()
  useChatStore().agents = null
  vi.unstubAllGlobals()
})

describe('the memory page', () => {
  it('shows each record with where it is from, the newest first', async () => {
    await hub()
    const page = await open()

    const rows = page.findAll('ul[aria-label="Records"] > li').map((row) => row.text())
    expect(rows[0]).toContain('Stand-up is at ten.')
    expect(rows[0]).toContain('Written by your agent on')
    expect(rows[1]).toContain('Written by you on')
    expect(page.find('a[download="memory.json"]').attributes('href')).toBe('/api/v1/memories')
  })

  it('marks the cited record even when it is not the newest', async () => {
    await hub()
    const page = await mountSuspended(MemoryPage, { route: '/memory#memory-m1' })
    await vi.waitFor(() => expect(page.text()).toContain('Ann likes tea.'))
    const cited = page.get('li[aria-current="location"]')
    expect(cited.attributes('id')).toBe('memory-m1')
    expect(cited.text()).toContain('Ann likes tea.')
    page.unmount()
  })

  it('adds, corrects, deletes and shares an own record', async () => {
    const { changes } = await hub()
    const page = await open()

    await page.find('textarea[aria-label="New record"]').setValue('Ann works in Samara.')
    await page.find('textarea[aria-label="New record"]').trigger('submit')
    await flushPromises()

    await press(page, 'Correct: Ann likes tea.')
    await page.find('textarea[aria-label="Text of the record"]').setValue('Ann likes coffee.')
    await page.find('textarea[aria-label="Text of the record"]').trigger('submit')
    await flushPromises()

    await press(page, 'Delete: Ann likes tea.')
    await word(page, 'Delete for good')

    expect(changes().map((one) => [one.method, one.path, one.body])).toEqual([
      ['POST', '/api/v1/memories', { text: 'Ann works in Samara.' }],
      ['PUT', '/api/v1/memories/m1', { text: 'Ann likes coffee.' }],
      ['DELETE', '/api/v1/memories/m1', null],
    ])
    expect(changes()[0]!.headers.get('idempotency-key')).toBeTruthy()
  })

  it('offers no change of a team record to whoever may not make one', async () => {
    await hub()
    const page = await open()

    page.findComponent({ name: 'USelect' }).vm.$emit('update:modelValue', 'ops')
    await vi.waitFor(() => expect(page.text()).toContain('The server is called Volga.'))

    expect(page.text()).toContain('Shared by Ben on')
    expect(button(page, 'Correct: The server is called Volga.').exists()).toBe(false)
    expect(button(page, 'Delete: The server is called Volga.').exists()).toBe(false)
    expect(page.find('textarea[aria-label="New record"]').exists()).toBe(false)
    expect(page.find('a[download="memory.json"]').attributes('href')).toBe(
      '/api/v1/teams/ops/memories',
    )
  })

  it('corrects a found record where it is, and says when search is off', async () => {
    const found = { ...theirs, may_change: true, team: 'ops' }
    const { changes } = await hub({
      'POST /api/v1/memories/search': [
        json({ memories: [found] }),
        json({ memories: [found] }),
        refused('memory_search_off', 404),
      ],
      'PUT /api/v1/teams/ops/memories/m3': [stored],
    })
    const page = await open()
    const field = page.find('input[aria-label="Search your memory and that of your teams"]')

    await field.setValue('server')
    await field.trigger('submit')
    await vi.waitFor(() => expect(page.text()).toContain('In team ops.'))
    await press(page, 'Correct: The server is called Volga.')
    await page.find('textarea[aria-label="Text of the record"]').setValue('It is called Oka.')
    await page.find('textarea[aria-label="Text of the record"]').trigger('submit')
    await flushPromises()

    expect(changes().map((one) => [one.path, one.body])).toEqual([
      ['/api/v1/memories/search', { query: 'server' }],
      ['/api/v1/teams/ops/memories/m3', { text: 'It is called Oka.' }],
      ['/api/v1/memories/search', { query: 'server' }],
    ])

    await field.trigger('submit')
    await vi.waitFor(() => expect(page.text()).toContain('Search is switched off on this hub.'))
  })
})
