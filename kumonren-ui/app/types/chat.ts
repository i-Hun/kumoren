import type { components, paths } from '~/types/api'

type Schemas = components['schemas']

export type Conversation =
  paths['/api/v1/sessions/{name}']['get']['responses'][200]['content']['application/json']
/** A conversation as the list has it. */
export type ListedConversation = Schemas['Conversation']
export type ConversationPage =
  paths['/api/v1/sessions']['get']['responses'][200]['content']['application/json']
export type Agents = paths['/api/v1/agents']['get']['responses'][200]['content']['application/json']
export type SignInWay =
  paths['/api/v1/sign-in']['get']['responses'][200]['content']['application/json']
export type Person = Schemas['Person']
export type Message = Schemas['Message']
export type Turn = NonNullable<Schemas['Turn']>
export type Step = Schemas['Step']
export type Cost = Schemas['Cost']
export type Approval = Schemas['Approval']
export type Question = Schemas['Question']
export type TurnEvent = Schemas['TurnEvent']
export type ChatFile = Schemas['File']
export type Decision = 'approve' | 'deny'

/** An agent that people wrote, which a conversation may use. */
export type WrittenAgent = Schemas['WrittenAgent']

/** Which conversation: with the personal agent, or with the agent of a team. */
export interface Address {
  team: string | null
  name: string
}

/** What belongs to one opened conversation, so that a late answer to another is dropped. */
export interface Visit {
  address: Address
  reading: Promise<void> | null
  readAgain: boolean
  timer: ReturnType<typeof setTimeout> | undefined
  /** The turn whose events are read, also after they ended. */
  turnId: string | null
  ended: boolean
  leave: () => void
}
