<script setup lang="ts">
import type { Address, Message } from '~/types/chat'
import { splitMessage } from '~/utils/attached'
import { pathOf } from '~/utils/conversationApi'

const { address } = defineProps<{ address: Address }>()

const route = useRoute()
const chat = useChatStore()
const conversations = useConversationsStore()
const agents = useAgents()
const model = computed(() => (chat.conversation ? chat.modelFor(address) : undefined))
const session = useSessionStore()
const messages = computed(() =>
  (chat.conversation?.messages ?? []).map((message) => ({
    ...message,
    ...splitMessage(message.text),
    anchor: message.turn ? `turn-${message.turn.turn_id}` : undefined,
    given: chat.files.filter(({ turn_id }) => turn_id && turn_id === message.turn?.turn_id),
  })),
)
const title = computed(() => {
  const listed = conversations.titleOf(address)
  if (listed !== null) return listed
  const first = messages.value[0]
  return first?.text || first?.files[0]?.name || 'Conversation'
})
const nothing = { settled_micro: 0, held_micro: 0 }
const base = computed(() => (address.team === null ? 'Personal agent' : `Team ${address.team}`))
/** The written agent of the conversation, by the last part of `scope/name`. */
const written = computed(() => chat.conversation?.agent?.split('/').at(-1))
const agent = computed(() => written.value ?? base.value)
const fixed = computed(() => chat.conversation?.model ?? model.value ?? '')
const profile = computed(() =>
  agents.value && model.value === agents.value.model ? agents.value.profile : '',
)
const person = computed(() => session.person?.name ?? 'You')

/** The turns that had failed before the person came: their errors do not interrupt. */
const past = shallowRef<Set<string> | null>(null)
onMounted(() => {
  void chat.open(address)
  // Only now: until here the store may hold the conversation of the page before.
  watch(
    () => chat.conversation,
    (read) => {
      if (!read || past.value) return
      past.value = new Set(
        read.messages.flatMap(({ turn }) => (turn?.state === 'failed' ? [turn.turn_id] : [])),
      )
    },
    { immediate: true, flush: 'sync' },
  )
})
watch(
  () => pathOf(address),
  () => (past.value = null),
)
onBeforeUnmount(chat.close)
// Nothing is read while nobody is signed in. Afterwards, or when somebody else
// has signed in from another tab, the store has nothing of it any more.
watch(
  () => session.person?.id,
  (id) => {
    past.value = null
    if (id === undefined) chat.close()
    else void chat.open(address)
  },
)
useHead({ title: () => `${title.value.slice(0, 80)} · Kumonren` })

/** A message without a turn of its own waits or corrects the turn before it. */
function note(message: Message): string {
  if (message.correction_read === null) return 'Queued: the agent takes it after this turn.'
  return message.correction_read
    ? 'The agent has read this.'
    : 'The agent will read this before its next step.'
}

const scroller = useTemplateRef<HTMLElement>('scroller')
let atEnd = true

function watchScroll() {
  const { scrollTop, clientHeight, scrollHeight } = scroller.value!
  atEnd = scrollHeight - scrollTop - clientHeight < 80
}

// A link may arrive before the messages or point elsewhere in the open conversation.
// Later readings and live replies must not take the person away from that turn.
watch(
  [() => chat.conversation, () => route.hash, () => chat.files, () => chat.liveText],
  ([conversation, hash], [before, previous]) => {
    if (conversation && (!before || hash !== previous)) {
      const turn = hash.startsWith('#turn-') && document.getElementById(hash.slice(1))
      if (turn && scroller.value?.contains(turn)) {
        atEnd = false
        turn.focus({ preventScroll: true })
        turn.scrollIntoView()
        return
      }
      atEnd = true
    }
    if (atEnd && scroller.value) scroller.value.scrollTop = scroller.value.scrollHeight
  },
  { flush: 'post' },
)
</script>

<template>
  <PageFrame :title="title">
    <template #below>
      <p class="flex min-w-0 flex-wrap items-center gap-x-2 text-sm">
        <FaceMark :name="agent" size="xs" />
        <span class="font-semibold text-highlighted">{{ agent }}</span>
        <span v-if="written" class="wrap-anywhere text-muted">{{ base }}</span>
        <span v-if="fixed" class="wrap-anywhere text-muted">{{ fixed }}</span>
        <span v-if="profile" class="text-muted max-sm:hidden">Profile: {{ profile }}</span>
      </p>
      <StatusLine
        :turn="chat.liveTurn"
        :cost="chat.conversation?.cost ?? nothing"
        :connected="chat.connected"
      />
    </template>
    <div
      ref="scroller"
      class="overflow-y-auto px-4 py-5 md:px-8"
      tabindex="0"
      role="region"
      :aria-label="title"
      @scroll.passive="watchScroll"
    >
      <div class="grid max-w-talk min-w-0 grid-cols-1 gap-4">
        <ErrorNote
          v-if="chat.readProblem"
          title="This page may be out of date"
          :text="chat.readProblem"
          :actions="[{ label: 'Read again', onClick: () => void chat.refresh() }]"
        />
        <ChatNotSent v-if="address.team === null" :conversation="address.name" />
        <template v-if="chat.missing">
          <h2 class="text-lg font-semibold text-highlighted">There is no such conversation</h2>
          <div><UButton to="/">New conversation</UButton></div>
        </template>
        <p v-else-if="!chat.conversation && !chat.readProblem" class="text-muted">Loading…</p>
        <div
          v-for="message in messages"
          :id="message.anchor"
          :key="message.sequence"
          :tabindex="message.anchor ? -1 : undefined"
          class="grid scroll-mt-5 grid-cols-1 gap-4"
          :class="
            message.anchor &&
            route.hash === `#${message.anchor}` &&
            'relative -mx-3 rounded-lg bg-selected px-3 py-2 before:absolute before:inset-y-0 before:left-0 before:w-0.75 before:bg-lead'
          "
        >
          <article
            :id="String(message.sequence)"
            class="grid grid-cols-[1.75rem_minmax(0,1fr)] gap-x-3"
          >
            <FaceMark :name="person" size="sm" />
            <div class="grid min-w-0 grid-cols-1 gap-1.5">
              <p class="flex min-h-7 items-center font-semibold text-highlighted">{{ person }}</p>
              <p
                v-if="message.text"
                class="max-w-prose wrap-anywhere whitespace-pre-wrap"
                v-text="message.text"
              />
              <FileLinks
                v-if="message.files.length > 0"
                label="Files of the message"
                :address="address"
                :files="message.files"
              />
              <p v-if="!message.turn" class="text-sm text-muted">{{ note(message) }}</p>
            </div>
          </article>
          <div
            v-if="message.turn || message.given.length > 0"
            class="grid grid-cols-[1.75rem_minmax(0,1fr)] gap-x-3"
          >
            <FaceMark :name="agent" size="sm" />
            <div class="grid min-w-0 grid-cols-1 gap-2">
              <p class="flex min-h-7 items-center font-semibold text-highlighted">{{ agent }}</p>
              <TurnView
                v-if="message.turn"
                :turn="message.turn"
                :model="chat.conversation?.model"
                :live-text="message.turn.turn_id === chat.liveTurn?.turn_id ? chat.liveText : ''"
                :past="past?.has(message.turn.turn_id)"
                :team="address.team"
              />
              <FileLinks
                v-if="message.given.length > 0"
                label="Files from the agent"
                :address="address"
                :files="message.given"
              />
            </div>
          </div>
        </div>
      </div>
    </div>
    <footer v-if="!chat.missing" class="px-3 pb-3 md:px-8 md:pb-5">
      <div class="max-w-talk">
        <MessageBox
          :address="address"
          :turn="chat.liveTurn"
          :autofocus="!route.hash.startsWith('#turn-')"
          :placeholder="chat.liveTurn ? 'Add a correction' : 'Ask a follow-up'"
          @sent="atEnd = true"
        />
      </div>
    </footer>
  </PageFrame>
</template>
