<script setup lang="ts">
import { useSessionStore } from '~/stores/session'
import { readAnswer } from '~/utils/answer'
import { outcome, problemText } from '~/utils/outcome'

const { answer } = defineProps<{ answer: string }>()

/** As much as the hub reads at once. */
const limit = 4096

const session = useSessionStore()
const hub = useHub()
const text = computed(() => {
  const shown = readAnswer(answer)
  // The server counts code points.
  return shown.kind === 'text' ? Array.from(shown.text).slice(0, limit).join('') : ''
})
const sound = ref<string | null>(null)
const reading = ref(false)
const problem = ref<string | null>(null)

/** Each press that gets here is paid, so the sound is asked for once. */
async function listen() {
  reading.value = true
  problem.value = null
  const made = await outcome(
    hub.POST('/api/v1/speech', { body: { text: text.value }, parseAs: 'blob' }),
  )
  reading.value = false
  if (made.ok) sound.value = URL.createObjectURL(made.data as unknown as Blob)
  else problem.value = problemText(made)
}

onBeforeUnmount(() => {
  if (sound.value) URL.revokeObjectURL(sound.value)
})
</script>

<template>
  <div v-if="session.speech && text.trim()" class="grid justify-items-start gap-2">
    <audio v-if="sound" :src="sound" controls autoplay aria-label="The answer read aloud" />
    <UButton
      v-else
      color="neutral"
      variant="ghost"
      size="sm"
      icon="i-lucide-volume-2"
      :loading="reading"
      :disabled="reading"
      @click="listen"
    >
      Listen
    </UButton>
    <ErrorNote v-if="problem" :text="problem" />
  </div>
</template>
