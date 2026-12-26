<script setup lang="ts">
import { pathOf } from '~/utils/conversationApi'

const { source, personal } = defineProps<{ source: string; personal: boolean }>()

// Only the two dated personal citations are links. Other sources are free text.
const citation = computed(() => {
  if (!personal) return null
  const message = /^(\d{4}-\d{2}-\d{2}) conversation:([^/\s]+):(\d+)$/.exec(source)
  if (message) {
    const [, date, name, sequence] = message
    if (!name || name === '.' || name === '..') return null
    return {
      to: `${pathOf({ team: null, name })}#${sequence}`,
      label: `${date} · Conversation ${name}, message ${sequence}`,
    }
  }
  const memory = /^(\d{4}-\d{2}-\d{2}) memory:([\w-]+)$/.exec(source)
  if (memory) return { to: `/memory#memory-${memory[2]}`, label: `${memory[1]} · Memory record` }
  return null
})
</script>

<template>
  <ULink v-if="citation" :to="citation.to">{{ citation.label }}</ULink>
  <template v-else>{{ source }}</template>
</template>
