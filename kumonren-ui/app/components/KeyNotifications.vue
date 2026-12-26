<script setup lang="ts">
import type { Outcome } from '~/utils/outcome'

/**
 * Where a program hears that a turn has ended or waits: the program of one key, or without
 * `keyId` the one that the person names for all of their own conversations.
 */
const props = defineProps<{ keyId?: string; name: string }>()

const api = useHub()
const path = { path: { id: props.keyId ?? '' } }

/** The address that is stored. Undefined until the hub has answered. */
const stored = ref<{ url: string | null; failing_since: string | null }>()
const url = ref('')
const secret = ref('')
const problem = ref('')
const busy = ref(false)

async function load() {
  const read = await outcome(
    props.keyId
      ? api.GET('/api/v1/keys/{id}/notifications', { params: path })
      : api.GET('/api/v1/notifications'),
  )
  if (read.ok) stored.value = read.data
  else problem.value = problemText(read)
}

async function change<T>(send: Promise<Outcome<T>>): Promise<T | undefined> {
  busy.value = true
  problem.value = ''
  secret.value = ''
  const answer = await send
  if (!answer.ok) problem.value = problemText(answer)
  await load()
  busy.value = false
  return answer.ok ? answer.data : undefined
}

async function save() {
  const body = { url: url.value.trim() }
  const made = await change(
    outcome(
      props.keyId
        ? api.PUT('/api/v1/keys/{id}/notifications', { params: path, body })
        : api.PUT('/api/v1/notifications', { body }),
    ),
  )
  if (made) secret.value = made.secret
}

function switchOff() {
  return change(
    outcome(
      props.keyId
        ? api.DELETE('/api/v1/keys/{id}/notifications', { params: path })
        : api.DELETE('/api/v1/notifications'),
    ),
  )
}

onMounted(async () => {
  await load()
  url.value = stored.value?.url ?? ''
})
</script>

<template>
  <div class="space-y-2">
    <p v-if="keyId" class="text-sm">
      Kumonren posts a short message there when a turn of this key ends or waits for a person. It
      holds ids and no text: the program reads the rest with its key.
    </p>
    <p v-else class="text-sm">
      Kumonren posts a short message there when the agent finishes, fails or stops in any
      conversation of yours, or waits for you. It holds ids and the name of the conversation, and no
      text of a message.
    </p>
    <ErrorNote v-if="problem" :text="problem" />
    <p v-if="stored?.failing_since" role="status">
      Nothing has arrived there since {{ new Date(stored.failing_since).toLocaleString() }}. Each
      message is tried for a day.
    </p>
    <form class="flex gap-2" @submit.prevent="save">
      <UInput
        v-model="url"
        :aria-label="`Address for ${name}`"
        placeholder="https://hooks.example.com/kumonren"
        class="grow"
      />
      <UButton type="submit" :disabled="busy || url.trim() === ''">Save address</UButton>
      <UButton
        v-if="stored?.url"
        color="neutral"
        variant="outline"
        :disabled="busy"
        @click="switchOff"
      >
        Switch off
      </UButton>
    </form>
    <div v-if="secret" class="space-y-1">
      <p>
        Copy the secret now, for the check of the signatures (Standard Webhooks). Kumonren cannot
        show it again, and an earlier one no longer works.
      </p>
      <UInput
        :model-value="secret"
        readonly
        aria-label="Secret of the signatures"
        class="w-full font-mono"
      />
    </div>
  </div>
</template>
