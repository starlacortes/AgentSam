import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { api } from '../api/client'
import { I18nProvider } from '../i18n'
import { AutomationsPage } from './AutomationsPage'
import { deployHook, digest, invoices } from './automationFixtures.test-data'

vi.mock('../api/client', async (importOriginal) => ({ ...await importOriginal<typeof import('../api/client')>(), api: vi.fn() }))

afterEach(() => { cleanup(); vi.mocked(api).mockReset() })

function serve(views = [digest, invoices, deployHook]) {
  vi.mocked(api).mockImplementation(async (path: string, init?: { method?: string }) => {
    if (path === 'automations') return views
    if (path === 'conversations') return [{ id: 'chat-billing', title: 'Billing inbox', projectName: 'Billing', updatedAt: '2026-11-30T00:00:00Z', running: false }]
    if (path === 'connectors') return [{ id: 'gmail', configured: true }]
    if (path === `automations/${digest.automation.id}/run` && init?.method === 'POST') {
      return { ...digest, automation: { ...digest.automation, runs: [{ id: 'run-4', reason: 'manual', status: 'running', startedAt: '2026-12-01T09:00:00Z', files: [] }, ...digest.automation.runs] } }
    }
    throw new Error(`unexpected ${path}`)
  })
}

function page(url = '/automations') {
  return render(<I18nProvider><MemoryRouter initialEntries={[url]}><AutomationsPage /></MemoryRouter></I18nProvider>)
}

describe('AutomationsPage', () => {
  it('shows every automation with when, where, approvals and run history', async () => {
    serve()
    page()
    await waitFor(() => expect(screen.getByText('Morning digest', { selector: 'h2' })).toBeTruthy())
    expect(screen.getByText('File invoices')).toBeTruthy()
    expect(screen.getByText(/Weekdays at 08:00/)).toBeTruthy()
    expect(screen.getByText('New email matching from:billing@acme.com has:attachment')).toBeTruthy()
    expect(screen.getByText(/In the chat Billing inbox/)).toBeTruthy()
    expect(screen.getByText(/Its own workspace in Personal/)).toBeTruthy()
    // The approval card its run is waiting on is right there, with the normal buttons.
    expect(screen.getByText('Waiting for your approval')).toBeTruthy()
    expect(screen.getByText('Approve once')).toBeTruthy()
    expect(screen.getByText(/An approval card from an automatic run is waiting/)).toBeTruthy()
    // Turned-off automations say so and offer Turn on; webhooks show their address.
    expect(screen.getByText('Off')).toBeTruthy()
    expect(screen.getByText(/\/api\/hooks\/aaaa/)).toBeTruthy()
    // History shows answers and why a run was skipped.
    expect(screen.getByText(/Added Acme invoice 41/)).toBeTruthy()
    expect(screen.getByText('Its chat was still busy with another reply.')).toBeTruthy()
  })

  it('runs an automation now and shows it running', async () => {
    serve()
    page()
    await waitFor(() => expect(screen.getAllByText('Run now').length).toBe(3))
    fireEvent.click(screen.getAllByText('Run now')[0]!)
    await waitFor(() => expect(api).toHaveBeenCalledWith('automations/auto-digest/run', { method: 'POST' }))
    await waitFor(() => expect(screen.getAllByText('Ada is working on it…').length).toBeGreaterThan(0))
  })

  it('filters to one chat and opens the form ready to automate it', async () => {
    serve()
    page('/automations?chat=chat-billing&new=1')
    await waitFor(() => expect(screen.getByText('Automations that run in Billing inbox')).toBeTruthy())
    expect(screen.queryByText('Morning digest', { selector: 'h2' })).toBeNull()
    expect(screen.getByRole('dialog', { name: 'New automation' })).toBeTruthy()
    expect((screen.getByText('In one of my chats') as HTMLButtonElement).getAttribute('aria-pressed')).toBe('true')
  })

  it('creates an automation from the form', async () => {
    serve([])
    page()
    await waitFor(() => expect(screen.getByText(/No automations yet/)).toBeTruthy())
    fireEvent.click(screen.getAllByText('New automation')[0]!)
    fireEvent.change(screen.getByPlaceholderText('Check my inbox for anything urgent and give me a short summary'), { target: { value: 'Check the site is up' } })
    fireEvent.click(screen.getByText('Every few minutes or hours'))
    fireEvent.click(screen.getByText('hourly'))
    vi.mocked(api).mockResolvedValueOnce({ ...invoices, automation: { ...invoices.automation, id: 'new', name: 'Check the site is up', prompt: 'Check the site is up', runs: [] } })
    fireEvent.click(screen.getByText('Create automation'))
    await waitFor(() => expect(api).toHaveBeenCalledWith('automations', expect.objectContaining({ method: 'POST', body: expect.objectContaining({ prompt: 'Check the site is up', when: 'interval', intervalMinutes: 60, workspace: 'own', projectName: 'Personal' }) })))
    await waitFor(() => expect(screen.getByText('Check the site is up', { selector: 'h2' })).toBeTruthy())
  })
})
