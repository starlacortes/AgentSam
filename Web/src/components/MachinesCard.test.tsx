import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { api } from '../api/client'
import { I18nProvider } from '../i18n'
import { DialogProvider } from './ConfirmDialog'
import { MachinesCard, parseFolders, type MachinesView } from './MachinesCard'

vi.mock('../api/client', async (importOriginal) => ({ ...await importOriginal<typeof import('../api/client')>(), api: vi.fn() }))

const view = (over: Partial<MachinesView> = {}): MachinesView => ({
  killed: false, canKill: true, canLimit: true,
  machines: [{ key: 'ada@host', title: 'Kokofast', location: 'ada@host over SSH', mine: true, paused: false, limits: { allowedFolders: ['~/projects'], maxTimeoutSeconds: 120 }, reachable: true, warnings: ['Disk is almost full (200 MB free).'], card: ['**Kokofast** (ada@host)', '- OS: Arch Linux.'] }],
  ...over,
})

const renderCard = () => render(<I18nProvider><DialogProvider><MachinesCard /></DialogProvider></I18nProvider>)

afterEach(() => { cleanup(); vi.mocked(api).mockReset() })

describe('MachinesCard', () => {
  it('parses one folder per line', () => {
    expect(parseFolders(' ~/projects \n\n/srv/site\n')).toEqual(['~/projects', '/srv/site'])
  })

  it('asks before switching everything off, then sends the kill', async () => {
    vi.mocked(api).mockImplementation(async (path: string) => {
      if (path === 'access/machines/kill') return view({ killed: true, killedBy: 'star' }) as never
      return view() as never
    })
    renderCard()
    fireEvent.click(await screen.findByRole('button', { name: /Switch off everything/ }))
    fireEvent.click(await screen.findByRole('button', { name: 'Switch off' }))
    await waitFor(() => expect(vi.mocked(api)).toHaveBeenCalledWith('access/machines/kill', { method: 'POST', body: { on: true } }))
    expect(await screen.findByRole('button', { name: /Turn back on/ })).toBeTruthy()
    expect(screen.getByText(/switched off \(star\)/)).toBeTruthy()
  })

  it('shows warnings and saves limits as folders and seconds', async () => {
    vi.mocked(api).mockImplementation(async () => view() as never)
    renderCard()
    expect(await screen.findByText('Disk is almost full (200 MB free).')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Details' }))
    expect(screen.getByText('OS: Arch Linux.')).toBeTruthy()
    fireEvent.change(screen.getByLabelText(/Folders Ada may work in/), { target: { value: '/srv/site\n~/projects' } })
    fireEvent.change(screen.getByLabelText(/Longest command/), { target: { value: '60' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save limits' }))
    await waitFor(() => expect(vi.mocked(api)).toHaveBeenCalledWith('access/machines/limits', { method: 'PUT', body: { key: 'ada@host', allowedFolders: ['/srv/site', '~/projects'], maxTimeoutSeconds: 60 } }))
  })

  it('shows nothing when no machine is available', async () => {
    vi.mocked(api).mockImplementation(async () => view({ machines: [] }) as never)
    const { container } = renderCard()
    await waitFor(() => expect(vi.mocked(api)).toHaveBeenCalled())
    expect(container.textContent).toBe('')
  })
})
