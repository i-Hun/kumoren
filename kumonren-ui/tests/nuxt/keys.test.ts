import { mountSuspended } from '@nuxt/test-utils/runtime'
import { afterEach, describe, expect, it, vi } from 'vitest'
import KeysPage from '~/pages/keys.vue'
import { useSessionStore } from '~/stores/session'
import { hubStandIn, json, refused } from '../hubStandIn'

const nightly = {
  id: 'k1',
  name: 'Nightly',
  owner: 'person/p1',
  owner_name: 'Ann',
  team: null,
  agent: 'company/reporter',
  created_at: '2027-01-01T00:00:00Z',
  expires_at: '2027-04-01T00:00:00Z',
  used_at: null,
  state: 'works',
  limit_micro: 5_000_000,
  used_micro: 120_000,
}

type Answer = () => Response

/** A hub with these answers to a new key, where Ann is signed in. */
async function hub(
  made: Answer[],
  away = true,
  managed: object[] = [],
  more: Record<string, Answer[]> = {},
) {
  const list = { works_while_away: away, keys: [nightly], makes_team_keys: managed.length > 0 }
  const standIn = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: 'p1', name: 'Ann' }, form_key: 'key-1' })],
    'GET /api/v1/keys': [json({ ...list, managed })],
    'POST /api/v1/keys': made,
    'POST /api/v1/teams/ops/keys': made,
    'PUT /api/v1/keys/k1': [nothing],
    'DELETE /api/v1/keys/k1': [nothing],
    'DELETE /api/v1/keys/k4': [nothing],
    ...more,
  })
  vi.stubGlobal('fetch', standIn.fetch)
  await useSessionStore().load()
  return () => standIn.asked.filter((one) => one.method !== 'GET')
}

const nothing = () => new Response(null, { status: 204 })

const secret = json({ id: 'k2', secret: 'shown-once', expires_at: nightly.expires_at })

async function open() {
  const page = await mountSuspended(KeysPage)
  await vi.waitFor(() => expect(page.text()).toContain('Nightly'))
  return page
}

afterEach(() => vi.unstubAllGlobals())

describe('keys', () => {
  it('shows what a key asks and what it spent', async () => {
    await hub([secret])
    const page = await open()
    expect(page.text()).toContain('Asks company/reporter.')
    expect(page.text()).toContain('Spent $0.12 of $5.00.')
    expect(page.text()).toContain('Never used.')
    expect(page.find('a[href$="/background"]').exists()).toBe(false)
  })

  it('makes a key and shows its secret', async () => {
    const changes = await hub([secret])
    const page = await open()
    await page.get('input[placeholder="Nightly report"]').setValue('Alerts')
    await page.get('input[placeholder="ops"]').setValue('ops')
    await page.findAll('form').at(-1)!.trigger('submit')

    const shown = 'input[aria-label="Secret of the key"]'
    await vi.waitFor(() => expect(page.find(shown).exists()).toBe(true))
    expect((page.get(shown).element as HTMLInputElement).value).toBe('shown-once')
    expect(page.text()).toContain('/api/v1/teams/ops/sessions/first/messages')
    expect(changes()).toHaveLength(1)
    expect(changes()[0]).toMatchObject({ method: 'POST', path: '/api/v1/keys' })
    expect(changes()[0]!.headers.get('x-form-key')).toBe('key-1')
    expect(changes()[0]!.body).toEqual({
      name: 'Alerts',
      team: 'ops',
      agent: null,
      days: 90,
      limit_micro: 5_000_000,
    })
  })

  it('sends a try without an answer again as the same request', async () => {
    const changes = await hub([refused('try_again', 503), secret])
    const page = await open()
    const form = page.findAll('form').at(-1)!
    await page.get('input[placeholder="Nightly report"]').setValue('Alerts')
    await form.trigger('submit')
    await vi.waitFor(() => expect(page.get('[role="alert"]').text()).toContain('Try again'))
    await vi.waitFor(() =>
      expect(
        page.get('button[aria-label="Revoke Nightly"]').attributes('disabled'),
      ).toBeUndefined(),
    )
    await form.trigger('submit')
    await vi.waitFor(() => expect(page.text()).toContain('Copy the key now'))
    expect(changes()).toHaveLength(2)
    expect(changes()[0]!.headers.get('idempotency-key')).toBeTruthy()
    expect(changes()[1]!.headers.get('idempotency-key')).toBe(
      changes()[0]!.headers.get('idempotency-key'),
    )
  })

  it('revokes a key only after a second word', async () => {
    const changes = await hub([secret])
    const page = await open()
    await page.get('button[aria-label="Revoke Nightly"]').trigger('click')
    expect(changes()).toEqual([])
    const sure = page.findAll('button').find((button) => button.text() === 'Revoke for good')
    await sure!.trigger('click')
    await vi.waitFor(() =>
      expect(changes()[0]).toMatchObject({ method: 'DELETE', path: '/api/v1/keys/k1' }),
    )
  })

  it('changes the limit', async () => {
    const changes = await hub([secret])
    const page = await open()
    await page.get('button[aria-label="Change the limit of Nightly"]').trigger('click')
    await page.get('input[aria-label="New limit in dollars"]').setValue('0.5')
    await page.findAll('form')[0]!.trigger('submit')
    await vi.waitFor(() => expect(changes()[0]!.body).toEqual({ limit_micro: 500_000 }))
    expect(changes()[0]).toMatchObject({ method: 'PUT', path: '/api/v1/keys/k1' })
  })

  it('makes and ends keys of teams for an administrator', async () => {
    const alerts = { ...nightly, id: 'k3', name: 'Alerts', owner: 'team/ops', owner_name: 'ops' }
    const report = { ...nightly, id: 'k4', name: 'Report', owner: 'person/p2', owner_name: 'Bo' }
    const changes = await hub([secret], true, [{ ...alerts, team: 'ops', agent: null }, report])
    const page = await open()
    expect(page.text()).toContain('Belongs to team ops. Asks the agent of team ops.')
    expect(page.text()).toContain('Belongs to Bo.')
    // The limit of another person is theirs.
    expect(page.find('button[aria-label="Change the limit of Alerts"]').exists()).toBe(true)
    expect(page.find('button[aria-label="Change the limit of Report"]').exists()).toBe(false)

    await page.get('input[placeholder="Nightly report"]').setValue('Pager')
    await page.get('input[placeholder="ops"]').setValue('ops')
    await page.get('button[role="checkbox"]').trigger('click')
    await page.findAll('form').at(-1)!.trigger('submit')
    await vi.waitFor(() =>
      expect(changes()[0]).toMatchObject({ method: 'POST', path: '/api/v1/teams/ops/keys' }),
    )
    expect(changes()[0]!.body).toEqual({
      name: 'Pager',
      agent: null,
      days: 90,
      limit_micro: 5_000_000,
    })

    await vi.waitFor(() =>
      expect(page.get('button[aria-label="Revoke Report"]').attributes('disabled')).toBeUndefined(),
    )
    await page.get('button[aria-label="Revoke Report"]').trigger('click')
    const sure = page.findAll('button').find((button) => button.text() === 'Revoke for good')
    await sure!.trigger('click')
    await vi.waitFor(() =>
      expect(changes()[1]).toMatchObject({ method: 'DELETE', path: '/api/v1/keys/k4' }),
    )
  })

  it('shows nobody else a way to make a key of a team', async () => {
    await hub([secret])
    const page = await open()
    expect(page.find('button[role="checkbox"]').exists()).toBe(false)
    expect(page.text()).not.toContain('Keys that you manage')
  })

  /** The notifications of Nightly, where the hub answers a new address so. */
  async function openNotifications(set: Answer) {
    const path = '/api/v1/keys/k1/notifications'
    const failing_since = '2027-01-02T00:00:00Z'
    const changes = await hub([secret], true, [{ ...nightly, id: 'k4', name: 'Report' }], {
      [`GET ${path}`]: [json({ url: 'https://hooks.example.com/in', failing_since })],
      [`PUT ${path}`]: [set],
      [`DELETE ${path}`]: [nothing],
    })
    const page = await open()
    // The address of another person is theirs.
    expect(page.find('button[aria-label="Notifications of Report"]').exists()).toBe(false)
    await page.get('button[aria-label="Notifications of Nightly"]').trigger('click')
    const address = 'input[aria-label="Address for Nightly"]'
    await vi.waitFor(() =>
      expect((page.get(address).element as HTMLInputElement).value).toContain('/in'),
    )
    return { page, address, path, changes }
  }

  it('sets where the program hears of its turns', async () => {
    const { page, address, path, changes } = await openNotifications(json({ secret: 'whsec_once' }))
    expect(page.get('[role="status"]').text()).toContain('Nothing has arrived there since')
    await page.get(address).setValue(' https://hooks.example.com/new ')
    await page.findAll('form')[0]!.trigger('submit')
    const shown = 'input[aria-label="Secret of the signatures"]'
    await vi.waitFor(() => expect(page.find(shown).exists()).toBe(true))
    expect((page.get(shown).element as HTMLInputElement).value).toBe('whsec_once')
    expect(changes()).toHaveLength(1)
    const body = { url: 'https://hooks.example.com/new' }
    expect(changes()[0]).toMatchObject({ method: 'PUT', path, body })
  })

  it('says why an address was not taken', async () => {
    const { page } = await openNotifications(refused('host_not_listed', 422))
    await page.findAll('form')[0]!.trigger('submit')
    await vi.waitFor(() =>
      expect(page.get('[role="alert"]').text()).toBe('The operator has not allowed this host.'),
    )
    expect(page.find('input[aria-label="Secret of the signatures"]').exists()).toBe(false)
  })

  it('switches the notifications off', async () => {
    const { page, path, changes } = await openNotifications(nothing)
    const off = page.findAll('button').find((button) => button.text() === 'Switch off')
    await off!.trigger('click')
    await vi.waitFor(() => expect(changes()[0]).toMatchObject({ method: 'DELETE', path }))
  })

  it('sets one address for all conversations of the person', async () => {
    const changes = await hub([secret], true, [], {
      'GET /api/v1/notifications': [json({ url: null, failing_since: null, notifications: [] })],
      'PUT /api/v1/notifications': [json({ secret: 'whsec_mine' })],
    })
    const page = await open()
    const address = page.get('input[aria-label="Address for your conversations"]')
    await address.setValue('https://hooks.example.com/me')
    await address.element.closest('form')!.dispatchEvent(new Event('submit'))
    const shown = 'input[aria-label="Secret of the signatures"]'
    await vi.waitFor(() => expect(page.find(shown).exists()).toBe(true))
    expect(changes()[0]).toMatchObject({ method: 'PUT', path: '/api/v1/notifications' })
  })

  it('says when keys stop with the browser', async () => {
    await hub([secret], false)
    const page = await open()
    expect(page.get('[role="status"]').text()).toContain('only while you are signed in')
    expect(page.find('a[href$="/background"]').exists()).toBe(true)
  })
})
