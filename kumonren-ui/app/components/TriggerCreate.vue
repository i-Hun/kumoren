<script setup lang="ts">
import type { paths } from '~/types/api'
import { mayRepeat, type Outcome } from '~/utils/outcome'

type Body = paths['/api/v1/triggers']['post']['requestBody']['content']['application/json']

const props = defineProps<{
  busy: boolean
  change: (send: () => Promise<Outcome<unknown>>) => Promise<boolean>
}>()
const emit = defineEmits<{ events: [{ name: string; address: string; secret: string }] }>()

const api = useHub()
const agents = useAgents()
const conversations = useConversationsStore()

const personal = 'Personal agent'
// A space in these values: no team, conversation or check can have them.
const fresh = 'a new one'

const name = ref('')
const prompt = ref('')
const kind = ref<'once' | 'cron' | 'event'>('once')
const at = ref('')
const cron = ref('')
const zone = ref(Intl.DateTimeFormat().resolvedOptions().timeZone)
const check = ref<'standard' | 'signed' | 'token'>('standard')
const header = ref('')
const field = ref('')
const values = ref('')
const team = ref(personal)
const conversation = ref(fresh)
const script = ref('')
const report = ref<'kept' | 'chat' | 'chat_if_news'>('kept')
const lost = ref(false)

const kinds: { value: typeof kind.value; label: string }[] = [
  { value: 'once', label: 'Once' },
  { value: 'cron', label: 'Again and again' },
  { value: 'event', label: 'On an event of a program' },
]
const checks: { value: typeof check.value; label: string }[] = [
  { value: 'standard', label: 'Signed as Standard Webhooks' },
  { value: 'signed', label: 'HMAC-SHA256 of the body in a header' },
  { value: 'token', label: 'The secret itself in a header' },
]
const reports: { value: typeof report.value; label: string }[] = [
  { value: 'kept', label: 'Only to its conversation' },
  { value: 'chat', label: 'To my chat too' },
  { value: 'chat_if_news', label: 'To my chat when there is something to report' },
]
const teams = computed(() => [
  { label: personal, value: personal },
  ...(agents.value?.teams ?? []).map((one) => ({ label: `Team ${one}`, value: one })),
])
const chosenTeam = computed(() => (team.value === personal ? null : team.value))
const places = computed(() => [
  { label: 'A new one each time', value: fresh },
  ...(conversations.entries ?? [])
    .filter((entry) => entry.team === chosenTeam.value)
    .map((entry) => ({ label: entry.title, value: entry.name })),
])
watch(team, () => (conversation.value = fresh))

const needsHeader = computed(() => kind.value === 'event' && check.value !== 'standard')
/** The values that the person wrote, between commas. */
const wanted = computed(() =>
  values.value
    .split(',')
    .map((one) => one.trim())
    .filter((one) => one !== ''),
)
const only = computed(() =>
  field.value.trim() === '' && wanted.value.length === 0
    ? undefined
    : { field: field.value.trim(), values: wanted.value },
)
/** Both fields of the filter, or neither. */
const halfFilter = computed(
  () => only.value !== undefined && (only.value.field === '' || only.value.values.length === 0),
)
const when = computed(() => {
  if (kind.value === 'once') return at.value !== ''
  if (kind.value === 'cron') return cron.value.trim() !== '' && zone.value.trim() !== ''
  return !halfFilter.value && (!needsHeader.value || header.value.trim() !== '')
})
const valid = computed(() => name.value.trim() !== '' && prompt.value.trim() !== '' && when.value)

function body(): Body {
  return {
    name: name.value.trim(),
    prompt: prompt.value,
    team: chosenTeam.value,
    conversation: conversation.value === fresh ? null : conversation.value,
    script: script.value.trim() === '' ? null : script.value,
    ...(report.value !== 'kept' && { report: report.value }),
    // The field holds the time of the clock here.
    ...(kind.value === 'once' && { at: new Date(at.value).toISOString() }),
    ...(kind.value === 'cron' && { cron: cron.value.trim(), zone: zone.value.trim() }),
    ...(kind.value === 'event' && {
      event: {
        check: check.value,
        ...(needsHeader.value && { header: header.value.trim() }),
        ...(only.value && { only: only.value }),
      },
    }),
  }
}

async function create() {
  if (!valid.value || props.busy) return
  lost.value = false
  const wanted = body()
  await props.change(async () => {
    const answer = await outcome(api.POST('/api/v1/triggers', { body: wanted }))
    if (answer.ok) {
      const { path, secret } = answer.data
      if (path && secret) {
        emit('events', { name: wanted.name, address: `${window.location.origin}${path}`, secret })
      }
      name.value = prompt.value = script.value = field.value = values.value = ''
    } else {
      // The hub takes no request key here: a second try may make a second one.
      lost.value = mayRepeat(answer.status)
    }
    return answer
  })
}
</script>

<template>
  <PageSection title="Add one">
    <form class="grid max-w-xl gap-5" @submit.prevent="create">
      <UFormField label="Name" help="For you, to tell them apart.">
        <UInput v-model="name" class="w-full" placeholder="Morning report" />
      </UFormField>
      <UFormField label="What the agent should do">
        <UTextarea
          v-model="prompt"
          class="w-full"
          placeholder="Sum up what changed since yesterday"
        />
      </UFormField>
      <URadioGroup v-model="kind" legend="Starts" :items="kinds" />
      <UFormField v-if="kind === 'once'" label="Date and time">
        <UInput v-model="at" type="datetime-local" class="w-full" />
      </UFormField>
      <template v-else-if="kind === 'cron'">
        <UFormField
          label="Cron expression"
          help="Minute, hour, day, month, weekday. 0 9 * * 1-5 is 9:00 from Monday to Friday."
        >
          <UInput v-model="cron" class="w-full font-mono" placeholder="0 9 * * 1-5" />
        </UFormField>
        <UFormField label="Time zone">
          <UInput v-model="zone" class="w-full" placeholder="Europe/Berlin" />
        </UFormField>
      </template>
      <template v-else>
        <UFormField label="How the program shows that the event is its own">
          <USelect
            v-model="check"
            :items="checks"
            aria-label="Check of the events"
            class="w-full"
          />
        </UFormField>
        <UFormField v-if="needsHeader" label="Header">
          <UInput v-model="header" class="w-full font-mono" placeholder="x-signature" />
        </UFormField>
        <UFormField
          label="Only when this field"
          help="Of the JSON of the event, with dots for a field inside another. Empty: every event starts the agent."
        >
          <UInput v-model="field" class="w-full font-mono" placeholder="action" />
        </UFormField>
        <UFormField label="Is one of" help="Values between commas.">
          <UInput v-model="values" class="w-full font-mono" placeholder="opened, synchronize" />
        </UFormField>
      </template>
      <UFormField v-if="teams.length > 1" label="Agent">
        <USelect v-model="team" :items="teams" aria-label="Agent" class="w-full" />
      </UFormField>
      <UFormField label="Conversation">
        <USelect v-model="conversation" :items="places" aria-label="Conversation" class="w-full" />
      </UFormField>
      <UFormField label="Result" help="The chat is the bot that you linked your account to.">
        <USelect v-model="report" :items="reports" aria-label="Result" class="w-full" />
      </UFormField>
      <UFormField
        label="Command to run first"
        help="It may be empty. It runs in a sandbox, and the model is asked only when it fails."
      >
        <UTextarea v-model="script" class="w-full font-mono" :rows="2" />
      </UFormField>
      <p v-if="lost" role="status">
        It is not known if this was made. Look at the list above before you try again.
      </p>
      <div>
        <UButton type="submit" :loading="busy" :disabled="!valid">Create</UButton>
      </div>
    </form>
  </PageSection>
</template>
