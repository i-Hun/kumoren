<script setup lang="ts">
/** The agent waits for the person: the one box with a red edge. */
defineProps<{ title: string; icon: string }>()

const heading = useId()

// An answered request goes away, and with it the focus of a person at a keyboard
// or a screen reader. It goes to the region around the request.
const panel = useTemplateRef<HTMLElement>('panel')
let held = false
function left(event: FocusEvent) {
  // A button that is disabled while the answer is on its way names no next place.
  const to = event.relatedTarget as Node | null
  if (to && !panel.value?.contains(to)) held = false
}
onBeforeUnmount(() => {
  const at = document.activeElement
  if (!held || (at !== document.body && !panel.value?.contains(at))) return
  const region = panel.value?.parentElement?.closest<HTMLElement>('[tabindex="0"]')
  region?.focus({ preventScroll: true })
})
</script>

<template>
  <section
    ref="panel"
    class="grid gap-3 rounded-xl border border-error/50 px-4 py-3.5"
    :aria-labelledby="heading"
    @focusin="held = true"
    @focusout="left"
  >
    <h2 :id="heading" class="flex gap-2.5 text-lg font-semibold text-error">
      <UIcon :name="icon" class="mt-0.5 size-5 shrink-0" />
      <span class="min-w-0 wrap-anywhere">{{ title }}</span>
    </h2>
    <slot />
  </section>
</template>
