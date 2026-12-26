import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import ConversationView from '~/components/ConversationView.vue'
import TurnSteps from '~/components/TurnSteps.vue'
import { useChatStore } from '~/stores/chat'
import { conversation, done, hubStandIn, json, turn } from '../hubStandIn'

afterEach(() => {
  useChatStore().forget()
  vi.unstubAllGlobals()
})

const failed = turn({ turn_id: 't2', state: 'failed', code: 'no_reports' })
const read = 'GET /api/v1/sessions/one'

async function open(...answers: ReturnType<typeof json>[]) {
  vi.stubGlobal('fetch', hubStandIn({ [read]: answers }).fetch)
  const page = await mountSuspended(ConversationView, {
    props: { address: { team: null, name: 'one' } },
  })
  await flushPromises()
  return page
}

it('does not interrupt for a turn that had failed before the page opened', async () => {
  const page = await open(json(conversation(done('First'), failed)))
  expect(page.text()).toContain('Failed: no_reports')
  expect(page.find('[role=alert]').exists()).toBe(false)
  page.unmount()
})

it('alerts for a turn that fails while the page is open', async () => {
  const running = turn({ turn_id: 't2' })
  const page = await open(
    json(conversation(done('First'), running)),
    json(conversation(done('First'), failed)),
  )
  await useChatStore().refresh()
  await flushPromises()
  expect(page.get('[role=alert]').text()).toContain('Failed: no_reports')
  page.unmount()
})

it('marks the request that waits with the hand, in the list of steps', async () => {
  const steps = [{ kind: 'approval' as const, event: 'asked' as const, tool: 'send', person: null }]
  const hand = async (state: 'waiting' | 'done') => {
    const approval = {
      id: 'a',
      tool: 'send',
      arguments: '{}',
      action_digest: 'd',
      expires_at: '2026-12-25T15:00:00Z',
      earlier_outcome_unknown: false,
      waits_for: [],
    }
    const props = { turn: turn({ state, steps, approval }) }
    const shown = await mountSuspended(TurnSteps, { props })
    return shown.find('li .text-error').exists()
  }
  expect(await hand('waiting')).toBe(true)
  expect(await hand('done')).toBe(false)
})
