export const evidenceMarker = '[evidence-required]'

export function hasEvidenceRequirement(body: string): boolean {
  return (
    body === evidenceMarker ||
    body.startsWith(`${evidenceMarker}\n`) ||
    body.startsWith(`${evidenceMarker}\r\n`)
  )
}

/** Match the hub's ASCII DNS authority, then check what the browser would open. */
function attachment(value: string): boolean {
  const address =
    /^https:\/\/([a-zA-Z0-9.-]{1,253})(?::(\d+))?(?:[/?#][\w.~!$&'()*+,;=:@/?#%-]*)?$/.exec(value)
  const host = address?.[1]
  if (!host || !host.includes('.') || /\.(?:\d+|0x[\da-f]*)$/i.test(host)) return false
  if (address?.[2] && Number(address[2]) === 0) return false
  const label = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i
  return (
    host.split('.').every((part) => label.test(part)) &&
    URL.parse(value)?.hostname === host.toLowerCase()
  )
}

export function evidenceIn(result: string) {
  const entries: { label: string; value: string }[] = []
  for (const line of result.split('\n')) {
    const match = /^(Test result|Screenshot|Pull request): (.+)$/.exec(line.trim())
    if (!match) continue
    const label = match[1]!
    const value = match[2]!.trim()
    if (value && (label === 'Test result' || attachment(value))) entries.push({ label, value })
  }
  return entries
}
