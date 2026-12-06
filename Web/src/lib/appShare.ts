// Things shared to Ada from another iPhone app's share sheet.
//
// The iPhone app's share extension saves what was shared, opens the app, and the app hands it to this page by
// calling `window.adaShare.receive(share)`. The page opens a new chat with the files attached and the text in
// the message box, then tells the app (`adaShare` message) so it can delete its copy. Until then the app keeps
// the share, so a reload or a sign-in in between loses nothing. In a browser none of this ever runs.

export interface SharedFile {
  name: string
  type: string
  /** The file's bytes, base64. */
  data: string
}

export interface SharedItem {
  id: string
  /** Shared text and web links, already joined. */
  text: string
  files: SharedFile[]
}

type Listener = () => void

const waiting: SharedItem[] = []
const received = new Set<string>()
const listeners = new Set<Listener>()

function isSharedItem(value: unknown): value is SharedItem {
  if (!value || typeof value !== 'object') return false
  const item = value as Partial<SharedItem>
  return typeof item.id === 'string' && item.id.length > 0
    && typeof item.text === 'string'
    && Array.isArray(item.files)
    && item.files.every((file) => file && typeof file.name === 'string' && typeof file.type === 'string' && typeof file.data === 'string')
}

/** Called by the iPhone app. Returns `accepted`, `duplicate` (already here) or `invalid`. */
export function receiveShare(value: unknown): 'accepted' | 'duplicate' | 'invalid' {
  if (!isSharedItem(value)) return 'invalid'
  if (received.has(value.id)) return 'duplicate'
  received.add(value.id)
  waiting.push(value)
  for (const listener of [...listeners]) listener()
  return 'accepted'
}

/** Calls `listener` whenever a share arrives, and at once if one is already waiting. Returns the unsubscribe. */
export function onShare(listener: Listener): () => void {
  listeners.add(listener)
  if (waiting.length) listener()
  return () => { listeners.delete(listener) }
}

export function hasShares(): boolean {
  return waiting.length > 0
}

/** Takes every waiting share; the caller attaches them and then calls `finishShare` for each. */
export function takeShares(): SharedItem[] {
  return waiting.splice(0, waiting.length)
}

let shareWaitingToSend = false

/** A share was put in the composer: the next message sent belongs to it. */
export function markShareComposed(): void { shareWaitingToSend = true }

/** "share" once, for the first message sent after a share; undefined after that. */
export function takeShareOrigin(): 'share' | undefined {
  if (!shareWaitingToSend) return undefined
  shareWaitingToSend = false
  return 'share'
}

/** Tells the iPhone app the share is in the composer, so it can delete its copy. */
export function finishShare(id: string): void {
  const handler = (window as unknown as { webkit?: { messageHandlers?: Record<string, { postMessage(body: unknown): void } | undefined> } })
    .webkit?.messageHandlers?.adaShare
  try { handler?.postMessage({ done: id }) } catch { /* not in the app */ }
}

/** The shared files as File objects, ready for the composer's normal attach path. */
export function sharedFiles(item: SharedItem): File[] {
  const files: File[] = []
  for (const file of item.files) {
    try {
      const binary = atob(file.data)
      const bytes = new Uint8Array(binary.length)
      for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index)
      files.push(new File([bytes], file.name || 'file', { type: file.type }))
    } catch { /* a damaged file is skipped */ }
  }
  return files
}

/** Adds shared text to whatever is already in the message box, on its own paragraph. */
export function withSharedText(draft: string, text: string): string {
  const addition = text.trim()
  if (!addition) return draft
  const current = draft.replace(/\s+$/, '')
  return (current ? `${current}\n\n${addition}` : addition).slice(0, 20000)
}

/** Makes `window.adaShare.receive` available to the iPhone app. */
export function installAppShare(): void {
  ;(window as unknown as { adaShare?: { receive: typeof receiveShare } }).adaShare = { receive: receiveShare }
}

/** For tests: forget every share. */
export function resetShares(): void {
  waiting.splice(0, waiting.length)
  received.clear()
  shareWaitingToSend = false
  listeners.clear()
}
