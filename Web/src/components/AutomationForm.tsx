import { useEffect, useRef, useState, type FormEvent } from 'react'
import { api, errorMessage } from '../api/client'
import type { AutomationView, ConversationSummary } from '../api/types'
import { intervalLabel } from '../api/types'
import { useI18n } from '../i18n'
import { clock, dayNames, daysParam, timeZoneName } from '../lib/automations'
import { Icon } from './coordinator/Icon'
import { ErrorBanner } from './ui'

const INTERVALS = [15, 30, 60, 360, 720, 1440] as const
const WEEKDAYS = [1, 2, 3, 4, 5]
const WEEKENDS = [6, 7]

type When = 'manual' | 'interval' | 'time' | 'gmail' | 'webhook'

function sameDays(a: number[], b: number[]): boolean {
  return a.length === b.length && a.every((day, index) => day === b[index])
}

function initialWhen(view: AutomationView | null): When {
  const automation = view?.automation
  if (automation?.schedule) return automation.schedule.at ? 'time' : 'interval'
  if (automation?.trigger) return automation.trigger.kind
  return 'manual'
}

/**
 * Makes or changes an automation: what Ada should do, when it runs, and where it runs (its own
 * workspace in a project, or one of the person's chats).
 */
export function AutomationForm({ view, chats, startChat, gmailConnected, onSaved, onClose }: {
  view: AutomationView | null
  chats: ConversationSummary[]
  /** Opened from a chat's menu: start with that chat picked. */
  startChat?: string | null
  gmailConnected: boolean
  onSaved: (view: AutomationView) => void
  onClose: () => void
}) {
  const { t, lang } = useI18n()
  const automation = view?.automation
  const schedule = automation?.schedule
  const [name, setName] = useState(automation?.name ?? '')
  const [prompt, setPrompt] = useState(automation?.prompt ?? '')
  const [when, setWhen] = useState<When>(initialWhen(view))
  const [interval, setIntervalMinutes] = useState<number>(schedule && !schedule.at ? schedule.intervalMinutes : 60)
  const [time, setTime] = useState(schedule?.at ? clock(schedule.at) : '08:00')
  const [days, setDays] = useState<number[]>(schedule?.at?.weekdays ?? WEEKDAYS)
  const [query, setQuery] = useState(automation?.trigger?.query ?? '')
  const [workspace, setWorkspace] = useState<'own' | 'chat'>(automation?.workspace ?? (startChat ? 'chat' : 'own'))
  const [chatID, setChatID] = useState(automation?.workspace === 'chat' ? automation.chatID ?? '' : startChat ?? '')
  const projects = [...new Set(['Personal', ...chats.map((chat) => chat.projectName)])]
  const [project, setProject] = useState(automation?.projectName ?? chats.find((chat) => chat.id === startChat)?.projectName ?? 'Personal')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const field = useRef<HTMLTextAreaElement>(null)
  const names = dayNames(lang)
  // The chat it runs in may be archived and so missing from the list; keep it pickable.
  const chatOptions = chatID && !chats.some((chat) => chat.id === chatID) && view?.chat
    ? [{ id: view.chat.id, title: view.chat.title, projectName: view.chat.projectName }, ...chats]
    : chats

  useEffect(() => {
    const escape = (event: globalThis.KeyboardEvent) => { if (event.key === 'Escape') onClose() }
    window.addEventListener('keydown', escape)
    window.setTimeout(() => field.current?.focus(), 0)
    return () => window.removeEventListener('keydown', escape)
  }, [onClose])

  const toggleDay = (day: number) => setDays((current) => current.includes(day) ? current.filter((value) => value !== day) : [...current, day].sort())

  const ready = prompt.trim() && (when !== 'gmail' || query.trim()) && (when !== 'time' || time) && (workspace === 'own' || chatID)

  const submit = async (event: FormEvent) => {
    event.preventDefault()
    if (!ready || saving) return
    setSaving(true)
    setError(null)
    const body = {
      name: name.trim(),
      prompt: prompt.trim(),
      language: lang,
      when,
      intervalMinutes: when === 'interval' ? interval : undefined,
      at: when === 'time' ? time : undefined,
      days: when === 'time' ? daysParam(days) : undefined,
      query: when === 'gmail' ? query.trim() : undefined,
      workspace,
      chatID: workspace === 'chat' ? chatID : undefined,
      projectName: workspace === 'own' ? project : undefined,
      timeZone: timeZoneName(),
    }
    try {
      onSaved(automation
        ? await api<AutomationView>(`automations/${automation.id}`, { method: 'PATCH', body })
        : await api<AutomationView>('automations', { method: 'POST', body }))
      onClose()
    } catch (err) { setError(errorMessage(err)) } finally { setSaving(false) }
  }

  const option = (value: When, label: string, disabled = false, title?: string) => <button type="button" className={when === value ? 'active' : ''} aria-pressed={when === value} onClick={() => setWhen(value)} disabled={saving || disabled} title={title}>{label}</button>

  return <div className="co-modal-overlay" role="dialog" aria-modal="true" aria-label={automation ? t('Edit automation') : t('New automation')} onClick={onClose}>
    <div className="co-modal co-schedule-modal au-form" onClick={(event) => event.stopPropagation()}>
      <div className="co-drawer-head">
        <Icon name="refresh" size={22} />
        <div>
          <span className="co-kicker">{t('Automations')}</span>
          <h2>{automation ? t('Edit automation') : t('New automation')}</h2>
          <p>{t('Ada runs the prompt with her normal tools. Anything that changes something outside still asks you on an approval card.')}</p>
        </div>
        <button className="co-icon-button" aria-label={t('Close')} onClick={onClose}><Icon name="close" /></button>
      </div>
      <form className="co-schedule-body" onSubmit={(event) => void submit(event)}>
        <label className="co-schedule-field">
          <span>{t('Name')}</span>
          <input className="co-schedule-input" value={name} onChange={(event) => setName(event.target.value)} maxLength={80} placeholder={t('Morning digest')} disabled={saving} />
        </label>
        <label className="co-schedule-field">
          <span>{t('What Ada should do')}</span>
          <textarea ref={field} value={prompt} onChange={(event) => setPrompt(event.target.value)} rows={3} maxLength={4000} placeholder={t('Check my inbox for anything urgent and give me a short summary')} disabled={saving} />
        </label>

        <div className="co-schedule-field">
          <span>{t('When it runs')}</span>
          <div className="co-schedule-intervals" role="group" aria-label={t('When it runs')}>
            {option('manual', t('Only when I run it'))}
            {option('interval', t('Every few minutes or hours'))}
            {option('time', t('At a set time'))}
            {option('gmail', t('New email'), !gmailConnected, gmailConnected ? undefined : t('Connect Gmail in Settings first'))}
            {option('webhook', t('Webhook'))}
          </div>
        </div>
        {when === 'interval' ? <div className="co-schedule-field">
          <span>{t('How often')}</span>
          <div className="co-schedule-intervals">
            {INTERVALS.map((minutes) => <button key={minutes} type="button" className={interval === minutes ? 'active' : ''} aria-pressed={interval === minutes} onClick={() => setIntervalMinutes(minutes)} disabled={saving}>{t(intervalLabel(minutes))}</button>)}
          </div>
        </div> : null}
        {when === 'time' ? <>
          <label className="co-schedule-field">
            <span>{t('Time')}</span>
            <input className="co-schedule-time" type="time" value={time} onChange={(event) => setTime(event.target.value)} required disabled={saving} />
          </label>
          <div className="co-schedule-field">
            <span>{t('Days')}</span>
            <div className="co-schedule-intervals">
              <button type="button" className={sameDays(days, WEEKDAYS) ? 'active' : ''} onClick={() => setDays(WEEKDAYS)} disabled={saving}>{t('Weekdays')}</button>
              <button type="button" className={sameDays(days, WEEKENDS) ? 'active' : ''} onClick={() => setDays(WEEKENDS)} disabled={saving}>{t('Weekends')}</button>
              <button type="button" className={days.length === 0 || days.length === 7 ? 'active' : ''} onClick={() => setDays([])} disabled={saving}>{t('Every day')}</button>
            </div>
            <div className="co-schedule-days">
              {names.map((dayName, index) => {
                const day = index + 1
                const on = days.length === 0 || days.includes(day)
                return <button key={day} type="button" className={on ? 'active' : ''} aria-pressed={on} onClick={() => days.length === 0 ? setDays([1, 2, 3, 4, 5, 6, 7].filter((value) => value !== day)) : toggleDay(day)} disabled={saving}>{dayName}</button>
              })}
            </div>
            <p className="co-schedule-note">{t('Times are in your time zone.')}</p>
          </div>
        </> : null}
        {when === 'gmail' ? <label className="co-schedule-field">
          <span>{t('Gmail search')}</span>
          <input className="co-schedule-input" value={query} onChange={(event) => setQuery(event.target.value)} maxLength={500} placeholder="from:billing@example.com has:attachment" disabled={saving} />
          <p className="co-schedule-note">{t('Checked every 5 minutes. It runs at most 6 times an hour.')}</p>
        </label> : null}
        {when === 'webhook' ? <p className="co-schedule-note">{t('You get a private address. Anything that sends a POST to it starts a run, with the request body attached. Keep the address secret.')}</p> : null}

        <div className="co-schedule-field">
          <span>{t('Where it runs')}</span>
          <div className="co-schedule-intervals" role="group" aria-label={t('Where it runs')}>
            <button type="button" className={workspace === 'own' ? 'active' : ''} aria-pressed={workspace === 'own'} onClick={() => setWorkspace('own')} disabled={saving}>{t('Its own workspace')}</button>
            <button type="button" className={workspace === 'chat' ? 'active' : ''} aria-pressed={workspace === 'chat'} onClick={() => setWorkspace('chat')} disabled={saving || chatOptions.length === 0}>{t('In one of my chats')}</button>
          </div>
        </div>
        {workspace === 'own' ? <label className="co-schedule-field">
          <span>{t('Project')}</span>
          <select className="co-schedule-input" value={project} onChange={(event) => setProject(event.target.value)} disabled={saving}>
            {projects.map((name) => <option key={name} value={name}>{t(name)}</option>)}
          </select>
          <p className="co-schedule-note">{t('It keeps its own files between runs, and sees this project’s shared files and your memory. Its chat stays out of your chat list.')}</p>
        </label> : <label className="co-schedule-field">
          <span>{t('Chat')}</span>
          <select className="co-schedule-input" value={chatID} onChange={(event) => setChatID(event.target.value)} disabled={saving}>
            <option value="" disabled>{t('Pick a chat')}</option>
            {chatOptions.map((chat) => <option key={chat.id} value={chat.id}>{chat.title}</option>)}
          </select>
          <p className="co-schedule-note">{t('It sees that chat’s messages and files, its project’s shared files and your memory. Each run appears in the chat, labeled as automatic.')}</p>
        </label>}

        <ErrorBanner message={error} />
        <div className="co-schedule-actions">
          <button type="button" className="co-secondary-button" onClick={onClose} disabled={saving}>{t('Cancel')}</button>
          <button type="submit" className="co-primary-button" disabled={saving || !ready}>{automation ? t('Save changes') : t('Create automation')}</button>
        </div>
      </form>
    </div>
  </div>
}
