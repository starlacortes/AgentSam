import { afterEach, describe, expect, it, vi } from 'vitest'
import { markShareComposed, takeShareOrigin, finishShare, hasShares, installAppShare, onShare, receiveShare, resetShares, sharedFiles, takeShares, withSharedText } from './appShare'

afterEach(() => {
  resetShares()
  delete (window as unknown as { webkit?: unknown }).webkit
})

const share = (id: string, text = '', files: { name: string; type: string; data: string }[] = []) => ({ id, text, files })

describe('shares from the iPhone app', () => {
  it('queues a share once and tells listeners', () => {
    const listener = vi.fn()
    onShare(listener)
    expect(receiveShare(share('a', 'hello'))).toBe('accepted')
    expect(receiveShare(share('a', 'hello'))).toBe('duplicate')
    expect(listener).toHaveBeenCalledTimes(1)
    expect(hasShares()).toBe(true)
    expect(takeShares().map((item) => item.id)).toEqual(['a'])
    expect(hasShares()).toBe(false)
  })

  it('refuses anything that is not a share', () => {
    expect(receiveShare(null)).toBe('invalid')
    expect(receiveShare({ id: 'x', text: 1, files: [] })).toBe('invalid')
    expect(receiveShare({ id: 'x', text: '', files: [{ name: 'a' }] })).toBe('invalid')
    expect(hasShares()).toBe(false)
  })

  it('calls a late listener at once when a share is already waiting (signed in after sharing)', () => {
    receiveShare(share('b'))
    const listener = vi.fn()
    onShare(listener)
    expect(listener).toHaveBeenCalledTimes(1)
  })

  it('is reachable from the app as window.adaShare.receive', () => {
    installAppShare()
    const bridge = (window as unknown as { adaShare: { receive(value: unknown): string } }).adaShare
    expect(bridge.receive(share('c'))).toBe('accepted')
  })

  it('turns base64 files into File objects', async () => {
    const file = sharedFiles(share('d', '', [{ name: 'note.pdf', type: 'application/pdf', data: btoa('%PDF-1') }]))[0]!
    expect(file.name).toBe('note.pdf')
    expect(file.type).toBe('application/pdf')
    expect(file.size).toBe(6)
    expect(await file.text()).toBe('%PDF-1')
  })

  it('skips a damaged file', () => {
    expect(sharedFiles(share('e', '', [{ name: 'bad', type: '', data: '***' }]))).toEqual([])
  })

  it('adds shared text on its own paragraph', () => {
    expect(withSharedText('', 'https://example.com')).toBe('https://example.com')
    expect(withSharedText('Look:  \n', 'https://example.com')).toBe('Look:\n\nhttps://example.com')
    expect(withSharedText('Keep', '   ')).toBe('Keep')
  })

  it('tells the app when a share is attached', () => {
    const postMessage = vi.fn()
    ;(window as unknown as { webkit: unknown }).webkit = { messageHandlers: { adaShare: { postMessage } } }
    finishShare('f')
    expect(postMessage).toHaveBeenCalledWith({ done: 'f' })
  })

  it('does nothing outside the app', () => {
    expect(() => finishShare('g')).not.toThrow()
  })
})

describe('where a message came from', () => {
  it('marks only the first message after a share', () => {
    expect(takeShareOrigin()).toBeUndefined()
    markShareComposed()
    expect(takeShareOrigin()).toBe('share')
    expect(takeShareOrigin()).toBeUndefined()
  })
})
