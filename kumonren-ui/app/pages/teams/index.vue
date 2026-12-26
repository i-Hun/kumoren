<script setup lang="ts">
import type { paths } from '~/types/api'

type Teams = paths['/api/v1/teams']['get']['responses'][200]['content']['application/json']

const api = useHub()
const managed = ref<Teams | null>(null)
const team = ref('')
const made = ref('')
const problem = ref('')
const busy = ref(false)
const isTeamName = (name: string) => /^[a-z0-9-]{1,63}$/.test(name)

async function load() {
  const read = await outcome(api.GET('/api/v1/teams'))
  if (read.ok) {
    managed.value = read.data
    problem.value = ''
  } else problem.value = problemText(read)
}

async function show() {
  const name = team.value.trim()
  if (isTeamName(name)) await navigateTo(`/teams/${name}/board`)
}

async function create() {
  if (busy.value) return
  busy.value = true
  problem.value = ''
  const done = await outcome(api.POST('/api/v1/teams', { body: { team: made.value.trim() } }))
  if (done.ok) {
    made.value = ''
    await load()
  } else problem.value = problemText(done)
  busy.value = false
}

useWhenSignedIn(load)
</script>

<template>
  <ScrollPage title="Teams">
    <ErrorNote v-if="problem" :text="problem" />
    <PageSection v-if="managed" title="Teams you manage">
      <p v-if="!managed.teams.length">You manage no team.</p>
      <ul v-else class="divide-y divide-default border-y border-default">
        <li v-for="name in managed.teams" :key="name" class="flex items-center gap-3 py-2 text-sm">
          <FaceMark :name="`Team ${name}`" size="sm" />
          <ULink :to="`/teams/${name}`" class="mr-auto font-semibold">{{ name }}</ULink>
          <ULink :to="`/teams/${name}/board`">Board of {{ name }}</ULink>
        </li>
      </ul>
    </PageSection>
    <PageSection v-if="managed?.may_create" title="New team">
      <form class="flex gap-2" @submit.prevent="create">
        <UInput v-model="made" aria-label="Name of the new team" placeholder="name" />
        <UButton type="submit" :loading="busy" :disabled="!isTeamName(made.trim())">
          Create the team
        </UButton>
      </form>
    </PageSection>
    <SandboxHosts v-if="managed?.may_create" :teams="managed.teams" />
    <PageSection title="Board of a team">
      <form class="flex gap-2" @submit.prevent="show">
        <UInput v-model="team" aria-label="Name of the team" placeholder="name" />
        <UButton
          type="submit"
          color="neutral"
          variant="outline"
          :disabled="!isTeamName(team.trim())"
          >Open the board</UButton
        >
      </form>
      <p class="text-sm text-muted">Lowercase letters, digits and hyphens.</p>
    </PageSection>
  </ScrollPage>
</template>
