// A stand-in for the outside world of the hub in the browser tests: a model
// that streams, the receiver of the tool `send` and an MCP server that only
// lists its tools. It costs nothing, and the words of the person choose what it
// does.
import { readFile } from 'node:fs/promises'
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http'

interface Message {
  role: string
  content: string | { text?: string }[]
}

interface Call {
  name: string
  arguments: Record<string, unknown>
}

const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))

const count = (to: number) => Array.from({ length: to }, (_, index) => index + 1).join(' ')

const report = `The report is below.

| Store | Orders |
|:--|--:|
| Samara | 702 |

\`\`\`sql
select count(*) from orders
\`\`\`

- one
- two

See [the source](https://example.com/source).

${'Checking the figures once more. '.repeat(8)}Done.`

const choice = {
  question: 'Which month?',
  options: ['November', 'December'],
  default: 'November',
  wait_minutes: 30,
}

/** The parts of the reply: texts and calls of tools. */
function script(messages: Message[]): (string | Call)[] {
  // The engine adds its status line in the role of the user.
  const lastUser = messages.findLastIndex(
    (message) => message.role === 'user' && !textOf(message).startsWith('[status line'),
  )
  const asked = textOf(messages[lastUser]!)
  const results = messages.slice(lastUser).filter(({ role }) => role === 'tool')
  if (asked.includes('markup')) {
    return ['<img src=x onerror="document.title=1"><b>bold</b> <script>document.title=2</script>']
  }
  if (asked.includes('formatted report')) return [report]
  if (asked.includes('blank answer')) return [' \n']
  if (asked.includes('slowly')) return [`Counting ${count(40)} and done.`]
  if (asked.includes('endless')) return [`Counting ${count(300)}`]
  if (asked.includes('letter')) {
    // A word with no place to break, as a long name of a file or a token is.
    const name = asked.includes('long letter') ? 'Samara'.repeat(20) : '<b>Samara</b>'
    if (results.length === 0) return [{ name: 'send', arguments: { text: `Hello ${name}` } }]
    return [`The tool said: ${textOf(results.at(-1)!)}`]
  }
  if (asked.includes('Ask me first')) {
    if (results.length === 0) return [{ name: 'ask', arguments: choice }]
    return [`The tool said: ${textOf(results.at(-1)!)}`]
  }
  const offer = /Offer to keep (\S+)/.exec(asked)
  if (offer) {
    if (results.length > 0) return ['I offered it to you.']
    const suggestion = {
      action: 'suggest',
      name: offer[1]!,
      description: 'How to write the weekly report. Use when the report is due.',
      instructions: '# Weekly report\n\n1. Collect what changed.\n2. Name the risks.',
    }
    return [{ name: 'skills', arguments: suggestion }]
  }
  // Fetches the file of the message and gives it back.
  const file = /\[attached file (\w+): ([^,]+), /.exec(asked)
  if (file && results.length === 0) return [{ name: 'get_file', arguments: { file: file[1]! } }]
  if (file && results.length === 1) {
    const path = `files/${file[1]!.slice(0, 12)}/${file[2]!}`
    return [{ name: 'send_file', arguments: { path } }]
  }
  if (file) return ['Here is your file.']
  return [`You wrote: ${asked}`]
}

function textOf({ content }: Message): string {
  if (typeof content === 'string') return content
  return content.map(({ text }) => text ?? '').join('')
}

async function complete(request: IncomingMessage, response: ServerResponse) {
  const { model, messages, tools } = JSON.parse(await bodyOf(request)) as {
    model: string
    messages: Message[]
    tools?: { function: { name: string } }[]
  }
  // The same two replies as the Compose smoke test, including real calls
  // to read both documents before a comparison can cite either one.
  if (tools?.some((tool) => tool.function.name === 'atlas_read')) {
    const step = messages.some(({ role }) => role === 'tool') ? 'answer' : 'read'
    const file = new URL(`../../deploy/compose/provider/${step}.json`, import.meta.url)
    const mapping = JSON.parse(await readFile(file, 'utf8')) as { response: { jsonBody: object } }
    response.writeHead(200, { 'content-type': 'application/json' })
    response.end(JSON.stringify(mapping.response.jsonBody))
    return
  }
  response.writeHead(200, { 'content-type': 'text/event-stream' })
  const send = (chunk: object) => response.write(`data: ${JSON.stringify({ model, ...chunk })}\n\n`)
  const choose = (delta: object, finish: string | null = null) =>
    send({ choices: [{ index: 0, delta, finish_reason: finish }] })
  let finish = 'stop'
  for (const piece of script(messages)) {
    if (typeof piece === 'string') {
      // Word by word, like a real model.
      for (const word of piece.split(/(?<= )/)) {
        if (response.destroyed) return
        choose({ content: word })
        await pause(200)
      }
    } else {
      finish = 'tool_calls'
      const call = { name: piece.name, arguments: JSON.stringify(piece.arguments) }
      choose({ tool_calls: [{ index: 0, id: 'call-1', type: 'function', function: call }] })
    }
  }
  choose({}, finish)
  send({ choices: [], usage: { prompt_tokens: 100, completion_tokens: 10, total_tokens: 110 } })
  response.end('data: [DONE]\n\n')
}

async function bodyOf(request: IncomingMessage): Promise<string> {
  let text = ''
  for await (const piece of request) text += piece
  return text
}

const tools = [
  {
    name: 'find_customer',
    description: 'Finds a customer',
    inputSchema: { type: 'object' },
    annotations: { readOnlyHint: true },
  },
  {
    name: 'drop_customer',
    description: 'Deletes a customer',
    inputSchema: { type: 'object' },
    annotations: { destructiveHint: true },
  },
]

/** The list of tools of an MCP server of 2026-07-28, which wants a key. */
function list(request: IncomingMessage, response: ServerResponse) {
  const allowed = request.headers.authorization === 'Bearer e2e-key'
  response.writeHead(allowed ? 200 : 401, { 'content-type': 'application/json' })
  const result = { tools, resultType: 'complete' }
  response.end(allowed ? JSON.stringify({ jsonrpc: '2.0', id: 1, result }) : '')
}

createServer(async (request, response) => {
  if (request.url === '/v1/chat/completions') return complete(request, response)
  const body = await bodyOf(request)
  if (request.url === '/mcp') return list(request, response)
  // A transcription server that hears the same words in every WAV file.
  if (request.url === '/v1/audio/transcriptions') {
    const heard = body.includes('RIFF') && body.includes('WAVEfmt ')
    response.writeHead(heard ? 200 : 400, { 'content-type': 'application/json' })
    response.end(JSON.stringify({ text: 'These words were spoken' }))
    return
  }
  const known = request.url === '/send'
  response.writeHead(known ? 200 : 404, { 'content-type': 'application/json' })
  response.end('{}')
}).listen(Number(process.env.PORT ?? 8080))
