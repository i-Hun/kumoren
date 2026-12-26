import type { Address, ChatFile, Conversation, TurnEvent, Visit } from '~/types/chat'
import { listFiles, readConversation } from '~/utils/conversationApi'
import { followTurn } from '~/utils/followTurn'
import { mayRepeat, problemText } from '~/utils/outcome'
import { isLive } from '~/utils/turnState'
import { useConversationsStore } from '~/stores/conversations'
import { useSessionStore } from '~/stores/session'

const readAgainMs = 3000

/** Read the conversation and follow the reply for as long as the page stays open. */
export function useLiveConversation() {
  const visit = shallowRef<Visit | null>(null)
  const conversation = shallowRef<Conversation | null>(null)
  const files = shallowRef<ChatFile[]>([])
  const liveText = ref('')
  const connected = ref(true)
  const missing = ref(false)
  const readProblem = ref<string | null>(null)
  const actionProblem = ref<string | null>(null)
  let liveRequest = ''

  const liveTurn = computed(
    () => conversation.value?.messages.find(({ turn }) => turn && isLive(turn))?.turn ?? null,
  )

  function open(address: Address) {
    close()
    visit.value = {
      address,
      reading: null,
      readAgain: false,
      timer: undefined,
      turnId: null,
      ended: false,
      leave: () => {},
    }
    return refresh()
  }

  function close() {
    visit.value?.leave()
    clearTimeout(visit.value?.timer)
    visit.value = null
    conversation.value = null
    files.value = []
    liveText.value = ''
    connected.value = true
    missing.value = false
    readProblem.value = null
    actionProblem.value = null
  }

  /** Many calls at once lead to one more reading, and it starts after the last call. */
  function refresh(): Promise<void> {
    const now = visit.value
    if (!now) return Promise.resolve()
    if (now.reading) {
      now.readAgain = true
      return now.reading
    }
    const read = async () => {
      do {
        now.readAgain = false
        await readOnce(now)
      } while (now.readAgain && now === visit.value)
      now.reading = null
    }
    now.reading = read()
    return now.reading
  }

  async function readOnce(now: Visit) {
    clearTimeout(now.timer)
    const read = await readConversation(useHub(), now.address)
    if (now !== visit.value) return
    if (read.ok) {
      useConversationsStore().seen(now.address)
      conversation.value = read.data
      missing.value = false
      readProblem.value = null
      follow(now)
      await readFiles(now)
      return
    }
    if (read.status === 401) return
    if (read.status === 404) {
      missing.value = true
      readProblem.value = null
      // What was shown is not for this person any more.
      conversation.value = null
      files.value = []
      follow(now)
    } else {
      readProblem.value = problemText(read)
    }
    if (mayRepeat(read.status)) readLater(now)
  }

  async function readFiles(now: Visit) {
    const read = await listFiles(useHub(), now.address)
    if (now !== visit.value) return
    if (read.ok) files.value = read.data.files
    else if (read.status !== 401) {
      readProblem.value = problemText(read)
      if (mayRepeat(read.status)) readLater(now)
    }
  }

  function readLater(now: Visit) {
    clearTimeout(now.timer)
    now.timer = setTimeout(() => void refresh(), readAgainMs)
  }

  function follow(now: Visit) {
    const turnId = liveTurn.value?.turn_id ?? null
    if (turnId === now.turnId) {
      // Its events are over, but the conversation did not say so yet.
      if (turnId !== null && now.ended) readLater(now)
      return
    }
    now.leave()
    now.leave = () => {}
    now.turnId = turnId
    now.ended = false
    liveText.value = ''
    liveRequest = ''
    connected.value = true
    if (turnId === null) return
    now.leave = followTurn(turnId, {
      event: take,
      connected: (is) => (connected.value = is),
      ended: () => {
        now.ended = true
        connected.value = true
        void refresh()
      },
      signedOut: () => void useSessionStore().expired(),
    })
  }

  function take(event: TurnEvent) {
    if (event.kind !== 'reply.text') return void refresh()
    // Every request to the model begins its own text.
    const request = String((event.facts as Record<string, unknown>).request_id)
    if (request !== liveRequest) liveText.value = ''
    liveRequest = request
    liveText.value += event.text ?? ''
  }

  return {
    visit,
    conversation,
    files,
    liveText,
    liveTurn,
    connected,
    missing,
    readProblem,
    actionProblem,
    open,
    close,
    refresh,
  }
}
