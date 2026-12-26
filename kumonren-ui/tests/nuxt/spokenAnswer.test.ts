import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import SpokenAnswer from '~/components/SpokenAnswer.vue'
import { useSessionStore } from '~/stores/session'
import { hubStandIn, refused } from '../hubStandIn'

const mp3 = () => new Response('sound', { headers: { 'content-type': 'audio/mpeg' } })

async function shown(speech: boolean, text = 'the answer', answer = mp3) {
  const hub = hubStandIn({ 'POST /api/v1/speech': [answer] })
  vi.stubGlobal('fetch', hub.fetch)
  // The sound of the test is no blob of its browser.
  vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:sound')
  vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
  const session = useSessionStore()
  session.person = { id: 'ada', name: 'Ada' }
  session.speech = speech
  session.formKey = 'key'
  const props = { answer: JSON.stringify({ text }) }
  const page = await mountSuspended(SpokenAnswer, { props })
  const listen = async () => {
    await page.find('button').trigger('click')
    await flushPromises()
  }
  return { hub, page, listen }
}

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('an answer read aloud', () => {
  it('has no button where the hub has no speech', async () => {
    const { page } = await shown(false)
    expect(page.find('button').exists()).toBe(false)
  })

  it('asks for the sound only when pressed, and plays it', async () => {
    const { hub, page, listen } = await shown(true)
    expect(hub.to('POST', '/api/v1/speech')).toEqual([])
    await listen()
    await vi.waitFor(() => expect(page.find('audio').exists()).toBe(true))
    expect(page.find('audio').attributes('src')).toBe('blob:sound')
    const [sent] = hub.to('POST', '/api/v1/speech')
    expect(sent!.headers.get('x-form-key')).toBe('key')
    expect(sent!.body).toEqual({ text: 'the answer' })
  })

  it('says why there is no sound', async () => {
    const { page, listen } = await shown(true, 'the answer', refused('limit_reached', 409))
    await listen()
    await vi.waitFor(() =>
      expect(page.find('[role=alert]').text()).toContain('The spending limit is used up.'),
    )
  })
})
