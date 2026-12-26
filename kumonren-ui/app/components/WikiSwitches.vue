<script setup lang="ts">
import type { paths } from '~/types/api'

type Change = paths['/api/v1/wiki/settings']['put']['requestBody']['content']['application/json']

const api = useHub()
const { settings, load } = useWiki()
const problem = ref('')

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
  problem.value = ''
  const done = await outcome(api.PUT('/api/v1/wiki/settings', { body: { ...change, enabled } }))
  await load()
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
      @update:model-value="set(one.change, $event)"
    />
    <ErrorNote v-if="problem" :text="problem" />
  </PageSection>
</template>
