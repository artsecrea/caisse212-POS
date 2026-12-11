# Expenses (contract, 2026-12-08)

Status (2026-12-08):

- **Backend:** built in bms as migration `V214_14__expenses.sql`, with ExpenseIT 7/7 green. It is not committed and not deployed. It sits in the working tree of branch `feature/agenda-staff-helper`, mixed with other uncommitted work.
- **POS:** built at schema v68. It is uncommitted and has never been run against the live backend.
- **Hub:** not started. Its notes are in the backend repo, `docs/expenses-v2-notes.md`.

## As built: differences from the contract below

Reported by the backend session. Its full write-up is `docs/expenses-backend.md` in bms.

1. **Back-office tokens:** they follow bms naming: `expenses:read`, `expenses:cancel`, `expense_categories:read`, `expense_categories:manage`.
2. **Same version after a back-office cancel:** the back office cancelled, then the till sends an edit with the **same** version. The server answers `STALE`, not `UUID_CONFLICT`. Cancel always wins.
3. **First sight of an unknown uuid:** it is never rejected for `Z_CLOSED`, whatever its version. It is stored and flagged `CHANGED_AFTER_Z_CLOSE`.
   - A change time that is missing counts as after the close.
   - Till times are read in the tenant timezone.
   - The Z close time is `z_closed_at`, else `ended_at` of the closing session.
4. **Single PUT and Z_CLOSED:** the single `PUT` answers `Z_CLOSED` with 409, the same status as `UUID_CONFLICT`. The till parks both.
5. **Missing userId:** a `userId` of null is accepted and flagged `UNKNOWN_USER`. The lost-permission flag checks:
   - `userId` on create;
   - `updatedBy` on update;
   - `canceledBy` on cancel.
6. **Frozen fields:** `sessionCode`, `zDay`, `userId` and `createdAtClient` are frozen at the first version the server sees.
   - A first sight at a version above 1, or already `CANCELED`, is created directly at that version.
7. **Session-close email:** the payload carries an optional `expenses` block: `{total, count, byCategory:[{categoryId, categoryName, count, amount}], canceledCount, canceledTotal}`. The POS sends it, because the email can go out before the expenses have synced.
8. **Back-office cancel:** `POST /api/expenses/{id}/cancel {reason}`, which answers 409 `ALREADY_CANCELED`. The history is at `GET /api/expenses/{id}/history`.
9. **Read-only field:** the server adds `canceledSource` (`POS` or `BACK_OFFICE`) to its responses and ignores it on a push.
10. **Request limits and filters**
    - A bulk push of more than 200 items is refused with 400 `BATCH_TOO_LARGE`.
    - `PUT` with a body uuid that differs from the path answers 400 `UUID_MISMATCH`.
    - `GET /pos/expenses` needs `sessionCode` or `zDay` (400 `FILTER_REQUIRED`) and returns the oldest first.
11. **Error codes**
    - `REJECTED`: `INVALID_UUID`, `INVALID_VERSION`, `INVALID_STATUS`, `AMOUNT_REQUIRED`, `INVALID_AMOUNT`, `NOTE_REQUIRED`, `NOTE_TOO_LONG`, `SESSION_REQUIRED`, `CANCEL_REASON_REQUIRED`, `CANCEL_REASON_TOO_LONG`, `CANCELED_BY_REQUIRED`, `CANCELED_AT_REQUIRED`, `SESSION_WRONG_BUSINESS`, `USER_NOT_IN_BUSINESS`, `UUID_CONFLICT`, `Z_CLOSED`.
    - `RETRY`: `SESSION_NOT_FOUND` and `INTERNAL_ERROR` (503 on the single PUT).

## POS as built (schema v68)

- **Data:** the `expenses` and `expense_categories` tables, in `lib/data/database/tables/expense_table.dart`.
- **Services**
  - `lib/services/expense_service.dart`: entry rules, version bumps, the closed-Z lock, the wire format and `ExpenseSummary`.
  - `lib/services/expense_sync.dart`: per-item result handling and the pull.
  - Wired into `DataSyncService` (`syncExpensesBulk`, `syncExpenseCategories`, `refreshExpense`), into the sync job after sessions, into the exit flush, and into the SSE commands `expense_categories_updated` and `expense_updated`.
- **Screens**
  - The **Expense** toolbar button (`showExpenseButton`, key `expense`, after `cashDrawer`).
  - `lib/presentation/widgets/expense_dialog.dart`: the entry and modify form, the shift/Z list, and the cancel reason prompt.
- **Printing:** `PrintingService.printExpenseSlip`. The slip prints, and the drawer opens on a new expense, on a cancel, and on a modify that changes the amount.
- **X and Z**
  - Expenses come off expected cash in `SessionSummary`, `SessionSummaryReport` and `CashReportSections.cash`.
  - A new Expenses band (`ZReportSection.expenses`) prints the per-category lines and a cancelled line.
  - Expenses also appear on the close-dialog line, in the session `details` (`cash.expenses`), in the admin notification (`expensesTotal`) and in the email `expenses` block.
- **Tests:** `test/expense_test.dart`.

## What an expense is

- Cash a cashier takes **out of the drawer** to pay for something: a delivery, bread, a plumber. It is recorded at the till, offline included.
- **Always drawer cash.** An active expense lowers the expected cash in the X and the Z exactly like a pay-out does, so the count is not short.
- **A new entity, not a cash movement.** Cash movements (`/pos/cash-movements`, PAY_IN / PAY_OUT) stay as they are, for float top-ups and bank drops. An expense is never also sent as a cash movement, so nothing is counted twice.
- **It belongs to a shift and a Z, like an order.**
  - It is attached to the session (shift) that was open on the till when it was entered (`sessionCode`), and through that session to its Z (terminal, zDay, zSeq).
  - Editing or cancelling it later never moves it to another session or Z.
  - Lists and reports filter expenses by session and by Z, as they do orders.
- Fields the cashier fills in:
  - an **amount** (> 0);
  - a **category**, or **Uncategorized** (`categoryId = null`);
  - a **note**. It is required: it must not be empty once the spaces are trimmed. The cashier sees only this text: there is no human-facing expense code or number.
- **Identity: a uuid (v7), created on the till the moment the expense is entered**, before any network call, and never changed. It is the idempotency key everywhere (till, hub, cloud). The server never assigns the identity of an expense.

## Lifecycle: create, modify, cancel

- **Status:** `ACTIVE` or `CANCELED`.
  - Cancelling is the only way an expense goes away. Nothing is ever hard-deleted, on the till or on the server.
  - A cancelled expense stays visible in lists and reports, marked as cancelled.
- **Modify** (`pos:expense:update`): changes the amount, category or note of an ACTIVE expense.
  - The note must still be non-empty.
  - Each modification records who made it and when.
- **Cancel** (`pos:expense:cancel`): sets `CANCELED`.
  - A **cancel reason** is required (non-empty after trim).
  - The till records who cancelled and when.
  - A cancelled expense cannot be modified or un-cancelled.
- **Version:** an integer that starts at 1 and goes up by 1 with every modification or cancellation on the till. It is how the server orders the changes it receives, offline included (see sync).
- **Locked once its Z is closed.** The till refuses to modify or cancel an expense whose Z is closed. The back office can still cancel one.
- **Back-office cancel is the same cancel:** it sets `CANCELED` with a reason and bumps the version. The till picks it up (see "Back-office changes reach the till").

## Permissions

| Token | Where | Gates |
|---|---|---|
| `pos:expense:create` | POS | The Expense button and dialog, writing to the local queue, and the sync call. |
| `pos:expense:view` | POS | The expenses list of a shift or Z, and reprinting a slip. |
| `pos:expense:update` | POS | Modifying an expense (amount, category, note). ⚠️ *Anti-fraud: lowering an amount afterwards hides cash. Give it to managers.* |
| `pos:expense:cancel` | POS | Cancelling an expense. ⚠️ *Anti-fraud: give it to managers.* |
| (back-office tokens, named to match bms RBAC, for example `admin:expense-category:manage` and `admin:expense:cancel`) | Back office | Creating, renaming, reordering and archiving categories, and cancelling expenses. |

- Suggested seeds:
  - POS_ADMIN and POS_SUPERVISOR: all four `pos:expense:*` tokens.
  - POS_CASHIER: `create` and `view`, assignable per role.
- `pos:*`, `pos:expense:*` and `type: admin` grant them, as for every `pos:` token.
- Add all four tokens to the token catalogue (`docs/permissions.md` §5) **and seed them before the POS ships**. Otherwise non-admins are locked out, as happened with `pos:z:*`.
- When the user lacks the token, the till hides or disables the action. An admin-PIN override is **not** in v1.

## Backend to-do (bms)

1. **Schema**
   - `expense_categories`: `id`, `business_id`, `name` (1–60), `sort_order`, `active` (archive flag), `created_at`, `updated_at`. Never hard-delete a category that an expense uses; archive it.
   - `expenses`:
     - `uuid` (PK or unique; the idempotency key), `business_id`, `tenant_id`, `terminal_id` (from `X-POS-Name`);
     - `session_code`, `z_day` (date), and the Z link the server derives from the session (as for orders);
     - `user_id` (who created it);
     - `amount` (numeric, > 0, 2 decimals);
     - `category_id` (nullable FK) and `category_name` (a snapshot of the name the cashier saw, so reports still read correctly after a rename or delete);
     - `note` (1–500 after trim);
     - `status` (`ACTIVE` or `CANCELED`) and `version` (int);
     - `updated_by` and `updated_at_client`;
     - `canceled_by`, `canceled_at_client`, `cancel_reason`, `canceled_source` (`POS` or `BACK_OFFICE`);
     - `created_at_client` (as the till sent it), `received_at` (server time of the first accept) and `updated_at` (server time of the last change);
     - `flags` (see the permission rule below).
   - Optional but recommended: an `expense_history` table with one row per received version (version, who, when, the old and new amount/category/note, status). It is the audit trail of edits, for the back office.
2. **Permissions:** add the four `pos:expense:*` tokens to the catalogue and the role seeds, and add the back-office tokens to the back-office RBAC.
3. **Category endpoints**
   - `GET /pos/expense-categories` → `[{id, name, sortOrder, active}]`. Return **archived ones too** (`active: false`): the till shows only active ones, but needs the rest to label queued expenses.
   - Back-office CRUD: create, rename, reorder, archive and unarchive. No hard delete once used.
   - SSE pos-command `expense_categories_updated` after any change, so tills refetch (same as `order_tags_updated`).
4. **Single push:** `PUT /pos/expenses/{uuid}`, with the full current state of one expense (the item body below). It is an idempotent upsert by uuid and version.
   - 201: created.
   - 200 with a `status` from the table below (`DUPLICATE`, `UPDATED` or `STALE`).
   - 409 `UUID_CONFLICT`: same uuid and same version, but different content. First write wins.
   - 400: validation failure, with `{code, message}`.
   - 404 `SESSION_NOT_FOUND`: the session isn't on the server yet. The till retries later.
   - 423: the account is disabled (the existing rule).
5. **Bulk push (the main path):** `POST /pos/expenses/bulk {"expenses": [ ... ]}`. At most 200 items (the till sends 50).
   - It **must answer per item and must not roll the whole batch back** because one item is bad:
     ```json
     {"results": [
       {"uuid": "0193…", "status": "CREATED",  "version": 1},
       {"uuid": "0193…", "status": "UPDATED",  "version": 3},
       {"uuid": "0193…", "status": "DUPLICATE","version": 2},
       {"uuid": "0193…", "status": "STALE",    "version": 4, "expense": { "…server's current state…" }},
       {"uuid": "0193…", "status": "RETRY",    "error": {"code": "SESSION_NOT_FOUND", "message": "…"}},
       {"uuid": "0193…", "status": "REJECTED", "error": {"code": "NOTE_REQUIRED", "message": "…"}}
     ]}
     ```

     | status | When | Till does |
     |---|---|---|
     | `CREATED` | new uuid | marks it synced |
     | `UPDATED` | the version sent is higher than the server's; the server stored it | marks it synced |
     | `DUPLICATE` | same uuid, same version, same content (a resend) | marks it synced |
     | `STALE` | the version sent is **lower** than the server's (for example the back office cancelled it meanwhile); the server keeps its own state and returns it in `expense` | replaces its local copy with the server's, then marks it synced |
     | `RETRY` | a temporary problem (session not pushed yet) | keeps the item and sends it again later |
     | `REJECTED` | permanent (validation) | parks the item with the message and stops re-sending it |

   - An item **missing** from `results` counts as not acknowledged and is retried.
   - A 5xx or a transport failure means nothing was acknowledged; the whole batch is retried.
   - **A cancel always wins over an edit.** When the server already holds `CANCELED` and receives a higher-version `ACTIVE` edit, it keeps it cancelled and answers `STALE` with its state.
6. **Item body** (single and bulk). It is always the **full current state**, never a delta:
   ```json
   {
     "uuid": "0193a3c2-…",
     "version": 2,
     "status": "ACTIVE",
     "amount": 45.50,
     "categoryId": 12,
     "categoryName": "Boulangerie",
     "note": "Pain pour le service du midi",
     "sessionCode": "S-…",
     "zDay": "2026-12-08",
     "userId": 7,
     "createdAtClient": "2026-12-08T13:04:22.118",
     "updatedBy": 7,
     "updatedAtClient": "2026-12-08T13:10:02.511",
     "canceledBy": null,
     "canceledAtClient": null,
     "cancelReason": null
   }
   ```
   - `categoryId` is `null` for Uncategorized. When it is null, `categoryName` is null too.
   - `zDay` is `yyyy-MM-dd` only (see the zDay rule: a datetime-shaped zDay is silently nulled).
   - All `…AtClient` fields are local wall-clock time with no offset, like every other till datetime.
   - `sessionCode`, `zDay`, `userId` and `createdAtClient` never change after version 1. The server ignores changes to them in a later version.
7. **Validation**
   - `amount` > 0 with at most 2 decimals.
   - `note` is not empty after trim, and at most 500 characters.
   - When `status` is `CANCELED`: `cancelReason` is not empty, and `canceledBy` and `canceledAtClient` are set.
   - `uuid` is a valid uuid, and `version` ≥ 1.
   - `sessionCode` belongs to this terminal's business.
8. **Stale categories never fail an expense:**
   - **Archived** category: accept it and keep the link.
   - **Unknown or deleted** id: accept it, set `category_id = null`, and keep `categoryName`.
   - Neither case is `REJECTED`: the cash has already left the drawer.
9. **Permission at sync time:** an expense may be synced hours after it was entered, and the user's rights may have changed in between. The till checks the token when the action is taken.
   - The server should **accept** a change whose user no longer holds the token, and flag it for back-office review (`flags: ["USER_LACKS_PERMISSION"]`).
   - Rejecting it would erase a record of money that really moved.
   - **Reject** only when the user doesn't belong to this business.
10. **Closed Z:** the server accepts changes to an expense of a closed Z only from the back office. A till change that arrives for an expense whose Z the server already holds as closed is accepted only if the till made it **before** the close (compare `updatedAtClient` / `canceledAtClient` with the Z close time). Otherwise it is `REJECTED` with `Z_CLOSED`.
11. **Back-office changes reach the till**
    - After a back-office cancel, send the SSE pos-command `expense_updated {"uuid": "…", "version": n}` to the terminal that owns the expense.
    - `GET /pos/expenses/{uuid}` returns the current state, in the item body shape.
    - `GET /pos/expenses?sessionCode=…` (and `?zDay=…`) lists one shift's or one day's expenses of this terminal. The till uses it to catch up after missing an SSE.
12. **X/Z**
    - The server's expected-cash formula becomes "open + cash sales − refunds − pay-outs + pay-ins − **active expenses**", over the session or the Z.
    - Add an "Expenses" section to the server-side X/Z and to the session-close email report: the total, the per-category breakdown, and the count and total of cancelled ones on their own line.
13. **Back office**
    - An expenses list filtered by Z, session (shift), day, terminal, cashier, category and status, with the flagged ones visible.
    - Cancel with a reason, and the edit history from `expense_history`.
    - CSV export.

## Hub to-do (`pos-hub-ready`, Go hub)

1. **Ids:** an expense keeps the **uuid the till created**. This is a deliberate exception to "in hub mode the till mints no ids": a uuid is not a counter, so two tills can never collide, and the till needs it to record an expense offline. The hub still mints nothing else for expenses, and the till keeps the version.
2. **Categories:** the hub mirrors `GET /pos/expense-categories` read-only (design §8.1), refetches on `expense_categories_updated`, and serves the list to its tills. It never creates a category.
3. **Till API:** the same item body, version rules and per-item results as the cloud (`PUT /expenses/{uuid}`, `POST /expenses/bulk`, `GET /expenses/{uuid}`, `GET /expenses?sessionCode=…`). The hub stores the expense in Postgres and answers once it is saved. A till then treats the hub's acknowledgement as final.
4. **Cloud mirror:**
   - The hub forwards expenses to `POST /pos/expenses/bulk` with the **same uuids and versions**, using the same per-item rules.
   - It relays the cloud's `expense_updated` (a back-office cancel) to the till.
5. **X/Z:** the hub's expected cash and its X/Z figures subtract active expenses. Add a golden case to `test/golden/` (generated from the Dart rule) before porting it to Go.
6. **Visibility:**
   - The hub's X/Z and session reports show the expenses section.
   - A read-only list of the shop's expenses (Z, shift, cashier, category, status) for the manager screen.
7. **Standalone is unchanged:** a till with no hub talks to the cloud directly, as below.

## POS to-do (after the backend)

- **Schema v68**
  - An `expenses` table with these columns:
    - `uuid` (unique), the item fields above and `sessionId`;
    - `syncState` (`PENDING`, `SYNCED` or `REJECTED`), `lastError` and `attempts`.
  - An `expense_categories` cache (server id, name, sortOrder, active), replaced whole on every fetch.
- **`ExpenseService`:** `record`, `modify` and `cancel`.
  - Each method checks its own token; it doesn't trust the button alone.
  - Each refuses an expense of a closed Z, writes an activity log entry, bumps the version and sets `syncState = PENDING`.
  - `record` creates the uuid (v7) before the insert. It needs an open session (for `sessionCode` and `zDay`).
- **Main screen button:** an **Expense** button on the POS toolbar. It gets its own setting `showExpenseButton` and toolbar key `expense`, like the other action buttons, and is added to saved button orders by migration. It is hidden when the user lacks `pos:expense:create`.
- **Expense dialog:**
  - an amount on the keypad;
  - active categories plus **Uncategorized**;
  - a required note, with an error under the field when it is blank.
- **Expenses list** (`pos:expense:view`): for the current shift, a chosen session or a Z, opened from the Expense button and from the session/Z screens.
  - It shows each expense's time, cashier, category, note, amount and status, and the shift total.
  - Its row actions are Modify (`pos:expense:update`), Cancel with a required reason (`pos:expense:cancel`) and Reprint.
  - Modify and Cancel are hidden when the expense's Z is closed.
- **Printing:** the receipt printer prints a slip.
  - On save: the business header, "EXPENSE", the date and time, the cashier, the category (or Uncategorized), the note, the amount, and a signature line for whoever receives the cash. The cash drawer opens.
  - On modify: the same slip, marked "EXPENSE MODIFIED", showing the old and new amount.
  - On cancel: an "EXPENSE CANCELED" slip with the reason. The drawer opens, because the cash goes back in.
  - Reprint is available from the list.
- **Sync**
  - The sync job sends `POST /pos/expenses/bulk` in batches of 50, after the session push.
  - `CREATED`, `UPDATED` and `DUPLICATE` mark the expense synced. `STALE` replaces the local copy with the server's.
  - `RETRY` items and missing items are kept. `REJECTED` items are parked with their message.
  - A transport failure stops the cycle.
  - On a 404 or 405 from an older server that has no bulk route, fall back to `PUT /pos/expenses/{uuid}` one at a time.
  - Pending and parked expenses show in the pending-sync view.
- **Pull**
  - The SSE `expense_updated` triggers `GET /pos/expenses/{uuid}`. The till applies the result when the server's version is higher and it has no unpushed change for that expense. If it does have one, the push resolves the conflict, and a `STALE` answer brings the server's state back.
  - A pull never removes an expense.
- **X and Z**
  - Active expenses come off the expected cash (`SessionSummary`), so variance and `moneyAtEnd` account for them.
  - The printed and on-screen X and Z show an **Expenses** section: the total, one line per category (Uncategorized last) with count and amount, then the cancelled ones on their own line.
  - The session-close email report includes the same section.
  - A Z spanning several sessions totals the expenses of all of them.
- **Categories:** fetched on full sync and on the SSE `expense_categories_updated`. A queued expense whose category was archived or removed still shows the `categoryName` snapshot and still syncs.

## Not in v1

- Photos of receipts or attachments.
- Expenses paid by card or any method other than drawer cash.
- An admin-PIN override for a cashier who lacks a token.
- Un-cancelling an expense.
