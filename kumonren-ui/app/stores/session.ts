import { defineStore } from 'pinia'
import type { Person, SignInWay } from '~/types/chat'
import { outcome, problemText, type Outcome } from '~/utils/outcome'
import { useChatStore } from '~/stores/chat'
import { useConversationsStore } from '~/stores/conversations'

/** `unknown` until the hub has answered who this is. */
type Status = 'unknown' | 'out' | 'in' | 'unreachable'

/** Who is signed in. The secret of the session is in a cookie that no script can read. */
export const useSessionStore = defineStore('session', () => {
  const status = ref<Status>('unknown')
  const person = ref<Person | null>(null)
  /** Whether this person decides who enters. */
  const administrator = ref(false)
  /** Whether the hub writes down recordings. */
  const dictation = ref(false)
  /** Whether the hub reads a text aloud. */
  const speech = ref(false)
  const formKey = ref<string | null>(null)
  const way = ref<SignInWay | null>(null)
  const problem = ref<string | null>(null)
  /**
   * Whose pages are open. They stay while this person signs in again, with what
   * was typed on them, and close for anybody else.
   */
  const pagesOf = ref<string | null>(null)

  const api = () =>
    useApiClient({
      baseUrl: window.location.origin,
      fetch: (request) => globalThis.fetch(request),
    })

  async function load() {
    const me = await outcome(api().GET('/api/v1/me'))
    if (me.ok) return enter(me.data)
    if (me.status === 401) return expired()
    status.value = 'unreachable'
    problem.value = problemText(me)
  }

  function enter(me: {
    person: Person
    form_key: string | null
    administrator: boolean
    dictation?: boolean
    speech?: boolean
  }) {
    // What somebody else has written here is not for this person.
    if (pagesOf.value !== null && pagesOf.value !== me.person.id) forget()
    pagesOf.value = me.person.id
    person.value = me.person
    administrator.value = me.administrator
    dictation.value = me.dictation === true
    speech.value = me.speech === true
    formKey.value = me.form_key
    problem.value = null
    status.value = 'in'
  }

  function forget() {
    useChatStore().forget()
    useConversationsStore().forget()
  }

  /** The session is over. The address stays, so the person comes back to it. */
  async function expired() {
    person.value = null
    administrator.value = false
    formKey.value = null
    const ways = await outcome(api().GET('/api/v1/sign-in'))
    if (ways.ok) {
      way.value = ways.data
      problem.value = null
      status.value = 'out'
    } else {
      problem.value = problemText(ways)
      status.value = 'unreachable'
    }
  }

  async function signIn(token: string) {
    const signedIn = await outcome(api().POST('/api/v1/browser-session', { body: { token } }))
    // Its answer does not say who is an administrator.
    if (signedIn.ok) return load()
    problem.value =
      signedIn.status === 401 ? 'This is not the token of this hub.' : problemText(signedIn)
  }

  async function signOut(): Promise<Outcome<unknown>> {
    const header = formKey.value === null ? {} : { 'x-form-key': formKey.value }
    const ended = await outcome(api().DELETE('/api/v1/browser-session', { params: { header } }))
    if (ended.ok || ended.status === 401) {
      forget()
      pagesOf.value = null
      await expired()
    } else if (ended.code === 'invalid_form_key') {
      await load()
    }
    return ended
  }

  return {
    status,
    person,
    administrator,
    dictation,
    speech,
    pagesOf,
    formKey,
    way,
    problem,
    load,
    expired,
    signIn,
    signOut,
  }
})
