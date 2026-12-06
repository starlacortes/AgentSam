import { useEffect, useState } from 'react'
import { api, errorMessage } from '../api/client'
import type { CoverageEntry, PersonProfileView, ProfileApproval, ProfileLanguage, ProfileLength, WorkspaceMemory } from '../api/types'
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
  const [editing, setEditing] = useState<{ id: string; text: string } | null>(null)
  const saveEdit = () => run(async () => {
    if (!editing) return
    onChange(await api<WorkspaceMemory>(`workspace/memory/pinned/${editing.id}`, { method: 'PUT', body: { text: editing.text } }))
    setEditing(null)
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
        {editing?.id === item.id ? <form className="remembered-form" onSubmit={(event) => { event.preventDefault(); if (editing.text.trim()) void saveEdit() }}>
          <input type="text" maxLength={500} autoFocus value={editing.text} aria-label={t('Edit this fact')} onChange={(event) => setEditing({ id: item.id, text: event.target.value })} />
          <button className="co-secondary-button" disabled={busy || !editing.text.trim()} type="submit">{t('Save')}</button>
          <button className="co-text-button" type="button" onClick={() => setEditing(null)}>{t('Cancel')}</button>
        </form> : <>
          <span>{item.text}</span>
          <button className="co-text-button" disabled={busy} aria-label={t('Edit')} title={t('Edit')} onClick={() => setEditing({ id: item.id, text: item.text })}><Icon name="edit" size={12} /></button>
        </>}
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

const LENGTHS: ProfileLength[] = ['brief', 'normal', 'detailed']
const APPROVALS: ProfileApproval[] = ['careful', 'balanced', 'light']

/** What Ada has learned about how you work, the three things you can set yourself, and the questions
 *  you already answered (so she does not ask them again). Everything here can be changed or forgotten. */
export function ProfilePanel({ enabled }: { enabled: boolean }) {
  const { t } = useI18n()
  const [view, setView] = useState<PersonProfileView | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  useEffect(() => {
    if (!enabled) return
    void api<PersonProfileView>('workspace/profile').then(setView).catch((err) => setError(errorMessage(err)))
  }, [enabled])
  if (!enabled) return null
  const run = async (work: () => Promise<PersonProfileView>) => {
    setBusy(true)
    setError(null)
    try { setView(await work()) } catch (err) { setError(errorMessage(err)) } finally { setBusy(false) }
  }
  const choose = (key: 'length' | 'approval' | 'language', value: string) => run(() => api<PersonProfileView>('workspace/profile', { method: 'PUT', body: value ? { [key]: value } : { clear: [key] } }))
  const lengthLabel: Record<ProfileLength, string> = { brief: t('Brief'), normal: t('Normal'), detailed: t('Detailed') }
  const approvalLabel: Record<ProfileApproval, string> = { careful: t('Ask me more'), balanced: t('Balanced'), light: t('Ask me less') }
  const languageLabel: Record<ProfileLanguage, string> = { en: 'English', es: 'Español' }
  return <section className="co-setting-card remembered profile-panel">
    <div className="co-setting-row"><div><b>{t('How you like to work')}</b><p>{t('What Ada has noticed from how you use her, and what you chose. She adjusts length, cards and when she checks with you. Approval cards and permission rules still apply.')}</p></div></div>
    {view?.learned.length ? <ul className="remembered-list profile-learned">{view.learned.map((fact) => <li key={fact}><span>{t(fact)}</span></li>)}</ul> : view ? <p className="co-panel-note">{t('Nothing learned yet.')}</p> : null}
    <div className="profile-choices">
      <label>{t('Reply length')}
        <select value={view?.length ?? ''} disabled={busy || !view} onChange={(event) => void choose('length', event.target.value)}>
          <option value="">{t('Let Ada decide')}</option>
          {LENGTHS.map((value) => <option key={value} value={value}>{lengthLabel[value]}</option>)}
        </select>
      </label>
      <label>{t('Approvals')}
        <select value={view?.approval ?? ''} disabled={busy || !view} onChange={(event) => void choose('approval', event.target.value)}>
          <option value="">{t('Let Ada decide')}</option>
          {APPROVALS.map((value) => <option key={value} value={value}>{approvalLabel[value]}</option>)}
        </select>
      </label>
      <label>{t('Usual language')}
        <select value={view?.language ?? ''} disabled={busy || !view} onChange={(event) => void choose('language', event.target.value)}>
          <option value="">{t('Let Ada decide')}</option>
          {(['en', 'es'] as ProfileLanguage[]).map((value) => <option key={value} value={value}>{languageLabel[value]}</option>)}
        </select>
      </label>
    </div>
    {view?.learned.length ? <button type="button" className="co-text-button danger" disabled={busy} onClick={() => void run(() => api<PersonProfileView>('workspace/profile/reset', { method: 'POST' }))}>{t('Forget what Ada noticed')}</button> : null}
    <div className="co-setting-row"><div><b>{t('Already answered')}</b><p>{t('Questions you answered on a card. Ada uses these instead of asking again.')}</p></div></div>
    {view?.answered.length ? <ul className="remembered-list covered-list">
      {view.answered.map((item) => <li key={item.id}>
        <span><b>{item.question}</b><small>{item.answer}</small></span>
        <button className="co-text-button danger" disabled={busy} aria-label={t('Remove')} title={t('Remove')} onClick={() => void run(() => api<PersonProfileView>(`workspace/profile/answered/${item.id}`, { method: 'DELETE' }))}><Icon name="close" size={12} /></button>
      </li>)}
    </ul> : view ? <p className="co-panel-note">{t('Nothing yet.')}</p> : null}
    <ErrorBanner message={error} />
  </section>
}
