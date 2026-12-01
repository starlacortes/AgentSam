import { chromium } from 'playwright'
import { digest, invoices, deployHook } from './fx.mjs'
const S = process.argv[2]
const views = [digest, invoices, deployHook]
const chats = [{ id: 'chat-billing', title: 'Billing inbox', projectName: 'Billing', updatedAt: '2026-11-30T14:06:00Z', running: false }, { id: 'chat-site', title: 'Website launch', projectName: 'Website', updatedAt: '2026-11-30T12:00:00Z', running: false }]
async function setup(page, lang) {
  await page.addInitScript((l) => { localStorage.setItem('agentsam.lang', l) }, lang)
  await page.route('**/api/**', (route) => {
    const url = new URL(route.request().url())
    const p = url.pathname.replace('/api/', '')
    const json = (body) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) })
    if (p === 'auth/me') return json({ via: 'session', name: 'Star', role: 'admin', user: { id: 'u1', email: 'x@example.com', name: 'Star', role: 'admin', createdAt: '2026-11-01T00:00:00Z' } })
    if (p === 'automations') return json(views)
    if (p.startsWith('automations/')) return json(views.find((v) => p.includes(v.automation.id)) ?? digest)
    if (p === 'conversations') return json(chats)
    if (p === 'connectors') return json([{ id: 'gmail', name: 'Gmail', detail: '', enabled: true, configured: true }])
    return json([])
  })
}
const browser = await chromium.launch()
for (const [name, opts, lang] of [['desk', { viewport: { width: 1360, height: 1000 }, deviceScaleFactor: 2 }, 'en'], ['phone', { viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true }, 'en'], ['phone_es', { viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true }, 'es']]) {
  const ctx = await browser.newContext(opts)
  const page = await ctx.newPage()
  await setup(page, lang)
  await page.goto('http://localhost:5179/automations')
  await page.waitForSelector('.au-card')
  await page.waitForTimeout(400)
  await page.screenshot({ path: `${S}/shots/${name}_1_list.png`, fullPage: name === 'desk' })
  if (name !== 'desk') {
    await page.evaluate(() => document.querySelectorAll('.au-card')[1].scrollIntoView())
    await page.screenshot({ path: `${S}/shots/${name}_2_more.png` })
  }
  // A run opened to its full answer.
  await page.locator('.au-run-row').first().click()
  await page.waitForTimeout(300)
  await page.locator('.au-history').first().scrollIntoViewIfNeeded()
  await page.screenshot({ path: `${S}/shots/${name}_3_run_open.png` })
  // The form, opened from a chat.
  await page.goto('http://localhost:5179/automations?new=1&chat=chat-billing')
  await page.waitForSelector('.au-form')
  await page.waitForTimeout(300)
  await page.screenshot({ path: `${S}/shots/${name}_4_new_from_chat.png` })
  await ctx.close()
}
await browser.close()
