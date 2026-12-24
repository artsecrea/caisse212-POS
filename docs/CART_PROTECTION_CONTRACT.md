# Cart protection: four new permissions for the back office and the mobile app

**Status:**
- **POS:** built 2026-12-20, schema v75, not committed, not run on a real till.
- **Backend (bms):** `V214_28__pos_cart_and_admin_ai_permissions.sql`, commit `89062c0` on branch
  `feature/orchi-returns-questions`. Applied on the dev database (test8); **not pushed, not deployed
  to prod**.
  - **The owner changed the grant:** every live role in every tenant holds all four tokens,
    **cashiers included**. Supervisor-only (the table below) was the original suggestion.
  - So with the lock on, nobody is blocked until the owner removes a token from a role in the
    roles screen. Every change is still recorded and printed on the X/Z.
  - `pos:cart:*` is not seeded: only the POS expands it.
- **Mobile app:** has to show and assign them. Nothing else.

**No new endpoint, no new SSE event, no change to any payload.** The tokens travel in the
`permissions` field the POS already reads on login and refresh, like every other `pos:*` token
([permissions.md](permissions.md)).

## The problem this solves

1. A cashier rings articles up without saving.
2. They show the customer the total (the customer display shows it too) and take the cash.
3. Then they remove the lines or empty the cart.

Nothing was saved, so nothing reached the X/Z. `removed_order_items` only knows saved orders.

## What the POS does now

1. **Every change that lowers a cart's total is recorded**, saved or not, lock on or off: who, how
   much, and who approved it. It prints on the X/Z in a new band, "Annulations avant
   enregistrement", per person.
2. **"Lock the cart"** is an admin setting, off by default. When it is on, each of those changes
   needs the matching right below.
   - Someone who holds the right does it alone.
   - Anyone else gets a box asking for the PIN, badge or password of someone who holds it. That
     person approves this one change, and their name is recorded.
3. **Free undo:** the article just tapped can be taken back without a right, for a number of
   seconds the admin sets (1 to 120, default 10). Discounts and prices never get the free undo.
4. **Each user's cart is kept on disk.** Closing the app, a power cut or a logout no longer
   empties it. The user gets it back at the next login.

## Backend: seed these four tokens

| Token | Lets the holder, while the lock is on, without approval… | Suggested grant (superseded: the owner gave all four to every role) |
|---|---|---|
| `pos:cart:remove` | remove a line, lower a quantity, drop a paid extra | supervisor |
| `pos:cart:clear` | throw away a whole unsaved cart | supervisor |
| `pos:cart:discount` | apply or raise a discount (order or line) | supervisor |
| `pos:cart:price` | lower a unit price or the delivery fee, or switch to a cheaper sales channel | supervisor |

- **Who gets them:**
  - The same way as `pos:refunds:override` (V192): the `%admin%` roles plus POS_ADMIN (100) and
    POS_SUPERVISOR (102).
  - **Not** POS_CASHIER: the point is that a cashier needs an approval.
  - Other tenants' supervisor roles need a manual grant, as for refunds.
- **Wildcard:** `pos:cart:*` grants all four. The POS already expands `pos:<resource>:*`.
- **Admins** (`type = admin`) hold everything on the POS whatever is stored.
- **Until the backend seeds them, they grant nobody.** The default is safe: the lock is off. Once
  an admin turns it on, every locked change needs an admin's approval.
- **The old rights no longer open the lock.** While it is on, `pos:orders:item:remove`,
  `pos:manualDiscount` and `pos:orders:item:price` do not let a change through by themselves.
  - With the lock off, they keep doing exactly what they did before.
  - `pos:manualDiscount` and `pos:orders:item:price` still decide who **sees** the discount and
    price fields.

### Labels (for the back-office role editor)

Group name: **Panier / Cart / السلة**.

| Token | FR | EN | AR |
|---|---|---|---|
| `pos:cart:remove` | Retirer des articles du panier | Take articles off the cart | حذف منتجات من السلة |
| `pos:cart:clear` | Vider le panier | Empty the cart | إفراغ السلة |
| `pos:cart:discount` | Remise sur le panier | Discount the cart | خصم على السلة |
| `pos:cart:price` | Baisser un prix du panier | Lower a price on the cart | تخفيض سعر في السلة |

Descriptions (FR):
- `remove`: « Panier verrouillé : retirer une ligne, baisser une quantité ou enlever un supplément
  payant sans accord. »
- `clear`: « Panier verrouillé : jeter tout un panier non enregistré sans accord. »
- `discount`: « Panier verrouillé : appliquer ou augmenter une remise sans accord. »
- `price`: « Panier verrouillé : baisser un prix, les frais de livraison ou passer à un canal moins
  cher sans accord. »

## Mobile app

- **Admin app:**
  - Wherever roles or user permissions are edited, show the **Panier** group with the four tokens
    and the labels above.
  - Nothing else is needed. The tokens are plain strings in the existing permission list.
- **Waiter app:**
  - Not affected.
  - Its line removals go through the POS LAN API on saved orders and stay governed by the existing
    order rights. They are recorded by the existing cancellation tombstones.
  - The till's cart lock does not apply to them.

## Remote control from the owner's app: `get_cart_lock` / `set_cart_lock`

Requested by bms on 2026-12-20. The bms side is built but not committed. The POS side is built (not
committed): `services/cart_lock_remote.dart`, answered by `RemoteCommandService`.

**Transport:** the remote console's usual path.
- The command arrives as an SSE `pos-command` with a `requestId`.
- The POS replies with `POST /pos/remote/{requestId}/result`.
- Both commands are declared in `X-POS-Capabilities`.
- They work at the login screen: the SSE stream needs the terminal, not a cashier.

**`get_cart_lock`:** `{"type":"get_cart_lock","requestId":"…"}`. The reply's `data` is:

```json
{"cartLockEnabled":false,"cartUndoEnabled":true,"cartUndoSeconds":10,"cartPersistPerUser":true}
```

**`set_cart_lock`:** `{"type":"set_cart_lock","requestId":"…", <any subset of the 4 keys>}`
- Only the keys sent change.
- **All or nothing:** one invalid value refuses the whole command with `ok:false` and the reason,
  and nothing is saved. Checks:
  - the switches must be `true` or `false`;
  - `cartUndoSeconds` must be a whole number from 1 to 120;
  - at least one of the four keys must be present.
- Saved exactly as the settings screen saves it. No PIN on the till: bms has already authorised the
  sender.
- The reply's `data` is the full state after the change, the same 4 keys as `get_cart_lock`.
- Logged as `POS_COMMAND remote:set_cart_lock` with the values set. The console also writes its
  usual `remote:set_cart_lock ok|failed` line.
- When `cartLockEnabled` actually flips, the till shows a toast for 6 seconds, for example
  « Verrouillage du panier activé par l'administrateur ».

**A till without this build** answers `unsupported: get_cart_lock`, or bms refuses with
`409 UNSUPPORTED_COMMAND` because the capability is missing from its list.

## Remote cart panel: `cart_watch` / `cart_action` / `PUT /pos/remote-cart`

The owner's phone sees the cart on a till's screen live and changes it. bms specified it on
2026-12-21; the user chose to build all of it at once.
- **POS:** built, not committed, not run against bms. Files: `services/remote_cart_service.dart`,
  `remote_cart_snapshot.dart`, `remote_line_builder.dart`, `remote_screen.dart`.
- **bms:** running on the local dev backend, not committed.

**Capabilities:** `cart_watch` and `cart_action` are declared in `X-POS-Capabilities`.

### Watch and push
- **`cart_watch`** has no `requestId` and gets no reply.
  - `on:true` opens a window of `ttlSeconds` (default 120, clamped to 5–900) and pushes at once.
  - `on:false`, or the window running out, stops the pushes.
- **`PUT /pos/remote-cart`:** pushed on every change to the cart, the screen or the person working.
  - Debounced 300 ms, one request at a time, always the latest state.
  - `{"watching":false}` stops the pushes until the next `cart_watch`.
  - A push that fails on the network keeps the watch open.
  - A body over 512 KB is not sent, and the till logs it.
- **`revision`** starts at the till's clock in seconds and goes up by one on every change. A
  restarted till therefore starts above its old numbers.
- **`screen`:**
  - LOGIN when nobody is signed in, or on `/login` or `/tenant`.
  - PAYMENT while the payment screen is open.
  - ORDER on `/main`.
  - OTHER for anything else.
- **`cart`** is null unless the screen is ORDER or PAYMENT.
- **Field names** are bms's, plus a few extras:
  - per line: `options[].componentId`, `options[].removalCharge`, `paid`, `saved`;
  - per cart: `discountPct`.

### Line ids (`lineUid`)
- Every line gets a uid the moment it is added to the cart.
- The save writes that uid to `order_products.line_uid`, so a line keeps one id from the first tap
  to the Z, before and after Validate.
- An old saved row with no uid is `local:<rowId>`. Treat it as opaque and never store it.

### `cart_action`

**Before any action, in this order:**

| Check | Code |
|---|---|
| no cashier signed in, or the screen is not ORDER | `NO_CART` |
| payment screen open | `BUSY`, error "the cashier is taking a payment" |
| one of the order panel's line editors open (edit line, quantity, note, course or round menu) | `BUSY`, error "the cashier is editing this order" |
| any other dialog (order type, reference, address…) | not a block: the action goes through (user ruling, 2026-12-21) |
| `expectedRevision` is not the current revision | `STALE`, error "cart changed" (no check when it is absent) |

- Actions run one at a time, in arrival order.
- The cart lock does not apply. Every change that lowers the total is still recorded in
  `cart_voids`, approved by `remoteUser.username`.
- **Every reply** carries `data.snapshot`, the cart after the action or as it is now. Refusals
  carry `data.code` too, and NEEDS_INPUT also carries `data.missing`.

| Action | What the till does | Refusals |
|---|---|---|
| `add_item` | `productId`, `quantity` (default 1, decimals allowed), `variantId?`, `note?`, `options?` = `[{"componentId":7,"quantity":1}]`, where `componentId` is the back-office **component** id (`components.id`), not a product-option link id. Priced from the catalogue as the product dialog does: channel price, variant price, free allowance on the dearest options, removal charges. No `options` = the product's defaults | `PRODUCT_NOT_FOUND` (unknown product, or a variant not on it); `OPTIONS_REQUIRED` (a required group left empty, every such group named); `INVALID` (option not offered, maximum exceeded, option hidden by the options chosen, unavailable, serial-tracked, variant missing) |
| `set_quantity` | `lineUid`, `quantity` > 0 | `LINE_NOT_FOUND`; `INVALID` (paid line, a serial line ≠ 1) |
| `remove_line` | `lineUid` | `INVALID` ("this is the last line of a saved order: use cancel_order", paid line) |
| `set_price` | `lineUid`, `unitPrice` ≥ 0. Tax is re-computed like the till's own override, and the change is logged as a price change | `INVALID` (paid line, the line discount larger than the new price) |
| `discount_line` | `lineUid`, `percent` 0–100 **or** `amount` ≥ 0, where `amount` is for the **whole line** and is spread over its quantity | `INVALID` (both or neither, larger than the line, paid line) |
| `discount_order` | `percent` **or** `amount` (converted to a percentage, as the till's discount dialog does) | `INVALID` (empty cart, a paid part, larger than the order) |
| `set_note` | `note` (`""` clears it), `lineUid?` (absent = the order's note) | `INVALID` (paid line) |
| `clear_cart` | empties the cart; what was never saved is recorded | — |
| `cancel_order` | `reason?`. The till's own cancel: status CANCELED, table freed, unsaved lines recorded as replaced | `NO_SAVED_ORDER`; `ORDER_LOCKED` (the order's session has ended) |
| `validate_order` | The order screen's Validate without its questions: save or update, free the till (and lock it if lock-after-order is on), order and kitchen tickets per the print settings. Never takes a payment | `INVALID` (empty cart, "no open session on the till"); `NEEDS_INPUT` with `missing` = `TABLE`, `WAITER`, `CUSTOMER` or `ADDRESS`; `BUSY` ("the till is already saving this order"); `NO_CART` (order screen not up) |
| `set_table` | `tableId`. Attaches the table and makes the order dine-in | `INVALID` (no such table, "table T5 already has an order", "a saved order is moved to another table on the till") |

**Notice on the till:** a toast after every successful action, « Modifié à distance par karim ».

**Activity log:** a `POS_COMMAND` entry `remote:cart_action` with `action=… by=… <ok|code>`. The
console adds its own line.

## What stays on the till (for the record, not to build)

- **Recorded changes are local only.** They live in the `cart_voids` table and print on the X/Z.
  They are not sent to the backend.
- **Each user's saved cart is local only** (`user_carts`).
- **The lock settings are local only**, stored on the till like the other session rules:
  `cartLockEnabled`, `cartUndoEnabled`, `cartUndoSeconds`, `cartPersistPerUser`.

## Possible next step, not built: send the voids to the back office

Only if the owner wants to see them in the back office or get a notification on the phone. This
draft is here for the backend to comment on.

`POST /pos/cart-voids/bulk` (idempotent on `uuid`):

```json
[{
  "uuid": "…",
  "createdAt": "2026-12-20T13:05:12",
  "kind": "LINE_REMOVED | QTY_REDUCED | LINE_CHANGED | CART_CLEARED | CART_REPLACED | DISCOUNT | PRICE | SALES_CHANNEL | DELIVERY_FEE",
  "isUndo": false,
  "actorUserId": 12, "actorName": "Amina",
  "approvedByUserId": 3, "approvedByName": "Karim",
  "sessionId": 881, "zDay": "2026-12-20",
  "orderCode": null,
  "productId": 45, "productName": "Pizza", "variantName": null,
  "quantity": 1, "unitPrice": 50.0, "amount": 50.0
}]
```

A matching admin notification could be `CART_VOID_APPROVED`, sent when someone approves a locked
change. It would use the existing notification outbox.
