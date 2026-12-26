import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import AnswerText from '~/components/AnswerText.vue'
import ConversationView from '~/components/ConversationView.vue'
import MessageBox from '~/components/MessageBox.vue'
import SideMenu from '~/components/SideMenu.vue'
import SignIn from '~/components/SignIn.vue'
import StatusLine from '~/components/StatusLine.vue'
import TurnView from '~/components/TurnView.vue'
import QuestionCard from '~/components/QuestionCard.vue'
import NewConversation from '~/pages/index.vue'
import NotFound from '~/pages/[...path].vue'
import { useChatStore } from '~/stores/chat'
import { useSessionStore } from '~/stores/session'
import type { Step } from '~/types/chat'
import { conversation, done, hubStandIn, json, noAnswer, refused, turn } from '../hubStandIn'

const agents = {
  'GET /api/v1/agents': [
    json({
      model: 'm-1',
      models: ['m-1'],
      profile: 'guided',
      teams: ['ops'],
      mattermost: false,
      company_sign_in: false,
      autonomy: 'full',
    }),
  ],
}
const hub = (routes: Parameters<typeof hubStandIn>[0]) => {
  const standIn = hubStandIn({ ...agents, ...routes })
  vi.stubGlobal('fetch', standIn.fetch)
  return standIn
}
const markup = '<img src=x onerror="alert(1)"><b>bold</b>'

afterEach(() => {
  useChatStore().forget()
  vi.unstubAllGlobals()
})

describe('what a model wrote', () => {
  it('is text and never HTML', async () => {
    for (const answer of [JSON.stringify({ text: markup }), markup]) {
      const shown = await mountSuspended(AnswerText, { props: { answer } })
      expect(shown.text()).toBe(markup)
      expect(shown.find('img, b').exists()).toBe(false)
    }
    // A single newline stays a line break.
    const props = { answer: JSON.stringify({ text: 'a\nb' }) }
    const broken = await mountSuspended(AnswerText, { props })
    expect(broken.findAll('p > br')).toHaveLength(1)
    const live = await mountSuspended(TurnView, { props: { turn: turn(), liveText: markup } })
    expect(live.text()).toContain(markup)
    expect(live.find('img, b').exists()).toBe(false)
  })

  it('of a comparison has its rows, each change with its sources, and the full answer', async () => {
    const answer = JSON.stringify({
      deltas: [
        {
          store: 'Samara',
          field: 'orders',
          kind: 'changed',
          citations: [{ report: 'b.json', pointer: '/samara/orders', value: 702 }],
        },
        {
          store: 'Perm',
          field: 'returns',
          kind: 'added',
          citations: [
            { report: 'a.json', pointer: '/perm/returns', value: 1 },
            { report: 'b.json', pointer: '/perm/returns', value: 2 },
          ],
        },
      ],
      aggregates: [{ name: 'orders', value_a: 870, value_b: 702, value: -168 }],
    })
    const view = await mountSuspended(AnswerText, { props: { answer } })
    const shown = view.text()
    expect(shown).toContain('orders: 870 → 702 (change: -168)')
    const changes = view.findAll('ol > li')
    expect(changes.map((change) => change.find('p').text())).toEqual([
      'Samara · orders: changed',
      'Perm · returns: added',
    ])
    expect(changes.map((change) => change.findAll('li').map((item) => item.text()))).toEqual([
      ['b.json · /samara/orders = 702'],
      ['a.json · /perm/returns = 1', 'b.json · /perm/returns = 2'],
    ])
    // In sight without a click.
    expect(view.find('ol').element.closest('details')).toBeNull()
    expect(view.find('ol details').exists()).toBe(false)
    expect(shown).toContain(answer)
  })
})

describe('a turn', () => {
  const steps: Step[] = [
    { kind: 'model_call', model: 'm-1', outcome: 'answered' },
    { kind: 'tool_call', name: '<b>', arguments: '{"a":1}', outcome: 'returned', result: markup },
    { kind: 'tool_call', name: 'send', arguments: '{}', outcome: 'unknown', result: null },
    { kind: 'document_read', name: 'a.json' },
    { kind: 'approval', event: 'approved', tool: 'send', person: 'local' },
    { kind: 'approval', event: 'denied', tool: 'send', person: 'bob' },
  ]

  it('lists its steps in order, with who decided', async () => {
    useSessionStore().person = { id: 'local', name: 'Ada' }
    const props = { turn: done('Ready', { steps, models: ['m-1', 'm-2'] }), liveText: '' }
    const shown = await mountSuspended(TurnView, { props })
    expect(shown.findAll('ol > li').map((step) => step.text().replace(/\s+/g, ' '))).toEqual([
      'Model call: m-1',
      `Tool call: <b>{"a":1}${markup}`,
      'Tool call: send{}No result: the outcome is unknown',
      'Document read: a.json',
      'Approved by you: send',
      'Denied by bob: send',
    ])
    expect(shown.text()).toContain('Model: m-1, m-2')
    expect(shown.find('img').exists()).toBe(false)
  })

  it('shows a past failure without announcing it as a new alert', async () => {
    const failed = turn({ state: 'failed', code: 'no_reports' })
    const props = { turn: failed, liveText: '', past: true }
    const shown = await mountSuspended(TurnView, { props })
    expect(shown.text()).toContain('The agent could not finish')
    expect(shown.text()).toContain('Failed: no_reports')
    expect(shown.find('[role="alert"]').exists()).toBe(false)
  })

  it('says how it ended', async () => {
    const text = async (fields: object) =>
      (await mountSuspended(TurnView, { props: { turn: turn(fields), liveText: '' } })).text()
    expect(await text({ state: 'stopped' })).toContain('Stopped.')
    expect(await text({ state: 'stopping' })).toContain('Stopping…')
    expect(await text({ state: 'waiting' })).toContain('no longer takes an answer')
    const looks = { state: 'waiting', looks_again_at: '2026-12-24T13:30:00Z' }
    expect(await text(looks)).toContain('the plan looks again at')
    expect(await text({ state: 'done', answer: '{}', private_draft: 'My draft' })).toContain(
      'My draft',
    )
  })
})

describe('the card of a choice', () => {
  const question = {
    id: 'q1',
    text: 'Which <b>month</b>?',
    options: ['November', 'December'],
    default: 'November',
    expires_at: '2026-12-24T13:30:00Z',
  }

  it('has a button for each option, own words and what happens without an answer', async () => {
    const chat = useChatStore()
    const answer = vi.spyOn(chat, 'answerQuestion').mockResolvedValue()
    const card = await mountSuspended(QuestionCard, { props: { question, turnId: 't1' } })
    expect(card.find('h2').text()).toBe('Which <b>month</b>?')
    expect(card.text().replace(/\s+/g, ' ')).toContain('the agent goes on with “November”')
    expect(card.find('time').attributes('datetime')).toBe(question.expires_at)

    const buttons = card.findAll('button')
    expect(buttons.map((button) => button.text())).toEqual(['November', 'December', 'Answer'])
    await buttons[1]!.trigger('click')
    await card.find('input').setValue('January')
    await card.find('form').trigger('submit')
    expect(answer.mock.calls.map(([given]) => given)).toEqual([
      { turnId: 't1', id: 'q1', answer: 'December' },
      { turnId: 't1', id: 'q1', answer: 'January' },
    ])
    answer.mockRestore()
  })
})

describe('the status line', () => {
  it('names the state, a lost connection and money that is held', async () => {
    const props = { cost: { settled_micro: 10, held_micro: 5 } }
    const text = async (more: object) =>
      (await mountSuspended(StatusLine, { props: { ...props, ...more } })).text()
    expect(await text({})).toContain('Ready')
    expect(await text({})).toContain('$0.00001 + $0.000005 held')
    expect(await text({ turn: turn() })).toContain('Working')
    expect(await text({ turn: turn({ state: 'waiting' }) })).toContain('Waiting for your answer')
    const looks = turn({ state: 'waiting', looks_again_at: '2026-12-24T13:30:00Z' })
    expect(await text({ turn: looks })).toContain('Waiting for its next look')
    expect(await text({ turn: turn(), connected: false })).toContain('Connection lost')
    const steps: Step[] = [
      { kind: 'document_read', name: 'a' },
      { kind: 'model_call', model: 'm-2', outcome: 'not_yet' },
    ]
    expect(await text({ turn: turn({ steps }) })).toContain('m-2, 1 done')
  })
})

describe('the menu', () => {
  it('leads to the people for an administrator only', async () => {
    const me = (id: string, administrator: boolean) =>
      json({ person: { id, name: id }, form_key: 'k', administrator })
    hub({ 'GET /api/v1/me': [me('ann', true), me('bob', false)] })
    const session = useSessionStore()
    await session.load()
    const menu = await mountSuspended(SideMenu)
    expect(menu.find('a[href="/app/people"]').text()).toBe('People')

    await session.load()
    await vi.waitFor(() => expect(menu.text()).toContain('bob'))
    expect(menu.find('nav').text()).not.toContain('People')
  })
})

describe('the pages', () => {
  it('of a new conversation keep the words when nothing was confirmed', async () => {
    hub({
      [`POST /api/v1/sessions/${useChatStore().nextName}/messages`]: [noAnswer],
    })
    const page = await mountSuspended(NewConversation)
    await flushPromises()
    expect(page.text()).toContain('What should the agent do?')
    expect(page.text()).toContain('Profile: guided')
    await page.find('textarea').setValue('Compare the weeks')
    await page.find('form').trigger('submit')
    await flushPromises()

    expect(page.find('[role=alert]').text()).toContain('It is not known')
    expect(page.find('textarea').element.value).toBe('Compare the weeks')
  })

  it('of a new conversation keep the words when another agent is chosen', async () => {
    hub({})
    const page = await mountSuspended(NewConversation)
    await flushPromises()
    await page.find('textarea').setValue('Compare the weeks')
    page.findComponent({ name: 'USelect' }).vm.$emit('update:modelValue', 'ops')
    await flushPromises()

    expect(page.findComponent(MessageBox).props('address').team).toBe('ops')
    expect(page.find('textarea').element.value).toBe('Compare the weeks')
  })

  it('of a new conversation keep the agent of a file, which may go without words', async () => {
    const chat = useChatStore()
    const path = `/api/v1/teams/ops/sessions/${chat.nextName}`
    const file = { id: 'a'.repeat(32), name: 'a.csv', bytes: 1, turn_id: null }
    const standIn = hub({
      [`POST ${path}/files`]: [json(file)],
      [`POST ${path}/messages`]: [refused('no_sandbox', 409)],
    })
    const before = await mountSuspended(NewConversation)
    await flushPromises()
    before.findComponent({ name: 'USelect' }).vm.$emit('update:modelValue', 'ops')
    await chat.attach({ team: 'ops', name: chat.nextName }, [new File(['a'], 'a.csv')])
    before.unmount()
    const page = await mountSuspended(NewConversation)
    await flushPromises()
    await page.find('button[aria-label="Send"]').trigger('click')
    await flushPromises()

    expect(page.find('button[aria-label="Remove a.csv"]').exists()).toBe(true)
    const [sent] = standIn.to('POST', `${path}/messages`)
    expect(sent?.body).toEqual({ text: '', files: [file.id], model: 'm-1' })
  })

  it('of a conversation open it again for another person', async () => {
    const session = useSessionStore()
    const me = (id: string) => json({ person: { id, name: id }, form_key: `key-${id}` })
    hub({
      'GET /api/v1/me': [me('ada'), me('bob')],
      'GET /api/v1/sessions/one': [
        json(conversation(done('For Ada'))),
        refused('unknown_session', 404),
      ],
      'POST /api/v1/sessions/one/messages': [refused('invalid_form_key', 403)],
    })
    await session.load()
    const page = await mountSuspended(ConversationView, {
      props: { address: { team: null, name: 'one' } },
    })
    await flushPromises()
    expect(page.text()).toContain('For Ada')
    await page.find('textarea').setValue('Hello')
    await page.find('form').trigger('submit')
    await flushPromises()

    expect(session.person?.id).toBe('bob')
    expect(page.text()).toContain('There is no such conversation')
    expect(page.text()).not.toContain('Loading…')
    expect(page.text()).not.toContain('For Ada')
  })

  it('of a conversation mark the cited message after it loads', async () => {
    hub({ 'GET /api/v1/sessions/one': [json(conversation(done('Hi'), done('Bye')))] })
    const page = await mountSuspended(ConversationView, {
      route: '/c/one#1',
      props: { address: { team: null, name: 'one' } },
    })
    await vi.waitFor(() => expect(page.text()).toContain('Message 2'))
    expect(page.get('article[aria-current="location"]').text()).toContain('Message 1')
    page.unmount()
  })

  it('of a conversation tell a correction from a queued message', async () => {
    const read = conversation(done('Hello'), null, null, null)
    read.messages[2]!.correction_read = true
    read.messages[3]!.correction_read = null
    hub({ 'GET /api/v1/sessions/one': [json(read)] })
    const page = await mountSuspended(ConversationView, {
      props: { address: { team: null, name: 'one' } },
    })
    await flushPromises()

    expect(page.find('h1').text()).toBe('Message 1')
    expect(page.text()).toContain('The agent will read this before its next step.')
    expect(page.text()).toContain('The agent has read this.')
    expect(page.text()).toContain('Queued: the agent takes it after this turn.')
    expect(page.text()).toContain('$0.0021')
    expect(page.find('textarea').attributes('placeholder')).toBe('Ask a follow-up')
  })

  it('of a conversation give the files of both sides to download', async () => {
    const read = conversation(done('Here it is'))
    const [asked, made] = ['a'.repeat(32), 'b'.repeat(32)]
    read.messages[0]!.text = `Read\n\n[attached file ${asked}: <b>.csv, 1200 bytes]`
    const file = { id: made, name: 'report.csv', bytes: 3, turn_id: 't1' }
    hub({
      'GET /api/v1/teams/ops/sessions/one': [json(read)],
      'GET /api/v1/teams/ops/sessions/one/files': [json({ files: [file] })],
    })
    const page = await mountSuspended(ConversationView, {
      props: { address: { team: 'ops', name: 'one' } },
    })
    await flushPromises()

    expect(page.find('h1').text()).toBe('Read')
    expect(page.text()).not.toContain('attached file')
    const links = page.findAll('a[download]')
    expect(links.map((link) => link.text())).toEqual(['<b>.csv1 KB', 'report.csv3 B'])
    expect(links.map((link) => link.attributes('href'))).toEqual(
      [asked, made].map((id) => `/api/v1/teams/ops/sessions/one/files/${id}`),
    )
  })

  it('say that there is no such page', async () => {
    const page = await mountSuspended(NotFound, { route: '/nothing/here' })
    expect(page.text()).toContain('There is no such page')
  })

  it('of the sign-in lead to the company and remember the address', async () => {
    useSessionStore().way = {
      kind: 'company',
      path: '/login/company?to=app',
      terminal_path: '/login/terminal',
    }
    const page = await mountSuspended(SignIn, { route: '/c/one' })
    const link = page.find('a[href="/login/company?to=app"]')
    expect(link.text()).toBe('Sign in with your company account')
    expect(page.find('form').exists()).toBe(false)
    await link.trigger('click')

    expect(sessionStorage.getItem('kumonren-return')).toBe('/c/one')
    sessionStorage.clear()
  })
})
