import type { LeftOut } from '~/utils/skillImport'

/** What the hub said to a request. Status 0: no answer came, so nobody knows. */
export type Outcome<T> = { ok: true; data: T } | Failure

export interface Failure {
  ok: false
  status: number
  code: string
  /** Which field of the request the hub refused, if it named one. */
  field?: string
  /** What is wrong, in the words of the hub. */
  problem?: string
  /** What the check of a skill found, if that is the reason. */
  findings?: Finding[]
  /** The file of a package that made the hub refuse all of it. */
  path?: string
  /** What of a package cannot be imported, if that is all of it. */
  left_out?: LeftOut[]
}

export interface Finding {
  file: string
  code: string
  detail: string
}

interface Answered<T> {
  data?: T
  error?: unknown
  response: Response
}

export async function outcome<T>(request: Promise<Answered<T>>): Promise<Outcome<T>> {
  try {
    const { data, error, response } = await request
    if (response.ok) return { ok: true, data: data as T }
    return { ok: false, status: response.status, code: 'no_reason_given', ...reasonOf(error) }
  } catch {
    return { ok: false, status: 0, code: 'no_answer' }
  }
}

function reasonOf(body: unknown): Partial<Failure> {
  if (typeof body !== 'object' || body === null || !('error' in body)) return {}
  const { error, field, problem, findings, path, left_out } = body as Partial<Failure> & {
    error: unknown
  }
  return {
    code: String(error),
    ...(field && { field }),
    ...(problem && { problem }),
    ...(findings && { findings }),
    ...(path && { path }),
    ...(left_out && { left_out }),
  }
}

/** The outcome is unknown or the hub asks to come back: the same request may be sent again. */
export function mayRepeat(status: number): boolean {
  return status === 0 || status >= 500
}

export const modelUnavailable =
  'This model is no longer available. Choose another model to continue.'

const texts: Record<string, string> = {
  no_answer: 'No answer from the hub. It is not known if it got this. Try again.',
  try_again: 'The hub cannot do this right now. Try again.',
  internal: 'The hub failed. Try again, and tell your administrator if it happens again.',
  unauthorized: 'You are not signed in.',
  invalid_form_key: 'Your session has changed. Try again.',
  empty_text: 'Write a message first.',
  text_too_long: 'The message is too long.',
  invalid_title: 'Use one line of 1 to 200 characters.',
  null_character: 'The message has a character that cannot be stored.',
  idempotency_key_reused: 'The hub refused the repeat of this message. Send it again.',
  no_sandbox: 'This hub has no sandboxes. Files and the agents of teams need them.',
  file_too_large: 'A file may have up to 10 MB.',
  empty_file: 'The file is empty.',
  invalid_name: 'The name is empty, too long or not one line.',
  no_room_for_files: 'Your files take 1 GB, and there is no room for more.',
  too_many_files: 'A message may have up to 10 files.',
  unknown_file: 'A file of this message is not there any more. Attach it again.',
  unknown_session: 'There is no such conversation.',
  unknown_message: 'There is no such message.',
  message_taken: 'The agent already took this message.',
  queue_changed: 'The queue changed. Check the order before moving the message again.',
  no_chat: 'This hub has no chat bot.',
  chat_not_linked: 'Link your chat account first, on the chat page of the menu.',
  model_not_selected: 'Choose a model before sending the first message.',
  model_unavailable: modelUnavailable,
  other_model: 'This conversation already uses another model. Check it before sending again.',
  other_agent: 'This conversation cannot switch to another agent.',
  turn_running: 'A turn has started. Change settings after it finishes.',
  not_an_approver: 'You are not among the people who may answer this question.',
  approval_expired: 'The time to answer is over.',
  approval_closed: 'This question already has an answer.',
  question_expired: 'The time to answer is over. The agent went on with its default.',
  question_closed: 'This question already has an answer.',
  forbidden: 'You may not do this in that scope.',
  unknown_skill: 'There is no such skill, or it is not for you.',
  unknown_proposal: 'There is no such proposal, or it is not for you.',
  never_checked: 'The version in use never passed the check, so nobody may use it.',
  draft_exists: 'There is already a draft.',
  version_not_next: 'This is not the number of the next version.',
  review_busy: 'Another version is in review.',
  wrong_state: 'The version is not in the state for this step.',
  text_changed: 'The draft changed meanwhile. Copy your text, then reload the page.',
  label_moved: 'Somebody changed the version in use. Reload and look again.',
  access_changed: 'Somebody changed the access. Reload and look again.',
  id_reused: 'An earlier try with other words arrived. Send again to propose these too.',
  already_decided: 'Somebody decided about it before.',
  check_failed: 'The text did not pass the check.',
  last_administrator: 'You are the only administrator. Appoint another one first.',
  local_user: 'The local user cannot be shut out.',
  unknown_person: 'There is no such person any more. Reload the page.',
  unknown_team: 'There is no such team, or it is not for you.',
  team_exists: 'There is a team with this name already.',
  role_changed: 'Somebody changed this role meanwhile. Look again, then repeat your change.',
  person_not_active: 'This person may not get a role now.',
  unknown_server: 'There is no such service, or it is not for you.',
  no_public_address: 'The hub does not know its own address. Tell whoever runs Kumonren.',
  unknown_task: 'There is no such task on this board.',
  not_allowed: 'The task does not allow this as it is now.',
  stale_claim: 'Somebody else moved the task on meanwhile.',
  cycle: 'A task cannot wait for itself, also not through other tasks.',
  task_conversation_used:
    'You wrote into the conversation of this attempt before. Start again for a new one.',
  turn_refused: 'The turn of the agent was refused.',
  not_assignee: 'The task is not yours.',
  unknown_key: 'There is no such key any more.',
  unknown_agent: 'There is no such agent, or it is not for you.',
  too_many_keys: 'There are 50 keys that work already. Revoke one first.',
  invalid_days: 'A key works from 1 to 366 days.',
  invalid_limit: 'This limit is too small or too big.',
  notifications_off: 'The operator has not switched notifications on.',
  invalid_url: 'This is not a complete http or https address.',
  host_not_listed: 'The operator has not allowed this host.',
  approval_stale: 'The question has changed. Read it again before you answer.',
  limit_reached: 'The spending limit is used up. Tell your administrator.',
  no_dictation: 'This hub has no dictation.',
  no_speech: 'This hub reads nothing aloud.',
  invalid_text: 'There is nothing to read aloud.',
  speech_failed: 'The speech server gave no sound.',
  invalid_recording: 'The recording could not be read.',
  unknown_trigger: 'This is not there any more. Reload the page.',
  too_many_triggers: 'You have 100 that can still start. Remove one first.',
  events_off: 'The operator has not switched events on.',
  never_starts: 'This would never start: the time has passed, or the expression matches no day.',
  unknown_zone: 'There is no such time zone. Write it like Europe/Berlin.',
  invalid_expression: 'This is not a cron expression.',
  invalid_time: 'Choose a date and a time.',
  invalid_header: 'A header name has letters, digits, hyphens and underscores.',
  invalid_prompt: 'Write what the agent should do, in at most 16000 characters.',
  invalid_script: 'A script has at most 4000 characters.',
  invalid_filter:
    'The filter needs a field, such as object.action, and from 1 to 20 values of up to 100 characters.',
  unknown_memory: 'There is no such record any more, or it is not for you.',
  memory_search_off: 'Search is switched off on this hub.',
  memory_index_not_ready: 'The search index is being built. Try again later.',
  wiki_off: 'This wiki is switched off.',
  unknown_page: 'There is no such page, or it is not for you.',
  page_exists: 'There is a page about this already.',
  page_deleted: 'This page was deleted.',
  changed: 'Somebody changed it meanwhile. Look again, then save.',
  invalid_statements: 'A page has at most 100 statements, each with text.',
  transcription_failed: 'The recording could not be written down. Try again.',
}

export function problemText(failure: Omit<Failure, 'ok'>): string {
  if (failure.code === 'invalid' && failure.field) {
    return `The field "${failure.field}" is not valid.`
  }
  const field = /^invalid_(\w+)$/.exec(failure.code)?.[1]
  if (field && !texts[failure.code]) return `The field "${field}" is not valid.`
  return texts[failure.code] ?? `The hub refused: ${failure.code} (${failure.status}).`
}
