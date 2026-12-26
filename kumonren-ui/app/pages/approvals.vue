<script setup lang="ts">
const session = useSessionStore()
const { waiting, load } = useApprovals()
const problem = ref('')

async function read() {
  const answer = await load()
  problem.value = answer.ok ? '' : problemText(answer)
}

useWhenSignedIn(read)
</script>

<template>
  <ScrollPage title="Approvals">
    <PageSection title="Waiting for you">
      <p class="max-w-prose text-sm text-muted">
        Calls of agents that work for others, where a rule names you. Your own are in their
        conversations.
      </p>
      <ErrorNote v-if="problem" :text="problem" />
      <p v-if="waiting && !waiting.length">Nothing waits for you.</p>
      <WaitingApproval v-for="one in waiting" :key="one.id" :approval="one" @answered="read" />
    </PageSection>
    <ApprovalRules v-if="session.administrator" />
  </ScrollPage>
</template>
