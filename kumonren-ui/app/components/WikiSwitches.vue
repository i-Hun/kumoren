<script setup lang="ts">
import type { WikiSettings } from '~/composables/useWiki'
import type { paths } from '~/types/api'

type Change = paths['/api/v1/wiki/settings']['put']['requestBody']['content']['application/json']

const api = useHub()
const { settings, load } = useWiki()
const problem = ref('')
const busy = ref(false)
const collection = shallowRef<WikiSettings['collection']>()
let reading = 0

async function refresh() {
  const now = ++reading
  collection.value = undefined
  problem.value = ''
  const answer = await load()
  if (now !== reading) return
  if (answer.ok) collection.value = answer.data.collection
  else problem.value = `Could not reload settings. ${problemText(answer)}`
}

useWhenSignedIn(refresh)

const switches = computed(() => {
  const read = settings.value
  if (!read) return []
  const all: { label: string; on: boolean; may: boolean; change: Omit<Change, 'enabled'> }[] = [
    {
      label: 'The wiki of this installation',
      on: read.installation.enabled,
      may: read.installation.may_change,
      change: { of: 'installation' },
    },
  ]
  if (!read.installation.enabled) return all.filter((one) => one.may)
  all.push({ label: 'Your wiki', on: read.personal.enabled, may: true, change: { of: 'personal' } })
  for (const team of read.teams) {
    all.push({
      label: `The wiki of team ${team.team}`,
      on: team.enabled,
      may: team.may_change,
      change: { of: 'team', team: team.team },
    })
  }
  return all.filter((one) => one.may)
})

async function set(change: Omit<Change, 'enabled'>, enabled: boolean) {
  if (busy.value) return
  busy.value = true
  problem.value = ''
  const done = await outcome(api.PUT('/api/v1/wiki/settings', { body: { ...change, enabled } }))
  await refresh()
  busy.value = false
  if (!done.ok) problem.value = problemText(done)
}
</script>

<template>
  <PageSection v-if="switches.length" title="Switches">
    <USwitch
      v-for="one in switches"
      :key="one.label"
      :label="one.label"
      :model-value="one.on"
      :disabled="busy"
      @update:model-value="set(one.change, $event)"
    />
    <div
      v-if="settings?.installation.enabled && collection"
      class="space-y-2 border-t border-default pt-3"
    >
      <h3 class="font-semibold text-highlighted">Automatic updates to your wiki</h3>
      <p class="max-w-prose text-sm">
        When your wiki is on, a model looks for facts in your private messages and personal memory.
        Pausing updates keeps your pages available.
      </p>
      <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <div role="status" class="text-sm">
          <p v-if="collection.paused">Updates are paused.</p>
          <p v-else-if="!settings.personal.enabled">
            Updates will start when you turn on your wiki.
          </p>
          <p v-if="collection.last_at" class="text-muted">
            Last run: {{ dateTime(collection.last_at) }} · {{ collection.changes }}
            {{ collection.changes === 1 ? 'change' : 'changes' }} ·
            {{ collection.tokens.toLocaleString() }}
            {{ collection.tokens === 1 ? 'token' : 'tokens' }}
          </p>
          <p v-else class="text-muted">No runs yet.</p>
          <ul
            v-if="settings.personal.enabled && collection.pages.length"
            aria-label="Changed pages"
            class="mt-1 flex flex-wrap gap-x-4 gap-y-1"
          >
            <li v-for="page in collection.pages" :key="page.id">
              <NuxtLink
                :to="`/wiki/${encodeURIComponent(page.id)}`"
                class="wrap-anywhere text-primary underline"
              >
                {{ page.title }}
              </NuxtLink>
            </li>
          </ul>
        </div>
        <UButton
          color="neutral"
          variant="outline"
          :icon="collection.paused ? 'i-lucide-play' : 'i-lucide-pause'"
          :disabled="busy"
          @click="set({ of: 'collection' }, collection.paused)"
        >
          {{ collection.paused ? 'Resume updates' : 'Pause updates' }}
        </UButton>
      </div>
    </div>
  </PageSection>
  <ErrorNote v-if="problem" :text="problem" />
</template>
