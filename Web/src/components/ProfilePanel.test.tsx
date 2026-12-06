import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { api } from '../api/client'
import type { PersonProfileView, WorkspaceMemory } from '../api/types'
import { I18nProvider } from '../i18n'
import { ProfilePanel, RememberedPanel } from './RememberedPanel'

vi.mock('../api/client', async (importOriginal) => ({ ...await importOriginal<typeof import('../api/client')>(), api: vi.fn() }))

afterEach(() => { cleanup(); vi.mocked(api).mockReset() })

const view: PersonProfileView = {
  enabled: true,
  learned: ['usually writes in Spanish', 'mostly on a phone'],
  approval: 'light',
  answered: [{ id: 'a1', question: 'Which city?', answer: 'Lisbon', createdAt: '2026-12-01T10:00:00Z' }],
}

describe('what Ada knows about you', () => {
  it('shows what was learned and the answers, and does nothing while memory is off', async () => {
    vi.mocked(api).mockResolvedValue(view)
    const { container, rerender } = render(<I18nProvider><ProfilePanel enabled={false} /></I18nProvider>)
    expect(container.textContent).toBe('')
    expect(api).not.toHaveBeenCalled()
    rerender(<I18nProvider><ProfilePanel enabled /></I18nProvider>)
    expect(await screen.findByText('usually writes in Spanish')).toBeTruthy()
    expect(screen.getByText('mostly on a phone')).toBeTruthy()
    expect(screen.getByText('Which city?')).toBeTruthy()
    expect(screen.getByText('Lisbon')).toBeTruthy()
  })

  it('saves a choice, clears one, forgets what was noticed and removes an answer', async () => {
    vi.mocked(api).mockResolvedValue(view)
    render(<I18nProvider><ProfilePanel enabled /></I18nProvider>)
    await screen.findByText('Which city?')
    fireEvent.change(screen.getByLabelText('Reply length'), { target: { value: 'brief' } })
    await waitFor(() => expect(api).toHaveBeenCalledWith('workspace/profile', { method: 'PUT', body: { length: 'brief' } }))
    fireEvent.change(screen.getByLabelText('Approvals'), { target: { value: '' } })
    await waitFor(() => expect(api).toHaveBeenCalledWith('workspace/profile', { method: 'PUT', body: { clear: ['approval'] } }))
    fireEvent.click(screen.getByRole('button', { name: 'Forget what Ada noticed' }))
    await waitFor(() => expect(api).toHaveBeenCalledWith('workspace/profile/reset', { method: 'POST' }))
    fireEvent.click(screen.getByRole('button', { name: 'Remove' }))
    await waitFor(() => expect(api).toHaveBeenCalledWith('workspace/profile/answered/a1', { method: 'DELETE' }))
  })

  it('edits a remembered fact in place', async () => {
    const memory = { enabled: true, markdown: '', pinned: [{ id: 'p1', text: 'I prefer Lisbon', createdAt: '2026-12-01T10:00:00Z', origin: 'person' }] } as unknown as WorkspaceMemory
    const onChange = vi.fn()
    vi.mocked(api).mockResolvedValue({ ...memory, pinned: [{ ...(memory.pinned ?? [])[0]!, text: 'I prefer Porto' }] })
    render(<I18nProvider><RememberedPanel memory={memory} onChange={onChange} /></I18nProvider>)
    fireEvent.click(screen.getByRole('button', { name: 'Edit' }))
    fireEvent.change(screen.getByLabelText('Edit this fact'), { target: { value: 'I prefer Porto' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() => expect(api).toHaveBeenCalledWith('workspace/memory/pinned/p1', { method: 'PUT', body: { text: 'I prefer Porto' } }))
    await waitFor(() => expect(onChange).toHaveBeenCalled())
  })
})
