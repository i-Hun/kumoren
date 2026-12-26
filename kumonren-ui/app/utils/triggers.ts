import type { paths } from '~/types/api'
import { dateTime } from './dateTime'

type Read<P extends '/api/v1/triggers' | '/api/v1/triggers/{id}/runs'> =
  paths[P]['get']['responses'][200]['content']['application/json']
export type Trigger = Read<'/api/v1/triggers'>['triggers'][number]
export type TriggerRun = Read<'/api/v1/triggers/{id}/runs'>['runs'][number]

/** When it starts, in words. An event has no time of its own. */
export function startsText(trigger: Trigger): string {
  if (trigger.event) return 'Starts on each event of a program.'
  const { cron, zone, next_at: next, paused } = trigger
  const when = cron ? `Repeats at "${cron}" in ${zone}.` : 'Once.'
  if (next === null) return `${when} Nothing is left to start.`
  if (paused) return when
  return cron ? `${when} Next on ${dateTime(next)}.` : `Once, on ${dateTime(next)}.`
}

const messageCancelled = 'The message was cancelled.'

const notes: Record<string, string> = {
  stopped: 'It was paused before this was sent.',
  no_answer: 'The hub got no answer for too long.',
  person_disabled: 'Your account was shut.',
  not_allowed_while_away: 'Kumonren may not work while you are away.',
  person_not_allowed: 'Your sign-in no longer allows this.',
  not_in_team: 'You are not in the team any more.',
  no_sandbox: 'This hub has no sandboxes.',
  conversation_gone: 'The conversation is not there any more.',
  message_cancelled: messageCancelled,
  not_accepted: 'The agent did not take the message.',
}

/** Why a run was not sent. */
export function noteText(note: string): string {
  return notes[note] ?? note
}

/** Where its results go besides the conversation; nothing when they stay there. */
export function reportText(trigger: Trigger): string {
  if (trigger.report === 'chat') return 'Results also go to your chat.'
  if (trigger.report === 'chat_if_news') {
    return 'Results go to your chat when there is something to report.'
  }
  return ''
}

const deliveryNotes: Record<string, string> = {
  not_sent: 'The chat did not take it.',
  waits_for_you: 'Write to the bot, so that it may answer.',
  no_chat: 'This hub has no chat bot.',
  chat_not_linked: 'Your chat account is not linked.',
  joined_a_working_turn: 'It joined work that was running in the conversation.',
  message_cancelled: messageCancelled,
}

/** What became of the result on its way to the chat. */
export function deliveryText(run: TriggerRun): string {
  const why = run.delivery_note ? ` ${deliveryNotes[run.delivery_note] ?? run.delivery_note}` : ''
  switch (run.delivery) {
    case 'waiting':
      return `Not in your chat yet.${why}`
    case 'delivered':
      return 'In your chat.'
    case 'quiet':
      return 'Nothing to report.'
    case 'failed':
      return `Not sent to your chat.${why}`
    default:
      return ''
  }
}
