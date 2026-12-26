<script setup lang="ts">
import type { MemoryRecord } from '~/utils/memory'
import type { Outcome } from '~/utils/outcome'

// A space in this value: no team has one in its name.
const own = 'your own'

const api = useHub()
const agents = useAgents()
const route = useRoute()
const keys = retryKeys()
// The page of a team can lead here with its name.
const place = ref(String(route.query.team ?? '') || own)
const words = ref('')
/** The question whose answer the list is. `null`: all records of the place. */
const question = ref<string | null>(null)
const records = ref<MemoryRecord[]>()
const added = ref('')
const problem = ref('')
const busy = ref(false)
/** Grows with each reading: a late answer is of another choice. */
let reading = 0

const team = computed(() => (place.value === own ? null : place.value))
const teams = computed(() => agents.value?.teams ?? [])
const places = computed(() => [
  { label: 'Yours', value: own },
  ...teams.value.map((one) => ({ label: `Team ${one}`, value: one })),
])
const file = computed(() =>
  team.value === null
    ? '/api/v1/memories'
    : `/api/v1/teams/${encodeURIComponent(team.value)}/memories`,
)
const searched = computed(() =>
  team.value === null
    ? 'Search your memory and that of your teams'
    : `Search the memory of team ${team.value}`,
)

async function read(of: string | null, asked: string | null): Promise<Outcome<MemoryRecord[]>> {
  if (asked !== null) {
    const found = await outcome(
      api.POST('/api/v1/memories/search', { body: { query: asked, ...(of && { team: of }) } }),
    )
    return found.ok ? { ok: true, data: found.data.memories } : found
  }
  const all = await outcome(
    of === null
      ? api.GET('/api/v1/memories')
      : api.GET('/api/v1/teams/{team}/memories', { params: { path: { team: of } } }),
  )
  // The hub gives the oldest first, and the newest is what one looks for.
  return all.ok
    ? { ok: true, data: all.data.memories.map((one) => ({ ...one, team: of })).reverse() }
    : all
}

async function load() {
  const now = ++reading
  const answer = await read(team.value, question.value)
  if (now !== reading) return
  records.value = answer.ok ? answer.data : undefined
  problem.value = answer.ok ? '' : problemText(answer)
}

/** One change at a time, and whether it was made. The list is read again either way. */
async function change(send: () => Promise<Outcome<unknown>>): Promise<boolean> {
  busy.value = true
  const done = await send()
  await load()
  if (!done.ok) problem.value = problemText(done)
  busy.value = false
  return done.ok
}

async function add() {
  const request = { text: added.value }
  if (busy.value || !request.text.trim()) return
  await change(async () => {
    const done = await outcome(
      api.POST('/api/v1/memories', {
        params: { header: { 'idempotency-key': keys.of(request) } },
        body: request,
      }),
    )
    keys.answered(request, done.ok ? 200 : done.status)
    if (done.ok) added.value = ''
    return done
  })
}

function show(asked: string | null) {
  question.value = asked
  records.value = undefined
  return load()
}

function search() {
  if (words.value.trim()) return show(words.value)
}

function showAll() {
  words.value = ''
  return show(null)
}

// The records arrive after the router has tried to follow the link.
const rows = useTemplateRef<HTMLElement>('rows')
watch(
  [() => route.hash, rows],
  ([hash, list]) => {
    if (hash)
      list?.querySelector('li[aria-current="location"]')?.scrollIntoView({ block: 'center' })
  },
  { flush: 'post' },
)
watch(place, showAll)
useWhenSignedIn(load)
</script>

<template>
  <ScrollPage title="Memory">
    <section class="space-y-3">
      <p class="max-w-prose">
        What your agent remembers for later conversations. Only you see your own records. A copy
        that you share with a team, its members see.
      </p>
      <div class="flex flex-wrap gap-2">
        <USelect v-model="place" :items="places" aria-label="Whose records" class="min-w-48" />
        <UButton
          :to="file"
          external
          download="memory.json"
          color="neutral"
          variant="outline"
          icon="i-lucide-file-down"
        >
          Export
        </UButton>
      </div>
      <form class="flex max-w-xl gap-2" @submit.prevent="search">
        <UInput v-model="words" :aria-label="searched" :placeholder="searched" class="grow" />
        <UButton type="submit" color="neutral" variant="outline" :disabled="!words.trim()">
          Search
        </UButton>
      </form>
      <ErrorNote v-if="problem" :text="problem" />
    </section>

    <form v-if="team === null" class="max-w-xl space-y-2" @submit.prevent="add">
      <UTextarea
        v-model="added"
        aria-label="New record"
        placeholder="Something to remember"
        :maxlength="4000"
        class="w-full"
      />
      <UButton type="submit" :disabled="busy || !added.trim()">Add</UButton>
    </form>
    <p v-else class="max-w-prose text-muted">
      A record of a team is a copy that a member shared. To add one, share one of your own.
    </p>

    <PageSection :title="question === null ? 'Records' : 'Found, the best first'">
      <p v-if="question !== null" class="flex flex-wrap items-center gap-2">
        <span class="text-muted">At most five records for "{{ question }}".</span>
        <UButton color="neutral" variant="ghost" @click="showAll">Show all</UButton>
      </p>
      <p v-if="!records && !problem" role="status" class="text-muted">Loading…</p>
      <p v-else-if="records && !records.length" role="status">
        {{ question === null ? 'Nothing is kept yet.' : 'No record fits.' }}
      </p>
      <ul
        v-else-if="records"
        ref="rows"
        aria-label="Records"
        class="divide-y divide-default border-y border-default"
      >
        <MemoryItem
          v-for="record in records"
          :id="`memory-${record.id}`"
          :key="record.id"
          :aria-current="route.hash === `#memory-${record.id}` ? 'location' : undefined"
          class="aria-[current=location]:border-l-3 aria-[current=location]:border-lead aria-[current=location]:bg-selected"
          :record="record"
          :teams="teams"
          :busy="busy"
          :change="change"
        />
      </ul>
    </PageSection>
  </ScrollPage>
</template>
