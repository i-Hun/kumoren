import { clearNuxtState } from '#imports'
import { flushPromises } from '@vue/test-utils'
import { mountSuspended } from '@nuxt/test-utils/runtime'
import { afterEach, describe, expect, it, vi } from 'vitest'
import SpendPage from '~/pages/spend.vue'
import { useSessionStore } from '~/stores/session'
import { firstDay } from '~/utils/spendSpan'
import { hubStandIn, json } from '../hubStandIn'

const row = {
  key: 'plan',
  label: 'Plan the launch',
  team: null,
  requests: 3,
  settled_micro: 1_500_000,
  held_micro: 0,
  input_tokens: 12_400,
  output_tokens: 900,
}
const none = { limit_micro: null, used_micro: 0 }
const team = {
  kind: 'team',
  id: 'ops',
  name: 'ops',
  limit_micro: 2_000_000,
  used_micro: 1_800_000,
  day: { limit_micro: 500_000, used_micro: 500_000 },
  month: none,
}

async function open(mayChange: boolean) {
  clearNuxtState('spend')
  const standIn = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: 'p1', name: 'Ann' }, form_key: 'key-1' })],
    'GET /api/v1/spend': [
      json({
        company: mayChange,
        teams: ['ops'],
        warnings: [
          { limit: 'team', team: 'ops', period: 'all', state: 'near' },
          { limit: 'team', team: 'ops', period: 'day', state: 'reached' },
        ],
      }),
    ],
    'GET /api/v1/spend/report': [json({ rows: [row] })],
    'GET /api/v1/limits': [json({ may_change: mayChange, limits: [team] })],
    'PUT /api/v1/limits/team/ops': [() => new Response(null, { status: 204 })],
  })
  vi.stubGlobal('fetch', standIn.fetch)
  await useSessionStore().load()
  const page = await mountSuspended(SpendPage)
  await vi.waitFor(() => expect(page.text()).toContain('Plan the launch'))
  await flushPromises()
  return { page, standIn }
}

afterEach(() => vi.unstubAllGlobals())

describe('spend', () => {
  it('shows the own spend by conversation and warns of a near limit', async () => {
    const { page, standIn } = await open(false)
    expect(standIn.to('GET', '/api/v1/spend/report')[0]!.query).toEqual({
      scope: 'own',
      by: 'conversation',
    })
    expect(page.text()).toContain('More than 80% of the spending limit of team ops is used.')
    expect(page.text()).toContain('The daily spending limit of team ops is used up')
    expect(page.text()).toContain('until the next day (UTC)')
    expect(page.text()).toContain('Total $1.50')
    expect(page.text()).toContain('12.4k / 900')
    expect(page.text()).toContain('Estimated cost')
    expect(page.text()).toContain('Today $0.50 of $0.50.')
    expect(page.text()).toContain('Used up')
    expect(page.text()).toContain('Only an administrator changes one.')
    expect(page.text()).not.toContain('Change limit')
  })

  it('lets an administrator change and remove a limit', async () => {
    const { page, standIn } = await open(true)
    const click = async (name: string) => {
      await page
        .findAll('button')
        .find((button) => button.text() === name)!
        .trigger(name === 'Save limit' ? 'submit' : 'click')
      await flushPromises()
    }
    await click('Change limit')
    await page.get('input[type="number"]').setValue('5')
    await click('Save limit')
    await click('Change limit')
    await click('Remove limit')
    await vi.waitFor(() => expect(standIn.to('PUT', '/api/v1/limits/team/ops')).toHaveLength(2))
    expect(standIn.to('PUT', '/api/v1/limits/team/ops').map((one) => one.body)).toEqual([
      { limit_micro: 5_000_000, period: 'all' },
      { limit_micro: null, period: 'all' },
    ])
  })

  it('starts a span of time on its first day in UTC', () => {
    const now = new Date('2027-03-03T23:30:00Z')
    expect(firstDay('all', now)).toBeUndefined()
    expect(firstDay('today', now)).toBe('2027-03-03')
    expect(firstDay('week', now)).toBe('2027-02-25')
    expect(firstDay('days30', now)).toBe('2027-02-02')
    expect(firstDay('month', now)).toBe('2027-03-01')
  })
})
