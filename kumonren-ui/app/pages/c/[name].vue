<script setup lang="ts">
// ConversationView scrolls its own pane once the turn is present.
definePageMeta({ scrollToTop: false })
const route = useRoute()
const name = computed(() => String(route.params.name))
</script>

<template>
  <ConversationView :key="name" :address="{ team: null, name }" />
</template>
