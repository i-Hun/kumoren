import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import TaskPage from '~/pages/teams/[team]/board/[task].vue'
import { useSessionStore } from '~/stores/session'
import { hubStandIn, json } from '../hubStandIn'

const board = '/api/v1/teams/ops/board'
const one = `${board}/t1`
const actions = `${one}/actions`
const task = {
  id: 't1',
  title: 'Fix the build',
  body: '[evidence-required]\r\nRun the integration tests.',
  status: 'review',
  assignee: 'agent',
  assignment: 1,
  revision: 2,
  waits_for: [],
  block: null,
}
const plan = {
  mode: 'classic',
  criterion: null,
  check_command: null,
  max_cycles: null,
  budget_micro: null,
  deadline: null,
  start_at: null,
  start_note: null,
}
const attempt = {
  revision: 2,
  who: 'agent',
  result: 'Test result: 23 passed',
  note: null,
  answer: null,
}

function shown(values: object = {}, extra: object = {}) {
  return json({
    task: { ...task, ...values },
    attempts: [attempt],
    run: null,
    plan,
    cycles: [],
    cost_micro: 0,
    ...extra,
  })
}

let page: VueWrapper

afterEach(() => {
  page?.unmount()
  vi.unstubAllGlobals()
})

async function open(...reads: (() => Response)[]) {
  const hub = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: 'p1', name: 'Ann' }, form_key: 'key-1' })],
    [`GET ${board}`]: [json({ tasks: [] })],
    [`GET ${one}`]: reads,
    [`POST ${actions}`]: [json({ task, replayed: false })],
  })
  vi.stubGlobal('fetch', hub.fetch)
  await useSessionStore().load()
  page = await mountSuspended(TaskPage, { route: '/teams/ops/board/t1' })
  await flushPromises()
  return hub
}

describe('evidence on an agent task', () => {
  it('shows the requirement and criteria instead of the marker before the first start', async () => {
    await open(shown({ status: 'ready', revision: 0 }, { attempts: [] }))
    expect(page.text()).toContain('Evidence required')
    expect(page.text()).toContain('Acceptance criteria')
    expect(page.text()).toContain('Run the integration tests.')
    expect(page.text()).not.toContain('[evidence-required]')
    expect(page.text()).toContain('Start')
    expect(page.find('[role="radiogroup"]').exists()).toBe(false)
  })

  it('keeps evidence with the goal and the reviewed revision after acceptance', async () => {
    const goal = { ...plan, mode: 'goal', criterion: 'The build passes.', max_cycles: 20 }
    const screenshot = 'https://runs.example.org:8443/build.png'
    const pull = 'https://git.example.org/tool/pull/1?tab=tests#lint'
    const result = [
      'The patch is ready.',
      ' Test result: 23 passed <img src="x"> ',
      `Screenshot: ${screenshot}`,
      `Pull request: ${pull}`,
      'Screenshot: javascript:alert(1)',
      'Screenshot: http://runs.example.org/insecure.png',
      'Screenshot: https://token@runs.example.org/secret.png',
      'Screenshot: https://runs.example.org/extra.png more',
      'Pull request: https://runs.example.org\\bad',
      'Pull request: https://127.0.0.1/private',
      'Screenshot: https://127.0x1/x',
      'Pull request: https://example.0XAf/x',
      'Screenshot: https://example.0x/x',
      'Pull request: https://example.0123/x',
      'Screenshot: https://example.org:/x',
      'Pull request: https://example.org:65536/x',
      'Pull request: https://wrong..example.org',
      'See Pull request: https://git.example.org/tool/pull/2',
      'screenshot: https://runs.example.org/ignored',
      'Test result:   ',
    ].join('\r\n')
    const review = { ...attempt, result }
    const card = { body: '[evidence-required]' }
    const hub = await open(
      shown(card, { plan: goal, attempts: [review] }),
      shown(
        { ...card, status: 'done' },
        { plan: goal, attempts: [{ ...review, answer: 'accepted' }] },
      ),
    )

    function checkEvidence() {
      const section = page.findAll('section').find((s) => s.text().includes('Evidence required'))!
      expect(section.text()).toContain(goal.criterion)
      const revision = section.get('article')
      expect(revision.text()).toContain('Revision 2')
      expect(revision.text()).toContain('The patch is ready.')
      expect(revision.findAll('pre').map((test) => test.text())).toEqual([
        '23 passed <img src="x">',
      ])
      expect(page.find('img, iframe, embed').exists()).toBe(false)
      const links = revision.findAll('a')
      expect(links.map((link) => link.attributes('href'))).toEqual([screenshot, pull])
      for (const link of links) {
        expect(link.attributes('target')).toBe('_blank')
        expect(link.attributes('rel')).toContain('noopener')
        expect(link.attributes('rel')).toContain('noreferrer')
      }
    }

    checkEvidence()
    await page
      .findAll('button')
      .find((button) => button.text() === 'Accept')!
      .trigger('click')
    await vi.waitFor(() => expect(page.get('article').text()).toContain('accepted'))
    expect(hub.to('POST', actions)[0]!.body).toEqual({ action: 'accept', revision: 2 })
    checkEvidence()
  })

  it('requires a reason to send back and keeps it with that attempt and its evidence', async () => {
    const note = 'Include the missing integration suite.'
    const returned = { ...attempt, note, answer: 'sent_back' }
    const hub = await open(shown(), shown({ status: 'ready' }, { attempts: [returned] }))
    const form = page.findAll('form').find((one) => one.text().includes('Send back'))!
    const input = form.get('input')
    const submit = form.get<HTMLButtonElement>('button')
    for (const blank of ['', '   ']) {
      await input.setValue(blank)
      expect(submit.element.disabled).toBe(true)
      await form.trigger('submit')
      await flushPromises()
      expect(hub.to('POST', actions)).toHaveLength(0)
    }
    await input.setValue(note)
    expect(submit.element.disabled).toBe(false)
    await form.trigger('submit')
    await vi.waitFor(() => expect(page.get('article').text()).toContain('sent back'))
    expect(hub.to('POST', actions)[0]!.body).toEqual({ action: 'send_back', revision: 2, note })
    expect(page.get('article').text()).toContain(note)
    expect(page.get('article pre').text()).toBe('23 passed')
    expect(page.text()).toContain('Run the integration tests.')
    expect(page.text()).toContain('Start')
  })

  it.each([
    '[Evidence-required]',
    '[evidence-required] extra',
    'Instructions\n[evidence-required]',
    ' [evidence-required]\nBody',
    '[evidence-required]\rBody',
  ])('keeps ordinary results and an optional note for %j', async (body) => {
    const result = 'Screenshot: https://runs.example.org/image.png'
    const hub = await open(shown({ body }, { attempts: [{ ...attempt, result }] }))
    expect(page.text()).not.toContain('Evidence required')
    expect(page.get('article').text()).toContain(result)
    expect(page.find('article a').exists()).toBe(false)
    const form = page.findAll('form').find((one) => one.text().includes('Send back'))!
    expect(form.get<HTMLButtonElement>('button').element.disabled).toBe(false)
    await form.trigger('submit')
    await vi.waitFor(() =>
      expect(hub.to('POST', actions)[0]!.body).toEqual({
        action: 'send_back',
        revision: 2,
        note: null,
      }),
    )
  })
})
