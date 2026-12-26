<script setup lang="ts">
import type { Approval, Decision } from '~/types/chat'

const { approval, turnId } = defineProps<{ approval: Approval; turnId: string }>()

const chat = useChatStore()
const title = computed(() =>
  approval.tool === 'call_tools' ? 'Allow these calls?' : `Allow ${approval.tool}?`,
)
function answer(decision: Decision) {
  void chat.answer({ turnId, id: approval.id, digest: approval.action_digest, decision })
}
</script>

<template>
  <AskingPanel :title="title" icon="i-lucide-hand">
    <CallArguments :text="approval.arguments" />
    <ErrorNote
      v-if="approval.earlier_outcome_unknown"
      quiet
      text="The outcome of an earlier call of this tool is unknown: it may have been sent."
    />
    <p v-if="approval.waits_for.length" class="text-sm text-muted">
      Only {{ approval.waits_for.join(', ') }} can allow this call, on their page Approvals. They
      have until
      <time :datetime="approval.expires_at" class="whitespace-nowrap">{{
        dateTime(approval.expires_at)
      }}</time>.
    </p>
    <div v-else class="flex flex-wrap items-center gap-x-4 gap-y-3">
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
          :loading="chat.busy === 'deny'"
          :disabled="chat.busy !== null"
          @click="answer('deny')"
        >
          Deny
        </UButton>
        <UButton
          class="justify-center max-sm:flex-1"
          :loading="chat.busy === 'approve'"
          :disabled="chat.busy !== null"
          @click="answer('approve')"
        >
          Approve
        </UButton>
      </div>
    </div>
  </AskingPanel>
</template>
