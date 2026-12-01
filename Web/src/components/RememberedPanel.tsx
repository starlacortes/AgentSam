import { useEffect, useState } from 'react'
import { api, errorMessage } from '../api/client'
import type { CoverageEntry, WorkspaceMemory } from '../api/types'
import { useI18n } from '../i18n'
import { Icon } from './coordinator/Icon'
import { ErrorBanner } from './ui'

/** Facts Ada keeps word for word, with add, remove and "forget anything about…". */
export function RememberedPanel({ memory, onChange }: { memory: WorkspaceMemory | null; onChange: (memory: WorkspaceMemory) => void }) {
  const { t } = useI18n()
  const [fact, setFact] = useState('')
  const [about, setAbout] = useState('')
  const [busy, setBusy] = useState(false)
  const [note, setNote] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const pinned = memory?.pinned ?? []

  const run = async (work: () => Promise<void>) => {
    setBusy(true)
    setError(null)
    setNote(null)
    try { await work() } catch (err) { setError(errorMessage(err)) } finally { setBusy(false) }
  }
  const add = () => run(async () => {
    onChange(await api<WorkspaceMemory>('workspace/memory/pinned', { method: 'POST', body: { text: fact } }))
    setFact('')
  })
  const remove = (id: string) => run(async () => {
    onChange(await api<WorkspaceMemory>(`workspace/memory/pinned/${id}`, { method: 'DELETE' }))
  })
  const forget = () => run(async () => {
    const view = await api<{ result: { pinnedRemoved: number; summaryLinesRemoved: number; pendingRemoved: number; indexRemoved?: number }; memory: WorkspaceMemory }>('workspace/memory/forget', { method: 'POST', body: { about } })
    onChange(view.memory)
    const total = view.result.pinnedRemoved + view.result.summaryLinesRemoved + view.result.pendingRemoved + (view.result.indexRemoved ?? 0)
    setNote(total ? t('Forgot {count} item(s) about “{about}”.', { count: total, about }) : t('Nothing in memory mentions “{about}”.', { about }))
    setAbout('')
  })

  return <section className="co-setting-card remembered">
    <div className="co-setting-row"><div><b>{t('Remembered on request')}</b><p>{t('Facts Ada keeps word for word. Ask her to remember or forget something in any chat, or edit the list here.')}</p></div></div>
    {pinned.length ? <ul className="remembered-list">
      {pinned.map((item) => <li key={item.id}>
        <span>{item.text}</span>
        <button className="co-text-button danger" disabled={busy} aria-label={t('Remove')} title={t('Remove')} onClick={() => void remove(item.id)}><Icon name="close" size={12} /></button>
      </li>)}
    </ul> : <p className="co-panel-note">{t('Nothing yet.')}</p>}
    <form className="remembered-form" onSubmit={(event) => { event.preventDefault(); if (fact.trim()) void add() }}>
      <input type="text" maxLength={500} value={fact} placeholder={t('Something Ada should always know')} aria-label={t('Something Ada should always know')} onChange={(event) => setFact(event.target.value)} />
      <button className="co-secondary-button" disabled={busy || !fact.trim()} type="submit"><Icon name="plus" size={14} />{t('Remember')}</button>
    </form>
    <form className="remembered-form" onSubmit={(event) => { event.preventDefault(); if (about.trim().length >= 3) void forget() }}>
      <input type="text" value={about} placeholder={t('Forget anything about…')} aria-label={t('Forget anything about…')} onChange={(event) => setAbout(event.target.value)} />
      <button className="co-secondary-button" disabled={busy || about.trim().length < 3} type="submit"><Icon name="trash" size={14} />{t('Forget')}</button>
    </form>
    {note ? <p className="co-panel-note">{note}</p> : null}
    <ErrorBanner message={error} />
  </section>
}

const COVERED_SHOWN = 8

/** The coverage index: what earlier answers covered, one line each, with remove. */
export function CoveragePanel({ enabled }: { enabled: boolean }) {
  const { t, lang } = useI18n()
  const [entries, setEntries] = useState<CoverageEntry[] | null>(null)
  const [all, setAll] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  useEffect(() => {
    void api<CoverageEntry[]>('workspace/coverage').then(setEntries).catch((err) => setError(errorMessage(err)))
  }, [])
  if (!enabled) return null
  const remove = async (id: string) => {
    setBusy(true)
    setError(null)
    try { setEntries(await api<CoverageEntry[]>(`workspace/coverage/${id}`, { method: 'DELETE' })) } catch (err) { setError(errorMessage(err)) } finally { setBusy(false) }
  }
  const list = entries ?? []
  const shown = all ? list : list.slice(0, COVERED_SHOWN)
  const day = (iso: string) => new Date(iso).toLocaleDateString(lang === 'es' ? 'es' : 'en', { month: 'short', day: 'numeric' })
  return <section className="co-setting-card remembered">
    <div className="co-setting-row"><div><b>{t('Covered topics')}</b><p>{t('One line per substantive answer, so Ada can point back to it in a new chat instead of explaining it again.')}</p></div></div>
    {shown.length ? <ul className="remembered-list covered-list">
      {shown.map((entry) => <li key={entry.id}>
        <span><b>{entry.topic}</b><small>{day(entry.createdAt)} · {entry.conversationTitle}{entry.facts ? ` · ${entry.facts}` : ''}</small></span>
        <button className="co-text-button danger" disabled={busy} aria-label={t('Remove')} title={t('Remove')} onClick={() => void remove(entry.id)}><Icon name="close" size={12} /></button>
      </li>)}
    </ul> : entries ? <p className="co-panel-note">{t('Nothing covered yet.')}</p> : null}
    {!all && list.length > COVERED_SHOWN ? <button type="button" className="co-text-button" onClick={() => setAll(true)}>{t('Show all {count}', { count: String(list.length) })}</button> : null}
    <ErrorBanner message={error} />
  </section>
}
