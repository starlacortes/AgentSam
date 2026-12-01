// Renders the Ada app icons from design/icon/Ada-icon.svg with headless Chromium.
//   iOS: the full-bleed tile (iOS applies its own rounded mask; the file must have no transparency).
//   macOS: the tile inside the standard rounded square with a soft shadow, at every size the Mac asks for.
// Run from anywhere: NODE_PATH="$(npm root -g)" node Apps/scripts/make-icons.cjs   (needs `npm i -g playwright`)
const { chromium } = require('playwright')
const fs = require('fs')
const path = require('path')

const root = path.resolve(__dirname, '..', '..')
const svg = fs.readFileSync(path.join(root, 'design/icon/Ada-icon.svg'))
const dataURL = `data:image/svg+xml;base64,${svg.toString('base64')}`
const out = path.join(root, 'Apps/Shared/Assets.xcassets/AppIcon.appiconset')

const iosPage = `<!doctype html><body style="margin:0;background:#0a1f15"><img src="${dataURL}" style="display:block;width:100vmin;height:100vmin"></body>`
// Apple's macOS icon grid: an 824-point rounded square (corner radius about 185) centered on a 1024 canvas.
const macPage = `<!doctype html><body style="margin:0;background:transparent;width:100vmin;height:100vmin;position:relative">
<div style="position:absolute;left:9.766vmin;top:9.766vmin;width:80.469vmin;height:80.469vmin;border-radius:18.1vmin;overflow:hidden;
  box-shadow:0 1.2vmin 2.4vmin rgba(0,0,0,.35)"><img src="${dataURL}" style="display:block;width:100%;height:100%"></div></body>`

async function render(browser, html, size, file, transparent) {
  const page = await browser.newPage({ viewport: { width: size, height: size }, deviceScaleFactor: 1 })
  await page.setContent(html)
  await page.waitForLoadState('load')
  await page.screenshot({ path: path.join(out, file), omitBackground: transparent })
  await page.close()
}

;(async () => {
  const browser = await chromium.launch()
  await render(browser, iosPage, 1024, 'ios-1024.png', false)
  for (const size of [16, 32, 64, 128, 256, 512, 1024]) await render(browser, macPage, size, `mac-${size}.png`, true)
  await browser.close()
  console.log('Icons written to', out)
})()
