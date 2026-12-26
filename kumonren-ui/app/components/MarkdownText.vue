<script setup lang="ts">
import type { Token, Tokens } from 'marked'
import type { VNodeChild } from 'vue'
import CodeBlock from './CodeBlock.vue'
import TurnLink from './TurnLink.vue'
import { characters, linkAddress, readReply } from '~/utils/markdown'

/**
 * A reply of the agent, formatted. A model wrote it: every part of it becomes a
 * text or one of the elements named here, never HTML of its own.
 */
const { text } = defineProps<{ text: string }>()

const tokens = computed(() => readReply(text))

const prose = 'max-w-prose wrap-anywhere'
const sides = { left: 'text-left', center: 'text-center', right: 'text-right' }

const linkStyle = 'text-lead underline underline-offset-3 hover:decoration-2'

// Only complete local turn addresses in prose. The capture keeps each
// address at an odd index, with the surrounding text at even indices.
const turnAddress =
  /(?<=^|[\s("'`])(\/app\/(?:c|t\/[\w-]+)\/[\w-]+#turn-[\w-]+)(?=$|[\s)"'`]|[.,;:!?](?:\s|$))/

// In a Markdown destination even trailing punctuation belongs to the address.
const isTurnAddress = (href: string) => turnAddress.exec(href)?.[0] === href

function proseText(value: string, linked: boolean): VNodeChild {
  const text = characters(value)
  if (linked || !text.includes('/app/')) return text
  return text
    .split(turnAddress)
    .map((part, index) => (index % 2 ? h(TurnLink, { link: part, class: linkStyle }) : part))
}

function link(address: string | null, content: VNodeChild): VNodeChild {
  if (!address) return content
  const attributes = {
    href: address,
    target: '_blank',
    rel: 'noopener noreferrer',
    class: linkStyle,
  }
  return h('a', attributes, [content])
}

/** Parts of a line. Inside a link there is no other link. */
function line(parts: Token[], linked = false): VNodeChild[] {
  return parts.map((part) => inline(part as Tokens.Generic, linked))
}

function inline(token: Tokens.Generic, linked: boolean): VNodeChild {
  switch (token.type) {
    case 'text':
      return token.tokens ? line(token.tokens, linked) : proseText(token.text, linked)
    case 'escape':
      return token.text
    case 'strong':
    case 'em':
    case 'del':
      return h(token.type, line(token.tokens!, linked))
    case 'codespan':
      return h('code', { class: 'rounded-sm bg-elevated px-1 font-mono' }, token.text)
    case 'br':
      return h('br')
    case 'link': {
      if (!linked && isTurnAddress(token.href)) {
        return h(TurnLink, { link: token.href, class: linkStyle }, () => line(token.tokens!, true))
      }
      const address = linked ? null : linkAddress(token.href)
      return link(address, line(token.tokens!, true))
    }
    case 'image': {
      // An image would be fetched by itself, so it is only a link to it.
      const name = characters(token.text || token.href)
      return linked ? name : link(linkAddress(token.href), name)
    }
    case 'checkbox':
      return h('input', {
        type: 'checkbox',
        disabled: true,
        checked: token.checked,
        'aria-label': token.checked ? 'Done' : 'Not done',
        class: 'mr-1.5',
      })
    default:
      return token.raw
  }
}

function blocks(parts: Token[]): VNodeChild[] {
  // The levels of the headings above, so that no level is skipped on the page.
  const above: number[] = []

  function block(token: Tokens.Generic): VNodeChild {
    switch (token.type) {
      case 'space':
        return null
      case 'paragraph':
        return h('p', { class: prose }, line(token.tokens!))
      case 'heading': {
        while (above.length > 0 && above.at(-1)! >= token.depth) above.pop()
        above.push(token.depth)
        const size = token.depth <= 2 ? 'text-lg' : 'text-base'
        const look = `${prose} ${size} font-semibold text-highlighted`
        return h(`h${Math.min(2 + above.length, 6)}`, { class: look }, line(token.tokens!))
      }
      case 'code': {
        const language = token.lang?.split(/\s/)[0]
        return h(CodeBlock, { code: token.text, language })
      }
      case 'blockquote': {
        const look = `${prose} grid grid-cols-1 gap-3 border-l-2 border-accented pl-3 text-muted`
        return h('blockquote', { class: look }, token.tokens!.map(block))
      }
      case 'list':
        return list(token as Tokens.List)
      case 'table':
        return table(token as Tokens.Table)
      case 'hr':
        return h('hr', { class: 'border-default' })
      case 'html':
        return h('p', { class: `${prose} whitespace-pre-wrap` }, token.raw.trimEnd())
      case 'def':
        // The definition of a link is not text, unless no link can come of it.
        return isTurnAddress(token.href) || linkAddress(token.href)
          ? null
          : h('p', { class: prose }, token.raw.trimEnd())
      // The line of an item of a tight list, and the box of a task.
      case 'text':
      case 'checkbox':
        return inline(token, false)
      default:
        return h('p', { class: `${prose} whitespace-pre-wrap` }, token.raw)
    }
  }

  function list({ ordered, start, loose, items }: Tokens.List): VNodeChild {
    const marks = ordered ? 'list-decimal' : 'list-disc'
    return h(
      ordered ? 'ol' : 'ul',
      {
        class: `${prose} ${marks} ${loose ? 'space-y-3' : 'space-y-1'} pl-5`,
        start: ordered && start !== 1 ? start : undefined,
      },
      items.map((item) =>
        h('li', { class: loose ? 'space-y-3' : 'space-y-1' }, item.tokens.map(block)),
      ),
    )
  }

  function table({ header, rows }: Tokens.Table): VNodeChild {
    const cells = (row: Tokens.TableCell[], tag: 'th' | 'td') =>
      row.map((cell) => {
        const look = tag === 'th' ? 'font-semibold text-highlighted' : ''
        const side = sides[cell.align ?? 'left']
        return h(tag, { class: `px-2 py-2 align-top ${side} ${look}` }, line(cell.tokens))
      })
    const frame = { class: 'overflow-x-auto', tabindex: '0', role: 'region', 'aria-label': 'Table' }
    return h('div', frame, [
      h('table', { class: 'w-full text-sm' }, [
        h('thead', [h('tr', cells(header, 'th'))]),
        h(
          'tbody',
          rows.map((row) => h('tr', { class: 'border-t border-default' }, cells(row, 'td'))),
        ),
      ]),
    ])
  }

  return parts.map(block)
}

const Reply = () => blocks(tokens.value ?? [])
</script>

<template>
  <p v-if="!tokens" class="max-w-prose wrap-anywhere whitespace-pre-wrap" v-text="text" />
  <div v-else class="grid min-w-0 grid-cols-1 gap-3">
    <Reply />
  </div>
</template>
