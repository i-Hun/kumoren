<script setup lang="ts">
/** The title and the statements of a page, as a person writes them. */
export interface WikiDraft {
  title: string
  statements: { text: string; source: string }[]
}

defineProps<{ busy: boolean; submit: string }>()
const emit = defineEmits<{ save: []; cancel: [] }>()
const draft = defineModel<WikiDraft>({ required: true })

const add = () => draft.value.statements.push({ text: '', source: '' })
const remove = (index: number) => draft.value.statements.splice(index, 1)
const ready = computed(
  () => draft.value.title.trim() && draft.value.statements.every((one) => one.text.trim()),
)
</script>

<template>
  <form class="space-y-4" @submit.prevent="emit('save')">
    <slot />
    <UFormField label="Title">
      <UInput v-model="draft.title" :maxlength="200" class="w-full" />
    </UFormField>
    <ol class="space-y-3">
      <li v-for="(one, index) in draft.statements" :key="index" class="flex items-start gap-2">
        <div class="grid grow gap-1.5">
          <UTextarea
            v-model="one.text"
            :aria-label="`Statement ${index + 1}`"
            :maxlength="2000"
            :rows="2"
            autoresize
          />
          <UInput
            v-model="one.source"
            :aria-label="`Source of statement ${index + 1}`"
            placeholder="Source. Empty: you"
            :maxlength="500"
            size="sm"
          />
        </div>
        <UButton
          color="neutral"
          variant="ghost"
          icon="i-lucide-x"
          :aria-label="`Remove statement ${index + 1}`"
          @click="remove(index)"
        />
      </li>
    </ol>
    <UButton color="neutral" variant="outline" icon="i-lucide-plus" @click="add">
      Add a statement
    </UButton>
    <div class="flex gap-2.5">
      <UButton type="submit" :loading="busy" :disabled="!ready">{{ submit }}</UButton>
      <UButton color="neutral" variant="ghost" @click="emit('cancel')">Cancel</UButton>
    </div>
  </form>
</template>
