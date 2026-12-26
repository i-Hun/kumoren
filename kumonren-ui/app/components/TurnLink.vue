<script setup lang="ts">
const { link } = defineProps<{ link: string }>()
const route = useRoute()
// The hub's address already includes the base that the router adds.
const base = useRuntimeConfig().app.baseURL
const destination = computed(() => link.slice(base.length - 1))
const current = computed(() => destination.value === route.fullPath)
</script>

<template>
  <!-- A second visit to the same fragment is a native jump, not a route change. -->
  <ULink
    :to="current ? link : destination"
    :external="current"
    :active="current"
    :aria-current="current ? 'location' : undefined"
  >
    <slot>{{ link }}</slot>
  </ULink>
</template>
