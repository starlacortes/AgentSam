// The iPhone app's live window onto Ada's browser. The app loads this page with the Ada server as
// its address, so the page is one of Ada's own pages: it signs in with a browser session cookie
// (the server refuses app tokens for the live picture) and draws the picture with noVNC, as the
// web app does. The app talks to it through window.adaViewer and hears back on the "ada" handler.

const post = (message) => {
  try { window.webkit.messageHandlers.ada.postMessage(message) } catch { /* not in the app */ }
}

const rfbReady = new Promise((resolve) => {
  if (window.RFB) resolve()
  else window.addEventListener('rfb-ready', () => resolve(), { once: true })
})

const ENTER = 0xff0d
const TAB = 0xff09

// The X11 key symbol for one typed character, as Web/src/lib/browser.ts does it.
function keysymFor(character) {
  const point = character.codePointAt(0)
  if (point === undefined) return null
  if (character === '\n' || character === '\r') return ENTER
  if (character === '\t') return TAB
  if (point < 0x20 || point === 0x7f) return null
  if (point <= 0xff) return point
  return 0x01000000 + point
}

let rfb = null
let attempt = 0

function liveURL() {
  return `${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/api/browser/live`
}

window.adaViewer = {
  /** True when this page holds a browser session for the server. */
  async hasSession() {
    try {
      const response = await fetch('/api/auth/me', { credentials: 'same-origin', headers: { Accept: 'application/json' } })
      if (!response.ok) return false
      const me = await response.json()
      return me.via === 'session'
    } catch {
      return false
    }
  },

  /** Signs in with the person's Ada password. Returns '' on success, else the server's reason. */
  async signIn(email, password) {
    try {
      const response = await fetch('/api/auth/login', {
        method: 'POST',
        credentials: 'same-origin',
        headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-AgentSam-Request': '1' },
        body: JSON.stringify({ email, password }),
      })
      if (response.ok) return ''
      let reason = ''
      try { reason = (await response.json()).reason || '' } catch { /* no body */ }
      return reason || `HTTP ${response.status}`
    } catch (error) {
      return String(error && error.message ? error.message : error)
    }
  },

  /** Ends this page's browser session, so the next watch asks for the password again. */
  async signOut() {
    try {
      await fetch('/api/auth/logout', { method: 'POST', credentials: 'same-origin', headers: { 'X-AgentSam-Request': '1' } })
    } catch { /* already gone */ }
    return true
  },

  async connect(password, viewOnly) {
    await rfbReady
    this.disconnect()
    const mine = ++attempt
    const screen = document.getElementById('screen')
    const client = new window.RFB(screen, liveURL(), { credentials: { password }, shared: true })
    client.scaleViewport = true
    client.resizeSession = false
    client.focusOnClick = false
    client.background = 'transparent'
    client.viewOnly = !!viewOnly
    client.addEventListener('connect', () => { if (mine === attempt) post({ type: 'connected' }) })
    client.addEventListener('disconnect', (event) => {
      if (mine !== attempt) return
      rfb = null
      post({ type: 'disconnected', clean: !!(event.detail && event.detail.clean) })
    })
    const refused = () => { if (mine === attempt) post({ type: 'refused' }) }
    client.addEventListener('securityfailure', refused)
    client.addEventListener('credentialsrequired', refused)
    rfb = client
    return true
  },

  disconnect() {
    attempt += 1
    if (rfb) { try { rfb.disconnect() } catch { /* closed */ } }
    rfb = null
    return true
  },

  setViewOnly(viewOnly) {
    if (rfb) rfb.viewOnly = !!viewOnly
    return true
  },

  /** Types text one key at a time; nothing typed presses Enter. Returns how many keys went. */
  type(text) {
    if (!rfb) return 0
    const key = (keysym) => { rfb.sendKey(keysym, null, true); rfb.sendKey(keysym, null, false) }
    if (!text) { key(ENTER); return 1 }
    let sent = 0
    for (const character of text) {
      const keysym = keysymFor(character)
      if (keysym === null) continue
      key(keysym)
      sent += 1
    }
    return sent
  },
}

post({ type: 'loaded' })
