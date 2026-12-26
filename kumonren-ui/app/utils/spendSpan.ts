/** The time that the report of spend covers, up to now. */
export type Span = 'all' | 'today' | 'week' | 'days30' | 'month'

/** The first day in UTC of the span, as `2026-12-01`, or nothing for all time. */
export function firstDay(span: Span, now: Date): string | undefined {
  if (span === 'all') return undefined
  const back = { today: 0, week: 6, days30: 29, month: now.getUTCDate() - 1 }[span]
  const first = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() - back)
  return new Date(first).toISOString().slice(0, 10)
}
