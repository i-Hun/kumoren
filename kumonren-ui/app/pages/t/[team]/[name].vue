<script setup lang="ts">
// ConversationView scrolls its own pane once the turn is present.
definePageMeta({ scrollToTop: false })
const route = useRoute()
const team = computed(() => String(route.params.team))
const name = computed(() => String(route.params.name))
</script>

<template>
  <ConversationView :key="`${team}/${name}`" :address="{ team, name }" />
</template>
