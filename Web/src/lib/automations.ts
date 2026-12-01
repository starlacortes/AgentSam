import type { Automation, AutomationView, ScheduleTime } from '../api/types'
import { intervalLabel } from '../api/types'

type T = (key: string, vars?: Record<string, string | number>) => string

export type AutomationState = 'running' | 'approval' | 'paused' | 'off' | 'on'

/** The one status chip an automation shows, most urgent first. */
export function automationState(view: AutomationView): AutomationState {
  const { automation } = view
  if (view.pending.length) return 'approval'
  if (automation.runs[0]?.status === 'running') return 'running'
  if (automation.schedule?.pausedAt || automation.trigger?.pausedAt) return 'paused'
  if (automation.offAt) return 'off'
  return 'on'
}

export const STATE_LABEL: Record<AutomationState, string> = {
  running: 'Running',
  approval: 'Needs your approval',
  paused: 'Paused',
  off: 'Off',
  on: 'On',
}

/** Short local weekday names, Monday first (1 January 2024 was a Monday). */
export function dayNames(lang: string): string[] {
  const format = new Intl.DateTimeFormat(lang, { weekday: 'short', timeZone: 'UTC' })
  return [0, 1, 2, 3, 4, 5, 6].map((offset) => format.format(new Date(Date.UTC(2024, 0, 1 + offset))))
}

export function clock(at: ScheduleTime): string {
  return `${String(at.hour).padStart(2, '0')}:${String(at.minute).padStart(2, '0')}`
}

/** Days as the server reads them: "every day", or "mon,wed,fri". */
export function daysParam(days: number[]): string {
  const names = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun']
  return days.length === 0 || days.length === 7 ? 'every day' : days.map((day) => names[day - 1]).join(',')
}

/** "Weekdays at 08:00", "Every day at 07:30", "Mon, Wed at 18:00". */
export function timeLabel(at: ScheduleTime, t: T, lang: string): string {
  const days = at.weekdays
  const which = days.length === 0 ? t('Every day')
    : days.join() === '1,2,3,4,5' ? t('Weekdays')
      : days.join() === '6,7' ? t('Weekends')
        : days.map((day) => dayNames(lang)[day - 1]).join(', ')
  return t('{days} at {time}', { days: which, time: clock(at) })
}

/** When it runs, in words. */
export function whenLabel(automation: Automation, t: T, lang: string): string {
  const { schedule, trigger } = automation
  if (schedule?.at) return timeLabel(schedule.at, t, lang)
  if (schedule) return t(intervalLabel(schedule.intervalMinutes))
  if (trigger?.kind === 'gmail') return t('New email matching {query}', { query: trigger.query ?? '' })
  if (trigger?.kind === 'webhook') return t('When its webhook is called')
  return t('Only when you run it')
}

/** The webhook's full private address. */
export function webhookAddress(automation: Automation, origin = window.location.origin): string | null {
  return automation.trigger?.kind === 'webhook' && automation.trigger.token ? `${origin}/api/hooks/${automation.trigger.token}` : null
}

export function timeZoneName(): string | undefined {
  try { return Intl.DateTimeFormat().resolvedOptions().timeZone } catch { return undefined }
}

/** First line of an answer, for the folded history row. */
export function preview(output: string | undefined, length = 160): string {
  const text = (output ?? '').replace(/```[\s\S]*?```/g, ' ').replace(/[#*_>`|]/g, '').replace(/\s+/g, ' ').trim()
  return text.length > length ? `${text.slice(0, length - 1)}…` : text
}

/** Counts the approval cards waiting across every automation. */
export function waitingApprovals(views: AutomationView[]): number {
  return views.reduce((sum, view) => sum + view.pending.length, 0)
}
