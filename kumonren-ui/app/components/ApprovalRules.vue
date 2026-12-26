<script setup lang="ts">
import type { paths } from '~/types/api'

type Rules = paths['/api/v1/approval-rules']['get']['responses'][200]['content']['application/json']

const api = useHub()
const found = ref<Rules>()
const tool = ref('')
const approvers = ref<string[]>([])
const problem = ref('')
const busy = ref(false)

const people = computed(() =>
  (found.value?.people ?? []).map((one) => ({ value: one.id, label: one.name })),
)

async function load() {
  const read = await outcome(api.GET('/api/v1/approval-rules'))
  if (read.ok) found.value = read.data
  else problem.value = problemText(read)
}

/** No approvers takes the rule away. */
async function write(name: string, ids: string[]) {
  busy.value = true
  problem.value = ''
  const done = await outcome(
    api.PUT('/api/v1/approval-rules', { body: { tool: name, approvers: ids } }),
  )
  if (!done.ok) problem.value = problemText(done)
  else if (ids.length) {
    tool.value = ''
    approvers.value = []
  }
  await load()
  busy.value = false
}

useWhenSignedIn(load)
</script>

<template>
  <PageSection title="Who may allow what">
    <p class="max-w-prose text-sm text-muted">
      A tool named here waits for one of these people at every level of autonomy. The person whom
      the agent works for cannot answer unless they are among them.
    </p>
    <p v-if="found && !found.rules.length">No tool is named. Nobody waits for anybody else.</p>
    <ul
      v-else-if="found"
      aria-label="Rules"
      class="divide-y divide-default border-y border-default text-sm"
    >
      <li
        v-for="rule in found.rules"
        :key="rule.tool"
        class="flex flex-wrap items-center gap-2 py-2"
      >
        <div class="mr-auto min-w-0">
          <p class="font-mono text-xs wrap-anywhere text-highlighted">{{ rule.tool }}</p>
          <p class="wrap-anywhere text-muted">
            {{ rule.approvers.map((one) => one.name).join(', ') }}
          </p>
        </div>
        <UButton
          size="xs"
          color="neutral"
          variant="outline"
          :disabled="busy"
          @click="write(rule.tool, [])"
        >
          Remove
        </UButton>
      </li>
    </ul>
    <form class="grid max-w-xl gap-3" @submit.prevent="write(tool.trim(), approvers)">
      <UFormField label="Tool" help="server/tool, server/* for every tool of a server, or send.">
        <UInput v-model="tool" class="w-full font-mono" placeholder="jira/create_issue" />
      </UFormField>
      <UFormField label="Who may allow it">
        <USelectMenu
          v-model="approvers"
          multiple
          value-key="value"
          :items="people"
          class="w-full"
          aria-label="Who may allow it"
        />
      </UFormField>
      <UButton
        type="submit"
        class="justify-self-start"
        :loading="busy"
        :disabled="!tool.trim() || !approvers.length"
        >Save rule</UButton
      >
    </form>
    <ErrorNote v-if="problem" :text="problem" />
  </PageSection>
</template>
