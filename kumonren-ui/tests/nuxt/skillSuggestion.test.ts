import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import TurnView from '~/components/TurnView.vue'
import { useSessionStore } from '~/stores/session'
import { done, hubStandIn, json, refused } from '../hubStandIn'

const text = '---\nname: invoices\ndescription: "Reads."\n---\nRead the table.\n'

function suggested(skill_md = text) {
  return {
    kind: 'tool_call' as const,
    name: 'skills',
    arguments: '{}',
    outcome: 'returned' as const,
    result: 'Shown.',
    suggestion: { name: 'invoices', description: 'Reads.', skill_md },
  }
}

const version = json({
  version: 1,
  sha256: 'abc',
  files: [{ path: 'SKILL.md', text }],
  findings: [],
})
const history = (state: string, in_use: number | null = null) =>
  json({
    versions: [{ version: 1, state, sha256: 'abc' }],
    in_use,
    moves: in_use === null ? 0 : 1,
    may_publish: true,
  })
const absent = refused('unknown_skill', 404)
const ok = json({ replayed: false })

const at = '/api/v1/skills/invoices'
const writes = {
  [`PUT ${at}/versions/1`]: [ok],
  [`GET ${at}/versions/1`]: [version],
  [`POST ${at}/versions/1/steps`]: [ok],
  [`PUT ${at}/in-use`]: [ok],
}

/** The card in a turn, with p1 signed in. */
async function card(
  routes: Parameters<typeof hubStandIn>[0],
  team: string | null = null,
  steps = [suggested()],
) {
  const standIn = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: 'p1', name: 'p1' }, form_key: 'key' })],
    'GET /api/v1/sign-in': [json({ kind: 'token' })],
    ...routes,
  })
  vi.stubGlobal('fetch', standIn.fetch)
  await useSessionStore().load()
  const page = await mountSuspended(TurnView, {
    props: { turn: done('Ready.', { steps }), liveText: '', team },
  })
  await flushPromises()
  const button = (label: string) => page.findAll('button').find((one) => one.text() === label)
  const press = async (label: string) => {
    await button(label)!.trigger('click')
    await flushPromises()
  }
  const written = () =>
    standIn.asked.filter((one) => one.method !== 'GET').map((one) => `${one.method} ${one.path}`)
  return { page, standIn, button, press, written }
}

afterEach(() => vi.unstubAllGlobals())

describe('a suggested skill', () => {
  it('shows the last one of a name and writes nothing by itself', async () => {
    const older = suggested(text.replace('table', 'list'))
    const { page, written } = await card({ [`GET ${at}/history`]: [absent] }, null, [
      older,
      suggested(),
    ])

    expect(page.text()).toContain('Read the table.')
    expect(page.text()).not.toContain('Read the list.')
    expect(page.findAll('button').filter((one) => one.text() === 'Keep for me')).toHaveLength(1)
    expect(page.text()).not.toContain('for review')
    expect(written()).toEqual([])
  })

  it('is kept by one press', async () => {
    const { page, standIn, press, written } = await card({
      ...writes,
      // On opening, on the press, and after the draft is saved.
      [`GET ${at}/history`]: [absent, absent, history('draft')],
    })

    await press('Keep for me')

    await vi.waitFor(() => expect(page.text()).toContain('Kept.'))
    expect(written()).toEqual([
      `PUT ${at}/versions/1`,
      `POST ${at}/versions/1/steps`,
      `POST ${at}/versions/1/steps`,
      `PUT ${at}/in-use`,
    ])
    const [saved] = standIn.to('PUT', `${at}/versions/1`)
    expect(saved!.query).toEqual({ scope: 'personal/p1' })
    expect(saved!.body).toEqual({ files: [{ path: 'SKILL.md', text }] })
    expect(standIn.to('POST', `${at}/versions/1/steps`).map((one) => one.body)).toEqual([
      { step: 'submit', sha256: 'abc' },
      { step: 'publish', sha256: 'abc' },
    ])
    expect(standIn.to('PUT', `${at}/in-use`)[0]!.body).toEqual({ version: 1, moves: 0 })
    expect(page.find(`a[href*="/skills/invoices"]`).exists()).toBe(true)
  })

  it('goes on where a failed press stopped', async () => {
    const { page, press, written } = await card({
      ...writes,
      [`GET ${at}/history`]: [absent, absent, history('draft'), history('in_review')],
      [`POST ${at}/versions/1/steps`]: [ok, refused('try_again', 503), ok],
    })

    await press('Keep for me')
    expect(page.text()).toContain('The hub cannot do this right now.')
    await press('Keep for me')

    await vi.waitFor(() => expect(page.text()).toContain('Kept.'))
    expect(written().slice(3)).toEqual([`POST ${at}/versions/1/steps`, `PUT ${at}/in-use`])
  })

  it('is only sent to review for a team', async () => {
    const { page, standIn, press, written } = await card(
      // Both places on opening, then the press.
      { ...writes, [`GET ${at}/history`]: [absent, absent, absent, history('draft')] },
      'ops',
    )

    await press('Send to ops for review')

    await vi.waitFor(() => expect(page.text()).toContain('Sent to ops for review.'))
    expect(written()).toEqual([`PUT ${at}/versions/1`, `POST ${at}/versions/1/steps`])
    expect(standIn.to('PUT', `${at}/versions/1`)[0]!.query).toEqual({ scope: 'team/ops' })
  })

  it('shows that it is kept already', async () => {
    const { page, button } = await card({
      ...writes,
      [`GET ${at}/history`]: [history('published', 1)],
    })

    await vi.waitFor(() => expect(page.text()).toContain('Kept.'))
    expect(button('Keep for me')).toBeUndefined()
  })

  it('changes nothing when another skill has the name', async () => {
    const { page, press, written } = await card(
      { ...writes, [`GET ${at}/history`]: [history('draft')] },
      null,
      [suggested(text.replace('table', 'list'))],
    )

    await press('Keep for me')

    expect(page.text()).toContain('There is already a skill with this name.')
    expect(written()).toEqual([])
  })
})
