import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import SideMenu from '~/components/SideMenu.vue'
import WikiPage from '~/pages/wiki/[id].vue'
import WikiList from '~/pages/wiki/index.vue'
import { useSessionStore } from '~/stores/session'
import { dateTime } from '~/utils/dateTime'
import { ended, hubStandIn, json, noAnswer, refused } from '../hubStandIn'

const waiting = {
  paused: false,
  last_at: '',
  changes: 0,
  tokens: 0,
  pages: [] as { id: string; title: string }[],
}
const settings = (installed: boolean, collection = waiting) =>
  json({
    installation: { enabled: installed, may_change: false },
    personal: { enabled: installed, may_change: true },
    collection,
    teams: [{ team: 'ops', enabled: installed, may_change: false }],
  })
const page = {
  id: 'wiki-1',
  team: null,
  kind: 'project',
  agent: '',
  title: 'Release plan',
  version: 1,
  confirmed_at: '2027-01-04T05:00:00Z',
}

const first = {
  title: page.title,
  version: 1,
  written_at: page.confirmed_at,
  author: 'Ann',
  statements: [{ text: 'Ship on Friday.', source: 'person:p1', by_person: true }],
}
const latest = {
  ...first,
  version: 2,
  title: 'Release and support',
  author: 'Ben',
  statements: [...first.statements, { text: 'Ben is on call.', source: 'rota', by_person: false }],
}
const detail = (current: typeof first, ...earlier: (typeof first)[]) =>
  json({
    ...page,
    team: 'ops',
    title: current.title,
    version: current.version,
    may_edit: true,
    may_delete: false,
    history: [current, ...earlier],
  })

type Answer = () => Response

/** A hub with these switches, where Ann is signed in. */
async function hub(read: Answer, person: string, more: Record<string, Answer[]> = {}) {
  const standIn = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: person, name: 'Ann' }, form_key: 'key-1' })],
    'GET /api/v1/agents': [json({ teams: ['ops'], models: ['m-1'], model: 'm-1' })],
    'GET /api/v1/sessions': [json({ conversations: [] })],
    'GET /api/v1/spend': [json({})],
    'GET /api/v1/wiki/settings': [read],
    'GET /api/v1/wiki/pages': [json({ pages: [page] })],
    'GET /api/v1/wiki/pages/wiki-2': [refused('unknown_page', 404)],
    ...more,
  })
  vi.stubGlobal('fetch', standIn.fetch)
  await useSessionStore().load()
  return standIn
}

async function press(opened: VueWrapper, label: string) {
  const button = opened.findAll('button').find((one) => one.text() === label)
  await button!.trigger('click')
}

async function saveDraft(save: Answer, reload: Answer) {
  const standIn = await hub(settings(true), 'p1', {
    'GET /api/v1/wiki/pages/wiki-1': [detail(first), reload, detail(latest, first)],
    'PUT /api/v1/wiki/pages/wiki-1': [save, ended],
  })
  const opened = await mountSuspended(WikiPage, { route: '/wiki/wiki-1' })
  await vi.waitFor(() => expect(opened.text()).toContain('Ship on Friday.'))
  await press(opened, 'Edit')
  await opened.get('form input').setValue('My plan')
  await opened.get('textarea').setValue('Ship on Monday.')
  await opened.get('form').trigger('submit')
  await flushPromises()
  return { opened, saves: () => standIn.to('PUT', '/api/v1/wiki/pages/wiki-1') }
}

afterEach(() => vi.unstubAllGlobals())

describe('the wiki', () => {
  it('has no section in the menu while it is off', async () => {
    const standIn = await hub(settings(false), 'p1')
    const menu = await mountSuspended(SideMenu)
    await vi.waitFor(() => expect(standIn.to('GET', '/api/v1/wiki/settings')).not.toHaveLength(0))
    await flushPromises()

    expect(menu.find('a[href="/app/wiki"]').exists()).toBe(false)
    menu.unmount()
  })

  it('has its section once it is on', async () => {
    await hub(settings(true), 'p2')
    const menu = await mountSuspended(SideMenu)

    await vi.waitFor(() => expect(menu.find('a[href="/app/wiki"]').exists()).toBe(true))
    menu.unmount()
  })

  it('shows the last automatic update and pauses and resumes without hiding pages', async () => {
    const last = {
      paused: false,
      last_at: '2027-01-04T05:00:00Z',
      changes: 2,
      tokens: 317,
      pages: [
        { id: 'wiki-2', title: 'Ana' },
        { id: page.id, title: page.title },
      ],
    }
    const read = settings(true, last)
    const standIn = await hub(read, 'collector', {
      'GET /api/v1/wiki/settings': [
        read,
        settings(true, { ...last, paused: true }),
        settings(true, { ...last, pages: [] }),
      ],
      'PUT /api/v1/wiki/settings': [ended],
    })
    const list = await mountSuspended(WikiList, { route: '/wiki' })
    await vi.waitFor(() => expect(list.text()).toContain('Release plan'))
    expect(list.text()).toContain(`Last run: ${dateTime(last.last_at)}`)
    expect(list.text()).toContain('2 changes')
    expect(list.text()).toContain('317 tokens')
    const links = () => list.findAll('ul[aria-label="Changed pages"] a')
    expect(links().map((a) => [a.text(), a.attributes('href')])).toEqual([
      ['Ana', '/app/wiki/wiki-2'],
      [page.title, '/app/wiki/wiki-1'],
    ])

    await press(list, 'Pause updates')
    await flushPromises()
    expect(list.text()).toContain('Updates are paused')
    expect(links()).toHaveLength(2)
    expect(list.text()).toContain('Release plan')
    await press(list, 'Resume updates')
    await flushPromises()
    expect(list.text()).toContain('Pause updates')
    expect(links()).toHaveLength(0)
    expect(list.text()).not.toContain('Ana')
    expect(standIn.to('PUT', '/api/v1/wiki/settings').map((one) => one.body)).toEqual([
      { of: 'collection', enabled: false },
      { of: 'collection', enabled: true },
    ])
    list.unmount()
  })

  it('does not reuse private titles from the menu when rereading the wiki fails', async () => {
    const last = {
      ...waiting,
      changes: 1,
      last_at: page.confirmed_at,
      pages: [{ id: 'wiki-2', title: 'Former colleague' }],
    }
    const read = settings(true, last)
    await hub(read, 'returning', { 'GET /api/v1/wiki/settings': [read, noAnswer] })
    const menu = await mountSuspended(SideMenu)
    await vi.waitFor(() => expect(menu.find('a[href="/app/wiki"]').exists()).toBe(true))
    menu.unmount()

    const list = await mountSuspended(WikiList, { route: '/wiki' })
    await flushPromises()
    expect(list.text()).not.toContain('Former colleague')
    list.unmount()
  })

  it('lists the own pages, searches them and changes to a team', async () => {
    const standIn = await hub(settings(true), 'p3')
    const list = await mountSuspended(WikiList)
    await vi.waitFor(() => expect(list.text()).toContain('Release plan'))

    await list.find('input[type="search"]').setValue('plan')
    await list.find('input[type="search"]').trigger('submit')
    await flushPromises()
    list.findComponent({ name: 'UTabs' }).vm.$emit('update:modelValue', 'ops')
    await flushPromises()

    const asked = () => standIn.to('GET', '/api/v1/wiki/pages').map((one) => one.query)
    await vi.waitFor(() => expect(asked().at(-1)).toEqual({ team: 'ops' }))
    expect(asked()).toContainEqual({ q: 'plan' })
    list.unmount()
  })

  it.each(['/wiki', '/wiki?team=closed'])(
    'opens an enabled wiki from the menu with cached settings at %s',
    async (route) => {
      const standIn = await hub(
        json({
          installation: { enabled: true, may_change: false },
          personal: { enabled: false, may_change: true },
          collection: waiting,
          teams: [
            { team: 'closed', enabled: false, may_change: false },
            { team: 'ops', enabled: true, may_change: false },
          ],
        }),
        route,
      )
      const menu = await mountSuspended(SideMenu)
      await vi.waitFor(() => expect(menu.find('a[href="/app/wiki"]').exists()).toBe(true))
      menu.unmount()

      const list = await mountSuspended(WikiList, { route })
      await flushPromises()
      expect(standIn.to('GET', '/api/v1/wiki/pages').map((one) => one.query)).toEqual([
        { team: 'ops' },
      ])
      expect(list.get('[role="tab"][aria-selected="true"]').text()).toBe('Team ops')
      expect(list.text()).toContain('No runs yet')
      expect(list.text()).toContain('Pause updates')
      expect(list.text()).toContain('Release plan')
      await press(list, 'New page')
      expect(list.text()).toContain('Create the page')
      list.unmount()
    },
  )

  it('links dated statements and their earlier versions to their own sources', async () => {
    const older = {
      text: 'Ship on Friday.',
      source: '2027-01-03 conversation:release:7',
      by_person: false,
    }
    const newer = {
      text: 'Ship on Monday.',
      source: '2027-01-04 memory:m2',
      by_person: false,
    }
    await hub(settings(true), 'author', {
      'GET /api/v1/wiki/pages/wiki-1': [
        json({
          ...page,
          version: 2,
          may_edit: true,
          may_delete: true,
          history: [
            {
              ...latest,
              author: null,
              statements: [
                { ...older, text: `[Superseded 2027-01-04] ${older.text}` },
                newer,
                { text: 'Note.', source: 'https://example.org', by_person: true },
              ],
            },
            { ...first, author: null, statements: [older] },
          ],
        }),
      ],
    })
    const opened = await mountSuspended(WikiPage, { route: '/wiki/wiki-1' })
    await vi.waitFor(() => expect(opened.text()).toContain(newer.text))
    const current = opened.get('ul[aria-label="Statements"]')
    expect(current.text()).toContain('[Superseded 2027-01-04] Ship on Friday.')
    expect(current.get('a[href="/app/c/release#7"]').text()).toContain('2027-01-03')
    expect(current.get('a[href="/app/memory#memory-m2"]').text()).toContain('2027-01-04')
    expect(current.findAll('a')).toHaveLength(2)
    await opened.get('ol button').trigger('click')
    await vi.waitFor(() => expect(opened.get('ol a').attributes('href')).toBe('/app/c/release#7'))
    opened.unmount()
  })

  it('shows the newer page with its sources alongside the draft before saving over it', async () => {
    const { opened, saves } = await saveDraft(refused('changed', 409), detail(latest, first))

    expect(opened.get('h1').text()).toBe('Release and support')
    expect(opened.get('ul[aria-label="Statements"]').text()).toContain('Ben is on call.')
    expect(opened.get('ul[aria-label="Statements"]').text()).toContain('Source: rota')
    expect(opened.get<HTMLInputElement>('form input').element.value).toBe('My plan')
    expect(opened.get('textarea').element.value).toBe('Ship on Monday.')

    await press(opened, 'Add a statement')
    await opened.get('[aria-label="Statement 2"]').setValue('Ben is on call.')
    await opened.get('[aria-label="Source of statement 2"]').setValue('rota')
    await opened.get('form').trigger('submit')
    await flushPromises()

    expect(saves()[1]!.body).toEqual({
      seen: 2,
      title: 'My plan',
      statements: [
        { text: 'Ship on Monday.', source: 'person:p1' },
        { text: 'Ben is on call.', source: 'rota' },
      ],
    })
    expect(opened.find('form').exists()).toBe(false)
    opened.unmount()
  })

  it.each([
    ['a conflict', refused('changed', 409)],
    ['a successful save', ended],
  ] as const)('keeps the draft when reloading fails after %s', async (_, save) => {
    const { opened, saves } = await saveDraft(save, noAnswer)

    expect(opened.get<HTMLInputElement>('form input').element.value).toBe('My plan')
    expect(opened.get('textarea').element.value).toBe('Ship on Monday.')
    expect(opened.text()).toContain('No answer from the hub.')
    expect(opened.get('form button[type="submit"]').text()).toBe('Reload page')
    await opened.get('form').trigger('submit')
    await flushPromises()
    expect(saves()).toHaveLength(1)
    expect(opened.text()).toContain('Ben is on call.')
    expect(opened.get('textarea').element.value).toBe('Ship on Monday.')
    opened.unmount()
  })

  it('shows nothing of a page of a colleague at its direct link', async () => {
    await hub(settings(true), 'p4')
    const opened = await mountSuspended(WikiPage, { route: '/wiki/wiki-2' })

    await vi.waitFor(() =>
      expect(opened.text()).toContain('There is no such page, or it is not for you.'),
    )
    expect(opened.text()).not.toContain('Source:')
    expect(opened.text()).not.toContain('Edit')
    opened.unmount()
  })
})
