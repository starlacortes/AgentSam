import { useState } from 'react'
import { api, errorMessage } from '../../api/client'
import type { ContextDigest as Digest, DigestItem } from '../../api/types'
import { useI18n } from '../../i18n'
import { Icon } from './Icon'

const SHOWN = 3

export function digestIsEmpty(digest: Digest | null): boolean {
  return !digest || !digest.enabled || (!digest.projects.length && !digest.decisions.length && !digest.openLoops.length)
}

/** "Where we left off" on the empty chat: active projects, open loops and recent decisions from
 *  earlier chats. Ada starts every new chat with the same digest, so nothing has to be repeated. */
export function ContextDigest({ digest, onChange, onStarter, onOpenChat }: { digest: Digest; onChange: (digest: Digest) => void; onStarter: (text: string) => void; onOpenChat: (id: string) => void }) {
  const { t, lang } = useI18n()
  const [all, setAll] = useState(false)
  const [busy, setBusy] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const day = (iso: string) => new Date(iso).toLocaleDateString(lang === 'es' ? 'es' : 'en', { month: 'short', day: 'numeric' })
  const act = async (id: string, path: string, method: 'POST' | 'DELETE') => {
    setBusy(id)
    setError(null)
    try { onChange(await api<Digest>(path, { method })) } catch (err) { setError(errorMessage(err)) } finally { setBusy(null) }
  }
  const loops = all ? digest.openLoops : digest.openLoops.slice(0, SHOWN)
  const decisions = all ? digest.decisions : digest.decisions.slice(0, SHOWN)
  const hidden = digest.openLoops.length - loops.length + digest.decisions.length - decisions.length
  const source = (item: DigestItem, since: boolean) => <small>
    {since ? t('since {date}', { date: day(item.createdAt) }) : day(item.createdAt)}
    {item.conversationID && item.conversationTitle ? <> · <button type="button" className="co-digest-link" onClick={() => onOpenChat(item.conversationID!)}>{item.conversationTitle}</button></> : null}
  </small>

  return <section className="co-digest" aria-label={t('Where we left off')}>
    <header><b>{t('Where we left off')}</b>{digest.updatedAt ? <span>{t('Updated {date}', { date: day(digest.updatedAt) })}</span> : <span />}</header>
    {digest.projects[0]?.lastTopic ? <p className="co-digest-last">
      <span>{t('Last time you were working on')} <b>{digest.projects[0].name}</b>{`: ${digest.projects[0].lastTopic}`}</span>
      <button type="button" className="co-digest-action" onClick={() => onStarter(t('Where are we with {name}?', { name: digest.projects[0]!.name }))}>{t('Continue')}</button>
    </p> : null}
    {digest.projects.length ? <div className="co-digest-projects" aria-label={t('Active projects')}>
      {digest.projects.map((project) => <button type="button" key={project.name} className="co-digest-chip" title={t('Ask where things stand')} onClick={() => onStarter(t('Where are we with {name}?', { name: project.name }))}>{project.name}</button>)}
    </div> : null}
    {loops.length ? <div className="co-digest-group">
      <h3>{t('Open loops')}</h3>
      <ul>{loops.map((item) => <li key={item.id}>
        <span className="co-digest-mark loop" aria-hidden="true" />
        <span className="co-digest-text"><span>{item.text}</span>{source(item, true)}</span>
        <button type="button" className="co-digest-action" onClick={() => onStarter(t('Let’s pick up: {text}', { text: item.text }))}>{t('Pick up')}</button>
        <button type="button" className="co-icon-button" disabled={busy === item.id} aria-label={t('Mark done')} title={t('Mark done')} onClick={() => void act(item.id, `workspace/digest/loops/${item.id}/done`, 'POST')}><Icon name="check" size={14} /></button>
      </li>)}</ul>
    </div> : null}
    {decisions.length ? <div className="co-digest-group">
      <h3>{t('Recent decisions')}</h3>
      <ul>{decisions.map((item) => <li key={item.id}>
        <span className="co-digest-mark decision" aria-hidden="true" />
        <span className="co-digest-text"><span>{item.text}</span>{source(item, false)}</span>
        <button type="button" className="co-icon-button" disabled={busy === item.id} aria-label={t('Remove')} title={t('Remove')} onClick={() => void act(item.id, `workspace/digest/items/${item.id}`, 'DELETE')}><Icon name="close" size={13} /></button>
      </li>)}</ul>
    </div> : null}
    {hidden > 0 ? <button type="button" className="co-text-button co-digest-more" onClick={() => setAll(true)}>{t('Show {count} more', { count: String(hidden) })}</button> : null}
    {error ? <p className="co-digest-error" role="alert">{error}</p> : null}
  </section>
}
