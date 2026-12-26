<script setup lang="ts">
import type { WikiDraft } from '~/components/WikiForm.vue'
import type { paths } from '~/types/api'

type Listed =
  paths['/api/v1/wiki/pages']['get']['responses'][200]['content']['application/json']['pages']

// A space in this value: no team has one in its name.
const own = 'your own'

const api = useHub()
const route = useRoute()
const router = useRouter()
const { settings, load: loadSettings } = useWiki()
const place = ref(String(route.query.team ?? '') || own)
const words = ref('')
const pages = ref<Listed>()
const problem = ref('')
const busy = ref(false)
const draft = ref<WikiDraft | null>(null)
const kinds: { label: string; value: 'project' | 'person' }[] = [
  { label: 'A project', value: 'project' },
  { label: 'A person', value: 'person' },
]
const kind = ref<'project' | 'person'>('project')
/** Grows with each reading: a late answer is of another choice. */
let reading = 0

const team = computed(() => (place.value === own ? null : place.value))
/** The wikis that are on. */
const places = computed(() => {
  const read = settings.value
  if (!read?.installation.enabled) return []
  return [
    ...(read.personal.enabled ? [{ label: 'Mine', value: own }] : []),
    ...read.teams
      .filter((one) => one.enabled)
      .map((one) => ({ label: `Team ${one.team}`, value: one.team })),
  ]
})
const on = computed(() => places.value.some((one) => one.value === place.value))

async function load() {
  const now = ++reading
  if (!on.value) {
    pages.value = undefined
    return
  }
  const query = {
    ...(team.value && { team: team.value }),
    ...(words.value.trim() && { q: words.value.trim() }),
  }
  const answer = await outcome(api.GET('/api/v1/wiki/pages', { params: { query } }))
  if (now !== reading) return
  pages.value = answer.ok ? answer.data.pages : undefined
  problem.value = answer.ok ? '' : problemText(answer)
}

function compose() {
  kind.value = 'project'
  draft.value = { title: '', statements: [{ text: '', source: '' }] }
}

async function create() {
  if (!draft.value || busy.value) return
  busy.value = true
  const body = {
    ...draft.value,
    kind: team.value ? ('project' as const) : kind.value,
    ...(team.value && { team: team.value }),
  }
  const done = await outcome(api.POST('/api/v1/wiki/pages', { body }))
  busy.value = false
  if (!done.ok) {
    problem.value = problemText(done)
    return
  }
  await router.push(`/wiki/${encodeURIComponent(done.data.id)}`)
}

watch(place, () => {
  words.value = ''
  draft.value = null
  pages.value = undefined
  return load()
})
// A switch turns a wiki on or off under the list, also the one that is shown.
watch(
  () => places.value.map((one) => one.value).join('\n'),
  () => {
    const first = places.value[0]
    if (!on.value && first) place.value = first.value
    else return load()
  },
  // The menu may already have read the switches before the list opened.
  { immediate: true },
)
useWhenSignedIn(async () => {
  const answer = await loadSettings()
  if (!answer.ok) problem.value = problemText(answer)
})
</script>

<template>
  <ScrollPage title="Wiki">
    <section class="space-y-3">
      <p class="max-w-prose text-muted">
        What is known about projects and people, with the source of each statement. Only you see
        your own pages. A page of a team, its members see.
      </p>
      <p v-if="settings && !places.length" role="status">The wiki is switched off.</p>
      <template v-if="places.length">
        <UTabs
          :model-value="place"
          :items="places"
          :content="false"
          aria-label="Whose wiki"
          class="w-fit"
          @update:model-value="place = String($event)"
        />
        <div class="flex flex-wrap gap-2">
          <form class="flex max-w-xl grow gap-2" @submit.prevent="load">
            <UInput
              v-model="words"
              type="search"
              aria-label="Search the pages"
              placeholder="Search the pages"
              icon="i-lucide-search"
              class="grow"
            />
            <UButton type="submit" color="neutral" variant="outline">Search</UButton>
          </form>
          <UButton v-if="!draft" icon="i-lucide-plus" @click="compose">New page</UButton>
        </div>
      </template>
      <ErrorNote v-if="problem" :text="problem" />
    </section>

    <WikiForm
      v-if="draft && on"
      v-model="draft"
      submit="Create the page"
      :busy="busy"
      @save="create"
      @cancel="draft = null"
    >
      <URadioGroup
        v-if="team === null"
        v-model="kind"
        legend="About"
        orientation="horizontal"
        :items="kinds"
      />
    </WikiForm>

    <PageSection v-if="on" title="Pages">
      <p v-if="!pages && !problem" role="status" class="text-muted">Loading…</p>
      <p v-else-if="pages && !pages.length" role="status">No page is here.</p>
      <ul
        v-else-if="pages"
        aria-label="Pages"
        class="divide-y divide-default border-y border-default"
      >
        <li v-for="page in pages" :key="page.id">
          <NuxtLink
            :to="`/wiki/${encodeURIComponent(page.id)}`"
            class="flex flex-wrap items-baseline gap-x-3 gap-y-1 py-3 hover:bg-elevated"
          >
            <span class="font-semibold wrap-anywhere text-highlighted">{{ page.title }}</span>
            <span class="text-sm text-muted">
              {{ page.kind === 'person' ? 'Person' : 'Project' }}
              <template v-if="page.agent">· for agent {{ page.agent }}</template>
            </span>
            <span class="ml-auto text-sm text-muted">
              Confirmed {{ dateTime(page.confirmed_at) }}
            </span>
          </NuxtLink>
        </li>
      </ul>
    </PageSection>

    <WikiSwitches />
  </ScrollPage>
</template>
