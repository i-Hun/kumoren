<script setup lang="ts">
import type { Address, Turn } from '~/types/chat'
import { pathOf } from '~/utils/conversationApi'
import { modelUnavailable } from '~/utils/outcome'

const {
  address,
  draft = undefined,
  turn = null,
} = defineProps<{
  address: Address
  /** Where the unsent text is kept, if not by the address. */
  draft?: string
  /** The turn that goes on, if one does. */
  turn?: Turn | null
  placeholder: string
}>()
const emit = defineEmits<{ sent: [to: Address] }>()

const chat = useChatStore()
const page = computed(() => draft ?? pathOf(address))
const text = computed({
  get: () => chat.drafts[page.value] ?? '',
  set: (value) => (chat.drafts[page.value] = value),
})
const canStop = computed(() => turn?.state === 'running' || turn?.state === 'waiting')

const choosing = computed(() => draft !== undefined || chat.conversation?.messages.length === 0)
const conflict = computed(() => (draft === undefined ? undefined : chat.conflict(pathOf(address))))
const conflicts = {
  other_model:
    'This conversation already uses another model. Check it before sending your draft again.',
  removed:
    'This model is unavailable. Your message may already have arrived. Check before sending again.',
  refused: 'The hub cannot use this model. Check the conversation before sending again.',
}
const readOnly = computed(() => {
  if (choosing.value || !chat.conversation) return null
  const fixed = chat.conversation.model
  if (fixed === null) return 'Choose a model to continue this conversation.'
  if (chat.agents && !chat.agents.models.includes(fixed)) return modelUnavailable
  return null
})
const model = computed(() =>
  choosing.value || chat.conversation ? chat.modelFor(address) : undefined,
)
const removed = computed(
  () =>
    choosing.value && chat.agents && chat.choices.has(pathOf(address)) && model.value === undefined,
)
const showModel = computed(
  () =>
    !conflict.value &&
    (choosing.value || chat.conversation) &&
    chat.agents &&
    (chat.agents.models.length > 1 || removed.value || readOnly.value),
)
const problem = computed(() =>
  removed.value
    ? 'The chosen model is no longer available. Choose another model to send this message.'
    : (chat.actionProblem ?? readOnly.value),
)
const files = computed(() => chat.attached[pathOf(address)] ?? [])
const empty = computed(() => text.value.trim() === '' && files.value.length === 0)
const picker = useTemplateRef<HTMLInputElement>('picker')
const written = useTemplateRef('written')

function chooseModel(name: string) {
  if (!choosing.value) return chat.changeModel(name)
  if (removed.value) chat.actionProblem = null
  chat.choices.set(pathOf(address), name)
}

async function attach() {
  const input = picker.value!
  const picked = [...(input.files ?? [])]
  // So that the same file can be picked again.
  input.value = ''
  await chat.attach(address, picked)
}

const {
  possible: canDictate,
  state: dictating,
  problem: dictationProblem,
  start: record,
  stop: endRecording,
} = useDictation(
  () => page.value,
  (at, spoken) => {
    // After what is written there already.
    const written = chat.drafts[at] ?? ''
    const space = written === '' || /\s$/.test(written) ? '' : ' '
    if (spoken.trim() !== '') chat.drafts[at] = written + space + spoken.trim()
  },
)

async function send() {
  const [to, message, from] = [address, text.value, page.value]
  if (empty.value) return
  if (!(await chat.send(to, message))) return
  chat.drafts[from] = ''
  emit('sent', to)
}
</script>

<template>
  <div>
    <ErrorNote
      v-if="chat.agentsProblem"
      :quiet="!choosing"
      class="mb-3"
      title="Could not load the models"
      :text="chat.agentsProblem"
      :actions="[{ label: 'Read again', onClick: chat.loadAgents }]"
    />
    <ErrorNote
      v-if="conflict"
      class="mb-3"
      :text="conflicts[conflict]"
      :actions="[
        { label: 'Check conversation', to: pathOf(address) },
        { label: 'Start a new conversation', onClick: chat.startNew },
      ]"
    />
    <ErrorNote v-else-if="problem" class="mb-3" :text="problem" />
    <ErrorNote v-if="dictationProblem" class="mb-3" :text="dictationProblem" />
    <ul v-if="files.length > 0" class="mb-3 flex flex-wrap gap-2" aria-label="Attached files">
      <li v-for="file in files" :key="file.id" class="min-w-0">
        <UButton
          color="neutral"
          variant="outline"
          size="sm"
          trailing-icon="i-lucide-x"
          :aria-label="`Remove ${file.name}`"
          :disabled="chat.busy !== null"
          @click="chat.detach(address, file.id)"
        >
          {{ file.name }}
        </UButton>
      </li>
    </ul>
    <UChatPrompt
      v-model="text"
      variant="outline"
      class="message-box"
      aria-label="Message"
      :placeholder="placeholder"
      :disabled="chat.busy === 'send'"
      :maxrows="8"
      :ui="{ footer: 'flex-wrap' }"
      autofocus
      @submit="send"
    >
      <template #footer>
        <input ref="picker" type="file" multiple class="hidden" @change="attach" />
        <UButton
          color="neutral"
          variant="ghost"
          icon="i-lucide-paperclip"
          aria-label="Attach files"
          :loading="chat.busy === 'attach'"
          :disabled="chat.busy !== null || !!readOnly || !!conflict"
          @click="picker?.click()"
        />
        <UButton
          v-if="canDictate"
          :color="dictating === 'recording' ? 'primary' : 'neutral'"
          variant="ghost"
          :icon="dictating === 'recording' ? 'i-lucide-square' : 'i-lucide-mic'"
          :aria-label="dictating === 'recording' ? 'Stop recording' : 'Dictate'"
          :loading="dictating === 'starting' || dictating === 'writing'"
          :disabled="dictating !== 'recording' && (chat.busy !== null || !!readOnly || !!conflict)"
          @click="dictating === 'recording' ? endRecording() : record()"
        >
          <template v-if="dictating === 'recording'">Recording, press to finish</template>
        </UButton>
        <slot />
        <WrittenAgentChoice
          v-if="draft !== undefined || chat.conversation?.messages.length"
          ref="written"
          :address="address"
          :started="!choosing"
        />
        <USelect
          v-if="showModel && chat.agents"
          :model-value="model"
          :items="chat.agents.models"
          aria-label="Model"
          aria-required="true"
          placeholder="Choose a model"
          variant="ghost"
          color="neutral"
          class="max-w-full min-w-0"
          :disabled="chat.busy !== null || !!turn"
          @update:model-value="chooseModel"
        />
        <span v-if="turn && (showModel || written?.available)" class="text-sm text-muted">
          Change settings after this turn.
        </span>
        <div class="ml-auto flex items-center gap-2.5">
          <UButton
            v-if="turn && canStop"
            color="neutral"
            variant="outline"
            icon="i-lucide-square"
            :loading="chat.busy === 'stop'"
            :disabled="chat.busy !== null"
            @click="chat.stop(turn.turn_id)"
          >
            Stop
          </UButton>
          <!-- Not a submit: the form has none without words, and files may go alone. -->
          <UButton
            icon="i-lucide-arrow-up"
            aria-label="Send"
            :loading="chat.busy === 'send'"
            :disabled="chat.busy !== null || empty || !!readOnly || model === undefined"
            @click="send"
          />
        </div>
      </template>
    </UChatPrompt>
  </div>
</template>
