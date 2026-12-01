import { useCallback, useEffect, useMemo, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { api, errorMessage } from '../api/client'
import type { AgentActionRequest, AutomationRun, AutomationView, ConnectorStatus, ConversationSummary } from '../api/types'
import { AutomationForm } from '../components/AutomationForm'
import { useDialogs } from '../components/ConfirmDialog'
import { ActionApprovalCard } from '../components/coordinator/ConversationMessages'
import { Icon } from '../components/coordinator/Icon'
import { Markdown } from '../components/Markdown'
import { ErrorBanner, Spinner } from '../components/ui'
import { dateLocale, useI18n } from '../i18n'
import { automationState, preview, STATE_LABEL, waitingApprovals, webhookAddress, whenLabel } from '../lib/automations'
import { useDocumentTitle } from '../lib/useDocumentTitle'

const REASON_LABEL: Record<AutomationRun['reason'], string> = { manual: 'Run by you', schedule: 'On schedule', trigger: 'Triggered' }
const RUN_STATUS: Record<AutomationRun['status'], string> = { running: 'Running', complete: 'Done', failed: 'Failed', skipped: 'Skipped' }

function when(iso: string): string {
  return new Date(iso).toLocaleString(dateLocale(), { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' })
}

/**
 * Everything Ada does without being asked, for this person, in one place: each automation's
 * prompt, when and where it runs, its run history with Ada's answers, the approval cards its
 * runs are waiting on, and Run now.
 */
export function AutomationsPage() {
  const { t } = useI18n()
  const [params, setParams] = useSearchParams()
  const [views, setViews] = useState<AutomationView[] | null>(null)
  const [chats, setChats] = useState<ConversationSummary[]>([])
  const [gmailConnected, setGmailConnected] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [editing, setEditing] = useState<AutomationView | 'new' | null>(params.get('new') === '1' ? 'new' : null)
  const chatFilter = params.get('chat')
  const waiting = views ? waitingApprovals(views) : 0
  useDocumentTitle(waiting ? t('● {count} waiting · Automations', { count: waiting }) : t('Automations'))

  const load = useCallback(async () => {
    try {
      setViews(await api<AutomationView[]>('automations'))
      setError(null)
    } catch (err) { setError(errorMessage(err)) }
  }, [])

  useEffect(() => {
    void load()
    void api<ConversationSummary[]>('conversations').then(setChats).catch(() => {})
    void api<ConnectorStatus[]>('connectors').then((list) => setGmailConnected(Boolean(list.find((connector) => connector.id === 'gmail')?.configured))).catch(() => {})
    // Refresh while the tab is visible, so runs and approvals show up without a reload.
    const timer = window.setInterval(() => { if (document.visibilityState === 'visible') void load() }, 8_000)
    const onVisible = () => { if (document.visibilityState === 'visible') void load() }
    document.addEventListener('visibilitychange', onVisible)
    return () => { window.clearInterval(timer); document.removeEventListener('visibilitychange', onVisible) }
  }, [load])

  const replace = (next: AutomationView) => setViews((current) => {
    const list = current ?? []
    return list.some((view) => view.automation.id === next.automation.id)
      ? list.map((view) => view.automation.id === next.automation.id ? next : view)
      : [next, ...list]
  })

  const shown = useMemo(() => (views ?? []).filter((view) => !chatFilter || view.automation.chatID === chatFilter), [views, chatFilter])
  const filterChat = chatFilter ? chats.find((chat) => chat.id === chatFilter) ?? shown[0]?.chat : null

  const closeForm = () => {
    setEditing(null)
    if (params.get('new')) {
      const next = new URLSearchParams(params)
      next.delete('new')
      setParams(next, { replace: true })
    }
  }

  return <>
    <div className="page-head">
      <div>
        <div className="kicker">{t('Automations')}</div>
        <h1>{t('Work Ada does without being asked')}</h1>
      </div>
      <button className="btn" onClick={() => setEditing('new')}><Icon name="plus" size={15} />{t('New automation')}</button>
    </div>
    <p className="au-intro">{t('Each automation has a prompt, when it runs, and where it runs. Every run’s answer is kept here, so you don’t have to find it in a chat.')}</p>
    <ErrorBanner message={error} />
    {waiting ? <div className="notice au-waiting" role="status"><Icon name="shield" size={15} /><span>{waiting === 1 ? t('An approval card from an automatic run is waiting for you below.') : t('{count} approval cards from automatic runs are waiting for you below.', { count: waiting })}</span></div> : null}
    {chatFilter ? <div className="au-filter">
      <span>{t('Automations that run in {chat}', { chat: filterChat?.title ?? t('this chat') })}</span>
      <button className="pill" onClick={() => setParams({}, { replace: true })}>{t('Show all')}</button>
    </div> : null}
    {!views ? <div className="center"><Spinner /></div>
      : shown.length === 0 ? <div className="card empty au-empty">
        <Icon name="refresh" size={22} />
        <p>{chatFilter ? t('Nothing runs in this chat yet.') : t('No automations yet. Make one here, or ask Ada in a chat to do something every morning or when an email arrives.')}</p>
        <button className="btn small" onClick={() => setEditing('new')}>{t('New automation')}</button>
      </div>
        : <div className="au-list">
          {shown.map((view) => <AutomationCard key={view.automation.id} view={view} onChanged={replace} onRemoved={(id) => setViews((current) => (current ?? []).filter((item) => item.automation.id !== id))} onEdit={() => setEditing(view)} onReload={() => void load()} />)}
        </div>}
    {editing ? <AutomationForm view={editing === 'new' ? null : editing} chats={chats} startChat={editing === 'new' ? chatFilter : null} gmailConnected={gmailConnected} onSaved={replace} onClose={closeForm} /> : null}
  </>
}

function AutomationCard({ view, onChanged, onRemoved, onEdit, onReload }: { view: AutomationView; onChanged: (view: AutomationView) => void; onRemoved: (id: string) => void; onEdit: () => void; onReload: () => void }) {
  const { t, lang } = useI18n()
  const { confirm } = useDialogs()
  const { automation, chat } = view
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [copied, setCopied] = useState(false)
  const [allRuns, setAllRuns] = useState(false)
  const state = automationState(view)
  const hook = webhookAddress(automation)
  const pausedReason = automation.schedule?.pausedAt || automation.trigger?.pausedAt
  const runs = allRuns ? automation.runs : automation.runs.slice(0, 4)

  const act = async (work: () => Promise<AutomationView | null>) => {
    if (busy) return
    setBusy(true)
    setError(null)
    try {
      const next = await work()
      if (next) onChanged(next)
    } catch (err) { setError(errorMessage(err)) } finally { setBusy(false) }
  }

  const runNow = () => void act(() => api<AutomationView>(`automations/${automation.id}/run`, { method: 'POST' }))
  const turn = (on: boolean) => void act(() => api<AutomationView>(`automations/${automation.id}/switch`, { method: 'POST', body: { on } }))
  const remove = async () => {
    const ok = await confirm({
      title: t('Delete “{name}”?', { name: automation.name }),
      detail: automation.workspace === 'own' ? t('Its run history and its own chat are deleted too.') : t('Its run history is deleted. The chat it runs in stays.'),
      confirm: t('Delete'),
      danger: true,
    })
    if (!ok) return
    await act(async () => {
      await api(`automations/${automation.id}`, { method: 'DELETE' })
      onRemoved(automation.id)
      return null
    })
  }

  const copy = () => {
    if (!hook) return
    void navigator.clipboard?.writeText(hook).then(() => { setCopied(true); window.setTimeout(() => setCopied(false), 1400) })
  }

  const where = automation.workspace === 'own'
    ? t('Its own workspace in {project}', { project: t(automation.projectName) })
    : chat ? t('In the chat {chat}', { chat: chat.title }) : t('In one of your chats')
  const next = automation.schedule && !automation.offAt && !automation.schedule.pausedAt ? t('Next run {time}', { time: when(automation.schedule.nextRunAt) }) : null

  return <section className={`card au-card state-${state}`} aria-label={automation.name}>
    <div className="au-head">
      <div className="au-title">
        <h2>{automation.name}</h2>
        <span className={`chip au-state ${state}`}>{state === 'running' ? <span className="au-dot" aria-hidden="true" /> : null}{t(STATE_LABEL[state])}</span>
      </div>
      <div className="au-actions">
        <button className="btn small" onClick={runNow} disabled={busy || state === 'running'}><Icon name="play" size={13} />{t('Run now')}</button>
        <button className="btn small ghost" onClick={onEdit} disabled={busy} aria-label={t('Edit')}><Icon name="edit" size={13} /><span className="au-label">{t('Edit')}</span></button>
        {automation.offAt || pausedReason
          ? <button className="btn small ghost" onClick={() => turn(true)} disabled={busy}>{t('Turn on')}</button>
          : <button className="btn small ghost" onClick={() => turn(false)} disabled={busy}>{t('Turn off')}</button>}
        <button className="btn small ghost au-delete" onClick={() => void remove()} disabled={busy} aria-label={t('Delete')} title={t('Delete')}><Icon name="trash" size={13} /></button>
      </div>
    </div>
    <p className="au-prompt">{automation.prompt}</p>
    <dl className="au-facts">
      <div><dt><Icon name="refresh" size={13} />{t('When')}</dt><dd>{whenLabel(automation, t, lang)}{next ? <span className="au-next"> · {next}</span> : null}</dd></div>
      <div><dt><Icon name="folder" size={13} />{t('Where')}</dt><dd>{where}{chat?.archived ? <span className="au-next"> · {t('archived')}</span> : null}{chat ? <> · <Link to={`/chats/${chat.id}`}>{t('Open chat')}</Link></> : null}</dd></div>
      <div><dt><Icon name="memory" size={13} />{t('Sees')}</dt><dd>{automation.workspace === 'own' ? t('Its own files, the project’s shared files, your memory and connections') : t('The chat’s messages and files, the project’s shared files, your memory and connections')}</dd></div>
    </dl>
    {hook ? <div className="co-trigger-address au-hook"><code>{hook}</code><button type="button" className="co-icon-button" aria-label={t('Copy webhook address')} onClick={copy}><Icon name={copied ? 'check' : 'copy'} size={13} /></button></div> : null}
    {pausedReason ? <span className="co-automation-paused" role="status">{t('Paused after {count} failed runs in a row.', { count: String(automation.schedule?.failures ?? automation.trigger?.failures ?? 3) })} {t('Turn it on to try again.')}</span> : null}
    {view.pending.length ? <div className="au-approvals">
      <h3><Icon name="shield" size={14} />{t('Waiting for your approval')}</h3>
      {view.pending.map((action) => <ActionApprovalCard key={action.id} action={action} onResolved={(_actions: AgentActionRequest[]) => onReload()} />)}
    </div> : null}
    <ErrorBanner message={error} />
    <div className="au-history">
      <h3>{t('Runs')}</h3>
      {automation.runs.length === 0 ? <p className="au-none">{t('No runs yet. Press Run now to try it.')}</p> : <ul>
        {runs.map((run) => <RunRow key={run.id} automationID={automation.id} run={run} />)}
      </ul>}
      {automation.runs.length > 4 ? <button className="au-more" onClick={() => setAllRuns(!allRuns)}>{allRuns ? t('Show fewer runs') : t('Show all {count} runs', { count: automation.runs.length })}</button> : null}
    </div>
  </section>
}

function RunRow({ automationID, run }: { automationID: string; run: AutomationRun }) {
  const { t } = useI18n()
  const [open, setOpen] = useState(false)
  const [full, setFull] = useState<string | null>(null)
  const clipped = (run.output ?? '').endsWith('…')

  const toggle = () => {
    const next = !open
    setOpen(next)
    if (next && clipped && full === null) {
      void api<AutomationView>(`automations/${automationID}`).then((view) => setFull(view.automation.runs.find((item) => item.id === run.id)?.output ?? '')).catch(() => setFull(null))
    }
  }

  const summary = run.status === 'running' ? t('Ada is working on it…') : run.note ? t(run.note) : preview(run.output) || t('No answer.')
  return <li className={`au-run ${run.status} ${open ? 'open' : ''}`}>
    <button className="au-run-row" onClick={toggle} aria-expanded={open}>
      <span className={`au-run-status ${run.status}`} aria-hidden="true" />
      <span className="au-run-main">
        <span className="au-run-meta"><b>{when(run.startedAt)}</b><span>{t(REASON_LABEL[run.reason])}</span><span className={`au-run-chip ${run.status}`}>{t(RUN_STATUS[run.status])}</span></span>
        {open ? null : <span className="au-run-preview">{summary}</span>}
      </span>
      <Icon name="chevron" size={13} />
    </button>
    {open ? <div className="au-run-body">
      {run.event ? <p className="au-run-event"><b>{t('What set it off')}</b> {run.event}</p> : null}
      {run.note ? <p className="au-run-event">{t(run.note)}</p> : null}
      {run.output ? <div className="co-response au-run-output"><Markdown source={full ?? run.output} /></div> : run.status === 'running' ? <p className="au-none">{t('Ada is working on it…')}</p> : null}
      {run.files.length ? <p className="au-run-files"><Icon name="file" size={13} />{run.files.join(', ')}</p> : null}
      {run.chatID && run.responseID ? <Link className="au-open" to={`/chats/${run.chatID}`}>{t('Open this run in its chat')} →</Link> : null}
    </div> : null}
  </li>
}
