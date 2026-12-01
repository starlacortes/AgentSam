// How to show and download a deliverable, decided by its file extension.

export type FileKind = 'markdown' | 'text'

const MIME: Record<string, string> = {
  md: 'text/markdown',
  markdown: 'text/markdown',
  json: 'application/json',
  csv: 'text/csv',
  tsv: 'text/tab-separated-values',
  html: 'text/html',
  htm: 'text/html',
  xml: 'application/xml',
  yaml: 'application/yaml',
  yml: 'application/yaml',
  js: 'text/javascript',
  ts: 'text/plain',
  py: 'text/x-python',
  svg: 'image/svg+xml',
}

export function extension(name: string): string {
  const dot = name.lastIndexOf('.')
  return dot < 0 ? '' : name.slice(dot + 1).toLowerCase()
}

export function fileKind(name: string): FileKind {
  const ext = extension(name)
  return ext === 'md' || ext === 'markdown' || ext === '' ? 'markdown' : 'text'
}

export function mimeType(name: string): string {
  return `${MIME[extension(name)] ?? 'text/plain'};charset=utf-8`
}

/** Pretty-prints JSON so it reads well; anything else is shown as written. */
export function displayText(name: string, text: string): string {
  if (extension(name) !== 'json') return text
  try {
    return JSON.stringify(JSON.parse(text), null, 2)
  } catch {
    return text
  }
}

export function saveFile(name: string, data: BlobPart, type: string): void {
  const url = URL.createObjectURL(new Blob([data], { type }))
  const a = document.createElement('a')
  a.href = url
  a.download = name
  document.body.appendChild(a)
  a.click()
  a.remove()
  window.setTimeout(() => URL.revokeObjectURL(url), 1000)
}

/** A file picked for the next message: uploaded to the project at once, then sent by name. */
export interface PendingFile {
  key: string
  name: string
  bytes: number
  /** `waiting`: picked in a chat that isn't saved yet, so it uploads when the message is sent. */
  status: 'waiting' | 'uploading' | 'ready' | 'error'
  /** `project:<path>` once uploaded, which the message sends as one of its `fileIDs`. */
  id?: string
  error?: string
  /** The picked file, kept until it has uploaded. */
  file?: File
}

/** At most this many files go with one message (the server allows the same). */
export const MAX_FILES = 5
/** The project upload limit. */
export const MAX_FILE_BYTES = 5_000_000

/** A short type label for a file chip, such as "PDF" or "CSV". */
export function fileBadge(name: string): string {
  const ext = extension(name)
  return ext && ext.length <= 4 ? ext.toUpperCase() : 'FILE'
}

/** "830 KB", "1.2 MB": a compact size for a file chip. */
export function fileSize(bytes: number): string {
  if (bytes < 1_000) return `${bytes} B`
  if (bytes < 1_000_000) return `${Math.max(1, Math.round(bytes / 1_000))} KB`
  return `${(bytes / 1_000_000).toFixed(bytes < 10_000_000 ? 1 : 0)} MB`
}

/** The name shown for an attached `project:<path>` file: its last path part. */
export function attachedFileName(id: string): string {
  const path = id.replace(/^project:/, '')
  return path.split('/').pop() || path
}
