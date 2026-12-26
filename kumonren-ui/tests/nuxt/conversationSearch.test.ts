import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises, type VueWrapper } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import AnswerText from '~/components/AnswerText.vue'
import ConversationList from '~/components/ConversationList.vue'
import ConversationView from '~/components/ConversationView.vue'
import SideMenu from '~/components/SideMenu.vue'
import { useChatStore } from '~/stores/chat'
import { useConversationsStore } from '~/stores/conversations'
import { useSessionStore } from '~/stores/session'
import {
  conversation,
  done,
  hubStandIn,
  json,
  listed,
  openStream,
  page,
  refused,
  turn,
} from '../hubStandIn'

const match = {
  team: 'ops team',
  name: 'two',
  turn_id: 'first',
  source: 'reply',
  snippet: '<img src=x onerror="alert(1)"><b>bold</b>',
  link: '/app/t/ops%20team/two#turn-first',
}

let shown: VueWrapper

function start(routes: Parameters<typeof hubStandIn>[0]) {
  const hub = hubStandIn(routes)
  vi.stubGlobal('fetch', hub.fetch)
  useSessionStore().$patch({ status: 'in', person: { id: 'ada', name: 'Ada' }, formKey: 'key-1' })
  return hub
}

afterEach(() => {
  shown.unmount()
  useChatStore().forget()
  useConversationsStore().forget()
  vi.unstubAllGlobals()
})

async function search(query: string) {
  await shown.get('input[aria-label="Search conversations"]').setValue(query)
  await shown.get('form').trigger('submit')
  await flushPromises()
}

it('searches beyond the list, without putting words in a URL, and links to matching turns', async () => {
  const matches = [
    match,
    {
      team: null,
      name: 'old #1',
      turn_id: 'second',
      source: 'question',
      snippet: 'Where is my report?',
      link: '/app/c/old%20%231#turn-second',
    },
  ]
  const hub = start({
    'GET /api/v1/sessions': [page([listed('two', { title: 'Report', team: 'ops team' })], 'next')],
    'POST /api/v1/session-search': [json({ matches })],
  })
  await useConversationsStore().load()
  shown = await mountSuspended(ConversationList, { attachTo: document.body })
  await search('  50%_off  ')

  const [sent] = hub.to('POST', '/api/v1/session-search')
  expect(sent?.body).toEqual({ query: '50%_off' })
  expect(sent?.query).toEqual({})
  expect(sent?.headers.get('x-form-key')).toBe('key-1')
  const links = shown.findAll('a')
  expect(links.map((link) => link.attributes('href'))).toEqual(matches.map(({ link }) => link))
  expect(links[0]!.text()).toContain('Report')
  expect(links[0]!.text()).toContain('Team ops team')
  expect(links[0]!.text()).toContain('Reply')
  expect(links[0]!.text()).toContain(match.snippet)
  expect(links[0]!.find('img, b').exists()).toBe(false)
  expect(links[1]!.text()).toContain('Question')
  expect(links[1]!.text()).toContain('Where is my report?')
  expect(shown.text()).not.toContain('Show older')

  await shown.get('button[aria-label="Clear search"]').trigger('click')
  expect(shown.text()).toContain('Show older')
  expect(shown.text()).not.toContain('Where is my report?')
  expect(document.activeElement).toBe(shown.get('input').element)
})

it('explains an invalid search and allows a retry', async () => {
  start({
    'POST /api/v1/session-search': [refused('invalid_query', 422), json({ matches: [match] })],
  })
  shown = await mountSuspended(ConversationList)
  await search('x'.repeat(201))
  expect(shown.get('[role=alert]').text()).toContain('1 to 200 characters')
  await search('bold')
  expect(shown.find('[role=alert]').exists()).toBe(false)
  expect(shown.text()).toContain(match.snippet)
})

it('drops a late reading after the words change, even when the person searches again', async () => {
  const { promise, resolve } = Promise.withResolvers<Response>()
  const hub = start({
    'POST /api/v1/session-search': [() => promise, json({ matches: [] })],
  })
  useConversationsStore().entries = [listed('Recent')]
  shown = await mountSuspended(ConversationList)
  await search('  ')
  expect(hub.asked).toHaveLength(0)
  await search('first')
  expect(shown.text()).toContain('Loading…')
  await search('second')
  expect(shown.text()).toContain('No matching turns.')
  resolve(json({ matches: [match] })())
  await flushPromises()
  expect(shown.text()).toContain('No matching turns.')
  await shown.get('input').setValue('')
  expect(shown.text()).toContain('Recent')
})

it('takes the search and its results away when another person signs in', async () => {
  start({ 'POST /api/v1/session-search': [json({ matches: [match] })] })
  shown = await mountSuspended(SideMenu)
  await search('private')
  expect(shown.text()).toContain(match.snippet)

  useSessionStore().person = { id: 'bob', name: 'Bob' }
  await flushPromises()
  expect(shown.get('input').element.value).toBe('')
  expect(shown.text()).not.toContain(match.snippet)
})

it.each(['/c/one', '/c/one#turn-t1'])(
  'returns focus to the conversation region after approval on %s',
  async (route) => {
    const approval = {
      id: 'a1',
      tool: 'send',
      arguments: '{}',
      action_digest: 'sha256:1',
      expires_at: '2026-12-24T13:30:00Z',
      earlier_outcome_unknown: false,
    }
    start({
      'GET /api/v1/agents': [json({ model: 'm-1', models: ['m-1'], teams: [] })],
      'GET /api/v1/sessions/one': [
        json(conversation(turn({ state: 'waiting', approval }))),
        json(conversation(done('Sent'))),
      ],
      'GET /api/v1/turns/t1/events': [openStream().answer],
      'POST /api/v1/sessions/one/turns/t1/approvals/a1': [json({})],
    })
    shown = await mountSuspended(ConversationView, {
      attachTo: document.body,
      route,
      props: { address: { name: 'one', team: null } },
    })
    const initial = route.includes('#') ? '#turn-t1' : 'textarea'
    await vi.waitFor(() => expect(document.activeElement).toBe(shown.get(initial).element))
    const approve = shown.findAll('button').find((button) => button.text() === 'Approve')!
    approve.element.focus()
    await approve.trigger('click')
    await flushPromises()
    expect(shown.text()).toContain('Sent')
    expect(document.activeElement).toBe(shown.get('[role="region"][tabindex="0"]').element)
  },
)

it('opens a linked turn after loading and follows a new link in the same conversation', async () => {
  const { promise, resolve } = Promise.withResolvers<Response>()
  const hub = start({
    'GET /api/v1/teams/ops%20team/sessions/two': [() => promise],
    'GET /api/v1/agents': [json({ model: 'm-1', models: ['m-1'], teams: ['ops team'] })],
  })
  shown = await mountSuspended(ConversationView, {
    attachTo: document.body,
    route: '/t/ops%20team/two#turn-first',
    props: { address: { name: match.name, team: match.team } },
  })
  expect(shown.text()).toContain('Loading…')
  resolve(
    json(
      conversation(
        done('First reply', { turn_id: 'first' }),
        done('Second reply', { turn_id: 'second' }),
        done('Last reply', { turn_id: 'last' }),
      ),
    )(),
  )
  await flushPromises()
  const first = shown.get('#turn-first')
  expect(first.text()).toContain('Message 1')
  expect(first.text()).toContain('First reply')
  expect(document.activeElement).toBe(first.element)

  await useRouter().push('/t/ops%20team/two#turn-second')
  await flushPromises()
  const second = shown.get('#turn-second')
  expect(document.activeElement).toBe(second.element)
  expect(second.text()).toContain('Second reply')
  expect(hub.to('GET', '/api/v1/teams/ops%20team/sessions/two')).toHaveLength(1)
})

it('turns only complete local turn addresses in the final answer into links', async () => {
  const personal = '/app/c/one_2#turn-9a'
  const team = '/app/t/team-A/work#turn-abc_23'
  const text = [
    `See **${personal}**. Also (${team})`,
    `<b>other text</b> https://example.test${personal} /app/c/one ${team}/more`,
    `//other${team} ${personal}?x=1 ${team}%2fmore javascript:${personal}`,
  ].join('\n')
  const { RouterLink } = useNuxtApp().vueApp._context.components
  shown = await mountSuspended(AnswerText, {
    props: { answer: JSON.stringify({ text }) },
    global: { components: { RouterLink: RouterLink! } },
  })
  expect(shown.get('strong a').text()).toBe(personal)
  expect(shown.findAll('br')).toHaveLength(2)
  expect(shown.find('b').exists()).toBe(false)
  expect(shown.text()).toContain('<b>other text</b>')
  const links = shown.findAll('a')
  expect(links.map((link) => link.attributes('href'))).toEqual([
    personal,
    team,
    `https://example.test${personal}`,
  ])
  const router = useRouter()
  await links[1]!.trigger('click')
  await vi.waitFor(() =>
    expect(router.currentRoute.value.fullPath).toBe('/t/team-A/work#turn-abc_23'),
  )
})
