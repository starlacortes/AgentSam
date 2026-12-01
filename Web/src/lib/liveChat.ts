import { useEffect, useRef, useState } from 'react'
import type { Conversation, ConversationMessage } from '../api/types'

/**
 * Live chat updates: while Ada's reply is running, the server sends it as it changes over
 * Server-Sent Events (`/api/conversations/:id/live`). The page uses polling only while this
 * stream is not connected, so a blocked or dropped stream still works as before.
 */

export type LiveChatHandlers = {
  /** The whole chat, sent first on every (re)connect. */
  onSnapshot: (conversation: Conversation) => void
  /** One message that was added or changed. */
  onMessage: (message: ConversationMessage) => void
  /** The chat's approval requests changed; fetch them again. */
  onActions: () => void
  /** The running reply ended (its final message, or null when the server only knows it is over). */
  onDone: (message: ConversationMessage | null) => void
}

/** Puts a message into the chat in place of the one with its ID, or at the end when it is new. */
export function upsertMessage(conversation: Conversation, message: ConversationMessage): Conversation {
  const index = conversation.messages.findIndex((item) => item.id === message.id)
  if (index === -1) return { ...conversation, messages: [...conversation.messages, message] }
  const messages = conversation.messages.slice()
  messages[index] = message
  return { ...conversation, messages }
}

/** 1s, 2s, 4s… capped at 15s, between attempts to reconnect the stream. */
export function liveRetryDelay(attempt: number): number {
  return Math.min(15000, 1000 * 2 ** Math.max(0, attempt - 1))
}

function parse<T>(event: Event): T | null {
  try {
    return JSON.parse((event as MessageEvent<string>).data) as T
  } catch {
    return null
  }
}

/**
 * Opens the live stream for one chat while `active` is true. Returns whether the stream is
 * connected right now; the caller polls only while it is not. After `done` the stream closes and
 * opens again only when `active` turns true for a new reply.
 */
export function useLiveChat(conversationID: string | null, active: boolean, handlers: LiveChatHandlers): boolean {
  const [connected, setConnected] = useState(false)
  const latest = useRef(handlers)
  latest.current = handlers

  useEffect(() => {
    setConnected(false)
    if (!conversationID || !active || typeof EventSource === 'undefined') return
    let source: EventSource | null = null
    let retry: number | null = null
    let attempt = 0
    let closed = false

    const open = () => {
      if (closed) return
      source = new EventSource(`/api/conversations/${conversationID}/live`, { withCredentials: true })
      source.addEventListener('snapshot', (event) => {
        const conversation = parse<Conversation>(event)
        if (!conversation) return
        attempt = 0
        setConnected(true)
        latest.current.onSnapshot(conversation)
      })
      source.addEventListener('message', (event) => {
        const message = parse<ConversationMessage>(event)
        if (message) latest.current.onMessage(message)
      })
      source.addEventListener('actions', () => latest.current.onActions())
      source.addEventListener('done', (event) => {
        closed = true
        source?.close()
        setConnected(false)
        latest.current.onDone(parse<ConversationMessage>(event))
      })
      source.onerror = () => {
        // Hand over to polling right away, and try the stream again with backoff.
        source?.close()
        setConnected(false)
        if (closed) return
        attempt += 1
        retry = window.setTimeout(open, liveRetryDelay(attempt))
      }
    }
    open()
    return () => {
      closed = true
      if (retry !== null) window.clearTimeout(retry)
      source?.close()
    }
  }, [conversationID, active])

  return connected
}
