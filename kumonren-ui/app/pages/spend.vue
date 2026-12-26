<script setup lang="ts">
import type { paths } from '~/types/api'
import type { Outcome } from '~/utils/outcome'
import { pathOf } from '~/utils/conversationApi'
import { saveCsv } from '~/utils/csv'
import { firstDay, type Span } from '~/utils/spendSpan'

type Report = paths['/api/v1/spend/report']['get']
type Row = Report['responses'][200]['content']['application/json']['rows'][number]
type By = NonNullable<NonNullable<Report['parameters']['query']>['by']>
type Limits = paths['/api/v1/limits']['get']['responses'][200]['content']['application/json']

const api = useHub()
const { spend, load: loadSpend } = useSpend()
const scope = ref('own')
const by = ref<By>('conversation')
const span = ref<Span>('all')
const rows = ref<Row[]>()
const limits = ref<Limits>()
const words = ref('')
const problem = ref('')
const busy = ref(false)

const named: Record<By, string> = {
  conversation: 'Conversation',
  model: 'Model',
  day: 'Day',
  month: 'Month',
  person: 'Person',
  team: 'Team',
}
const scopes = computed(() => [
  { label: 'Your spend', value: 'own' },
  ...(spend.value?.teams ?? []).map((team) => ({ label: `Team ${team}`, value: `team/${team}` })),
  ...(spend.value?.company ? [{ label: 'Everybody', value: 'company' }] : []),
])
function offered(of: string): By[] {
  if (of === 'own') return ['conversation', 'model', 'day', 'month']
  if (of === 'company') return ['person', 'team', 'model', 'day', 'month']
  return ['person', 'model', 'day', 'month']
}
const spans: { label: string; value: Span }[] = [
  { label: 'All time', value: 'all' },
  { label: 'Today', value: 'today' },
  { label: 'Last 7 days', value: 'week' },
  { label: 'Last 30 days', value: 'days30' },
  { label: 'This month', value: 'month' },
]
/** Spend over time has a bar in each row, as long as the row is dear. */
const overTime = computed(() => by.value === 'day' || by.value === 'month')
const dearest = computed(() =>
  Math.max(1, ...(rows.value ?? []).map((row) => row.settled_micro + row.held_micro)),
)
const costOf = (row: Row) => row.settled_micro + row.held_micro
const groups = computed(() =>
  offered(scope.value).map((value) => ({ label: `By ${named[value].toLowerCase()}`, value })),
)
/** A request counts for each team of its person, so rows by team add up to more. */
const total = computed(() => {
  if (by.value === 'team' || !rows.value?.length) return undefined
  const sum = (of: (row: Row) => number) => rows.value!.reduce((all, row) => all + of(row), 0)
  return costText({
    settled_micro: sum((row) => row.settled_micro),
    held_micro: sum((row) => row.held_micro),
  })
})
const columns = computed(() => [
  { accessorKey: 'label', header: named[by.value] },
  { accessorKey: 'requests', header: 'Requests' },
  {
    accessorKey: 'tokens',
    header: 'Tokens in / out',
    // A phone has no room for it. The file has both numbers.
    meta: { class: { th: 'max-sm:hidden', td: 'max-sm:hidden' } },
  },
  { accessorKey: 'cost', header: 'Estimated cost' },
])
const many = computed(() => (limits.value?.limits.length ?? 0) > 10)
const found = computed(() => {
  const wanted = many.value ? words.value.trim().toLowerCase() : ''
  return (limits.value?.limits ?? []).filter((limit) => limit.name.toLowerCase().includes(wanted))
})

function addressOf(row: Row): string | undefined {
  if (by.value !== 'conversation' || !row.key) return undefined
  return pathOf({ team: row.team, name: row.key })
}

async function loadRows() {
  const chosen = span.value
  const since = firstDay(chosen, new Date())
  const asked = { scope: scope.value, by: by.value, ...(since ? { since } : {}) }
  const read = await outcome(api.GET('/api/v1/spend/report', { params: { query: asked } }))
  // A later choice has asked again.
  if (asked.scope !== scope.value || asked.by !== by.value || chosen !== span.value) return
  rows.value = read.ok ? read.data.rows : undefined
  if (!read.ok) problem.value = problemText(read)
}

async function loadLimits() {
  const read = await outcome(api.GET('/api/v1/limits'))
  if (read.ok) limits.value = read.data
  else problem.value = problemText(read)
}

async function load() {
  problem.value = ''
  const mine = await loadSpend()
  if (!mine.ok) problem.value = problemText(mine)
  await Promise.all([loadRows(), loadLimits()])
}

/** One change at a time, and whether it was made. The limits are read again either way. */
async function change(send: () => Promise<Outcome<unknown>>): Promise<boolean> {
  busy.value = true
  problem.value = ''
  const done = await send()
  if (!done.ok) problem.value = problemText(done)
  await Promise.all([loadLimits(), loadSpend()])
  busy.value = false
  return done.ok
}

const inDollars = (micro: number) => micro / 1_000_000

function exportRows() {
  saveCsv(`spend-by-${by.value}.csv`, [
    [
      named[by.value],
      'Id',
      'Team',
      'Model requests',
      'Input tokens',
      'Output tokens',
      'Spent, USD',
      'Held, USD',
    ],
    ...(rows.value ?? []).map((row) => [
      row.label,
      row.key,
      row.team ?? '',
      row.requests,
      row.input_tokens,
      row.output_tokens,
      inDollars(row.settled_micro),
      inDollars(row.held_micro),
    ]),
  ])
}

function exportLimits() {
  saveCsv('limits.csv', [
    ['Kind', 'Id', 'Name', 'Starts over', 'Used, USD', 'Limit, USD'],
    ...(limits.value?.limits ?? []).flatMap((limit) =>
      (
        [
          ['never', limit],
          ['every day', limit.day],
          ['every month', limit.month],
        ] as const
      ).map(([every, of]) => [
        limit.kind,
        limit.id,
        limit.name,
        every,
        inDollars(of.used_micro),
        of.limit_micro === null ? '' : inDollars(of.limit_micro),
      ]),
    ),
  ])
}

watch(scope, (of) => {
  const next = offered(of)[0]!
  if (next === by.value) void loadRows()
  else by.value = next
})
watch([by, span], () => {
  rows.value = undefined
  void loadRows()
})
useWhenSignedIn(load)
</script>

<template>
  <ScrollPage title="Spend">
    <section class="space-y-3">
      <SpendWarnings />
      <ErrorNote v-if="problem" :text="problem" />
    </section>

    <PageSection title="What was spent">
      <p class="max-w-prose">
        The cost is an estimate: the tokens of each model request at the prices set for its model,
        so the provider's bill may differ. Held money is a request whose price is not known yet.
        Days and months are in UTC.
      </p>
      <div class="flex flex-wrap gap-2">
        <USelect v-model="scope" :items="scopes" aria-label="Whose spend" class="min-w-48" />
        <USelect v-model="by" :items="groups" aria-label="Group by" class="min-w-40" />
        <USelect v-model="span" :items="spans" aria-label="When" class="min-w-40" />
        <UButton
          color="neutral"
          variant="outline"
          icon="i-lucide-download"
          class="ml-auto"
          :disabled="!rows?.length"
          @click="exportRows"
        >
          Export CSV
        </UButton>
      </div>
      <p v-if="rows && !rows.length">Nothing was spent.</p>
      <UTable
        v-else-if="rows"
        :data="
          rows.map((row) => ({
            ...row,
            tokens: `${tokens(row.input_tokens)} / ${tokens(row.output_tokens)}`,
            cost: costText(row),
          }))
        "
        :columns="columns"
        :ui="{ th: 'px-2 whitespace-normal', td: 'px-2 whitespace-normal' }"
      >
        <template #label-cell="{ row }">
          <ULink v-if="addressOf(row.original)" :to="addressOf(row.original)" class="wrap-anywhere">
            {{ row.original.label }}
          </ULink>
          <span v-else class="wrap-anywhere">{{ row.original.label }}</span>
          <!-- The number stands beside it, so the bar is for the eye alone. -->
          <UProgress
            v-if="overTime"
            aria-hidden="true"
            data-testid="spend-bar"
            color="neutral"
            size="xs"
            :max="dearest"
            :model-value="costOf(row.original)"
            class="mt-1"
          />
        </template>
      </UTable>
      <p v-else role="status" class="text-muted">Loading…</p>
      <p v-if="total" class="font-semibold text-highlighted tabular-nums">Total {{ total }}</p>
    </PageSection>

    <PageSection title="Limits">
      <p class="max-w-prose">
        A person or a team may have a limit of each day, of each month and one that never starts
        over. Days and months are those of UTC.
        {{ limits?.may_change ? '' : 'Only an administrator changes one.' }}
      </p>
      <div class="flex flex-wrap gap-2">
        <UInput
          v-if="many"
          v-model="words"
          type="search"
          aria-label="Find by name"
          placeholder="Find by name"
          class="grow"
        />
        <UButton
          color="neutral"
          variant="outline"
          icon="i-lucide-download"
          class="ml-auto"
          :disabled="!limits?.limits.length"
          @click="exportLimits"
        >
          Export limits
        </UButton>
      </div>
      <ul v-if="limits" class="divide-y divide-default border-y border-default">
        <LimitRow
          v-for="entry in found"
          :key="`${entry.kind}/${entry.id}`"
          :entry="entry"
          :changeable="limits.may_change"
          :busy="busy"
          :change="change"
        />
      </ul>
    </PageSection>
  </ScrollPage>
</template>
