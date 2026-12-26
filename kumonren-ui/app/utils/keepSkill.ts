/** Keeping a suggested skill: the usual requests about skills, in their order. */

export interface Offered {
  scope: string
  name: string
  /** SKILL.md */
  text: string
  /** Put it to use at once. Without it the review of the scope decides. */
  publish: boolean
}

/** `open`: the person may press. `kept`: there is nothing left to do. */
export type Standing = { ok: true; state: 'open' | 'kept' } | { ok: false; problem: string }

const taken = 'There is already a skill with this name.'

type Hub = ReturnType<typeof useHub>

interface Found {
  ok: true
  moves: number
  inUse: number | null
  /** Version 1; absent when the hub has nothing of the skill. */
  version?: { state: string; sha256: string }
}

type Read = Found | { ok: false; problem: string }

async function read(api: Hub, { scope, name, text }: Offered): Promise<Read> {
  const params = { path: { name }, query: { scope } }
  const history = await outcome(api.GET('/api/v1/skills/{name}/history', { params }))
  if (!history.ok && history.status !== 404) return { ok: false, problem: problemText(history) }
  const known = history.ok ? history.data : null
  if (!known?.versions.length) return { ok: true, moves: 0, inUse: null }
  const [version, ...more] = known.versions
  if (more.length > 0 || version!.version !== 1) return { ok: false, problem: taken }
  const shown = await outcome(
    api.GET('/api/v1/skills/{name}/versions/{version}', {
      params: { path: { name, version: 1 }, query: { scope } },
    }),
  )
  if (!shown.ok) return { ok: false, problem: problemText(shown) }
  const [file, ...others] = shown.data.files
  if (others.length > 0 || file?.path !== 'SKILL.md' || file.text !== text) {
    return { ok: false, problem: taken }
  }
  return {
    ok: true,
    moves: known.moves,
    inUse: known.in_use,
    version: { state: version!.state, sha256: shown.data.sha256 },
  }
}

function done(offered: Offered, found: Found) {
  if (offered.publish) return found.inUse === 1
  return found.version?.state === 'in_review' || found.version?.state === 'published'
}

/** Writes nothing. */
export async function skillStanding(api: Hub, offered: Offered): Promise<Standing> {
  const found = await read(api, offered)
  if (!found.ok) return found
  return { ok: true, state: done(offered, found) ? 'kept' : 'open' }
}

/** Safe to repeat: it goes on from what the hub has of version 1. */
export async function keepSkill(api: Hub, offered: Offered): Promise<Standing> {
  const { scope, name, text, publish } = offered
  const params = { path: { name, version: 1 }, query: { scope } }
  let found = await read(api, offered)
  if (!found.ok) return found
  if (!found.version) {
    const saved = await outcome(
      api.PUT('/api/v1/skills/{name}/versions/{version}', {
        params,
        body: { files: [{ path: 'SKILL.md', text }] },
      }),
    )
    if (!saved.ok) return { ok: false, problem: problemText(saved) }
    // Read again: the digest is of what the hub keeps.
    found = await read(api, offered)
    if (!found.ok) return found
  }
  if (done(offered, found)) return { ok: true, state: 'kept' }
  const { version } = found
  if (!version) return { ok: false, problem: problemText({ status: 409, code: 'wrong_state' }) }
  if (version.state === 'rejected') {
    return { ok: false, problem: 'This text was rejected in review.' }
  }
  const take = (step: 'submit' | 'publish') =>
    outcome(
      api.POST('/api/v1/skills/{name}/versions/{version}/steps', {
        params,
        body: { step, sha256: version.sha256 },
      }),
    )
  if (version.state === 'draft') {
    const sent = await take('submit')
    if (!sent.ok) return { ok: false, problem: problemText(sent) }
  }
  if (!publish) return { ok: true, state: 'kept' }
  if (version.state !== 'published') {
    const published = await take('publish')
    if (!published.ok) return { ok: false, problem: problemText(published) }
  }
  const used = await outcome(
    api.PUT('/api/v1/skills/{name}/in-use', {
      params: { path: { name }, query: { scope } },
      body: { version: 1, moves: found.moves },
    }),
  )
  if (!used.ok) return { ok: false, problem: problemText(used) }
  return { ok: true, state: 'kept' }
}
