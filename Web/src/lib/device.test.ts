import { afterEach, describe, expect, it, vi } from 'vitest'
import { deviceKind } from './device'

afterEach(() => { vi.unstubAllGlobals() })

const media = (matches: Record<string, boolean>) => vi.stubGlobal('matchMedia', (query: string) => ({ matches: Object.entries(matches).some(([key, value]) => value && query.includes(key)) }))

describe('deviceKind', () => {
  it('is a phone only for a narrow touch screen', () => {
    media({ 'max-width': true, 'pointer: coarse': true })
    expect(deviceKind()).toBe('phone')
    media({ 'max-width': true })
    expect(deviceKind()).toBe('desktop')
    media({ 'pointer: coarse': true })
    expect(deviceKind()).toBe('desktop')
  })
})
