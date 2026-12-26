<script setup lang="ts">
import type { components } from '~/types/api'
import type { Decision } from '~/types/chat'

const { approval } = defineProps<{ approval: components['schemas']['WaitingApproval'] }>()
const emit = defineEmits<{ answered: [] }>()

const api = useHub()
const busy = ref<Decision | null>(null)
const problem = ref('')

async function answer(decision: Decision) {
  busy.value = decision
  problem.value = ''
  const done = await outcome(
    api.POST('/api/v1/approvals/{id}', {
      params: { path: { id: approval.id } },
      body: { decision, action_digest: approval.action_digest },
    }),
  )
  if (!done.ok) problem.value = problemText(done)
  busy.value = null
  emit('answered')
}
</script>

<template>
  <AskingPanel :title="approval.title" icon="i-lucide-hand">
    <p class="text-sm wrap-anywhere">For {{ approval.asked_for }}.</p>
    <CallArguments :text="approval.arguments" />
    <ErrorNote
      v-if="approval.earlier_outcome_unknown"
      quiet
      text="The outcome of an earlier call of this tool is unknown: it may have been sent."
    />
    <ErrorNote v-if="problem" :text="problem" />
    <div class="flex flex-wrap items-center gap-x-4 gap-y-3">
      <p class="min-w-56 flex-1 text-sm text-muted">
        Your approval allows exactly this call, once. Answer before
        <time :datetime="approval.expires_at" class="whitespace-nowrap">{{
          dateTime(approval.expires_at)
        }}</time>.
      </p>
      <div class="flex gap-2 max-sm:w-full">
        <UButton
          color="neutral"
          variant="outline"
          class="justify-center max-sm:flex-1"
          :loading="busy === 'deny'"
          :disabled="busy !== null"
          @click="answer('deny')"
        >
          Deny
        </UButton>
        <UButton
          class="justify-center max-sm:flex-1"
          :loading="busy === 'approve'"
          :disabled="busy !== null"
          @click="answer('approve')"
        >
          Approve
        </UButton>
      </div>
    </div>
  </AskingPanel>
</template>
