import { decodeHTMLStrict } from 'entities'
import { marked, type Token, type Tokens } from 'marked'

// The lexer runs on the main thread and cannot be interrupted, and it takes the
// square of the length for some inputs. Such a reply is not read at all.
const longest = 100_000
/** Characters of one run of white space, line ends included: marked rescans such a run. */
const widestGap = /\s{1000}/
/** The sum over the blocks of the square of their runs of emphasis marks. */
const mostEmphasis = 4_000_000
/** Lines times the pipes of the fullest line: a bound of the cells of a table. */
const mostCells = 50_000
/** Deeper tokens would not fit on a screen, and drawing them could end the stack. */
const deepest = 32

// An underscore inside a word marks nothing, as in `some_name`.
const emphasis = /\*+|~+|(?<![\p{L}\p{N}_])_+|_+(?![\p{L}\p{N}_])/gu

function tooCostly(text: string): boolean {
  if (text.length > longest) return true
  const normalized = text.replace(/\r\n?/g, '\n')
  if (widestGap.test(normalized)) return true
  let marks = 0
  // Only spaces and tabs make a line blank for marked.
  for (const block of normalized.split(/\n[ \t]*\n/)) {
    marks += (block.match(emphasis)?.length ?? 0) ** 2
    if (marks > mostEmphasis) return true
  }
  const lines = normalized.split('\n')
  const pipes = lines.reduce((most, line) => Math.max(most, line.split('|').length - 1), 0)
  return pipes * lines.length > mostCells
}

function inside(token: Token): Token[] {
  if (token.type === 'list') return (token as Tokens.List).items
  if (token.type === 'table') {
    const table = token as Tokens.Table
    return [table.header, ...table.rows].flat().flatMap((cell) => cell.tokens)
  }
  return (token as Tokens.Generic).tokens ?? []
}

const tooDeep = (tokens: Token[], depth = 0): boolean =>
  depth > deepest || tokens.some((token) => tooDeep(inside(token), depth + 1))

/** The parts of a reply in Markdown, or nothing when it is to be shown as it is. */
export function readReply(text: string): Token[] | null {
  if (tooCostly(text)) return null
  try {
    const tokens = marked.lexer(text, { gfm: true, breaks: true })
    return tooDeep(tokens) ? null : tokens
  } catch {
    // The lexer ends the stack on thousands of nested quotes or lists.
    return null
  }
}

/** Text of a reply with its character references read. It stays a text. */
export const characters = (text: string): string => decodeHTMLStrict(text)

/** The address of a link a reply may have: an absolute one of the web or of mail. */
export function linkAddress(href: string): string | null {
  try {
    const url = new URL(characters(href))
    return ['http:', 'https:', 'mailto:'].includes(url.protocol) ? url.href : null
  } catch {
    return null
  }
}
