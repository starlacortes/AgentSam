import type { AgentActionRequest, AutomationView } from '../api/types'

const base = { ownerID: 'owner', language: 'en', createdAt: '2026-11-28T08:00:00Z', updatedAt: '2026-11-30T08:00:00Z', origin: 'panel' as const }

export const pendingAction: AgentActionRequest = {
  id: 'action-1', ownerID: 'owner', conversationID: 'chat-own', kind: 'connectorWrite', title: 'Approve gmail_send', detail: 'Ada requested an external connector write. Review the exact arguments. Nothing has been sent or changed yet.',
  toolName: 'gmail_send', arguments: { raw: '{"to":"team@example.com","subject":"Morning digest"}' }, status: 'pending', createdAt: '2026-12-01T08:00:20Z', expiresAt: '2099-01-01T00:00:00Z',
} as AgentActionRequest

export const digest: AutomationView = {
  automation: {
    ...base, id: 'auto-digest', name: 'Morning digest', prompt: 'Check my inbox and calendar for today and send the team a short digest.',
    schedule: { prompt: 'Check my inbox and calendar for today and send the team a short digest.', intervalMinutes: 1440, language: 'en', createdAt: base.createdAt, nextRunAt: '2026-12-02T08:00:00Z', at: { hour: 8, minute: 0, weekdays: [1, 2, 3, 4, 5] } },
    workspace: 'own', chatID: 'chat-own', projectName: 'Personal', timeZone: 'Europe/Madrid',
    runs: [
      { id: 'run-3', reason: 'schedule', status: 'complete', startedAt: '2026-12-01T08:00:00Z', finishedAt: '2026-12-01T08:00:40Z', chatID: 'chat-own', responseID: 'm3', output: '**3 things today.** Invoice 42 from Acme is due Friday; the design review moved to 15:00; Marta asked for the Q4 numbers. I drafted the digest email and it is waiting for your approval.', files: [] },
      { id: 'run-2', reason: 'manual', status: 'complete', startedAt: '2026-11-30T17:12:00Z', finishedAt: '2026-11-30T17:12:30Z', chatID: 'chat-own', responseID: 'm2', output: 'Nothing urgent in the inbox. Two meetings tomorrow: standup at 9:30 and the client call at 12:00.', files: ['digest-2026-11-30.md'] },
      { id: 'run-1', reason: 'schedule', status: 'skipped', startedAt: '2026-11-28T08:00:00Z', finishedAt: '2026-11-28T08:00:00Z', chatID: 'chat-own', files: [], note: 'Its chat was still busy with another reply.' },
    ],
  },
  chat: { id: 'chat-own', title: 'Morning digest', projectName: 'Personal', archived: false, own: true },
  pending: [pendingAction],
}

export const invoices: AutomationView = {
  automation: {
    ...base, id: 'auto-invoices', name: 'File invoices', prompt: 'Summarize the new invoice email and add it to invoices.csv', origin: 'migrated',
    trigger: { id: 'trig-1', kind: 'gmail', prompt: 'Summarize the new invoice email and add it to invoices.csv', language: 'en', query: 'from:billing@acme.com has:attachment', createdAt: base.createdAt, lastFiredAt: '2026-11-30T14:05:00Z' },
    workspace: 'chat', chatID: 'chat-billing', projectName: 'Billing',
    runs: [{ id: 'run-i1', reason: 'trigger', status: 'complete', startedAt: '2026-11-30T14:05:00Z', finishedAt: '2026-11-30T14:05:50Z', chatID: 'chat-billing', responseID: 'm9', output: 'Added Acme invoice 41 (€1,240.00, due 12 Dec) to invoices.csv.', files: ['invoices.csv'], event: '1 new email matched: From: Acme Billing | Subject: Invoice 41' }],
  },
  chat: { id: 'chat-billing', title: 'Billing inbox', projectName: 'Billing', archived: false, own: false },
  pending: [],
}

export const deployHook: AutomationView = {
  automation: {
    ...base, id: 'auto-hook', name: 'Deploy news', prompt: 'Tell me how the deploy went and flag anything that failed.', offAt: '2026-11-30T10:00:00Z', origin: 'chat',
    trigger: { id: 'trig-2', kind: 'webhook', prompt: 'Tell me how the deploy went and flag anything that failed.', language: 'en', token: 'a'.repeat(64), createdAt: base.createdAt },
    workspace: 'own', chatID: 'chat-hook', projectName: 'Website',
    runs: [{ id: 'run-h1', reason: 'trigger', status: 'failed', startedAt: '2026-11-29T22:10:00Z', finishedAt: '2026-11-29T22:10:20Z', chatID: 'chat-hook', responseID: 'm7', output: 'The model provider did not answer.', files: [] }],
  },
  chat: { id: 'chat-hook', title: 'Deploy news', projectName: 'Website', archived: false, own: true },
  pending: [],
}
