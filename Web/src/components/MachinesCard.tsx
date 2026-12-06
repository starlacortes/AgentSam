import { useCallback, useEffect, useState } from 'react'
import { api, errorMessage } from '../api/client'
import { useI18n } from '../i18n'
import { useDialogs } from './ConfirmDialog'
import { Icon } from './coordinator/Icon'
import { ErrorBanner } from './ui'

export interface MachineEntry {
  key: string
  title: string
  location: string
  mine: boolean
  paused: boolean
  limits: { allowedFolders: string[]; maxTimeoutSeconds?: number | null }
  reachable?: boolean | null
  checkedAt?: string | null
  problem?: string | null
  warnings: string[]
  card: string[]
}

export interface MachinesView {
  killed: boolean
  killedBy?: string | null
  killedAt?: string | null
  canKill: boolean
  canLimit: boolean
  machines: MachineEntry[]
}

/** Parses the folder box: one folder per line, blank lines dropped. */
export function parseFolders(text: string): string[] {
  return text.split('\n').map((line) => line.trim()).filter(Boolean)
}

/**
 * The machines Ada works on: a kill switch that works from a phone, a pause for your own machine,
 * allowed folders and a longest command time, and what each machine is (its capability card).
 */
export function MachinesCard() {
  const { t } = useI18n()
  const dialogs = useDialogs()
  const [view, setView] = useState<MachinesView | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [open, setOpen] = useState<string | null>(null)

  const run = useCallback(async (path: string, method: 'GET' | 'POST' | 'PUT' = 'POST', body?: unknown) => {
    setBusy(true)
    setError(null)
    try {
      setView(await api<MachinesView>(path, { method, body }))
    } catch (err) { setError(errorMessage(err)) } finally { setBusy(false) }
  }, [])

  useEffect(() => { void api<MachinesView>('access/machines').then(setView).catch(() => setView(null)) }, [])
  if (!view || view.machines.length === 0) return null

  const kill = async () => {
    const ok = await dialogs.confirm({
      title: t('Switch off all of Ada’s machine access?'),
      detail: t('Running jobs stop, and nothing runs on any machine or in the browser until you turn it back on.'),
      confirm: t('Switch off'),
      danger: true,
    })
    if (ok) await run('access/machines/kill', 'POST', { on: true })
  }

  return <div className="co-setting-card machines-card">
    <div className="co-setting-row">
      <div>
        <b>{t('Ada’s machines')}</b>
        <p>{view.killed
          ? t('Machine access is switched off{who}. Nothing runs until it is turned back on.', { who: view.killedBy ? ` (${view.killedBy})` : '' })
          : t('Ada checks a machine before she works on it, says what a change does and how to undo it, and keeps a journal on it.')}</p>
      </div>
      {view.canKill ? (view.killed
        ? <button className="co-primary-button" disabled={busy} onClick={() => void run('access/machines/kill', 'POST', { on: false })}><Icon name="check" size={14} />{t('Turn back on')}</button>
        : <button className="co-secondary-button danger" disabled={busy} onClick={() => void kill()}><Icon name="stop" size={14} />{t('Switch off everything')}</button>) : null}
    </div>
    {view.machines.map((machine) => <MachineRow key={machine.key} machine={machine} view={view} busy={busy} open={open === machine.key} onToggle={() => setOpen(open === machine.key ? null : machine.key)} run={run} />)}
    <ErrorBanner message={error} />
  </div>
}

function MachineRow({ machine, view, busy, open, onToggle, run }: { machine: MachineEntry; view: MachinesView; busy: boolean; open: boolean; onToggle: () => void; run: (path: string, method?: 'GET' | 'POST' | 'PUT', body?: unknown) => Promise<void> }) {
  const { t } = useI18n()
  const [folders, setFolders] = useState(machine.limits.allowedFolders.join('\n'))
  const [timeout, setTimeoutText] = useState(machine.limits.maxTimeoutSeconds ? String(machine.limits.maxTimeoutSeconds) : '')
  const status = machine.problem
    ? machine.problem
    : machine.reachable ? t('Reachable.') : t('Not checked yet.')
  const saveLimits = () => {
    const seconds = Number.parseInt(timeout, 10)
    void run('access/machines/limits', 'PUT', { key: machine.key, allowedFolders: parseFolders(folders), maxTimeoutSeconds: Number.isFinite(seconds) ? seconds : null })
  }
  return <div className="machine-row">
    <div className="co-setting-row">
      <div>
        <b>{machine.title}</b>{machine.mine ? <span className="co-pill"> {t('yours')}</span> : null}
        <p>{machine.location} · {machine.paused ? t('Paused.') : status}</p>
        {machine.warnings.map((warning) => <p key={warning} className="hint">{warning}</p>)}
      </div>
      <div className="co-connector-actions">
        <button className="co-text-button" disabled={busy} onClick={() => void run('access/machines/check')}>{t('Check now')}</button>
        {machine.mine || view.canKill ? <button className="co-text-button" disabled={busy} onClick={() => void run('access/machines/pause', 'POST', { on: !machine.paused, key: machine.key })}>{machine.paused ? t('Resume') : t('Pause')}</button> : null}
        <button className="co-text-button" aria-expanded={open} onClick={onToggle}>{open ? t('Hide details') : t('Details')}</button>
      </div>
    </div>
    {open ? <div className="machine-details">
      <ul>{machine.card.map((line) => <li key={line}>{line.replace(/^- /, '').replace(/\*\*/g, '')}</li>)}</ul>
      {view.canLimit ? <div className="machine-limits">
        <label className="field"><span>{t('Folders Ada may work in (one per line, empty means anywhere)')}</span>
          <textarea className="input" rows={3} value={folders} onChange={(event) => setFolders(event.target.value)} placeholder="~/projects" /></label>
        <label className="field"><span>{t('Longest command, in seconds (5 to 600)')}</span>
          <input className="input" inputMode="numeric" value={timeout} onChange={(event) => setTimeoutText(event.target.value)} placeholder="120" /></label>
        <button className="co-secondary-button" disabled={busy} onClick={saveLimits}>{t('Save limits')}</button>
      </div> : null}
    </div> : null}
  </div>
}
