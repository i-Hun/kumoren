import { defineStore } from 'pinia'
import { useLiveConversation } from '~/composables/useLiveConversation'
import type { Address, Agents, ChatFile } from '~/types/chat'
import {
  answerCard,
  answerQuestion as sendAnswer,
  cancelMessage,
  changeSettings,
  pathOf,
  reorderMessages,
  sendMessage,
  stopTurn,
  uploadFile,
  type CardAnswer,
  type QuestionAnswer,
} from '~/utils/conversationApi'
import { createOutbox } from '~/utils/outbox'
import { mayRepeat, outcome, problemText, type Outcome } from '~/utils/outcome'
import { randomId } from '~/utils/randomId'
import { useConversationsStore } from '~/stores/conversations'

/** The hub has the same limit, but it may close the connection before it says so. */
const maxFileBytes = 10_000_000
const tooLarge = { ok: false, status: 413, code: 'file_too_large' } as const

type Action =
  'send' | 'attach' | 'stop' | 'approve' | 'deny' | 'answer' | 'cancel' | 'move' | 'settings'
type Direction = 'up' | 'down'

/**
 * The open conversation. It shows only what the hub says: after an action it is
 * read again, and nothing is drawn as done before.
 */
export const useChatStore = defineStore('chat', () => {
  const { visit, ...live } = useLiveConversation()
  const { actionProblem, close, conversation, refresh } = live
  const busy = ref<Action | null>(null)
  /** Unsent texts, by the page they were written on. */
  const drafts = ref<Record<string, string>>({})
  /** The files that go with the next message, by the conversation that keeps them. */
  const attached = ref<Record<string, ChatFile[]>>({})
  /** The name that the next new conversation gets. */
  const nextName = ref(randomId())
  /** The team whose agent gets it. Its words and files are kept too. */
  const nextTeam = ref<string | null>(null)
  const agents = shallowRef<Agents | null>(null)
  const agentsProblem = ref<string | null>(null)
  /** Until the hub fixes a model, keep the choice with its draft, also over a lost reply. */
  const choices = reactive(new Map<string, string>())
  /** The written agent that a new conversation chooses, by its page. */
  const writtenChoices = reactive(new Map<string, string>())
  // A lost first reply can mean the hub already fixed the model at this address.
  const firstSend = reactive(new Map<string, 'uncertain' | 'other_model' | 'removed' | 'refused'>())
  let loadingAgents: Promise<Outcome<Agents>> | null = null
  const outbox = createOutbox()

  async function loadAgents() {
    if (loadingAgents) return
    agents.value = null
    agentsProblem.value = null
    const request = outcome(useHub().GET('/api/v1/agents'))
    loadingAgents = request
    const read = await request
    if (loadingAgents !== request) return
    loadingAgents = null
    if (read.ok) agents.value = read.data
    else if (read.status !== 401) agentsProblem.value = problemText(read)
  }

  function conflict(path: string) {
    const state = firstSend.get(path)
    if (state !== 'uncertain') return state
    const chosen = choices.get(path)
    if (agents.value && chosen && !agents.value.models.includes(chosen)) return 'removed'
  }

  function startNew() {
    const path = pathOf({ team: nextTeam.value, name: nextName.value })
    actionProblem.value = attached.value[path]?.length
      ? 'Files belong to the previous conversation. Attach the files again before sending.'
      : null
    attached.value[path] = []
    choices.delete(path)
    writtenChoices.delete(path)
    firstSend.delete(path)
    outbox.drop(path)
    nextName.value = randomId()
  }

  /** Undefined for a new page, null while the open conversation is loading. */
  function current(address: Address) {
    const open = visit.value?.address
    if (open?.team === address.team && open.name === address.name) return conversation.value
  }

  function modelFor(address: Address): string | undefined {
    const read = current(address)
    if (read === null) return undefined
    if (read?.messages.length) {
      const fixed = read.model
      if (fixed === null || (agents.value && !agents.value.models.includes(fixed))) return undefined
      return fixed
    }
    const models = agents.value?.models
    if (!models) return undefined
    const path = pathOf(address)
    if (conflict(path)) return undefined
    const chosen = choices.get(path)
    if (chosen !== undefined) return models.includes(chosen) ? chosen : undefined
    return models.length === 1 ? models[0] : undefined
  }

  /** Another person is here, or nobody: nothing that was written may stay. */
  function forget() {
    close()
    drafts.value = {}
    attached.value = {}
    nextName.value = randomId()
    nextTeam.value = null
    choices.clear()
    writtenChoices.clear()
    firstSend.clear()
    agents.value = null
    agentsProblem.value = null
    loadingAgents = null
    outbox.clear()
  }

  /** The hub keeps the files at once. The next message names them. */
  async function attach(address: Address, picked: File[]) {
    if (busy.value !== null) return
    const path = pathOf(address)
    const [ofPerson, now] = [attached.value, visit.value]
    for (const file of picked) {
      if (visit.value !== now) return
      const kept = await act<ChatFile>('attach', async () =>
        file.size > maxFileBytes ? tooLarge : uploadFile(useHub(), address, file),
      )
      // After a sign-out the rest may not go in the name of the next person.
      if (attached.value !== ofPerson) return
      if (!kept.ok) {
        // The files after it were not sent either.
        if (actionProblem.value) actionProblem.value = `${file.name}: ${actionProblem.value}`
        return
      }
      detach(address, kept.data.id)
      attached.value[path] = [...(attached.value[path] ?? []), kept.data]
    }
  }

  /** The next message goes without this file. */
  function detach(address: Address, id: string) {
    const path = pathOf(address)
    attached.value[path] = (attached.value[path] ?? []).filter((file) => file.id !== id)
  }

  /** `true` when the hub has stored the message. The text stays until then. */
  async function send(address: Address, text: string): Promise<boolean> {
    if (busy.value !== null) return false
    const path = pathOf(address)
    const chosen = modelFor(address)
    if (chosen === undefined) return false
    // Another tab may have changed the settings since we read this conversation.
    const first = !current(address)?.messages.length
    const model = first ? chosen : undefined
    if (first) choices.set(path, chosen)
    const ids = (attached.value[path] ?? []).map(({ id }) => id)
    const written = first ? writtenChoices.get(path) : undefined
    const key = outbox.keyFor(path, JSON.stringify([model, written ?? null, text, ...ids]))
    const sent = await act('send', () =>
      sendMessage(useHub(), address, text, ids, model, key, written),
    )
    if (sent.ok) {
      // It is now the newest of the list, also when it was new or removed.
      void useConversationsStore().load()
      outbox.drop(path)
      choices.delete(path)
      writtenChoices.delete(path)
      firstSend.delete(path)
      attached.value[path] = []
      if (address.name === nextName.value) {
        nextName.value = randomId()
        nextTeam.value = null
      }
    } else if (sent.code === 'idempotency_key_reused') {
      outbox.drop(path)
    } else if (sent.status === 412 || sent.code === 'model_unavailable') {
      await loadAgents()
      if (address.name === nextName.value) {
        if (sent.status === 412) firstSend.set(path, 'other_model')
        else if (firstSend.get(path) === 'uncertain') firstSend.set(path, 'removed')
        else if (agents.value?.models.includes(chosen)) firstSend.set(path, 'refused')
      }
    } else if (address.name === nextName.value && mayRepeat(sent.status)) {
      firstSend.set(path, 'uncertain')
    }
    return sent.ok
  }

  /** Corrections and messages for later turns have separate queues, in history order. */
  const moves = computed(() => {
    const neighbours = new Map<number, Partial<Record<Direction, number>>>()
    const last: { next?: number; current?: number } = {}
    for (const message of conversation.value?.messages ?? []) {
      if (!message.waiting) continue
      const kind = message.correction_read === null ? 'next' : 'current'
      const above = last[kind]
      if (above !== undefined) neighbours.get(above)!.down = message.sequence
      neighbours.set(message.sequence, above === undefined ? {} : { up: above })
      last[kind] = message.sequence
    }
    return neighbours
  })

  async function move(sequence: number, direction: Direction) {
    const address = visit.value?.address
    const other = moves.value.get(sequence)?.[direction]
    if (!address || busy.value !== null || other === undefined) return
    const order = direction === 'up' ? [sequence, other] : [other, sequence]
    await act('move', () => reorderMessages(useHub(), address, order))
  }

  async function cancel(sequence: number) {
    const address = visit.value?.address
    if (!address || busy.value !== null) return
    await act('cancel', () => cancelMessage(useHub(), address, sequence))
  }

  async function changeModel(model: string) {
    const now = visit.value
    if (!now || busy.value !== null || live.liveTurn.value) return
    const done = await act('settings', () => changeSettings(useHub(), now.address, { model }))
    if (now === visit.value && !done.ok && done.code === 'model_unavailable') await loadAgents()
  }

  async function changeAgent(agent: string | null) {
    const now = visit.value
    if (!now || busy.value !== null || live.liveTurn.value) return
    const done = await act('settings', () => changeSettings(useHub(), now.address, { agent }))
    if (now === visit.value && done.ok) void useConversationsStore().load()
  }

  async function stop(turnId: string) {
    const address = visit.value?.address
    if (!address || busy.value !== null) return
    const stopped = await act('stop', () => stopTurn(useHub(), address, turnId))
    // It ended by itself meanwhile: the conversation shows how.
    if (!stopped.ok && stopped.status === 409) actionProblem.value = null
  }

  async function answer(card: CardAnswer) {
    const address = visit.value?.address
    if (!address || busy.value !== null) return
    await act(card.decision, () => answerCard(useHub(), address, card))
  }

  async function answerQuestion(question: QuestionAnswer) {
    const address = visit.value?.address
    if (!address || busy.value !== null) return
    await act('answer', () => sendAnswer(useHub(), address, question))
  }

  async function act<T>(what: Action, ask: () => Promise<Outcome<T>>): Promise<Outcome<T>> {
    const now = visit.value
    busy.value = what
    actionProblem.value = null
    const done = await ask()
    if (now === visit.value) {
      if (!done.ok) actionProblem.value = problemText(done)
      // Also after a refusal: something was not as it looked.
      if (done.ok || done.status !== 401) await refresh()
    }
    busy.value = null
    return done
  }

  return {
    ...live,
    busy,
    drafts,
    attached,
    nextName,
    nextTeam,
    agents,
    agentsProblem,
    loadAgents,
    choices,
    writtenChoices,
    conflict,
    startNew,
    modelFor,
    forget,
    attach,
    detach,
    send,
    moves,
    move,
    cancel,
    changeModel,
    changeAgent,
    stop,
    answer,
    answerQuestion,
  }
})
