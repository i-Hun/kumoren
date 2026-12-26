import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import TaskPage from '~/pages/teams/[team]/board/[task].vue'
import BoardPage from '~/pages/teams/[team]/board/index.vue'
import { useSessionStore } from '~/stores/session'

interface Asked {
  method: string
  path: string
  key: string | null
  body: Record<string, unknown>
}

interface Answer {
  status?: number
  body: unknown
}

/** A hub that answers from a table of `METHOD path`. A list answers in turn and
 * repeats its last entry. */
function hub(answers: Record<string, Answer | Answer[]>): Asked[] {
  const asked: Asked[] = []
  vi.stubGlobal('fetch', async (request: Request) => {
    const path = new URL(request.url).pathname
    const at = `${request.method} ${path}`
    asked.push({
      method: request.method,
      path,
      key: request.headers.get('idempotency-key'),
      body: request.method === 'GET' ? {} : JSON.parse(await request.text()),
    })
    const table: Answer | Answer[] | undefined = at === 'GET /api/v1/me' ? signedIn : answers[at]
    const answer = (Array.isArray(table)
      ? table.length > 1
        ? table.shift()
        : table[0]
      : table) ?? {
      status: 404,
      body: { error: 'unknown_session' },
    }
    return new Response(JSON.stringify(answer.body), {
      status: answer.status ?? 200,
      headers: { 'content-type': 'application/json' },
    })
  })
  return asked
}

const signedIn = { body: { person: { id: 'p1', name: 'Ann' }, form_key: 'key-1' } }

const task = {
  id: 't1',
  title: 'Write the report',
  body: 'By Friday.',
  status: 'ready',
  assignee: 'p1' as string | null,
  assignment: 3,
  revision: 2,
  waits_for: [] as string[],
  block: null,
  waits_for_person: false,
  asks: null as 'approval' | 'question' | null,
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
const unplanned = { plan, cycles: [], cost_micro: 0, stop_reason: null }

function shown(over: Partial<typeof task> = {}, more: object = {}): Answer {
  return {
    body: { task: { ...task, ...over }, attempts: [], run: null, ...unplanned, ...more },
  }
}

const board = '/api/v1/teams/ops/board'
const one = `${board}/t1`
const actions = `POST ${one}/actions`
const list = { [`GET ${board}`]: { body: { tasks: [] } } }

type Page = VueWrapper

async function button(page: Page, label: string) {
  const find = () => page.findAll('button').find((found) => found.text() === label)
  await vi.waitFor(() => expect(find()).toBeDefined())
  return find()!
}

async function mounted(component: Parameters<typeof mountSuspended>[0], route: string) {
  await useSessionStore().load()
  return mountSuspended(component, { route })
}
const open = () => mounted(TaskPage, '/teams/ops/board/t1')
const posts = (asked: Asked[]) => asked.filter((request) => request.method === 'POST')

let page: Page | undefined

afterEach(() => {
  page?.unmount()
  page = undefined
  vi.unstubAllGlobals()
})

describe('the board of a team', () => {
  it('marks a task whose agent waits for a person', async () => {
    const waiting = (id: string, asks: 'approval' | 'question') => ({
      ...task,
      id,
      status: 'running',
      waits_for_person: true,
      asks,
    })
    hub({
      [`GET ${board}`]: {
        body: { tasks: [waiting('t1', 'approval'), waiting('t2', 'question'), task] },
      },
    })
    page = await mounted(BoardPage, '/teams/ops/board')

    await flushPromises()
    const rows = page.findAll('tr').map((row) => row.text())
    expect(rows.filter((row) => row.includes('Waits for an approval'))).toHaveLength(1)
    expect(rows.filter((row) => row.includes('Has a question'))).toHaveLength(1)
  })

  it('groups the tasks by status and names who has them', async () => {
    hub({
      [`GET ${board}`]: {
        body: {
          tasks: [
            { ...task, status: 'review', assignee: 'agent' },
            { ...task, id: 't2', title: 'Second', assignee: null },
          ],
        },
      },
    })

    page = await mounted(BoardPage, '/teams/ops/board')

    await vi.waitFor(() => expect(page!.text()).toContain('Write the report'))
    const headings = page.findAll('h2').map((heading) => heading.text())
    expect(headings).toEqual(['ready', 'review', 'New task'])
    expect(page.text()).toContain('the agent')
    expect(page.text()).toContain('nobody')
  })

  it('says the status of each task in words', async () => {
    hub({ [`GET ${board}`]: { body: { tasks: [{ ...task, status: 'review' }] } } })

    page = await mounted(BoardPage, '/teams/ops/board')

    await vi.waitFor(() => expect(page!.text()).toContain('Write the report'))
    const cells = page.findAll('tbody tr')[1]!.findAll('td')
    expect(cells[0]!.find('.sr-only').text()).toBe('review')
  })

  it('says what holds each task', async () => {
    hub({
      [`GET ${board}`]: {
        body: {
          tasks: [
            { ...task, status: 'todo', waits_for: ['t2'] },
            {
              ...task,
              id: 't2',
              title: 'Second',
              status: 'blocked',
              block: { reason: 'no_access', note: 'No login.' },
            },
            { ...task, id: 't3', title: 'Third', status: 'review' },
            { ...task, id: 't4', title: 'Fourth', status: 'done', waits_for: ['t2'] },
          ],
        },
      },
    })

    page = await mounted(BoardPage, '/teams/ops/board')

    await vi.waitFor(() => expect(page!.text()).toContain('Waits for: Second'))
    expect(page.text()).toContain('No login.')
    expect(page.text()).toContain('Somebody has to accept the result')
    expect(page.text().match(/Waits for: Second/g)).toHaveLength(1)
  })

  it('creates a task with the same key when the press is retried', async () => {
    const asked = hub({
      ...list,
      [`POST ${board}`]: [
        { status: 503, body: { error: 'try_again' } },
        { body: { task, replayed: false } },
      ],
    })

    page = await mounted(BoardPage, '/teams/ops/board')
    const add = await button(page, 'Add task')
    await page.find('input[aria-label="Title"]').setValue('Write the report')
    await page.find('form').trigger('submit')
    await vi.waitFor(() => expect(page!.text()).toContain('The hub cannot do this right now'))
    await page.find('form').trigger('submit')
    await vi.waitFor(() => expect(posts(asked)).toHaveLength(2))
    await flushPromises()

    const [first, second] = posts(asked)
    expect(second!.key).toBe(first!.key)
    expect(first!.body).toEqual({
      title: 'Write the report',
      body: '',
      assignee: null,
      waits_for: [],
    })
    await vi.waitFor(() =>
      expect(page!.find<HTMLInputElement>('input[aria-label="Title"]').element.value).toBe(''),
    )
    expect(add.exists()).toBe(true)
  })

  it('requires evidence only for the selected agent task, even on retry', async () => {
    const asked = hub({
      ...list,
      [`POST ${board}`]: [
        { status: 503, body: { error: 'try_again' } },
        { body: { task, replayed: false } },
      ],
    })
    page = await mounted(BoardPage, '/teams/ops/board')
    await button(page, 'Add task')
    expect(page.text()).not.toContain('Require evidence')
    await page.get('[role="radio"][value="agent"]').trigger('click')
    expect(page.text()).toContain('Require evidence')
    await page.get('[role="checkbox"]').trigger('click')
    await page.get('input[aria-label="Title"]').setValue('Fix export')
    await page.get('textarea[aria-label="Body"]').setValue('All tests pass.')
    await page.get('form').trigger('submit')
    await vi.waitFor(() => expect(page!.text()).toContain('The hub cannot do this right now'))
    await page.get('form').trigger('submit')
    await vi.waitFor(() =>
      expect(page!.get('[role="checkbox"]').attributes('aria-checked')).toBe('false'),
    )
    const [first, second] = posts(asked)
    expect(first!.body.body).toBe('[evidence-required]\nAll tests pass.')
    expect(second).toEqual(first)
  })

  it('keeps one evidence marker and lets the author recover from incompatible autonomy', async () => {
    const asked = hub({
      ...list,
      [`POST ${board}`]: [
        { status: 422, body: { error: 'invalid_evidence_review' } },
        { body: { task, replayed: false } },
      ],
    })
    page = await mounted(BoardPage, '/teams/ops/board')
    await button(page, 'Add task')
    await page.get('input[aria-label="Title"]').setValue('Fix export')
    await page.get('[role="radio"][value="agent"]').trigger('click')
    await page.get('[role="checkbox"]').trigger('click')
    const body = page.get('textarea[aria-label="Body"]')
    const marked = '[evidence-required]\nCSV opens.'
    await body.setValue(marked)
    await page.get('form').trigger('submit')
    await vi.waitFor(() => expect(page!.text()).toContain('human review'))
    expect(posts(asked)[0]!.body.body).toBe(marked)
    await body.setValue('CSV opens.')
    await page.get('[role="radio"][value="me"]').trigger('click')
    await page.get('form').trigger('submit')
    await vi.waitFor(() => expect(posts(asked)[1]?.body.body).toBe('CSV opens.'))
  })

  it('shows no data of an unknown team', async () => {
    hub({})

    page = await mounted(BoardPage, '/teams/ops/board')

    await vi.waitFor(() => expect(page!.text()).toContain('There is no such page'))
    expect(page.text()).not.toContain('New task')
  })
})

describe('a task of a team', () => {
  it('sends the revision that it shows', async () => {
    const asked = hub({
      ...list,
      [`GET ${one}`]: shown(),
      [actions]: { body: { task, replayed: false } },
    })

    page = await open()
    await (await button(page, 'Start')).trigger('click')

    await vi.waitFor(() => expect(posts(asked)).toHaveLength(1))
    expect(posts(asked)[0]!.body).toEqual({ action: 'start', revision: 2 })
    expect(posts(asked)[0]!.key).toBeTruthy()
  })

  it('sends the assignment that it shows', async () => {
    const asked = hub({
      ...list,
      [`GET ${one}`]: shown({ assignee: null }),
      [actions]: { body: { task, replayed: false } },
    })

    page = await open()
    await button(page, 'Assign')
    await page
      .findAll('form')
      .find((form) => form.text().includes('Assign'))!
      .trigger('submit')

    await vi.waitFor(() => expect(posts(asked)).toHaveLength(1))
    expect(posts(asked)[0]!.body).toEqual({ action: 'assign', assignee: null, assignment: 3 })
  })

  it('loads the task again after a conflict and says what happened', async () => {
    const asked = hub({
      ...list,
      [`GET ${one}`]: [shown(), shown({ status: 'cancelled' })],
      [actions]: { status: 409, body: { error: 'stale_claim' } },
    })

    page = await open()
    await (await button(page, 'Start')).trigger('click')

    await vi.waitFor(() => expect(page!.text()).toContain('cancelled'))
    expect(page.text()).toContain('Somebody else moved the task on meanwhile.')
    expect(page.findAll('button').map((found) => found.text())).not.toContain('Start')
    expect(asked.filter((request) => request.path === one)).toHaveLength(2)
  })

  it('drops the data when the membership is lost', async () => {
    hub({
      ...list,
      [`GET ${one}`]: [shown(), { status: 404, body: { error: 'unknown_session' } }],
      [actions]: { status: 404, body: { error: 'unknown_session' } },
    })

    page = await open()
    await (await button(page, 'Start')).trigger('click')

    await vi.waitFor(() => expect(page!.text()).toContain('There is no such page'))
    expect(page.text()).not.toContain('By Friday.')
  })

  it('shows the text of a task, a result and a note as text, never as HTML', async () => {
    const html = '<img src="x" onerror="alert(1)">'
    hub({
      ...list,
      [`GET ${one}`]: shown(
        { title: `title ${html}`, body: `body ${html}` },
        {
          attempts: [
            {
              revision: 1,
              who: 'agent',
              result: `result ${html}`,
              note: `note ${html}`,
              answer: 'sent_back',
            },
          ],
        },
      ),
    })

    page = await open()

    await vi.waitFor(() => expect(page!.text()).toContain('result <img'))
    for (const field of ['title', 'body', 'note']) expect(page.text()).toContain(`${field} <img`)
    expect(page.find('img').exists()).toBe(false)
  })

  it('names a waiting approval, and refreshes while the task runs', async () => {
    const run = { conversation: 'task-2-ab', turn_id: 'u1', state: 'waiting', started_by: 'p1' }
    hub({
      ...list,
      [`GET ${one}`]: [
        shown({ status: 'running', assignee: 'agent' }, { run }),
        shown({ status: 'review', assignee: 'agent' }),
      ],
    })

    page = await open()

    await vi.waitFor(() => expect(page!.text()).toContain('waits for an approval'))
    expect(page.text()).toContain('is not accepting')
    expect(page.findAll('button').map((found) => found.text())).not.toContain('Accept')
    await vi.waitFor(() => expect(page!.text()).toContain('Accept'), { timeout: 10_000 })
  })
})
