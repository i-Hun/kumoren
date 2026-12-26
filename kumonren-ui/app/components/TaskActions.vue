<script setup lang="ts">
import type { components } from '~/types/api'

type Task = components['schemas']['BoardTaskWithBody']
const props = defineProps<{
  team: string
  task: Task
  evidenceRequired: boolean
  /** The other tasks of the board. */
  others: components['schemas']['BoardTask'][]
  run: string | null
}>()
const emit = defineEmits<{ answered: [] }>()

const session = useSessionStore()
const {
  act: send,
  problem,
  busy,
} = useTaskAction(
  props.team,
  () => props.task.id,
  () => emit('answered'),
)
const result = ref('')
const note = ref('')
const missingNote = computed(() => props.evidenceRequired && !note.value.trim())
const parent = ref<string>()
const assignee = ref('')

const actions = computed(() => actionsFor(props.task, session.person?.id ?? '', props.run))
const can = (action: Action) => actions.value.includes(action)

// What is chosen follows the task, until the person chooses.
watch(
  () => props.task.assignment,
  () => (assignee.value = props.task.assignee ?? 'nobody'),
  { immediate: true },
)
const assignees = computed(() => {
  const items = [
    { value: 'nobody', label: 'Nobody' },
    { value: session.person?.id ?? '', label: 'Me' },
    { value: agent, label: 'The agent' },
  ]
  const now = props.task.assignee
  if (now && !items.some((item) => item.value === now)) items.push({ value: now, label: now })
  return items
})
// A cancelled task is never done.
const parents = computed(() =>
  props.others
    .filter((other) => other.id !== props.task.id && other.status !== 'cancelled')
    .filter((other) => !props.task.waits_for.includes(other.id))
    .map((other) => ({ value: other.id, label: other.title })),
)
const titleOf = (id: string) => props.others.find((other) => other.id === id)?.title ?? id

async function act(request: ActionRequest) {
  if (!(await send(request))) return
  result.value = ''
  note.value = ''
  parent.value = undefined
}

/** An action on the attempt that the screen shows. */
function onAttempt(action: 'start' | 'release' | 'accept' | 'unblock' | 'stop') {
  return act({ action, revision: props.task.revision })
}
</script>

<template>
  <section class="space-y-4">
    <ErrorNote v-if="problem" :text="problem" />
    <div class="flex flex-wrap gap-2">
      <UButton v-if="can('start')" :loading="busy" @click="onAttempt('start')">Start</UButton>
      <UButton v-if="can('accept')" :loading="busy" @click="onAttempt('accept')">Accept</UButton>
      <UButton v-if="can('unblock')" :loading="busy" @click="onAttempt('unblock')">Unblock</UButton>
      <UButton
        v-if="can('stop')"
        color="neutral"
        variant="outline"
        :loading="busy"
        @click="onAttempt('stop')"
        >Stop</UButton
      >
      <UButton
        v-if="can('release')"
        color="neutral"
        variant="outline"
        :loading="busy"
        @click="onAttempt('release')"
      >
        Release
      </UButton>
      <UButton
        v-if="can('cancel')"
        color="error"
        variant="outline"
        :loading="busy"
        @click="act({ action: 'cancel' })"
      >
        Cancel task
      </UButton>
    </div>
    <form
      v-if="can('finish')"
      class="space-y-2"
      @submit.prevent="act({ action: 'finish', revision: task.revision, result: result || null })"
    >
      <UTextarea v-model="result" aria-label="Result" placeholder="Result" class="w-full" />
      <UButton type="submit" :loading="busy">Finish</UButton>
    </form>
    <form
      v-if="can('send_back')"
      class="flex gap-2"
      @submit.prevent="
        !missingNote && act({ action: 'send_back', revision: task.revision, note: note || null })
      "
    >
      <UInput
        v-model="note"
        aria-label="Note"
        :required="evidenceRequired"
        :placeholder="evidenceRequired ? 'What to change (required)' : 'What to change'"
        class="min-w-0 grow"
      />
      <UButton
        type="submit"
        color="neutral"
        variant="outline"
        :loading="busy"
        :disabled="missingNote"
      >
        Send back
      </UButton>
    </form>
    <form
      v-if="can('assign') && !evidenceRequired"
      class="flex flex-wrap items-end gap-2"
      @submit.prevent="
        act({
          action: 'assign',
          assignee: assignee === 'nobody' ? null : assignee,
          assignment: task.assignment,
        })
      "
    >
      <URadioGroup
        v-model="assignee"
        legend="Assignee"
        orientation="horizontal"
        :items="assignees"
        :ui="{ fieldset: 'min-h-8 flex-wrap items-center', label: 'wrap-anywhere' }"
      />
      <UButton type="submit" color="neutral" variant="outline" :loading="busy">Assign</UButton>
    </form>
    <ul v-if="can('unlink')" class="space-y-1">
      <li v-for="id in task.waits_for" :key="id">
        <UButton
          size="xs"
          color="neutral"
          variant="outline"
          class="max-w-full text-left wrap-anywhere"
          :loading="busy"
          @click="act({ action: 'unlink', waits_for: [id] })"
        >
          Stop waiting for {{ titleOf(id) }}
        </UButton>
      </li>
    </ul>
    <form
      v-if="can('link') && parents.length"
      class="flex gap-2"
      @submit.prevent="parent && act({ action: 'link', waits_for: [parent] })"
    >
      <USelect v-model="parent" aria-label="Task to wait for" :items="parents" class="min-w-48" />
      <UButton type="submit" color="neutral" variant="outline" :loading="busy" :disabled="!parent"
        >Wait for it</UButton
      >
    </form>
  </section>
</template>
