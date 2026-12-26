<script setup lang="ts">
import { readAnswer } from '~/utils/answer'

const { answer } = defineProps<{ answer: string }>()

// A model wrote it: no part is ever HTML.
const shown = computed(() => readAnswer(answer))
</script>

<template>
  <MarkdownText v-if="shown.kind === 'text'" :text="shown.text" />
  <pre v-else-if="shown.kind === 'other'" class="text-sm wrap-anywhere whitespace-pre-wrap">{{
    shown.raw
  }}</pre>
  <div v-else class="grid gap-4">
    <ul class="grid gap-1">
      <li v-for="total in shown.totals" :key="total.name">
        {{ total.name }}: {{ total.before }} → {{ total.after }} (change: {{ total.difference }})
      </li>
    </ul>
    <ol class="grid list-decimal gap-1.5 pl-5">
      <li v-for="(change, index) in shown.changes" :key="index">
        <p>{{ change.store }} · {{ change.field }}: {{ change.kind }}</p>
        <ul v-if="change.sources.length > 0" class="mt-1 flex flex-wrap gap-2">
          <li
            v-for="(source, at) in change.sources"
            :key="at"
            class="rounded-md border border-default px-2.5 py-1 text-sm wrap-anywhere"
          >
            {{ source.report }} · {{ source.pointer }} = {{ source.value }}
          </li>
        </ul>
      </li>
    </ol>
    <details>
      <summary class="cursor-pointer text-sm text-muted">Full answer</summary>
      <pre class="mt-2 text-sm wrap-anywhere whitespace-pre-wrap">{{ shown.raw }}</pre>
    </details>
  </div>
</template>
