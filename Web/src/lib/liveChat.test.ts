import { act, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Conversation, ConversationMessage } from '../api/types'
import { liveRetryDelay, upsertMessage, useLiveChat } from './liveChat'

class FakeEventSource {
  static all: FakeEventSource[] = []
  listeners: Record<string, ((event: MessageEvent<string>) => void)[]> = {}
  onerror: (() => void) | null = null
  closed = false
  constructor(public url: string) { FakeEventSource.all.push(this) }
  addEventListener(name: string, listener: (event: MessageEvent<string>) => void) { (this.listeners[name] ??= []).push(listener) }
  close() { this.closed = true }
  emit(name: string, data: unknown) { for (const listener of this.listeners[name] ?? []) listener({ data: JSON.stringify(data) } as MessageEvent<string>) }
}

const message = (id: string, text: string, status: ConversationMessage['status'] = 'running') => ({ id, role: 'assistant', text, status }) as unknown as ConversationMessage
const chat = (messages: ConversationMessage[]) => ({ id: 'c1', messages }) as unknown as Conversation

describe('live chat updates', () => {
  beforeEach(() => {
    FakeEventSource.all = []
    vi.stubGlobal('EventSource', FakeEventSource)
    vi.useFakeTimers()
  })
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.useRealTimers()
  })

  it('replaces a known message and adds a new one', () => {
    const start = chat([message('a', 'Hi')])
    expect(upsertMessage(start, message('a', 'Hi there')).messages.map((item) => item.text)).toEqual(['Hi there'])
    expect(upsertMessage(start, message('b', 'New')).messages.map((item) => item.id)).toEqual(['a', 'b'])
    expect(start.messages[0]?.text).toBe('Hi')
  })

  it('backs off between reconnects, up to 15 seconds', () => {
    expect([1, 2, 3, 4, 5, 9].map(liveRetryDelay)).toEqual([1000, 2000, 4000, 8000, 15000, 15000])
  })

  it('connects while a reply runs, passes events on, and closes after done', () => {
    const handlers = { onSnapshot: vi.fn(), onMessage: vi.fn(), onActions: vi.fn(), onDone: vi.fn() }
    const { result } = renderHook(() => useLiveChat('c1', true, handlers))
    const source = FakeEventSource.all[0]!
    expect(source.url).toBe('/api/conversations/c1/live')
    expect(result.current).toBe(false)
    act(() => source.emit('snapshot', chat([message('a', '')])))
    expect(result.current).toBe(true)
    act(() => source.emit('message', message('a', 'Hel')))
    act(() => source.emit('actions', null))
    expect(handlers.onMessage).toHaveBeenCalledWith(expect.objectContaining({ text: 'Hel' }))
    expect(handlers.onActions).toHaveBeenCalledTimes(1)
    act(() => source.emit('done', message('a', 'Hello', 'complete')))
    expect(handlers.onDone).toHaveBeenCalledWith(expect.objectContaining({ status: 'complete' }))
    expect(source.closed).toBe(true)
    expect(result.current).toBe(false)
  })

  it('hands over to polling on an error and tries again later', () => {
    const handlers = { onSnapshot: vi.fn(), onMessage: vi.fn(), onActions: vi.fn(), onDone: vi.fn() }
    const { result } = renderHook(() => useLiveChat('c1', true, handlers))
    act(() => FakeEventSource.all[0]!.emit('snapshot', chat([])))
    expect(result.current).toBe(true)
    act(() => FakeEventSource.all[0]!.onerror?.())
    expect(result.current).toBe(false)
    expect(FakeEventSource.all[0]!.closed).toBe(true)
    act(() => { vi.advanceTimersByTime(1000) })
    expect(FakeEventSource.all).toHaveLength(2)
  })

  it('does not connect when nothing is running', () => {
    renderHook(() => useLiveChat('c1', false, { onSnapshot: vi.fn(), onMessage: vi.fn(), onActions: vi.fn(), onDone: vi.fn() }))
    expect(FakeEventSource.all).toHaveLength(0)
  })
})
