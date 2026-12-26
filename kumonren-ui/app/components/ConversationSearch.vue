<script setup lang="ts">
import type { components } from '~/types/api'

type Match = components['schemas']['SessionMatch']

const conversations = useConversationsStore()
const field = useTemplateRef('field')
const words = ref('')
const matches = shallowRef<Match[]>()
const reading = shallowRef<AbortController>()
const problem = ref('')

function reset() {
  reading.value?.abort()
  reading.value = undefined
  matches.value = undefined
  problem.value = ''
}

watch(words, reset)
onBeforeUnmount(reset)

async function search() {
  const query = words.value.trim()
  if (!query || reading.value) return
  // On a phone the list is below the other pages in a scrolling menu.
  field.value?.inputRef?.scrollIntoView({ block: 'center' })
  const request = new AbortController()
  reading.value = request
  problem.value = ''
  matches.value = undefined
  const found = await outcome(
    useHub().POST('/api/v1/session-search', { body: { query }, signal: request.signal }),
  )
  if (request.signal.aborted) return
  reading.value = undefined
  if (found.ok) matches.value = found.data.matches
  else if (found.code === 'invalid_query') problem.value = 'Search for 1 to 200 characters.'
  else problem.value = problemText(found)
}

function clear() {
  words.value = ''
  field.value?.inputRef?.focus()
}
</script>

<template>
  <form
    role="search"
    :data-searching="words.trim() ? '' : undefined"
    class="flex shrink-0 items-center gap-1 border-b border-default px-3 py-2"
    @submit.prevent="search"
  >
    <UInput
      ref="field"
      v-model="words"
      aria-label="Search conversations"
      placeholder="Search conversations"
      autocomplete="off"
      enterkeyhint="search"
      :spellcheck="false"
      class="min-w-0 flex-1"
    />
    <UButton
      v-if="words"
      icon="i-lucide-x"
      aria-label="Clear search"
      color="neutral"
      variant="ghost"
      @click="clear"
    />
    <UButton
      type="submit"
      icon="i-lucide-search"
      aria-label="Search"
      color="neutral"
      variant="outline"
      :disabled="!words.trim()"
      :loading="!!reading"
    />
  </form>
  <div class="min-h-0 overflow-y-auto">
    <p v-if="reading" role="status" class="px-4 py-3 text-muted">Loading…</p>
    <ErrorNote v-else-if="problem" :text="problem" class="m-3" />
    <template v-else-if="matches">
      <p v-if="!matches.length" role="status" class="px-4 py-3 text-muted">No matching turns.</p>
      <ul v-else aria-label="Matching turns">
        <li v-for="match in matches" :key="match.link" class="border-b border-default">
          <TurnLink
            :link="match.link"
            raw
            class="relative grid gap-1 px-4 py-2 text-sm -outline-offset-2 hover:bg-elevated"
            active-class="bg-selected before:absolute before:inset-y-0 before:left-0 before:w-0.75 before:bg-lead"
          >
            <span class="truncate font-medium text-highlighted">{{
              conversations.titleOf(match) ?? match.name
            }}</span>
            <span class="wrap-anywhere">{{ match.snippet }}</span>
            <span class="wrap-anywhere text-muted">
              {{ match.source === 'question' ? 'Question' : 'Reply' }} ·
              {{ match.team ? `Team ${match.team}` : 'Personal agent' }}
            </span>
          </TurnLink>
        </li>
      </ul>
    </template>
    <slot v-else />
  </div>
</template>
