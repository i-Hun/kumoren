<script setup lang="ts">
/** The limits that stop the person, or will soon. */
const { spend } = useSpend()

type Warning = NonNullable<typeof spend.value>['warnings'][number]

function words({ limit, team, period, state }: Warning): string {
  const every = { all: '', day: 'daily ', month: 'monthly ' }[period]
  const whose = {
    own: `your ${every}spending limit`,
    team: `the ${every}spending limit of team ${team}`,
    installation: 'the budget of this installation',
  }[limit]
  if (state === 'near') return `More than 80% of ${whose} is used.`
  const raises = limit === 'installation' ? 'the operator' : 'an administrator'
  const next = {
    all: '',
    day: 'the next day (UTC) or until ',
    month: 'the next month (UTC) or until ',
  }
  return `${whose[0]!.toUpperCase()}${whose.slice(1)} is used up. The agent cannot go on until ${next[period]}${raises} raises it.`
}
</script>

<template>
  <ul v-if="spend?.warnings.length" aria-label="Limits" class="space-y-2">
    <li
      v-for="warning in spend.warnings"
      :key="`${warning.limit}/${warning.team}/${warning.period}`"
    >
      <UAlert
        :color="warning.state === 'reached' ? 'error' : 'neutral'"
        variant="outline"
        icon="i-lucide-triangle-alert"
        :description="words(warning)"
      />
    </li>
  </ul>
</template>
