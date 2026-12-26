import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import { UCheckbox, URadioGroup } from '#components'
import ConversationList from '~/components/ConversationList.vue'
import SideMenu from '~/components/SideMenu.vue'
import TurnSteps from '~/components/TurnSteps.vue'
import { useConversationsStore } from '~/stores/conversations'
import { useSessionStore } from '~/stores/session'
import type { Step, Turn } from '~/types/chat'
import { hubStandIn, refused, turn } from '../hubStandIn'

afterEach(() => {
  useConversationsStore().forget()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

/** For each step, whether it has the red hand. */
async function hands(fields: Partial<Turn>) {
  const shown = await mountSuspended(TurnSteps, { props: { turn: turn(fields) } })
  return shown.findAll('li').map((step) => step.find('.text-error').exists())
}

const held: Step = {
  kind: 'tool_call',
  name: 'send',
  arguments: '{}',
  result: null,
  outcome: 'held',
}
const asked: Step = { kind: 'approval', event: 'asked', tool: 'send', person: null }
const approval = {
  id: 'a',
  tool: 'send',
  arguments: '{}',
  action_digest: 'd',
  expires_at: '2026-12-25T15:00:00Z',
  earlier_outcome_unknown: false,
  waits_for: [],
}

it('has no hand for a held call of a turn that has ended', async () => {
  expect(await hands({ state: 'stopped', steps: [held] })).toEqual([false])
})

it('has the hand only at the request that is still open', async () => {
  const steps: Step[] = [asked, { ...asked, event: 'approved' }, { ...asked, event: 'used' }, asked]
  expect(await hands({ state: 'waiting', approval, steps })).toEqual([false, false, false, true])
})

it('has no hand while the turn waits for its next look', async () => {
  const looks = { state: 'waiting' as const, looks_again_at: '2026-12-25T15:00:00Z' }
  expect(await hands({ ...looks, approval, steps: [held, asked] })).toEqual([false, false])
})

it('fills a checked box and a chosen radio button with the ink of the main color', async () => {
  const box = await mountSuspended(UCheckbox, { props: { modelValue: true } })
  const radios = await mountSuspended(URadioGroup, { props: { items: ['a'], modelValue: 'a' } })
  for (const shown of [box, radios]) {
    const indicator = shown.get('[data-slot=indicator]').classes()
    expect(indicator).toContain('bg-lead')
    expect(indicator).not.toContain('bg-primary')
  }
  // The tick and the dot have the color of the sheet.
  expect(box.get('[data-slot=indicator]').classes()).toContain('text-(--ui-bg)')
  expect(radios.get('[data-slot=indicator]').classes()).toContain('after:bg-default')
})

it('marks a list that could not be read with the sign of an error', async () => {
  vi.stubGlobal('fetch', hubStandIn({ 'GET /api/v1/sessions': [refused('try_again', 503)] }).fetch)
  await useConversationsStore().load()
  const shown = await mountSuspended(ConversationList)
  expect(shown.get('[role=status] p').find('svg, .iconify').exists()).toBe(true)
})

it('gives the toast of a failed sign-out an icon', async () => {
  const session = useSessionStore()
  session.$patch({ status: 'in', person: { id: 'ada', name: 'Ada' }, formKey: 'k' })
  vi.spyOn(session, 'signOut').mockResolvedValue({ ok: false, status: 503 } as never)
  const menu = await mountSuspended(SideMenu)
  await menu
    .findAll('button')
    .find((button) => button.text() === 'Sign out')!
    .trigger('click')
  await flushPromises()
  expect(useToast().toasts.value.at(-1)?.icon).toBe('i-lucide-circle-alert')
})
