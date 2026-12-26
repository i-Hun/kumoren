import { randomBytes } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { begin, expect, signIn, test, write, joinNewTeam } from './fixtures'

test.describe('sign-in', () => {
  test.use({ refusals: ['401 /api/v1/me', '401 /api/v1/browser-session'] })

  test('takes the token of the hub and no other', async ({ page }) => {
    await page.goto('/app/')
    await page.getByLabel('Local access token').fill('wrong')
    await page.getByRole('button', { name: 'Sign in' }).click()
    await expect(page.getByRole('alert')).toHaveText('This is not the token of this hub.')
    await signIn(page)
    await page.reload()
    await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible()

    await page.getByRole('button', { name: 'Sign out' }).click()
    await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible()
    await page.reload()
    await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible()
  })
})

test('a new conversation shows the model, profile and starting cost', async ({ page }) => {
  await page.goto('/app/')
  await signIn(page)

  await expect(page.getByText('synthetic-model', { exact: true })).toBeVisible()
  await expect(page.getByText('Profile: guided')).toBeVisible()
  await expect(page.getByTitle('Cost of the conversation')).toHaveText('$0.00')
})

test('a message gets a reply that grows while it is written', async ({ page }) => {
  await begin(page, 'Answer slowly')

  await expect(page.getByText(/^Counting [\d ]+$/)).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Working')
  await expect(page.getByText(/^Counting 1 2 3 .* 40 and done\.$/)).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Ready')
  // The steps, the model and the money of the turn.
  await page.getByText('1 step, $0.00011').click()
  await expect(page.getByText('Model call: synthetic-model')).toBeVisible()
  const header = page.getByRole('main').locator('header')
  await expect(header.getByText('synthetic-model', { exact: true })).toBeVisible()
  await expect(page.getByTitle('Cost of the conversation')).toHaveText('$0.00011')
  await expect(page.getByText('Profile: guided')).toBeVisible()

  // The same conversation goes on, also from its address.
  await page.reload()
  await expect(page.getByText(/^Counting 1 2 3 .* 40 and done\.$/)).toBeVisible()
  await write(page, 'And one more')
  await expect(page.getByText('You wrote: And one more')).toBeVisible()
  await expect(page.getByTitle('Cost of the conversation')).toHaveText('$0.00022')
  await expect(page.getByText('1 step, $0.00011', { exact: true })).toHaveCount(2)
})

test('the reply goes on after the page was opened again in the middle', async ({ page }) => {
  await begin(page, 'Answer slowly')
  await expect(page.getByText(/^Counting [\d ]+$/)).toBeVisible()
  await page.reload()
  await expect(page.getByText(/^Counting [\d ]+$/)).toBeVisible()
  await expect(page.getByText(/^Counting 1 2 3 .* 40 and done\.$/)).toBeVisible()
})

test('markup in a reply and in a message is only text', async ({ page }) => {
  await begin(page, 'Show me <i>markup</i>')

  const reply =
    '<img src=x onerror="document.title=1"><b>bold</b> <script>document.title=2</script>'
  await expect(page.getByText(reply)).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Ready')
  await expect(page.getByRole('article').getByText('Show me <i>markup</i>')).toBeVisible()
  const main = page.getByRole('main')
  await expect(main.locator('img, script, b, i')).toHaveCount(0)
  await expect(page).toHaveTitle('Show me <i>markup</i> · Kumonren')
})

test('a reply is formatted while it is written and after a reload', async ({ page }) => {
  await begin(page, 'A formatted report')

  const formatted = async () => {
    const table = page.getByRole('region', { name: 'Table' })
    await expect(table.getByRole('cell', { name: '702' })).toBeVisible()
    await expect(page.getByRole('region', { name: 'Code, sql' })).toHaveText(
      'select count(*) from orders',
    )
    await expect(page.getByRole('button', { name: 'Copy', exact: true })).toBeVisible()
    await expect(page.getByRole('link', { name: 'the source' })).toHaveAttribute(
      'href',
      'https://example.com/source',
    )
  }
  await formatted()
  await expect(page.getByRole('status')).toHaveText('Working')
  await expect(page.getByRole('status')).toHaveText('Ready', { timeout: 30_000 })
  await page.reload()
  await formatted()
})

test('the agent sends a letter only after a person approved it', async ({ page }) => {
  await begin(page, 'Send a letter')

  const card = page.getByRole('region', { name: 'Allow send?' })
  await expect(card.getByRole('definition')).toHaveText('Hello <b>Samara</b>')
  await card.getByText('Exact text of the call').click()
  await expect(card.getByText('{"text":"Hello <b>Samara</b>"}')).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Waiting for your answer')
  await expect(page.getByText('Held for a person: it has not run')).toBeVisible()
  await card.getByRole('button', { name: 'Approve' }).click()

  await expect(page.getByText('The tool said: ')).toBeVisible()
  await expect(card).toBeHidden()
  await page.getByText(/\d+ steps, /).click()
  await expect(page.getByText('Approved by you: send')).toBeVisible()
})

test('the agent goes on with the choice of the person', async ({ page }) => {
  await begin(page, 'Ask me first')

  const card = page.getByRole('region', { name: 'Which month?' })
  await expect(card.getByText('the agent goes on with “November”')).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Waiting for your answer')
  await card.getByRole('button', { name: 'December' }).click()

  await expect(page.getByText('The tool said: The person answered: December')).toBeVisible()
  await expect(card).toBeHidden()
})

test('the agent goes on with an answer in the person’s own words', async ({ page }) => {
  await begin(page, 'Ask me first')

  const card = page.getByRole('region', { name: 'Which month?' })
  await card.getByRole('textbox', { name: 'Your own answer' }).fill('Early January')
  await card.getByRole('button', { name: 'Answer', exact: true }).click()

  await expect(page.getByText('The tool said: The person answered: Early January')).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Ready')
  await expect(card).toBeHidden()
})

test('a message while the agent waits for a person gets its own turn', async ({ page }) => {
  await begin(page, 'Ask me first')
  await expect(page.getByRole('status')).toHaveText('Waiting for your answer')
  await write(page, 'Now list the dates')

  const queued = page.getByText('Queued: the agent takes it after this turn.')
  await expect(queued).toBeVisible()
  await page.reload()
  await expect(queued).toBeVisible()
  await page.getByRole('button', { name: 'December' }).click()

  await expect(page.getByText('The tool said: The person answered: December')).toBeVisible()
  await expect(page.getByText('You wrote: Now list the dates')).toBeVisible()
  await expect(queued).toBeHidden()
  await expect(page.getByRole('status')).toHaveText('Ready')
})

test('a failed turn shows its reason and the conversation can continue', async ({ page }) => {
  await begin(page, 'Give a blank answer')

  await expect(page.getByText('The agent could not finish')).toBeVisible()
  await expect(page.getByText('Failed: empty_answer')).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Ready')
  await write(page, 'Try once more')
  await expect(page.getByText('You wrote: Try once more')).toBeVisible()
})

test('a refused letter is not sent', async ({ page }) => {
  await begin(page, 'Send a letter')
  await page.getByRole('button', { name: 'Deny' }).click()

  await expect(page.getByRole('status')).toHaveText('Ready')
  await page.getByText(/\d+ steps, /).click()
  await expect(page.getByText('Denied by you: send')).toBeVisible()
  await expect(page.getByText('Approval used: send')).toHaveCount(0)
})

test('a file goes to the agent and comes back', async ({ page }) => {
  // The first sandbox of the stack waits for its images.
  test.setTimeout(300_000)
  const content = Buffer.from([0, 255, 10, 13, 60, 98, 62])
  await page.goto('/app/')
  await signIn(page)
  const choosing = page.waitForEvent('filechooser')
  await page.getByRole('button', { name: 'Attach files' }).click()
  const chooser = await choosing
  await chooser.setFiles({ name: 'отчёт.csv', mimeType: 'text/csv', buffer: content })
  await expect(page.getByRole('button', { name: 'Remove отчёт.csv' })).toBeVisible()
  await write(page, 'Look at this')

  await expect(page.getByText('Here is your file.')).toBeVisible({ timeout: 240_000 })
  await expect(page.getByRole('article').getByText('Look at this')).toBeVisible()
  for (const side of ['Files of the message', 'Files from the agent']) {
    const downloading = page.waitForEvent('download')
    await page.getByRole('list', { name: side }).getByRole('link').click()
    const download = await downloading
    expect(download.suggestedFilename()).toBe('отчёт.csv')
    expect(await readFile(await download.path())).toEqual(content)
  }
})

test('Stop ends the turn', async ({ page }) => {
  await begin(page, 'An endless answer')
  await expect(page.getByText(/^Counting/)).toBeVisible()
  await page.getByRole('button', { name: 'Stop', exact: true }).click()

  await expect(page.getByText('Stopped.')).toBeVisible()
  await expect(page.getByRole('status')).toHaveText('Ready')
  await expect(page.getByRole('button', { name: 'Stop', exact: true })).toBeHidden()
})

test('a message during a turn corrects it', async ({ page }) => {
  await begin(page, 'Answer slowly')
  await expect(page.getByText(/^Counting/)).toBeVisible()
  await expect(page.getByPlaceholder('Add a correction')).toBeVisible()
  await write(page, 'Make it short')

  await expect(page.getByText('The agent will read this before its next step.')).toBeVisible()
  await expect(page.getByText('You wrote: Make it short')).toBeVisible()
  await expect(page.getByText('The agent has read this.')).toBeVisible()
})

test.describe('an ended session', () => {
  test('leads to the sign-in and back to the same page', async ({ page, refusals }) => {
    await begin(page, 'Hello')
    await expect(page.getByText('You wrote: Hello')).toBeVisible()
    await expect(page.getByRole('status')).toHaveText('Ready')
    // A page opened on an ended turn asks nothing more by itself, so no late
    // reading can meet the ended session before the message is sent.
    await page.reload({ waitUntil: 'networkidle' })
    await expect(page.getByRole('status')).toHaveText('Ready')
    const address = page.url()
    refusals.push(
      `401 ${new URL(address).pathname.replace('/app/c/', '/api/v1/sessions/')}/messages`,
    )
    await page.context().clearCookies()
    await write(page, 'Are you there?')

    await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible()
    expect(page.url()).toBe(address)
    await signIn(page)
    await expect(page.getByText('You wrote: Hello')).toBeVisible()
    // Nothing was stored, and the words are still there to send.
    await expect(page.getByRole('textbox', { name: 'Message' })).toHaveValue('Are you there?')
    await page.getByRole('button', { name: 'Send', exact: true }).click()
    await expect(page.getByText('You wrote: Are you there?')).toBeVisible()
  })
})

test.describe('a message whose answer is lost', () => {
  test('is stored once when it is sent again', async ({ page, refusals }) => {
    page.on('request', (request) => refusals.push(`503 ${new URL(request.url()).pathname}`))
    await page.goto('/app/')
    await signIn(page)
    // The hub gets the message and the browser never hears of it.
    await page.route('**/messages', async (route) => {
      await route.fetch()
      await route.fulfill({ status: 503, json: { error: 'try_again' } })
    })
    await write(page, 'Only once')
    await expect(page.getByRole('alert')).toContainText('Try again')
    await page.unroute('**/messages')
    await page.getByRole('button', { name: 'Send', exact: true }).click()

    await expect(page.getByText('You wrote: Only once')).toBeVisible()
    await expect(page.getByRole('article')).toHaveCount(1)
  })
})

test('the agent of a team answers its members', async ({ page }) => {
  const team = `e2e-${randomBytes(4).toString('hex')}`
  await page.goto('/app/')
  await signIn(page)
  await joinNewTeam(page, team)

  await page.goto('/app/')
  await page.getByRole('combobox', { name: 'Agent', exact: true }).click()
  await page.getByRole('option', { name: `Team ${team}` }).click()
  await write(page, 'Hello, team')
  await expect(page).toHaveURL(new RegExp(`/app/t/${team}/[0-9a-f]{32}$`))
  await expect(page.getByText('You wrote: Hello, team')).toBeVisible()
})

test('a conversation that is not there says so', async ({ page, refusals }) => {
  refusals.push('404 /api/v1/sessions/nobody-has-this')
  await page.goto('/app/c/nobody-has-this')
  await signIn(page)

  await expect(page.getByRole('heading', { name: 'There is no such conversation' })).toBeVisible()
})
