<script setup lang="ts">
import { pathOf } from '~/utils/conversationApi'
import type { Outcome } from '~/utils/outcome'
import type { Trigger, TriggerRun } from '~/utils/triggers'

const props = defineProps<{
  entry: Trigger
  busy: boolean
  change: (send: () => Promise<Outcome<unknown>>) => Promise<boolean>
}>()

const api = useHub()
const path = computed(() => ({ path: { id: props.entry.id } }))
const removing = ref(false)
const shown = ref(false)
const runs = ref<TriggerRun[]>()
const problem = ref('')

const address = computed(() =>
  props.entry.event ? `${window.location.origin}${props.entry.event.path}` : '',
)
const checked = computed(() => {
  const event = props.entry.event
  if (!event) return ''
  if (event.check === 'standard') return 'Checked as Standard Webhooks.'
  if (event.check === 'signed') return `Signed in the header ${event.header}.`
  return `The secret comes in the header ${event.header}.`
})
const filtered = computed(() => {
  const only = props.entry.event?.only
  return only ? `Only when ${only.field} is ${only.values.join(' or ')}.` : ''
})
/** A single time that has started has nothing to pause. */
const goesOn = computed(() => props.entry.next_at !== null || !!props.entry.event)

async function load() {
  const read = await outcome(api.GET('/api/v1/triggers/{id}/runs', { params: path.value }))
  if (read.ok) {
    runs.value = read.data.runs
    problem.value = ''
  } else problem.value = problemText(read)
}

function toggle() {
  shown.value = !shown.value
  if (shown.value) void load()
}

// A run that waits is sent within seconds. One that keeps waiting is asked less often.
useRefreshWhile(
  () => shown.value && !!runs.value?.some((run) => run.state === 'due'),
  load,
  () => 2000,
)

function pause(paused: boolean) {
  return props.change(async () => {
    const done = await outcome(
      api.PUT('/api/v1/triggers/{id}/paused', { params: path.value, body: { paused } }),
    )
    // Pausing drops what waits to be sent.
    if (shown.value) await load()
    return done
  })
}

function remove() {
  return props.change(() => outcome(api.DELETE('/api/v1/triggers/{id}', { params: path.value })))
}
</script>

<template>
  <li class="space-y-3 py-2.5 text-sm">
    <div class="flex flex-wrap items-center gap-2">
      <div class="mb-1 min-w-0 basis-full space-y-1">
        <p class="flex flex-wrap items-center gap-2">
          <span class="font-semibold wrap-anywhere text-highlighted">{{ entry.name }}</span>
          <UBadge v-if="entry.paused">Paused</UBadge>
        </p>
        <p class="text-muted">
          {{ startsText(entry) }}
          {{ entry.team ? `Asks the agent of team ${entry.team}.` : 'Asks your own agent.' }}
          {{
            entry.conversation
              ? 'Speaks into one conversation.'
              : 'Each start is a new conversation.'
          }}
          {{ reportText(entry) }}
        </p>
        <p class="line-clamp-3 max-w-prose whitespace-pre-wrap">{{ entry.prompt }}</p>
        <p v-if="entry.script" class="text-muted">
          First runs
          <code class="font-mono text-xs wrap-anywhere">{{ entry.script }}</code>
        </p>
        <p v-if="address" class="text-muted">
          <code class="font-mono text-xs wrap-anywhere">{{ address }}</code>
          {{ checked }}
          {{ filtered }}
        </p>
        <p v-if="entry.conversation">
          <ULink :to="pathOf({ team: entry.team, name: entry.conversation })">
            Open its conversation
          </ULink>
        </p>
      </div>
      <UButton
        :aria-label="`Starts of ${entry.name}`"
        :aria-expanded="shown"
        color="neutral"
        variant="outline"
        @click="toggle"
      >
        Past starts
      </UButton>
      <UButton
        v-if="goesOn"
        :aria-label="`${entry.paused ? 'Resume' : 'Pause'} ${entry.name}`"
        color="neutral"
        variant="outline"
        :disabled="busy"
        @click="pause(!entry.paused)"
      >
        {{ entry.paused ? 'Resume' : 'Pause' }}
      </UButton>
      <UButton
        :aria-label="`Remove ${entry.name}`"
        color="error"
        variant="outline"
        :disabled="busy"
        @click="removing = true"
      >
        Remove
      </UButton>
    </div>
    <div v-if="removing" class="flex flex-wrap items-center gap-2">
      <p class="grow">It never starts again, and it cannot come back.</p>
      <UButton color="error" :disabled="busy" @click="remove">Remove for good</UButton>
      <UButton color="neutral" variant="ghost" @click="removing = false">Cancel</UButton>
    </div>
    <div v-if="shown" class="space-y-2">
      <ErrorNote v-if="problem" :text="problem" />
      <p v-if="!runs && !problem" class="text-muted">Loading…</p>
      <p v-else-if="runs && !runs.length" class="text-muted">
        It has not started in the last 30 days.
      </p>
      <ul v-else-if="runs" :aria-label="`Past starts of ${entry.name}`" class="space-y-1">
        <li v-for="(run, index) in runs" :key="index" class="flex flex-wrap gap-x-2">
          <span class="tabular-nums">{{ dateTime(run.planned_at) }}</span>
          <ULink v-if="run.conversation" :to="pathOf({ team: entry.team, name: run.conversation })">
            Sent: open the conversation
          </ULink>
          <span v-else-if="run.state === 'refused'">
            Not sent. {{ noteText(run.note ?? '') }}
          </span>
          <span v-else>Waits to be sent.</span>
          <span v-if="run.delivery" class="text-muted">{{ deliveryText(run) }}</span>
        </li>
      </ul>
    </div>
  </li>
</template>
