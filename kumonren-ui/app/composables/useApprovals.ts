import type { paths } from '~/types/api'
import { useSessionStore } from '~/stores/session'

type Waiting =
  paths['/api/v1/approvals']['get']['responses'][200]['content']['application/json']['approvals']

/**
 * The calls of others that wait for the yes of this person. The menu counts them
 * and the page Approvals shows them.
 */
export function useApprovals() {
  const api = useHub()
  const session = useSessionStore()
  const read = useState<{ of?: string; waiting: Waiting } | null>('approvals', () => null)
  async function load() {
    const of = session.person?.id
    const answer = await outcome(api.GET('/api/v1/approvals'))
    if (answer.ok && answer.data.approvals) read.value = { of, waiting: answer.data.approvals }
    return answer
  }
  // What was read for one person is not shown to the next one.
  const waiting = computed(() =>
    read.value?.of === session.person?.id ? read.value?.waiting : undefined,
  )
  return { waiting, load }
}
