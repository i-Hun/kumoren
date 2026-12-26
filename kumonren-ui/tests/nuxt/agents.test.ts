import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import AgentsPage from '~/pages/agents/index.vue'
import NewConversation from '~/pages/index.vue'
import VersionPage from '~/pages/skills/[name]/versions/[version].vue'
import SkillsPage from '~/pages/skills/index.vue'
import ConversationView from '~/components/ConversationView.vue'
import { useChatStore } from '~/stores/chat'
import { useSessionStore } from '~/stores/session'
import { conversation, done, hubStandIn, json, openStream, refused, turn } from '../hubStandIn'

const catalogue = json({
  model: 'm-1',
  models: ['m-1'],
  profile: 'guided',
  teams: ['ops'],
  mattermost: false,
  company_sign_in: false,
  autonomy: 'full',
})

const onCall = {
  agent: 'team/ops/on-call',
  name: 'on-call',
  scope: 'team/ops',
  description: 'Looks into an alert.',
}

const inUse = (name: string, agent: boolean) => ({
  scope: 'team/ops',
  name,
  description: `About ${name}.`,
  version: 1,
  sha256: 'a',
  agent,
})

/** A hub where p1 is signed in. */
async function hub(routes: Parameters<typeof hubStandIn>[0]) {
  const standIn = hubStandIn({
    'GET /api/v1/me': [json({ person: { id: 'p1', name: 'p1' }, form_key: 'key-1' })],
    'GET /api/v1/sign-in': [json({ kind: 'token' })],
    ...routes,
  })
  vi.stubGlobal('fetch', standIn.fetch)
  await useSessionStore().load()
  return standIn
}

afterEach(() => {
  useChatStore().forget()
  vi.unstubAllGlobals()
})

describe('written agents', () => {
  it('sends the first message with the agent that was chosen', async () => {
    const path = `/api/v1/sessions/${useChatStore().nextName}/messages`
    const { to } = await hub({
      'GET /api/v1/agents': [catalogue],
      'GET /api/v1/written-agents': [json({ agents: [onCall] })],
      [`POST ${path}`]: [refused('unknown_agent', 404)],
    })
    const page = await mountSuspended(NewConversation)
    await flushPromises()
    const select = page
      .findAllComponents({ name: 'USelect' })
      .find((item) => item.vm.$attrs['aria-label'] === 'Written agent')!
    select.vm.$emit('update:modelValue', onCall.agent)
    await flushPromises()
    await page.get('textarea').setValue('Hello')
    await page.get('form').trigger('submit')
    await flushPromises()

    expect(to('POST', path).map(({ body }) => body)).toEqual([
      { text: 'Hello', model: 'm-1', agent: onCall.agent },
    ])
    expect(page.text()).toContain('There is no such agent, or it is not for you.')
    page.unmount()
  })

  it('shows which written agent answers', async () => {
    await hub({
      'GET /api/v1/agents': [catalogue],
      'GET /api/v1/sessions/one': [json({ ...conversation(done('Looked.')), agent: onCall.agent })],
    })
    const page = await mountSuspended(ConversationView, {
      props: { address: { team: null, name: 'one' } },
    })

    await vi.waitFor(() => expect(page.text()).toContain('on-call'))
    page.unmount()
  })

  it.each([null, 'ops'])(
    'changes and clears the written agent of a %s conversation',
    async (team) => {
      const path = `/api/v1${team ? `/teams/${team}` : ''}/sessions/one`
      const read = conversation(done('Ready'))
      const { to } = await hub({
        'GET /api/v1/agents': [catalogue],
        'GET /api/v1/written-agents': [json({ agents: [onCall] })],
        'GET /api/v1/sessions': [json({ sessions: [], active: [], next_cursor: null })],
        [`GET ${path}`]: [json(read), json({ ...read, agent: onCall.agent }), json(read)],
        [`PUT ${path}/settings`]: [json({})],
      })
      const page = await mountSuspended(ConversationView, {
        props: { address: { team, name: 'one' } },
      })
      await flushPromises()
      expect(to('GET', '/api/v1/written-agents')[0]?.query).toEqual(team ? { team } : {})
      await page.get('textarea').setValue('Keep this')
      const select = page.findComponent({ name: 'USelect' })
      select.vm.$emit('update:modelValue', onCall.agent)
      await flushPromises()
      expect(page.get('header').text()).toContain('on-call')
      select.vm.$emit('update:modelValue', 'none')
      await flushPromises()
      expect(to('PUT', `${path}/settings`).map(({ body }) => body)).toEqual([
        { agent: onCall.agent },
        { agent: null },
      ])
      expect(page.get('header').text()).not.toContain('on-call')
      expect(page.get('textarea').element.value).toBe('Keep this')
      page.unmount()
    },
  )

  it('does not clear a missing written agent until asked', async () => {
    const read = conversation(done('Ready'))
    const { to } = await hub({
      'GET /api/v1/agents': [catalogue],
      'GET /api/v1/written-agents': [json({ agents: [] })],
      'GET /api/v1/sessions/one': [json({ ...read, agent: onCall.agent })],
      'PUT /api/v1/sessions/one/settings': [refused('other_agent', 409)],
    })
    const page = await mountSuspended(ConversationView, {
      props: { address: { team: null, name: 'one' } },
    })
    await flushPromises()
    expect(to('PUT', '/api/v1/sessions/one/settings')).toHaveLength(0)
    expect(page.get('[aria-label="Written agent"]').text()).toContain('on-call')
    page.findComponent({ name: 'USelect' }).vm.$emit('update:modelValue', 'none')
    await flushPromises()
    expect(page.get('[role="alert"]').text()).toContain('agent')
    expect(page.get('[aria-label="Written agent"]').text()).toContain('on-call')
    page.unmount()
  })

  it('disables the agent choice and explains why until the turn has stopped', async () => {
    await hub({
      'GET /api/v1/agents': [catalogue],
      'GET /api/v1/written-agents': [json({ agents: [onCall] })],
      'GET /api/v1/sessions/one': [json(conversation(turn({ state: 'stopping' })))],
      'GET /api/v1/turns/t1/events': [openStream().answer],
    })
    const page = await mountSuspended(ConversationView, {
      props: { address: { team: null, name: 'one' } },
    })
    await flushPromises()
    expect(page.get('[aria-label="Written agent"]').attributes('disabled')).toBeDefined()
    expect(page.get('footer').text()).toContain('after this turn')
    page.unmount()
  })

  it('lists agents apart from skills', async () => {
    await hub({
      'GET /api/v1/skills': [
        json({
          in_use: [inUse('on-call', true), inUse('invoices', false)],
          written: [
            { scope: 'personal/p1', name: 'draft-one', version: 1, state: 'draft', agent: true },
          ],
        }),
      ],
    })

    const agents = await mountSuspended(AgentsPage)
    await vi.waitFor(() => expect(agents.text()).toContain('About on-call.'))
    expect(agents.text()).toContain('draft-one')
    expect(agents.text()).not.toContain('invoices')

    const skills = await mountSuspended(SkillsPage)
    await vi.waitFor(() => expect(skills.text()).toContain('About invoices.'))
    expect(skills.text()).not.toContain('on-call')
    expect(skills.text()).not.toContain('draft-one')
  })

  it('starts a new agent and fills its tools from the list', async () => {
    await hub({
      'GET /api/v1/skills/helper/history': [refused('unknown_skill', 404)],
      'GET /api/v1/agent-parts': [
        json({
          tools: [{ name: 'jira/create_issue', description: 'Files an issue.' }],
          skills: [],
        }),
      ],
    })
    const page = await mountSuspended(VersionPage, {
      route: '/agents/helper/versions/1?scope=personal%2Fp1',
    })
    const text = () => page.get<HTMLTextAreaElement>('textarea').element.value
    await vi.waitFor(() => expect(page.text()).toContain('Files an issue.'))
    expect(text()).toContain('name: helper')

    await page.get('button[aria-label="Add jira/create_issue"]').trigger('click')
    await flushPromises()

    expect(text()).toContain('tools: [jira/create_issue]')
    expect(page.text()).toContain('Named')
    expect(page.text()).not.toContain('Add a file')
  })

  const coder = {
    name: 'coder',
    description: 'Changes code.',
    text: '---\nname: helper\ndescription: Changes code.\ntools: [sandbox, ask]\n---\nYou change code.\n',
    missing: ['sandbox'],
  }

  it('offers the templates for a new agent', async () => {
    const { to } = await hub({
      'GET /api/v1/skills': [json({ in_use: [], written: [] })],
      'GET /api/v1/agent-templates': [json({ templates: [coder] })],
    })
    const page = await mountSuspended(AgentsPage)
    await vi.waitFor(() => expect(page.findComponent({ name: 'USelect' }).exists()).toBe(true))
    page.findComponent({ name: 'USelect' }).vm.$emit('update:modelValue', 'coder')
    await flushPromises()

    expect(page.text()).toContain('Changes code.')
    expect(
      page.get<HTMLInputElement>('input[aria-label="Name of the new agent"]').element.value,
    ).toBe('coder')
    expect(to('GET', '/api/v1/agent-templates')).toHaveLength(1)
    page.unmount()
  })

  it('starts a draft from a template and says what is not here', async () => {
    await hub({
      'GET /api/v1/skills/helper/history': [refused('unknown_skill', 404)],
      'GET /api/v1/agent-templates': [json({ templates: [coder] })],
      'GET /api/v1/agent-parts': [json({ tools: [], skills: [] })],
    })
    const page = await mountSuspended(VersionPage, {
      route: '/agents/helper/versions/1?scope=personal%2Fp1&template=coder',
    })
    await vi.waitFor(() => expect(page.text()).toContain('Not here: sandbox.'))
    const text = page.get<HTMLTextAreaElement>('textarea')
    expect(text.element.value).toBe(coder.text)

    // What the text names no more is not missing.
    await text.setValue(coder.text.replace('[sandbox, ask]', '[ask]'))
    expect(page.text()).not.toContain('Not here')
    page.unmount()
  })
})
