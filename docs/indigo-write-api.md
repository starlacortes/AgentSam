# Indigo write API for Ada (spec for the Indigo side)

Status: 2026-12-30. Ada's first proposal, revised after the Indigo project's review. The Indigo
project's final contract (`ada-access/indigo-write-api-final.md` in that project, built in web-maloon
PR 18) wins wherever the two differ; this file records what Ada's tools send. Ada's side is built
against this contract and stays switched off until the Indigo side ships and the tokens are set. Before
the write token is set, Indigo fixes its Jobs-page time zone bug.

Indigo is Maloon's field app (`Malooncleaningservice/web-maloon`, `app/maloon-app`, SvelteKit + Prisma on
Railway). Today Ada can only read it, through `GET /api/integrations/agentsam/snapshot` and the
`AGENTSAM_INTEGRATION_TOKEN` service token (`src/lib/integration-auth.ts`). This spec adds a small,
separately authorized set of changes Ada may make, and an audit log of every one.

## Goals and limits

- Ada can do six things: create a job, update a job, assign a worker to a job, create a quote **in draft
  status** (with her own prices where needed), add a service to the saved price list, and change or
  retire one. Nothing else: no deletes, no unassigning, no completing jobs, no sending quotes, no worker,
  client, user, photo or W-9 changes.
- Every change on the Ada side is approved by a person on an approval card, and only runs while an Ada
  admin has "Allow Indigo changes" switched on. Indigo must still enforce everything below itself and must
  never trust Ada for authorization, totals, or validation.
- Every change, applied or refused, is written to an append-only audit log in Indigo.
- These endpoints never send anything to customers or workers (no email, SMS or notification) in v1.

## Authentication

- A **new** token, `AGENTSAM_INTEGRATION_WRITE_TOKEN`, used only for the write endpoints. It is a
  separate `Integration` in `integration-auth.ts`, for example:

  ```ts
  export const AGENTSAM_WRITE: Integration = {
    name: 'agentsam-write',
    tokenEnv: 'AGENTSAM_INTEGRATION_WRITE_TOKEN',
    paths: [
      '/api/integrations/agentsam/write/status',
      '/api/integrations/agentsam/jobs/create',
      '/api/integrations/agentsam/jobs/update',
      '/api/integrations/agentsam/jobs/assign',
      '/api/integrations/agentsam/quotes/create-draft',
    ],
    maxPerMinute: 20,
  };
  ```

- Same rules as the read token: at least 32 characters, `Authorization: Bearer <token>`, constant-time
  compare, no variable means 503 `not_configured`. Generate it with `openssl rand -hex 32`. Never log it.
- The **read token must not work** on the write paths (answer 401), and the write token must not work on
  the snapshot or on any staff (cookie) route. Keep the paths exact-match, as `isIntegrationPath` does
  today; that is why ids travel in the body, not in the URL.
- Rotation: optionally accept `AGENTSAM_INTEGRATION_WRITE_TOKEN_NEXT` as a second valid value while Ada
  is switched over.
- On Ada's server the same value is set as `AGENTSAM_MALOON_WRITE_TOKEN` (next to the existing
  `AGENTSAM_MALOON_URL` and `AGENTSAM_MALOON_TOKEN`).

## Common request rules

Every write is `POST` with a JSON body (at most 32 KB). Write paths also include
`/api/integrations/agentsam/services/create` and `/api/integrations/agentsam/services/update`.

| Header | Required | Meaning |
| --- | --- | --- |
| `Authorization: Bearer <write token>` | yes | |
| `Idempotency-Key` | yes, unless `dryRun` | 8 to 128 characters. Ada sends its approval id. |
| `X-AgentSam-Approval` | no | Ada's approval id, stored in the audit log. |

Body fields on every write:

- `reason` (string, required, 1 to 500 characters): why Ada is making the change, in the approving
  person's terms. Stored in the audit log.
- `dryRun` (boolean, default false): validate everything exactly as a real call would, including the
  schedule conflict and availability checks, and return what would change, **without writing anything**.
  Ada calls this before asking for approval. Dry runs are not written to the audit table (log them with
  `logIntegrationCall` only).
- Unknown fields are rejected with 422 (`unknown_field`), so a typo never silently does nothing.

Dates and time zone: `scheduledDate` is ISO 8601. A value with an offset (`2027-01-04T09:00:00-06:00`)
is taken as is; a value without one (`2027-01-04T09:00`) is read in `AGENTSAM_BUSINESS_TIMEZONE`. A date
only (`2027-01-04`) means that local day with no time, and local midnight also means "no time". All
same-day, two-hour and availability checks run in `AGENTSAM_BUSINESS_TIMEZONE`. If that variable is
missing or not a valid IANA zone, every write answers 503 `not_configured`.

Idempotency: store the key with a hash of the body. Keys never expire, and only an **applied** change
uses one up. The same key and the same body returns the stored response with `"replayed": true` and
changes nothing; the same key with a different body is 409 `idempotency_conflict`. A refused or failed
call does not use up its key, so it can be retried with the same key and body. `reason` is part of the
body, so a retry sends the same reason.

## Responses

Success (`201` for creates, `200` for updates and dry runs):

```json
{
  "ok": true,
  "dryRun": false,
  "replayed": false,
  "changeId": "clx…",
  "action": "job.update",
  "entity": { "type": "job", "id": "clx…" },
  "before": { "scheduledDate": "2027-01-04T09:00:00-06:00" },
  "after":  { "scheduledDate": "2027-01-05T09:00:00-06:00" },
  "warnings": []
}
```

- `before` and `after` hold only the fields the call touched, from the allowlists below. Address and
  notes are never echoed: they appear only as `{ "changed": true }` (in responses, dry runs and
  `/changes`). Never return contact details (phone, email), W-9 data, photos or password/session data.
  `changeId` is the audit row (absent on dry runs).
- Every response about a job (dry runs included) carries the job's `updatedAt` as exact UTC with
  milliseconds (`2027-01-04T15:00:00.123Z`), which Ada sends back as `expectedUpdatedAt`.
- `warnings` is for things that are allowed but worth saying, for example "job has no workers assigned".

Errors use one shape:

```json
{ "ok": false, "error": { "code": "schedule_conflict", "message": "Worker already assigned to another job on this date", "field": "workerId" } }
```

| Status | Codes |
| --- | --- |
| 401 | `unauthorized` (missing, wrong, or read token) |
| 404 | `not_found` (job, worker, client, quote or line item id) |
| 409 | `schedule_conflict`, `not_available`, `already_assigned`, `stale`, `invalid_transition`, `idempotency_conflict`, `duplicate` (service name) |
| 413 | `too_large` |
| 422 | `validation`, `unknown_field` |
| 429 | `rate_limited` (with `Retry-After`) |
| 503 | `not_configured` |

Messages are short, plain English, and safe to show the approving person. No stack traces or SQL.
Conflict errors (`schedule_conflict`, `not_available`) return the code, the conflicting `jobId` and its
time, never the other client's name.

## Endpoints

### `GET /api/integrations/agentsam/write/status`

Lets Ada's "Test connection" check the write token. Returns
`{ "ok": true, "actions": ["job.create", "job.update", "job.assign", "quote.createDraft"] }`.

### `POST /api/integrations/agentsam/jobs/create` (`job.create`)

| Field | Type | Rules |
| --- | --- | --- |
| `clientId` | string | optional; must exist. Fills `clientName`, and `address` when not given, like `POST /api/jobs`. |
| `clientName` | string | required without `clientId`, 1 to 200 characters |
| `address` | string | required unless the client has one; geocode it as `POST /api/jobs` does (soft fail) |
| `scheduledDate` | string | optional |
| `total` | number | optional, 0 to 100000 |
| `notes` | string | optional, at most 2000 characters |

Status is always `pending`. Converting a quote into a job is not part of v1 (no `quoteId`). Recurring jobs, `clientPhone` and `clientEmail` are not accepted in v1
(staff add them in Indigo), which keeps contact details out of Ada's AI provider.

### `POST /api/integrations/agentsam/jobs/update` (`job.update`)

| Field | Type | Rules |
| --- | --- | --- |
| `jobId` | string | required |
| `scheduledDate` | string or null | null clears the date |
| `address` | string | re-geocode as `PATCH /api/jobs/[id]` does |
| `total` | number | 0 to 100000 |
| `notesAppend` | string | appended to the notes on a new line, at most 2000 characters. Ada never replaces notes. |
| `status` | string | only `pending`, `in_progress` or `cancelled`, and only where `VALID_STATUS_TRANSITIONS` allows it. Not `completed`: completion stays with the field team. |
| `expectedUpdatedAt` | string | required (optional on a dry run); if the job's `updatedAt` differs, answer 409 `stale` |

At least one change is required. When `scheduledDate` changes, assignments whose date matched the job's
old date move with it; other assignments stay where they are, with one warning each. Re-run the conflict
and availability checks for each moved assignment and return failures as warnings (they do not block the
reschedule).

### `POST /api/integrations/agentsam/jobs/assign` (`job.assign`)

| Field | Type | Rules |
| --- | --- | --- |
| `jobId` | string | required; job must not be `completed` or `cancelled` |
| `workerId` | string | required; worker must be `active` |
| `scheduledDate` | string | optional; defaults to the job's date, as today |
| `expectedUpdatedAt` | string | the job's `updatedAt`; required (optional on a dry run); 409 `stale` if it differs |

Run exactly the checks `POST /api/jobs/[id]/assign` runs today (same-day conflict, the two-hour window,
weekly availability). Move that logic into a shared function in `$lib/server` so the staff route and this
route cannot drift. A second assignment of the same worker to the same job is 409 `already_assigned`.
The 409 body may name the conflicting job's client name and time, as the staff route does.

### `POST /api/integrations/agentsam/quotes/create-draft` (`quote.createDraft`)

| Field | Type | Rules |
| --- | --- | --- |
| `clientId` | string | optional; must exist |
| `clientName` | string | required without `clientId` |
| `address` | string | optional |
| `squareFootage` | number | optional, 0 to 1000000 |
| `ratePerSqFt` | number | optional, 0 to 100; default as the model (0.15) |
| `workerCount` | integer | optional, 1 to 50 |
| `notes` | string | optional, at most 2000 characters |
| `lineItems` | array | optional, at most 50: `{ lineItemId?, name?, price?, size?, quantity? }`. With `lineItemId`, take the name from the catalog `LineItem` (which must be active) and its price (by `size` when `hasSizeMod`) unless `price` is also sent, which overrides it; `name` together with `lineItemId` is refused. Without `lineItemId`, `name` (at most 180 characters) and `price` are required. `quantity` 1 to 100, default 1. |
| `addons` | array | optional, at most 20: `{ name, price }` |

The quote is always created with status `draft`, and `total` is always computed by Indigo as
`squareFootage × ratePerSqFt + Σ(unit price × quantity) + Σ(add-on prices)`, rounded to cents. Do not
copy the quote screen's formula, which counts quantity twice. A catalog item with `hasSizeMod` and no
`size`, or a size with no price, is 422. A `total` from Ada is rejected (`unknown_field`).

star decided (2026-12-30) that Ada may set job totals and custom prices on quote items, each change still
approved on a card. The quote itself is always a draft.

### `POST /api/integrations/agentsam/services/create` (`service.create`)

| Field | Type | Rules |
| --- | --- | --- |
| `name` | string | required, 1 to 191 characters; an active service with the same name is 409 `duplicate` |
| `description` | string | optional, at most 191 characters |
| `price` | number | required, 0 to 100000 |
| `priceBySize` | object | optional `{ small, medium, large }`, all three required, each 0 to 100000 |

Created active. `entity.type` is `service`.

### `POST /api/integrations/agentsam/services/update` (`service.update`)

| Field | Type | Rules |
| --- | --- | --- |
| `serviceId` | string | required |
| `expectedUpdatedAt` | string | required (optional on a dry run); 409 `stale` if the service changed |
| `name` | string | 1 to 191 characters; 409 `duplicate` as above |
| `description` | string or null | null clears it |
| `price` | number | 0 to 100000 |
| `priceBySize` | object or null | as above; null means one price for every size |
| `active` | boolean | false retires the service, true restores it |

At least one change is required. No delete. Price list changes never alter existing quotes. Snapshot
services gain `updatedAt` and stay active-only. Nothing is sent to
the client. Sending stays a staff action in Indigo.

## Audit log

New Prisma model, written in the **same transaction** as the change it records:

```prisma
model AgentChange {
  id             String   @id @default(cuid())
  createdAt      DateTime @default(now())
  integration    String   // "agentsam"
  action         String   // job.create, job.update, job.assign, quote.createDraft
  entityType     String   // job, assignment, quote
  entityId       String?
  outcome        String   // applied, rejected, failed
  errorCode      String?
  reason         String   @db.Text
  idempotencyKey String   @unique
  approvalId     String?
  requestHash    String
  request        Json     // the validated, allowlisted body
  before         Json?
  after          Json?

  @@index([createdAt])
  @@index([entityType, entityId])
}
```

- Append-only: no update or delete route, and no code path that edits or removes rows. Keep rows at least
  one year.
- Refused calls (4xx after authentication) are recorded with `outcome: "rejected"` and the error code;
  server errors with `failed`. Unauthenticated calls are not recorded here (only in the call log).
- A read-only admin page, for example `/admin/ada-changes`, lists the newest first: time, action, entity
  link, reason, outcome. Staff can see exactly what Ada changed and undo it by hand.
- Add `GET /api/integrations/agentsam/changes?limit=50&since=<ISO>` to the **read** integration's
  paths (read token), returning the same columns minus `request`, newest first, `limit` at most 200, so
  Ada can tell people what it changed recently.

## Snapshot additions (small, same read token)

So Ada can name the right records before changing them, add to each snapshot job `updatedAt` (exact UTC
with milliseconds) and to each assignment its `id`. Bump nothing else; `schemaVersion` stays 1 because the additions are optional.

## Tests to add on the Indigo side

- Each write path: 401 with no token, with the read token, and with a wrong token; 503 with no variable.
- The write token is refused on `/api/integrations/agentsam/snapshot` and on a staff route.
- Dry run writes nothing (row counts unchanged) and returns the same validation errors as a real call.
- Idempotency: replay returns `replayed: true` and no second row; a changed body is 409; a refused call
  can be retried with the same key.
- Missing or invalid `AGENTSAM_BUSINESS_TIMEZONE` makes every write 503.
- Rescheduling moves the assignments on the old date and warns for the others.
- Quote total matches the formula above, with quantity counted once.
- `job.assign` returns the same 409s as the staff route for a same-day conflict, the two-hour window,
  and outside availability.
- `quote.createDraft` ignores any total from Ada (422) and always creates `draft`.
- Every applied or rejected call leaves exactly one `AgentChange` row; a failed transaction leaves no
  half-written change.

## What Ada does with this (for reference)

- Tools: `indigo_snapshot` and `indigo_changes` (read), `indigo_preview` (dry run, no approval), and
  `indigo_create_job`, `indigo_update_job`, `indigo_assign_worker`, `indigo_create_quote_draft`,
  `indigo_create_service`, `indigo_update_service` (each one on an approval card).
- The write tools are only offered when "Allow Indigo changes" is on (off by default) and
  `AGENTSAM_MALOON_WRITE_TOKEN` is set. Approved changes are also recorded in Ada's own audit log.
- Ada sends its approval id as the `Idempotency-Key`, so an approved card runs at most once in Indigo.
- Ada previews `indigo_update_job` and `indigo_assign_worker` first and sends the `updatedAt` from the
  preview as `expectedUpdatedAt`.
