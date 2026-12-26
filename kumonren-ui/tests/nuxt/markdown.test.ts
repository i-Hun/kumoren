import { mountSuspended } from '@nuxt/test-utils/runtime'
import { flushPromises } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import AnswerText from '~/components/AnswerText.vue'
import MarkdownText from '~/components/MarkdownText.vue'
import TurnView from '~/components/TurnView.vue'
import { turn } from '../hubStandIn'

const show = (text: string) => mountSuspended(MarkdownText, { props: { text } })

afterEach(() => vi.unstubAllGlobals())

describe('a formatted reply', () => {
  it('has a table in a scrolling region with its alignment', async () => {
    const view = await show('| Store | Orders |\n|:--|--:|\n| **Perm** | 7 |')
    const region = view.get('[role="region"][aria-label="Table"]')
    expect(region.attributes('tabindex')).toBe('0')
    expect(region.findAll('th').map((cell) => cell.text())).toEqual(['Store', 'Orders'])
    expect(region.get('td strong').text()).toBe('Perm')
    expect(region.findAll('td')[1]!.classes()).toContain('text-right')
    expect(view.find('[style]').exists()).toBe(false)
  })

  it('has lists that nest, keep their start and show tasks', async () => {
    const view = await show('3. three\n4. four\n   - inner\n\n- [x] done\n- [ ] open')
    expect(view.get('ol').attributes('start')).toBe('3')
    expect(view.get('ol ul li').text()).toBe('inner')
    const boxes = view.findAll('input[type="checkbox"]')
    expect(boxes.map((box) => box.attributes('aria-label'))).toEqual(['Done', 'Not done'])
    expect(boxes.every((box) => box.attributes('disabled') !== undefined)).toBe(true)
  })

  it('has headings that skip no level, quotes, rules, breaks and inline marks', async () => {
    const view = await show('### A\n\n# B\n\n> q\n\n---\n\none\ntwo *e* ~~d~~ `c &amp;`')
    expect(view.findAll('h3, h4, h5, h6').map((heading) => heading.element.tagName)).toEqual([
      'H3',
      'H3',
    ])
    expect(view.get('blockquote').text()).toBe('q')
    expect(view.find('hr').exists()).toBe(true)
    expect(view.find('br').exists()).toBe(true)
    expect(view.get('em').text()).toBe('e')
    expect(view.get('del').text()).toBe('d')
    expect(view.get('code').text()).toBe('c &amp;')
  })

  it('shows character references as their characters, as text', async () => {
    const view = await show('a &amp; &lt;b&gt; &#65; \\*')
    expect(view.text()).toBe('a & <b> A *')
    expect(view.find('b').exists()).toBe(false)
  })
})

describe('a code block', () => {
  it('is copied, says so, and keeps saying it while the reply grows', async () => {
    const writeText = vi.fn(() => Promise.resolve())
    vi.stubGlobal('navigator', { clipboard: { writeText } })
    const view = await show('```sql\nselect 1\n```')
    expect(view.text()).toContain('sql')
    expect(view.get('pre').attributes('tabindex')).toBe('0')
    const button = view.get('button')
    expect(button.text()).toBe('Copy')
    expect(button.attributes('aria-label') ?? button.text()).toBe('Copy')
    expect(button.attributes('aria-live')).toBe('polite')
    await button.trigger('click')
    await flushPromises()
    expect(writeText).toHaveBeenCalledWith('select 1')
    await view.setProps({ text: '```sql\nselect 1\n```\n\nMore' })
    expect(button.text()).toBe('Copied')
    expect(button.attributes('aria-label') ?? button.text()).toBe('Copied')
  })

  it('shows a refusal only until the next copy attempt', async () => {
    const writeText = vi.fn(() => Promise.resolve()).mockRejectedValueOnce(new Error('no'))
    vi.stubGlobal('navigator', { clipboard: { writeText } })
    const view = await show('```\nx\n```')
    await view.get('button').trigger('click')
    await flushPromises()
    expect(view.get('[role="alert"]').text()).toContain('did not allow copying')

    await view.get('button').trigger('click')
    await flushPromises()
    expect(view.get('button').text()).toBe('Copied')
    expect(view.find('[role="alert"]').exists()).toBe(false)
  })

  it('is a code block before its fence is closed', async () => {
    const view = await show('Look:\n\n```js\nconst a = `<b>`')
    expect(view.get('pre').text()).toBe('const a = `<b>`')
    expect(view.find('b').exists()).toBe(false)
  })
})

describe('what a reply must not do', () => {
  const html =
    '<script>a()</script>\n\ntext <b>bold</b> <img src=x onerror=a()>\n\n<iframe src="//x"></iframe>'

  it('makes no element of its HTML', async () => {
    const answered = await mountSuspended(AnswerText, {
      props: { answer: JSON.stringify({ text: html }) },
    })
    const live = await mountSuspended(TurnView, { props: { turn: turn(), liveText: html } })
    for (const view of [answered, live]) {
      expect(view.find('script, img, b, iframe').exists()).toBe(false)
      for (const part of ['<script>a()</script>', '<b>bold</b>', '<img src=x onerror=a()>']) {
        expect(view.text()).toContain(part)
      }
      expect(view.text()).toContain('<iframe src="//x"></iframe>')
    }
  })

  it('opens absolute web and mail addresses in a new tab', async () => {
    const view = await show('[a](https://a.example/?q=1&amp;r=2) [b](mailto:b@example.com)')
    const [web, mail] = view.findAll('a')
    expect(web!.attributes()).toMatchObject({
      href: 'https://a.example/?q=1&r=2',
      target: '_blank',
      rel: 'noopener noreferrer',
    })
    expect(mail!.attributes('href')).toBe('mailto:b@example.com')
  })

  it.each([
    'javascript:alert(1)',
    'JaVaScRiPt:alert(1)',
    'javascript&#58;alert(1)',
    '&#x6A;avascript:alert(1)',
    'data:text/html,x',
    'vbscript:x',
    '/app/teams',
    '/app/c/one#turn-',
    '/app/c/one#turn-first.',
    '/app/t/ops/two#turn-first?',
    '/app/t/ops/two#turn-first/more',
    '/app/c/one#turn-first?next=elsewhere',
    '/app/t/ops%2Fother/two#turn-first',
    '/app/c/..#turn-first',
    'teams',
    '//evil.example',
    '//evil.example/app/c/one#turn-first',
    'javascript:/app/c/one#turn-first',
  ])('shows only the text of a link or image to %s', async (address) => {
    const view = await show(
      `[label](${address}) ![picture](${address})\n\n[r][1]\n\n[1]: ${address}`,
    )
    expect(view.find('a, img').exists()).toBe(false)
    for (const part of ['label', 'picture', 'r']) expect(view.text()).toContain(part)
  })

  it.each(['/app/c/one_2#turn-9a', '/app/t/team-A/work#turn-abc_23'])(
    'links both a bare and a labeled turn at %s in the current tab',
    async (address) => {
      const view = await show(`${address}. [See **earlier** *notes*](${address})`)
      const links = view.findAll('a')
      expect(links.map((link) => link.attributes('href'))).toEqual([address, address])
      expect(links.map((link) => link.text())).toEqual([address, 'See earlier notes'])
      expect(view.get('a strong').text()).toBe('earlier')
      expect(view.get('a em').text()).toBe('notes')
      expect(view.find('a[target="_blank"]').exists()).toBe(false)
    },
  )

  it('resolves a turn reference without repeating its definition or linking its label twice', async () => {
    const address = '/app/t/ops/two#turn-first'
    const view = await show(`[See **${address}**][source]\n\n[source]: ${address}`)
    expect(view.findAll('a').map((link) => link.attributes('href'))).toEqual([address])
    expect(view.get('a strong').text()).toBe(address)
    expect(view.text()).toBe(`See ${address}`)
  })

  it('links a bare turn in prose, never in code or another link label', async () => {
    const turn = '/app/c/research#turn-first'
    const view = await show(
      [
        `Notes: ${turn}.`,
        `\`${turn}\``,
        `\`\`\`\n${turn}\n\`\`\``,
        `[**${turn}**](https://example.com)`,
        `[${turn}](javascript:alert)`,
      ].join('\n\n'),
    )
    expect(view.findAll('a').map((link) => link.attributes('href'))).toEqual([
      turn,
      'https://example.com/',
    ])
    expect(view.get('a strong').text()).toBe(turn)
    expect(view.find('code a, pre a, a a').exists()).toBe(false)
    expect(view.get('p code').text()).toBe(turn)
    expect(view.get('pre').text()).toBe(turn)
  })

  it('fetches no image by itself', async () => {
    const view = await show(
      '![chart](https://a.example/c.png) ![](https://a.example/d.png) [![in](https://a.example/e.png)](https://b.example)',
    )
    expect(view.find('img').exists()).toBe(false)
    expect(view.findAll('a').map((link) => link.text())).toEqual([
      'chart',
      'https://a.example/d.png',
      'in',
    ])
    expect(view.find('a a').exists()).toBe(false)
  })

  it.each([
    ['quotes', `${'>'.repeat(5000)} x`],
    ['lists', `${'- '.repeat(3000)}x`],
    ['some quotes', `${'>'.repeat(100)} x`],
  ])('shows very deep %s as plain text', async (_, text) => {
    const view = await show(text)
    expect(view.get('p').element.textContent).toBe(text)
    expect(view.find('blockquote, ul').exists()).toBe(false)
  })
})
