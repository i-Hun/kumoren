import type { Address, ChatFile, Conversation, ConversationPage, Decision } from '~/types/chat'
import { outcome, type Outcome } from './outcome'
import type { useHub } from '~/composables/useHub'

type Hub = ReturnType<typeof useHub>

/** The page of a conversation, and its key wherever one is needed. */
export function pathOf({ team, name }: Address): string {
  const encoded = encodeURIComponent(name)
  return team === null ? `/c/${encoded}` : `/t/${encodeURIComponent(team)}/${encoded}`
}

/**
 * One page of the list; `null` is the first. An unattended reading is one that
 * the person did not cause, and it does not keep their session.
 */
export function listConversations(
  hub: Hub,
  cursor: string | null,
  unattended: boolean,
): Promise<Outcome<ConversationPage>> {
  const query = cursor === null ? {} : { cursor }
  const header = unattended ? { 'x-unattended': '1' as const } : {}
  return outcome(hub.GET('/api/v1/sessions', { params: { query, header } }))
}

// The same requests for both kinds of agents.

export function readConversation(
  hub: Hub,
  { team, name }: Address,
): Promise<Outcome<Conversation>> {
  return team === null
    ? outcome(hub.GET('/api/v1/sessions/{name}', { params: { path: { name } } }))
    : outcome(hub.GET('/api/v1/teams/{team}/sessions/{name}', { params: { path: { team, name } } }))
}

export function sendMessage(
  hub: Hub,
  { team, name }: Address,
  text: string,
  files: string[],
  model: string | undefined,
  key: string,
  agent?: string,
): Promise<Outcome<unknown>> {
  const header = { 'idempotency-key': key }
  const body = {
    text,
    ...(model && { model }),
    ...(files.length > 0 && { files }),
    ...(agent && { agent }),
  }
  return team === null
    ? outcome(
        hub.POST('/api/v1/sessions/{name}/messages', { params: { path: { name }, header }, body }),
      )
    : outcome(
        hub.POST('/api/v1/teams/{team}/sessions/{name}/messages', {
          params: { path: { team, name }, header },
          body,
        }),
      )
}

export function cancelMessage(
  hub: Hub,
  { team, name }: Address,
  sequence: number,
): Promise<Outcome<unknown>> {
  return team === null
    ? outcome(
        hub.DELETE('/api/v1/sessions/{name}/messages/{sequence}', {
          params: { path: { name, sequence } },
        }),
      )
    : outcome(
        hub.DELETE('/api/v1/teams/{team}/sessions/{name}/messages/{sequence}', {
          params: { path: { team, name, sequence } },
        }),
      )
}

export function reorderMessages(
  hub: Hub,
  { team, name }: Address,
  sequences: number[],
): Promise<Outcome<unknown>> {
  const body = { sequences }
  return team === null
    ? outcome(hub.PUT('/api/v1/sessions/{name}/queue', { params: { path: { name } }, body }))
    : outcome(
        hub.PUT('/api/v1/teams/{team}/sessions/{name}/queue', {
          params: { path: { team, name } },
          body,
        }),
      )
}

export function changeSettings(
  hub: Hub,
  { team, name }: Address,
  body: { model: string } | { agent: string | null },
): Promise<Outcome<unknown>> {
  return team === null
    ? outcome(hub.PUT('/api/v1/sessions/{name}/settings', { params: { path: { name } }, body }))
    : outcome(
        hub.PUT('/api/v1/teams/{team}/sessions/{name}/settings', {
          params: { path: { team, name } },
          body,
        }),
      )
}

export function listFiles(
  hub: Hub,
  { team, name }: Address,
): Promise<Outcome<{ files: ChatFile[] }>> {
  return team === null
    ? outcome(hub.GET('/api/v1/sessions/{name}/files', { params: { path: { name } } }))
    : outcome(
        hub.GET('/api/v1/teams/{team}/sessions/{name}/files', { params: { path: { team, name } } }),
      )
}

export function uploadFile(
  hub: Hub,
  { team, name }: Address,
  file: File,
): Promise<Outcome<ChatFile>> {
  const query = { name: file.name }
  const sent = {
    // The document has no better type for bytes than text.
    body: file as unknown as string,
    bodySerializer: () => file,
    headers: { 'content-type': 'application/octet-stream' },
  }
  return team === null
    ? outcome(
        hub.POST('/api/v1/sessions/{name}/files', { params: { path: { name }, query }, ...sent }),
      )
    : outcome(
        hub.POST('/api/v1/teams/{team}/sessions/{name}/files', {
          params: { path: { team, name }, query },
          ...sent,
        }),
      )
}

/** Where a browser downloads a file. */
export function filePath({ team, name }: Address, id: string): string {
  const conversation = `sessions/${encodeURIComponent(name)}/files/${id}`
  return team === null
    ? `/api/v1/${conversation}`
    : `/api/v1/teams/${encodeURIComponent(team)}/${conversation}`
}

export function stopTurn(
  hub: Hub,
  { team, name }: Address,
  turnId: string,
): Promise<Outcome<unknown>> {
  return team === null
    ? outcome(
        hub.POST('/api/v1/sessions/{name}/turns/{turn_id}/stop', {
          params: { path: { name, turn_id: turnId } },
        }),
      )
    : outcome(
        hub.POST('/api/v1/teams/{team}/sessions/{name}/turns/{turn_id}/stop', {
          params: { path: { team, name, turn_id: turnId } },
        }),
      )
}

export function renameConversation(
  hub: Hub,
  { team, name }: Address,
  title: string,
): Promise<Outcome<{ title: string }>> {
  const body = { title }
  return team === null
    ? outcome(hub.PUT('/api/v1/sessions/{name}/title', { params: { path: { name } }, body }))
    : outcome(
        hub.PUT('/api/v1/teams/{team}/sessions/{name}/title', {
          params: { path: { team, name } },
          body,
        }),
      )
}

export function removeConversation(hub: Hub, { team, name }: Address): Promise<Outcome<unknown>> {
  return team === null
    ? outcome(hub.DELETE('/api/v1/sessions/{name}', { params: { path: { name } } }))
    : outcome(
        hub.DELETE('/api/v1/teams/{team}/sessions/{name}', { params: { path: { team, name } } }),
      )
}

export interface CardAnswer {
  turnId: string
  id: string
  /** What the person saw: the hub refuses an answer to anything else. */
  digest: string
  decision: Decision
}

export function answerCard(
  hub: Hub,
  { team, name }: Address,
  { turnId, id, digest, decision }: CardAnswer,
): Promise<Outcome<unknown>> {
  const body = { decision, action_digest: digest }
  return team === null
    ? outcome(
        hub.POST('/api/v1/sessions/{name}/turns/{turn_id}/approvals/{id}', {
          params: { path: { name, turn_id: turnId, id } },
          body,
        }),
      )
    : outcome(
        hub.POST('/api/v1/teams/{team}/sessions/{name}/turns/{turn_id}/approvals/{id}', {
          params: { path: { team, name, turn_id: turnId, id } },
          body,
        }),
      )
}

export interface QuestionAnswer {
  turnId: string
  id: string
  /** The text of an option, or own words. It permits no action. */
  answer: string
}

export function answerQuestion(
  hub: Hub,
  { team, name }: Address,
  { turnId, id, answer }: QuestionAnswer,
): Promise<Outcome<unknown>> {
  const body = { answer }
  return team === null
    ? outcome(
        hub.POST('/api/v1/sessions/{name}/turns/{turn_id}/questions/{id}', {
          params: { path: { name, turn_id: turnId, id } },
          body,
        }),
      )
    : outcome(
        hub.POST('/api/v1/teams/{team}/sessions/{name}/turns/{turn_id}/questions/{id}', {
          params: { path: { team, name, turn_id: turnId, id } },
          body,
        }),
      )
}
