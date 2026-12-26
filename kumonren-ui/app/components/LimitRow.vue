<script setup lang="ts">
import type { paths } from '~/types/api'
import type { Outcome } from '~/utils/outcome'

type Limit =
  paths['/api/v1/limits']['get']['responses'][200]['content']['application/json']['limits'][number]

const props = defineProps<{
  entry: Limit
  changeable: boolean
  busy: boolean
  change: (send: () => Promise<Outcome<unknown>>) => Promise<boolean>
}>()

const api = useHub()
const open = ref(false)
const typed = ref('')
type Every = 'all' | 'day' | 'month'
const every = ref<Every>('all')

const choices: { label: string; value: Every }[] = [
  { label: 'Never starts over', value: 'all' },
  { label: 'Each day', value: 'day' },
  { label: 'Each month', value: 'month' },
]
const whose = computed(() =>
  props.entry.kind === 'team' ? `Team ${props.entry.id}` : props.entry.name,
)
const amounts = computed(() => ({
  all: { limit_micro: props.entry.limit_micro, used_micro: props.entry.used_micro },
  day: props.entry.day,
  month: props.entry.month,
}))
/** The day and the month are named when they have a limit. */
const windows = computed(() =>
  (
    [
      ['Today', amounts.value.day],
      ['This month', amounts.value.month],
    ] as const
  ).flatMap(([name, { limit_micro: limit, used_micro: used }]) =>
    limit === null ? [] : [`${name} ${dollars(used)} of ${dollars(limit)}.`],
  ),
)
const state = computed(() => {
  const parts = Object.values(amounts.value).flatMap(({ limit_micro: limit, used_micro: used }) =>
    limit === null ? [] : [{ limit, used }],
  )
  if (parts.some(({ limit, used }) => used >= limit)) return 'Used up'
  return parts.some(({ limit, used }) => used >= limit * 0.8) ? 'Nearly used up' : undefined
})

/** What the field shows is the limit that is there now. */
function show() {
  const { limit_micro: limit } = amounts.value[every.value]
  typed.value = limit === null ? '' : String(limit / 1_000_000)
}

function choose() {
  open.value = true
  every.value = 'all'
  show()
}

async function set(limitMicro: number | null) {
  const path = { kind: props.entry.kind, id: props.entry.id }
  const body = { limit_micro: limitMicro, period: every.value }
  const done = await props.change(() =>
    outcome(api.PUT('/api/v1/limits/{kind}/{id}', { params: { path }, body })),
  )
  if (done) open.value = false
}

function save() {
  const limitMicro = microdollars(typed.value)
  if (limitMicro !== undefined) return set(limitMicro)
}
</script>

<template>
  <li class="space-y-2 py-2.5 text-sm">
    <div class="flex flex-wrap items-center gap-2">
      <p class="min-w-0 grow">
        <span class="font-semibold wrap-anywhere text-highlighted">{{ whose }}</span>
        <span class="block text-muted tabular-nums">
          Spent {{ dollars(entry.used_micro) }}
          {{ entry.limit_micro === null ? '' : `of ${dollars(entry.limit_micro)}.` }}
          {{ entry.limit_micro === null && !windows.length ? '. No limit.' : '' }}
        </span>
        <span v-for="line in windows" :key="line" class="block text-muted tabular-nums">
          {{ line }}
        </span>
      </p>
      <span v-if="state" class="flex items-center gap-1.5 text-error">
        <UIcon name="i-lucide-triangle-alert" class="size-4" />{{ state }}
      </span>
      <UButton
        v-if="changeable"
        :aria-label="`Change limit of ${whose}`"
        color="neutral"
        variant="outline"
        :disabled="busy"
        @click="choose"
      >
        Change limit
      </UButton>
    </div>
    <form v-if="open" class="flex flex-wrap gap-2" @submit.prevent="save">
      <USelect
        v-model="every"
        :items="choices"
        :aria-label="`How often the limit of ${whose} starts over`"
        class="min-w-44"
        @update:model-value="show"
      />
      <UInput
        v-model="typed"
        type="number"
        step="any"
        :aria-label="`Limit of ${whose} in dollars`"
      />
      <UButton type="submit" :disabled="busy || microdollars(typed) === undefined">
        Save limit
      </UButton>
      <UButton
        v-if="amounts[every].limit_micro !== null"
        color="neutral"
        variant="outline"
        :disabled="busy"
        @click="set(null)"
      >
        Remove limit
      </UButton>
      <UButton color="neutral" variant="ghost" @click="open = false">Cancel</UButton>
    </form>
  </li>
</template>
