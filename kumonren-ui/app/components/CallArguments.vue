<script setup lang="ts">
const { text } = defineProps<{ text: string }>()

const fields = computed(() => callFields(text))
</script>

<template>
  <dl v-if="fields" class="grid gap-x-4 text-sm sm:grid-cols-[minmax(0,max-content)_minmax(0,1fr)]">
    <template v-for="field in fields" :key="field.name">
      <dt
        class="font-semibold wrap-anywhere whitespace-pre-wrap text-muted max-sm:mt-2"
        :class="field.label !== field.name && 'font-mono text-xs'"
        v-text="field.label"
      />
      <dd
        class="wrap-anywhere whitespace-pre-wrap text-highlighted"
        :class="field.written && 'font-mono text-xs'"
        v-text="field.value"
      />
    </template>
  </dl>
  <!-- As the hub sends it: read as JSON it could look like another call. -->
  <details v-if="fields">
    <summary class="cursor-pointer text-sm text-muted">Exact text of the call</summary>
    <pre class="mt-2 font-mono text-xs wrap-anywhere whitespace-pre-wrap">{{ text }}</pre>
  </details>
  <pre v-else class="font-mono text-xs wrap-anywhere whitespace-pre-wrap">{{ text }}</pre>
</template>
