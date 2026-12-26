<script setup lang="ts">
import type { Address, WrittenAgent } from '~/types/chat'
import { pathOf } from '~/utils/conversationApi'

/** Until the first send the choice belongs to the draft, then to the conversation. */
const { address, started } = defineProps<{ address: Address; started: boolean }>()

const chat = useChatStore()
const api = useHub()
/** A written agent is named `scope/name`, so this is none of them. */
const none = 'none'
const agents = ref<WrittenAgent[]>([])
const path = computed(() => pathOf(address))

const chosen = computed({
  get: () => (started ? chat.conversation?.agent : chat.writtenChoices.get(path.value)) ?? none,
  set: (value) => {
    if (started) void chat.changeAgent(value === none ? null : value)
    else if (value === none) chat.writtenChoices.delete(path.value)
    else chat.writtenChoices.set(path.value, value)
  },
})

const items = computed(() => {
  const choices = agents.value.map((one) => ({
    // Two scopes may have an agent of one name.
    label: agents.value.some((other) => other !== one && other.name === one.name)
      ? `${one.name} (${one.scope})`
      : one.name,
    value: one.agent,
  }))
  // A conversation can return to the base agent even if the old one has gone.
  if (started && chosen.value !== none && !choices.some((one) => one.value === chosen.value)) {
    choices.push({ label: chosen.value, value: chosen.value })
  }
  return [{ label: 'No written agent', value: none }, ...choices]
})
const available = computed(() => items.value.length > 1)
defineExpose({ available })

async function load() {
  const { team } = address
  const query = team === null ? {} : { team }
  const read = await outcome(api.GET('/api/v1/written-agents', { params: { query } }))
  // Another team was chosen meanwhile.
  if (team !== address.team) return
  agents.value = read.ok ? read.data.agents : []
  if (!started && read.ok && !agents.value.some((one) => one.agent === chosen.value)) {
    chosen.value = none
  }
}

watch(() => address.team, load)
useWhenSignedIn(load)
</script>

<template>
  <USelect
    v-if="available"
    v-model="chosen"
    :items="items"
    :disabled="chat.busy !== null || (started && !!chat.liveTurn)"
    variant="ghost"
    color="neutral"
    aria-label="Written agent"
    class="max-w-full min-w-0"
  />
</template>
