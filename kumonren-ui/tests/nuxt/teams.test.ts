import { mountSuspended } from '@nuxt/test-utils/runtime'
import { clearNuxtState } from '#imports'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import SideMenu from '~/components/SideMenu.vue'
import BackgroundPage from '~/pages/background.vue'
import MattermostPage from '~/pages/mattermost.vue'
import MembersPage from '~/pages/teams/[team]/index.vue'
import TeamsPage from '~/pages/teams/index.vue'
import { hubStandIn, json, refused } from '../hubStandIn'

const company = '/api/v1/sandbox-hosts'
const ops = '/api/v1/teams/ops/sandbox-hosts'
const runtime = { launcher: true, images: 3, sizes: 2, events: [] }

const hub = (routes: Parameters<typeof hubStandIn>[0]) => {
  const standIn = hubStandIn({
    [`GET ${company}`]: [json({ hosts: null, may_change: false, runtime })],
    [`GET ${ops}`]: [json({ hosts: null, may_change: false })],
    ...routes,
  })
  vi.stubGlobal('fetch', standIn.fetch)
  return standIn
}

afterEach(() => vi.unstubAllGlobals())

const button = (page: VueWrapper, text: string) =>
  page.findAll('button').find((one) => one.text() === text)!

async function click(page: VueWrapper, text: string) {
  await button(page, text).trigger('click')
  await flushPromises()
}

describe('the teams', () => {
  const list = (teams: string[], may_create: boolean) => json({ teams, may_create })

  it('are listed, and one is created by who may', async () => {
    const standIn = hub({
      'GET /api/v1/teams': [list(['ops'], true), list(['ops', 'web'], true)],
      'POST /api/v1/teams': [json({ team: 'web' }, 201)],
    })
    const page = await mountSuspended(TeamsPage)
    await vi.waitFor(() => expect(page.text()).toContain('ops'))
    await page.get('input[aria-label="Name of the new team"]').setValue('web')
    await page.get('input[aria-label="Name of the new team"]').trigger('submit')
    await vi.waitFor(() => expect(page.text()).toContain('Board of web'))
    expect(standIn.to('POST', '/api/v1/teams')[0]!.body).toEqual({ team: 'web' })
  })

  it('offer no creation to who may not', async () => {
    hub({ 'GET /api/v1/teams': [list([], false)] })
    const page = await mountSuspended(TeamsPage)
    await vi.waitFor(() => expect(page.text()).toContain('You manage no team.'))
    expect(page.text()).not.toContain('New team')
    expect(page.text()).toContain('Open the board')
  })
})

describe('the members of a team', () => {
  const at = '/api/v1/teams/ops/members'
  const roster = json({
    members: [{ id: 'p2', name: 'Bo', role: 'member', seen: 4 }],
    candidates: [{ id: 'p3', name: 'Cy', seen: 0 }],
    history: [{ at: '2026-12-24T08:00:00Z', by: 'Ann', member: 'Bo', role: 'member' }],
  })
  const open = () => mountSuspended(MembersPage, { route: '/teams/ops' })

  it('show names as text even when they contain markup', async () => {
    const name = '<img src=x onerror=alert(1)>'
    hub({
      [`GET ${at}`]: [
        json({
          members: [{ id: 'p2', name, role: 'member', seen: 4 }],
          candidates: [],
          history: [],
        }),
      ],
    })
    const page = await open()
    await vi.waitFor(() => expect(page.text()).toContain(name))
    expect(page.find('img[src="x"]').exists()).toBe(false)
  })

  it('shows when a role changed in the time zone of the reader', async () => {
    hub({ [`GET ${at}`]: [roster] })
    const page = await open()
    await vi.waitFor(() => expect(page.find('time').exists()).toBe(true))
    const time = page.find('time')
    expect(time.attributes('datetime')).toBe('2026-12-24T08:00:00Z')
    expect(time.text()).toBe(
      new Date('2026-12-24T08:00:00Z').toLocaleString(undefined, {
        dateStyle: 'medium',
        timeStyle: 'short',
      }),
    )
    expect(page.text()).not.toContain('2026-12-24T08:00:00Z')
  })

  it('are removed with what the page showed, and a stale change is told', async () => {
    const standIn = hub({
      [`GET ${at}`]: [roster],
      [`PUT ${at}/p2`]: [refused('role_changed', 409)],
    })
    const page = await open()
    await vi.waitFor(() => expect(page.text()).toContain('Ann made Bo a member'))
    await click(page, 'Remove')
    expect(standIn.to('PUT', `${at}/p2`)[0]!.body).toEqual({ role: null, seen: 4 })
    expect(page.get('[role="alert"]').text()).toContain('Somebody changed this role')
    expect(standIn.to('GET', at)).toHaveLength(2)
  })

  it('get another role, and a candidate is added', async () => {
    const standIn = hub({
      [`GET ${at}`]: [roster],
      [`PUT ${at}/p2`]: [() => new Response(null, { status: 204 })],
      [`PUT ${at}/p3`]: [() => new Response(null, { status: 204 })],
    })
    const page = await open()
    await vi.waitFor(() => expect(page.text()).toContain('Ann made Bo a member'))
    const selects = () => page.findAllComponents({ name: 'USelect' })
    selects()[0]!.vm.$emit('update:modelValue', 'lead')
    await flushPromises()
    await vi.waitFor(() => expect(standIn.to('GET', at)).toHaveLength(2))
    selects()[1]!.vm.$emit('update:modelValue', 'p3')
    await flushPromises()
    await page.get('form').trigger('submit')
    await flushPromises()
    expect(standIn.to('PUT', `${at}/p2`)[0]!.body).toEqual({ role: 'lead', seen: 4 })
    expect(standIn.to('PUT', `${at}/p3`)[0]!.body).toEqual({ role: 'member', seen: 0 })
  })

  it('leave no choice of a person who can no longer be added', async () => {
    const candidates = (...ids: string[]) =>
      json({ members: [], candidates: ids.map((id) => ({ id, name: id, seen: 0 })), history: [] })
    hub({
      [`GET ${at}`]: [candidates('p3', 'p4'), candidates('p4')],
      [`PUT ${at}/p3`]: [refused('person_not_active', 422)],
    })
    const page = await open()
    await vi.waitFor(() => expect(page.text()).toContain('Add a person'))
    const person = () => page.findAllComponents({ name: 'USelect' })[0]!
    person().vm.$emit('update:modelValue', 'p3')
    await flushPromises()
    await page.get('form').trigger('submit')
    await vi.waitFor(() => expect(person().props('modelValue')).toBe(''))
    expect(button(page, 'Add').attributes('disabled')).toBeDefined()
  })

  it('are not shown to who may not manage the team', async () => {
    hub({ [`GET ${at}`]: [refused('unknown_team', 404)] })
    const page = await open()
    await vi.waitFor(() => expect(page.text()).toContain('There is no such team'))
    expect(page.text()).not.toContain('Members')
  })
})

describe('the hosts of sandboxes', () => {
  const log = (hosts: string[] | null) => json({ hosts, may_change: true, runtime })
  const done = () => new Response(null, { status: 204 })
  const teams = json({ teams: ['ops'], may_create: true })
  const roster = json({ members: [], candidates: [], history: [] })
  const field = (page: VueWrapper) =>
    page.get('input[aria-label="Hosts, with commas between them"]')

  it('of the company are set and reset by an administrator', async () => {
    const standIn = hub({
      'GET /api/v1/teams': [teams],
      [`GET ${company}`]: [log(null), log(['pypi.org', 'a.example']), log(null)],
      [`PUT ${company}`]: [done],
      [`DELETE ${company}`]: [done],
    })
    const page = await mountSuspended(TeamsPage)
    await vi.waitFor(() => expect(page.text()).toContain('All that the operator allows.'))
    await field(page).setValue(' pypi.org, a.example, ')
    await field(page).trigger('submit')
    await vi.waitFor(() => expect(page.text()).toContain('Now: pypi.org, a.example'))
    expect(standIn.to('PUT', company)[0]!.body).toEqual({ hosts: ['pypi.org', 'a.example'] })
    await click(page, 'Reset the list')
    await vi.waitFor(() => expect(page.text()).toContain('All that the operator allows.'))
    expect(standIn.to('DELETE', company)).toHaveLength(1)
  })

  it('of the company are not asked for by who creates no team', async () => {
    const standIn = hub({ 'GET /api/v1/teams': [json({ teams: ['ops'], may_create: false })] })
    const page = await mountSuspended(TeamsPage)
    await vi.waitFor(() => expect(page.text()).toContain('Board of ops'))
    expect(page.text()).not.toContain('Hosts of')
    expect(standIn.to('GET', company)).toHaveLength(0)
  })

  it('of a team are only shown to its lead', async () => {
    const standIn = hub({
      'GET /api/v1/teams/ops/members': [roster],
      [`GET ${ops}`]: [json({ hosts: [], may_change: false })],
    })
    const page = await mountSuspended(MembersPage, { route: '/teams/ops' })
    await vi.waitFor(() => expect(page.text()).toContain('Now: None.'))
    expect(page.text()).not.toContain('Save the hosts')
    expect(page.text()).not.toContain('Sandbox activity')
    expect(standIn.to('GET', company)).toHaveLength(0)
  })

  it('that the hub refuses are told, and the text stays', async () => {
    hub({
      'GET /api/v1/teams/ops/members': [roster],
      [`GET ${ops}`]: [json({ hosts: null, may_change: true })],
      [`PUT ${ops}`]: [json({ error: 'invalid', field: 'hosts' }, 422)],
    })
    const page = await mountSuspended(MembersPage, { route: '/teams/ops' })
    await vi.waitFor(() => expect(page.text()).toContain('As for the company.'))
    await field(page).setValue('*.org')
    await field(page).trigger('submit')
    await vi.waitFor(() => expect(page.text()).toContain('The field "hosts" is not valid.'))
    expect((field(page).element as HTMLInputElement).value).toBe('*.org')
  })
})

describe('the link to Mattermost', () => {
  it('gets a code and unlinks', async () => {
    hub({
      'POST /api/v1/mattermost/code': [json({ code: 'ABC123' })],
      'DELETE /api/v1/mattermost': [() => new Response(null, { status: 204 })],
    })
    const page = await mountSuspended(MattermostPage)
    await click(page, 'Get a code')
    expect(page.text()).toContain('link ABC123')
    await click(page, 'Unlink')
    expect(page.text()).toContain('is not linked')
    expect(page.text()).not.toContain('ABC123')
  })

  it('says why WhatsApp did not get a message', async () => {
    const notSent = { why: 'reply_window', since: '2026-01-01T00:00:00Z', conversation: 's1' }
    const standIn = hub({
      'GET /api/v1/agents': [
        json({
          model: 'm',
          models: ['m'],
          profile: 'guided',
          teams: [],
          mattermost: true,
          chat: 'WhatsApp',
          company_sign_in: false,
          autonomy: 'full',
        }),
      ],
      'GET /api/v1/mattermost': [json({ not_sent: notSent })],
    })
    const page = await mountSuspended(MattermostPage)
    await vi.waitFor(() => expect(page.text()).toContain('within 24 hours of your last message'))
    expect(standIn.to('GET', '/api/v1/mattermost')).not.toHaveLength(0)
  })
})

describe('work while you are away', () => {
  const grant = (state: string) => json({ grant: state })

  it('is withdrawn and allowed again', async () => {
    const standIn = hub({
      'GET /api/v1/background': [grant('given'), grant('withdrawn'), grant('absent')],
      'PUT /api/v1/background': [() => new Response(null, { status: 204 })],
    })
    const page = await mountSuspended(BackgroundPage)
    await vi.waitFor(() => expect(button(page, 'Withdraw')).toBeDefined())
    await click(page, 'Withdraw')
    await click(page, 'Allow again')
    expect(standIn.to('PUT', '/api/v1/background').map((one) => one.body)).toEqual([
      { allowed: false },
      { allowed: true },
    ])
    expect(page.get('a[href="/login/background?to=app"]').text()).toBe('Allow')
  })
  it('can be refused before it was ever asked, with what is kept told first', async () => {
    const standIn = hub({
      'GET /api/v1/background': [grant('absent'), grant('withdrawn')],
      'PUT /api/v1/background': [() => new Response(null, { status: 204 })],
    })
    const page = await mountSuspended(BackgroundPage)
    await vi.waitFor(() => expect(button(page, 'Do not ask at sign-in')).toBeDefined())
    expect(page.text()).toContain('keeps a token of your company sign-in, encrypted')
    expect(page.text()).toContain('only to ask whether your account is still open')
    await click(page, 'Do not ask at sign-in')
    expect(standIn.to('PUT', '/api/v1/background')[0]!.body).toEqual({ allowed: false })
    expect(page.text()).toContain('You have withdrawn the permission.')
  })
})

describe('the menu', () => {
  const agents = (on: boolean) => ({
    'GET /api/v1/agents': [
      json({
        model: 'm',
        models: ['m'],
        profile: 'guided',
        teams: [],
        mattermost: on,
        ...(on ? { chat: 'Telegram' } : {}),
        company_sign_in: on,
        autonomy: 'full',
      }),
    ],
  })

  it('marks the page Spend while a limit is near', async () => {
    for (const warnings of [[], [{ limit: 'own', team: null, state: 'near' }]]) {
      clearNuxtState('spend')
      const standIn = hub({ ...agents(false), 'GET /api/v1/spend': [json({ warnings })] })
      const menu = await mountSuspended(SideMenu)
      await vi.waitFor(() => expect(standIn.to('GET', '/api/v1/spend')).not.toHaveLength(0))
      await flushPromises()
      expect(menu.text().includes('a limit is near')).toBe(warnings.length > 0)
    }
  })

  it('names only what the hub has configured', async () => {
    for (const on of [true, false]) {
      const standIn = hub(agents(on))
      const menu = await mountSuspended(SideMenu)
      await vi.waitFor(() => expect(standIn.to('GET', '/api/v1/agents')).toHaveLength(1))
      await flushPromises()
      expect(menu.text().includes('Telegram')).toBe(on)
      expect(menu.text().includes('Work while you are away')).toBe(on)
    }
  })
})
