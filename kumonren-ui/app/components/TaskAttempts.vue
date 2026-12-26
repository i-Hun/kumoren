<script setup lang="ts">
import type { components } from '~/types/api'

defineProps<{
  attempts: components['schemas']['Attempt'][]
  evidenceRequired?: boolean
}>()

const session = useSessionStore()
const answers = { accepted: 'accepted', sent_back: 'sent back', unblocked: 'unblocked' }
</script>

<template>
  <div class="divide-y divide-default border-y border-default">
    <article v-for="attempt in attempts" :key="attempt.revision" class="space-y-1 py-2.5">
      <h3 class="font-semibold">
        Revision {{ attempt.revision }} by
        {{ assigneeName(attempt.who, session.person?.id) }}
        <UBadge v-if="attempt.answer">
          {{ answers[attempt.answer] }}
        </UBadge>
      </h3>
      <template v-if="attempt.result !== null">
        <template v-if="evidenceRequired">
          <div
            v-for="(entry, index) in evidenceIn(attempt.result)"
            :key="index"
            class="wrap-anywhere"
          >
            <span class="font-medium">{{ entry.label }}: </span>
            <pre v-if="entry.label === 'Test result'" class="whitespace-pre-wrap">{{
              entry.value
            }}</pre>
            <a
              v-else
              :href="entry.value"
              target="_blank"
              rel="noopener noreferrer"
              class="text-primary underline"
              >{{ entry.value }}</a
            >
          </div>
          <details>
            <summary class="cursor-pointer text-muted">Full result</summary>
            <p class="wrap-anywhere whitespace-pre-wrap">{{ attempt.result }}</p>
          </details>
        </template>
        <p v-else class="wrap-anywhere whitespace-pre-wrap">{{ attempt.result }}</p>
      </template>
      <p v-if="attempt.note !== null" class="wrap-anywhere whitespace-pre-wrap text-muted">
        Note: {{ attempt.note }}
      </p>
    </article>
  </div>
</template>
