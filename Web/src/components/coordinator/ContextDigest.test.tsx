import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { api } from '../../api/client'
import type { ContextDigest as Digest } from '../../api/types'
import { I18nProvider } from '../../i18n'
import { ContextDigest, DigestLine, DigestModal, digestIsEmpty } from './ContextDigest'

vi.mock('../../api/client', async (importOriginal) => ({ ...await importOriginal<typeof import('../../api/client')>(), api: vi.fn() }))

afterEach(() => { cleanup(); vi.mocked(api).mockReset() })

const digest: Digest = {
  enabled: true,
  projects: [{ name: 'Google Ads', lastActive: '2026-11-30T10:00:00Z', answers: 3 }],
  decisions: [{ id: 'd1', text: 'Keep display paused', conversationID: 'c1', conversationTitle: 'Ads budget', createdAt: '2026-11-28T10:00:00Z' }],
  openLoops: [
    { id: 'l1', text: 'Check results on Friday', conversationID: 'c1', conversationTitle: 'Ads budget', createdAt: '2026-11-28T10:00:00Z' },
    { id: 'l2', text: 'Send copy to Kim', createdAt: '2026-11-27T10:00:00Z' },
    { id: 'l3', text: 'Pick a photo', createdAt: '2026-11-26T10:00:00Z' },
    { id: 'l4', text: 'Book the van', createdAt: '2026-11-25T10:00:00Z' },
  ],
  updatedAt: '2026-11-30T10:00:00Z',
}

describe('last time you were working on', () => {
  it('names the newest project and carries on from it', () => {
    const onStarter = vi.fn()
    const withTopic: Digest = { ...digest, projects: [{ name: 'Google Ads', lastActive: '2026-11-30T10:00:00Z', answers: 3, conversationID: 'c1', conversationTitle: 'Ads budget', lastTopic: 'Spring Google Ads budget' }] }
    render(<I18nProvider><ContextDigest digest={withTopic} onChange={vi.fn()} onStarter={onStarter} onOpenChat={vi.fn()} /></I18nProvider>)
    expect(screen.getByText(/Last time you were working on/).textContent).toContain('Spring Google Ads budget')
    fireEvent.click(screen.getByRole('button', { name: 'Continue' }))
    expect(onStarter).toHaveBeenCalledWith('Where are we with Google Ads?')
  })

  it('says nothing when there is no topic yet', () => {
    render(<I18nProvider><ContextDigest digest={digest} onChange={vi.fn()} onStarter={vi.fn()} onOpenChat={vi.fn()} /></I18nProvider>)
    expect(screen.queryByText(/Last time you were working on/)).toBeNull()
  })
})

describe('where we left off', () => {
  it('shows projects, loops and decisions, and picks one up as a starter', () => {
    const onStarter = vi.fn()
    const onOpenChat = vi.fn()
    render(<I18nProvider><ContextDigest digest={digest} onChange={vi.fn()} onStarter={onStarter} onOpenChat={onOpenChat} /></I18nProvider>)
    expect(screen.getByText('Where we left off')).toBeTruthy()
    expect(screen.getByText('Keep display paused')).toBeTruthy()
    expect(screen.queryByText('Book the van')).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Show 1 more' }))
    expect(screen.getByText('Book the van')).toBeTruthy()
    fireEvent.click(screen.getAllByRole('button', { name: 'Pick up' })[0]!)
    expect(onStarter).toHaveBeenCalledWith('Let’s pick up: Check results on Friday')
    fireEvent.click(screen.getByRole('button', { name: 'Google Ads' }))
    expect(onStarter).toHaveBeenCalledWith('Where are we with Google Ads?')
    fireEvent.click(screen.getAllByRole('button', { name: 'Ads budget' })[0]!)
    expect(onOpenChat).toHaveBeenCalledWith('c1')
  })

  it('ticks a loop off on the server', async () => {
    const onChange = vi.fn()
    vi.mocked(api).mockResolvedValue({ ...digest, openLoops: digest.openLoops.slice(1) })
    render(<I18nProvider><ContextDigest digest={digest} onChange={onChange} onStarter={vi.fn()} onOpenChat={vi.fn()} /></I18nProvider>)
    fireEvent.click(screen.getAllByRole('button', { name: 'Mark done' })[0]!)
    await waitFor(() => expect(onChange).toHaveBeenCalled())
    expect(api).toHaveBeenCalledWith('workspace/digest/loops/l1/done', { method: 'POST' })
  })

  it('counts as empty when memory is off or nothing is there', () => {
    expect(digestIsEmpty(null)).toBe(true)
    expect(digestIsEmpty({ ...digest, enabled: false })).toBe(true)
    expect(digestIsEmpty({ enabled: true, projects: [], decisions: [], openLoops: [] })).toBe(true)
    expect(digestIsEmpty(digest)).toBe(false)
  })
})

describe('the empty chat line', () => {
  const withTopic: Digest = { ...digest, projects: [{ name: 'Google Ads', lastActive: '2026-11-30T10:00:00Z', answers: 3, lastTopic: 'Spring budget' }] }

  it('keeps only last time and a count of open loops on the new chat', () => {
    const onStarter = vi.fn()
    const onOpen = vi.fn()
    render(<I18nProvider><DigestLine digest={withTopic} onStarter={onStarter} onOpen={onOpen} /></I18nProvider>)
    expect(screen.getByText(/Spring budget/)).toBeTruthy()
    expect(screen.queryByText('Check results on Friday')).toBeNull()
    expect(screen.queryByText('Keep display paused')).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Continue' }))
    expect(onStarter).toHaveBeenCalledWith('Where are we with Google Ads?')
    fireEvent.click(screen.getByRole('button', { name: '4 open loops' }))
    expect(onOpen).toHaveBeenCalled()
  })

  it('offers where we left off when there are no loops or topic', () => {
    render(<I18nProvider><DigestLine digest={{ ...digest, openLoops: [] }} onStarter={vi.fn()} onOpen={vi.fn()} /></I18nProvider>)
    expect(screen.queryByRole('button', { name: 'Continue' })).toBeNull()
    expect(screen.getByRole('button', { name: 'Where we left off' })).toBeTruthy()
  })

  it('opens the full digest in a dialog that closes when something is picked up', () => {
    const onStarter = vi.fn()
    const onClose = vi.fn()
    render(<I18nProvider><DigestModal digest={digest} onChange={vi.fn()} onStarter={onStarter} onOpenChat={vi.fn()} onClose={onClose} /></I18nProvider>)
    expect(screen.getByRole('dialog', { name: 'Where we left off' })).toBeTruthy()
    fireEvent.click(screen.getAllByRole('button', { name: 'Pick up' })[0]!)
    expect(onClose).toHaveBeenCalled()
    expect(onStarter).toHaveBeenCalledWith('Let’s pick up: Check results on Friday')
  })
})
