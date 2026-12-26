<script setup lang="ts">
import type { Turn } from '~/types/chat'
import { modelUnavailable } from '~/utils/outcome'
import { clock } from '~/utils/turnState'

const { turn, team = null } = defineProps<{
  turn: Turn
  model?: string | null
  /** The reply while it is being written. */
  liveText: string
  /** It had already failed when the conversation was first read. */
  past?: boolean
  /** The team of the conversation, null in the person's own. */
  team?: string | null
}>()

/** The skills that the agent offers in this turn, the last one of each name. */
const suggestions = computed(() => [
  ...new Map(
    turn.steps.flatMap((step) =>
      step.kind === 'tool_call' && step.suggestion
        ? [[step.suggestion.name, step.suggestion] as const]
        : [],
    ),
  ).values(),
])
</script>

<template>
  <TurnSteps :turn="turn" :model="model" />
  <MarkdownText v-if="liveText" :text="liveText" />
  <template v-if="turn.state === 'waiting'">
    <ApprovalCard v-if="turn.approval" :approval="turn.approval" :turn-id="turn.turn_id" />
    <QuestionCard
      v-else-if="turn.question"
      :key="turn.question.id"
      :question="turn.question"
      :turn-id="turn.turn_id"
    />
    <p v-else-if="turn.looks_again_at" class="text-muted">
      Nothing to do for you: the plan looks again at
      <time :datetime="turn.looks_again_at">{{ clock(turn.looks_again_at) }}</time>.
    </p>
    <p v-else class="text-muted">The question no longer takes an answer.</p>
  </template>
  <template v-else-if="turn.state === 'done'">
    <AnswerText :answer="turn.answer" />
    <SpokenAnswer :answer="turn.answer" />
    <details v-if="turn.private_draft">
      <summary class="cursor-pointer text-sm text-muted">Private draft</summary>
      <p class="mt-2 wrap-anywhere whitespace-pre-wrap">{{ turn.private_draft }}</p>
    </details>
  </template>
  <p v-else-if="turn.state === 'stopping'" class="text-muted">Stopping…</p>
  <p v-else-if="turn.state === 'stopped'" class="text-muted">Stopped.</p>
  <ErrorNote
    v-else-if="turn.state === 'failed'"
    :quiet="past"
    title="The agent could not finish"
    :text="turn.code === 'model_unavailable' ? modelUnavailable : `Failed: ${turn.code}`"
  />
  <SkillSuggestion
    v-for="suggestion in suggestions"
    :key="suggestion.skill_md"
    :suggestion="suggestion"
    :team="team"
  />
</template>
