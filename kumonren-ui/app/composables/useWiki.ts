import type { paths } from '~/types/api'
import { useSessionStore } from '~/stores/session'

export type WikiSettings =
  paths['/api/v1/wiki/settings']['get']['responses'][200]['content']['application/json']

/** Which wikis are on. The menu and the pages of the wiki share one reading. */
export function useWiki() {
  const api = useHub()
  const session = useSessionStore()
  // Share switches with the menu, never private page titles.
  const read = useState<{ of?: string; settings: Omit<WikiSettings, 'collection'> } | null>(
    'wiki',
    () => null,
  )
  async function load() {
    const of = session.person?.id
    const answer = await outcome(api.GET('/api/v1/wiki/settings'))
    if (answer.ok && answer.data.installation && of === session.person?.id) {
      const { installation, personal, teams } = answer.data
      read.value = { of, settings: { installation, personal, teams } }
    }
    return answer
  }
  // What was read for one person is not shown to the next one.
  const settings = computed(() =>
    read.value?.of === session.person?.id ? read.value?.settings : undefined,
  )
  // With the installation switch off only an administrator has the section, to turn it on.
  const shows = computed(
    () => !!(settings.value?.installation.enabled || settings.value?.installation.may_change),
  )
  return { settings, shows, load }
}
