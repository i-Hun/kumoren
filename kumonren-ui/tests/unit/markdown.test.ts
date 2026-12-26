import { marked } from 'marked'
import { describe, expect, it, vi } from 'vitest'
import { readReply } from '../../app/utils/markdown'

const size = 100_000
const fill = (unit: string) => unit.repeat(Math.ceil(size / unit.length)).slice(0, size)

describe('the lexer of replies', () => {
  it.each([
    ['brackets', fill('[')],
    ['stars', fill('*')],
    ['underscores', fill('_')],
    ['backticks', fill('`')],
    ['pipes', fill('|')],
    ['emphasis', '*a '.repeat(size / 6) + 'a* '.repeat(size / 6)],
    ['emphasis in blocks', fill(`${'*a '.repeat(500)}${'a* '.repeat(500)}\n\n`)],
    ['spaces', `a${' '.repeat(size)}b`],
    ['a wide table', `|${'a|'.repeat(20_000)}\n|${'-|'.repeat(20_000)}\n${'x\n'.repeat(10_000)}`],
    ['quotes', fill('>')],
  ])('is not held up by %s', (_, text) => {
    const start = performance.now()
    readReply(text)
    expect(performance.now() - start).toBeLessThan(5000) // a stall takes 16 s and more
  })

  it.each([
    ['a non-breaking space', '\u00a0'],
    ['a form feed', '\f'],
    ['an ideographic space', '\u3000'],
  ])('rejects costly emphasis across lines containing %s before lexing', (_, space) => {
    const separator = `\n${space}\n`
    const open = '*a '.repeat(5) + separator
    const close = 'a* '.repeat(5) + separator
    const count = Math.floor(size / (open.length + close.length))
    // Do not stall the test runner if the guard fails.
    const empty = marked.lexer('')
    using lexer = vi.spyOn(marked, 'lexer').mockReturnValue(empty)
    expect(readReply(open.repeat(count) + close.repeat(count))).toBeNull()
    expect(lexer).not.toHaveBeenCalled()
  })

  it.each(['\u3000\n', '\f\n', '\u00a0\n'])('rejects a long run of %j before lexing', (unit) => {
    using lexer = vi.spyOn(marked, 'lexer')
    expect(readReply(`a${fill(unit)}`.slice(0, size))).toBeNull()
    expect(lexer).not.toHaveBeenCalled()
  })

  it.each(['\r', '\r\n'])('recognizes blank lines with %j line endings', (newline) => {
    const block = `${'*a* '.repeat(10)}${newline} \t${newline}`
    expect(readReply(block.repeat(110))).not.toBeNull()
  })

  it('still reads a long reply with many names and marks', () => {
    const code = `\`\`\`\n${'some_long_name = other_name\n'.repeat(1500)}\`\`\``
    expect(readReply(`${code}\n\n${'A **bold** word.\n\n'.repeat(500)}`)).not.toBeNull()
  })
})
