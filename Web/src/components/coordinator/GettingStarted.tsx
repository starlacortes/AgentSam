import { Link } from 'react-router-dom'
import { useI18n } from '../../i18n'
import { Icon } from './Icon'

export interface SetupStep {
  id: 'key' | 'service' | 'alerts'
  done: boolean
  /** Left out when this person cannot do the step themselves (a member cannot add a key). */
  to?: string
}

const copy: Record<SetupStep['id'], { title: string; detail: string }> = {
  key: { title: 'Add a model key', detail: 'Ada needs one to think and answer.' },
  service: { title: 'Connect a service', detail: 'Gmail, Google Ads, GitHub or Cloudflare, so Ada can work with your accounts.' },
  alerts: { title: 'Turn on alerts', detail: 'Get a notification when Ada needs your approval.' },
}

function Steps({ steps }: { steps: SetupStep[] }) {
  const { t } = useI18n()
  return <ol>{steps.map((step) => {
    const body = <><span className="co-setup-mark" aria-hidden="true">{step.done ? <Icon name="check" size={12} /> : null}</span><span className="co-setup-text"><b>{t(copy[step.id].title)}</b><small>{step.id === 'key' && !step.to && !step.done ? t('Ask an admin to add one.') : t(copy[step.id].detail)}</small></span>{!step.done && step.to ? <Icon name="chevron" size={14} /> : null}</>
    return <li key={step.id} className={step.done ? 'done' : ''}>{!step.done && step.to ? <Link to={step.to}>{body}</Link> : <div>{body}</div>}{step.done ? <span className="co-setup-sr">{t('Done')}</span> : null}</li>
  })}</ol>
}

/** The three things worth setting up first, as a card. */
export function GettingStarted({ steps, onDismiss }: { steps: SetupStep[]; onDismiss: () => void }) {
  const { t } = useI18n()
  const done = steps.filter((step) => step.done).length
  return <section className="co-setup" aria-label={t('Getting started')}>
    <header><b>{t('Getting started')}</b><span>{t('{done} of {total} done', { done, total: steps.length })}</span><button type="button" className="co-icon-button" aria-label={t('Hide getting started')} title={t('Hide getting started')} onClick={onDismiss}><Icon name="close" size={14} /></button></header>
    <Steps steps={steps} />
  </section>
}

/** Getting started in the sidebar, folded to one row, so the new chat stays a plain chat.
 *  It opens by itself while nothing is done yet (a brand-new account), and goes away once every step is done or hidden. */
export function SidebarSetup({ steps, onDismiss, onNavigate }: { steps: SetupStep[]; onDismiss: () => void; onNavigate?: () => void }) {
  const { t } = useI18n()
  const done = steps.filter((step) => step.done).length
  return <details className="co-side-setup" open={done === 0} onClick={(event) => { if ((event.target as HTMLElement).closest('a')) onNavigate?.() }}>
    <summary><span className="co-side-setup-count" aria-hidden="true">{done}/{steps.length}</span><span className="co-side-setup-title"><b>{t('Getting started')}</b><small>{t('{done} of {total} done', { done, total: steps.length })}</small></span><Icon name="chevron" size={13} /></summary>
    <div className="co-setup">
      <Steps steps={steps} />
      <button type="button" className="co-text-button co-side-setup-hide" onClick={onDismiss}>{t('Hide getting started')}</button>
    </div>
  </details>
}
