<script setup lang="ts">
/**
 * `large` for a page with a name of its own; a conversation has a line of its text.
 * A `bare` page has its heading in its body, and only the button of the menu above.
 */
const { large = false, bare = false } = defineProps<{
  title: string
  large?: boolean
  bare?: boolean
}>()

const menu = ref(false)
const route = useRoute()
const failure = useSignInFailure()

watch(
  () => route.fullPath,
  () => (menu.value = false),
)
let fragment: HTMLElement | null = null

/** Also when the page of the link is the open one, and the address does not change. */
function closeAfterChoice({ target }: MouseEvent) {
  const link = (target as Element).closest('a')
  if (!link) return
  if (link.hash && link.pathname === window.location.pathname) {
    fragment = document.getElementById(link.hash.slice(1))
  }
  menu.value = false
}

// A jump within the page must not give the focus back to the menu button.
function focusChoice(event: Event) {
  if (!fragment) return
  event.preventDefault()
  fragment.focus({ preventScroll: true })
  fragment = null
}
</script>

<template>
  <main class="grid h-full min-h-0 min-w-0 grid-cols-1 grid-rows-[auto_minmax(0,1fr)_auto]">
    <header
      class="px-4 md:px-8"
      :class="
        large ? 'pt-3 md:pt-7' : bare ? 'pt-1.5' : 'border-b border-default py-1.5 md:pt-4 md:pb-2'
      "
    >
      <div class="flex min-h-10 flex-wrap items-center gap-3" :class="large && 'max-w-column'">
        <USlideover
          v-model:open="menu"
          side="left"
          title="Menu"
          description="Pages and your account"
          :content="{ onCloseAutoFocus: focusChoice }"
          :ui="{ content: 'max-w-menu' }"
        >
          <UButton
            color="neutral"
            variant="ghost"
            icon="i-lucide-menu"
            aria-label="Menu"
            class="-ml-1.5 md:hidden"
          />
          <template #content>
            <SideMenu @click="closeAfterChoice" />
          </template>
        </USlideover>
        <h1
          v-if="!bare"
          class="min-w-0 flex-1 font-bold text-highlighted"
          :class="large ? 'text-3xl wrap-anywhere' : 'truncate text-lg md:text-2xl'"
        >
          {{ title }}
        </h1>
        <slot name="action" />
        <ErrorNote v-if="failure" :text="failure" />
      </div>
      <slot name="below" />
    </header>
    <slot />
  </main>
</template>
