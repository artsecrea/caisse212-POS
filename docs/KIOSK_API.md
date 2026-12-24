# Kiosk (borne) API

The kiosk is a self-service ordering screen. A customer browses the menu, builds an order, pays (or chooses to pay at the counter) and gets a ticket with an order number.

This document covers two things:

1. **The current kiosk app** (`kskecrea`): what it does, what it calls, and what is wrong with it.
2. **The kiosk API for the rewrite**: the endpoints the new kiosk calls, with request and response shapes. It is the starting point for the design. Pairing is named and its endpoints are reserved, but its logic is left for a later pass.

Only the calls the kiosk makes are covered here. Back-office screens, the till's own UI and the cloud sync are out of scope.

---

## 0. Status: v1 as built on the till (2026-12-24)

Code: `lib/services/kiosk/` (`kiosk_api.dart` router, `kiosk_catalogue.dart`, `kiosk_orders.dart`, `kiosk_registry.dart`, `kiosk_live_service.dart`, `kiosk_profile.dart`), mounted at `/kiosk/v1/` by `ServerService`. Till UI: the kiosk panel on the Devices screen (`presentation/widgets/kiosk_panel.dart`). Tests: `test/kiosk_api_live_test.dart` (real HTTP). Schema v76 adds `kiosks.device_id/token_hash/platform/app_version/paired_at` and `orders.client_order_uid`.

Built: health, pairing (approved on the Devices screen), config, catalogue, availability, events, verify, place, read order, heartbeat, plus `GET /assets/logo` and `GET /assets/media/{file}`.

Not built yet: `payment` (4.9) and `cancel` (4.10), which come with the card terminal. v1 is **pay at the counter only**, and the kitchen gets the order **as soon as it is placed**.

Where v1 differs from the sections below (v1 wins):

| Section | v1 |
|---|---|
| 3.1 | No server password: `kiosk/v1/*` is exempt from it. The bearer token + `X-Kiosk-Id` (the device id sent at pairing) are the only auth. |
| 3.3 | No `CATALOGUE_STALE`: the till re-prices everything and `expectedTotal` catches any change. No `HOLD_EXPIRED` / `ORDER_NOT_HELD` (no kiosk payment yet). |
| 4.1 | Adds `availabilityVersion`. `kioskEnabled` is only present when the device is known. |
| 4.3 | `payment.modes` is always `["AT_COUNTER"]`, `kitchenFireOn` always `PLACED`. `business.logoPath` (`/kiosk/v1/assets/logo`, no auth) replaces `logoUrl`. `theme` = `template` (`essential`/`signature`/`bistro`/`express`), `mode` (`light`/`dark`), `primaryColor`, optional `accentColor`, `backgroundColor`, `surfaceColor`, `textColor` (`#RRGGBB`; left out = the template's), optional `corners` (`sharp`/`soft`/`round`; left out = the template's), `productCardStyle` (`large`/`compact`), `categoryLayout` (`side`/`top`), `showDescriptions`, `showPrepTime`, `logo` = `{idle: center/top/hidden, header: start/center/hidden, size: small/medium/large, showName}`, `idle` = `{layout: fullscreen/split, videoSound, showWelcome}`, `orderTypes` = `{"DINE_IN": {"imagePath": "/kiosk/v1/assets/media/…"}}` (only enabled types that have a photo). Template defaults (the till's dialog applies them when one is picked; a kiosk fills in what is left out from the same table): essential light `#1F3A5F`/`#E0A526` soft · signature dark `#C8A96A`/`#C8A96A` sharp · bistro light `#B5452B`/`#2F5D50` round · express light `#D62828`/`#FFB703` soft. `texts.*` are per-language maps; a missing language means "use the kiosk's own text". `media` items are `{type, url, durationSeconds}`; `url` is an absolute `http(s)` link or a till path `/kiosk/v1/assets/media/{file}` (resolve it against the till's address). The profile is edited on the till (Devices → Kiosk settings) until the back office owns it. |
| 4.4 | Two versions: `version` (structure: products, prices, rules) and `availabilityVersion` (the 86 flags). The ETag covers both. Components carry no `maxQuantity`/`minQuantity`/`isRequired`/`available`: group rules (`selectionType`, `minSelection`, `maxSelection`, `freeQuantity`, `visibleWhenComponentIds`) are the only limits the till enforces. Components the back office deactivated are left out entirely. The group of components that belong to no group has no `id`. Serial-tracked and plannable products, and products outside an active category, are left out. |
| 4.5 | `{catalogueVersion, availabilityVersion, unavailableProductIds}` only. |
| 4.6 | Events: `connected` (hello with versions and open state), `catalogue`, `availability` (carries the 4.5 body), `config` (empty: refetch with ETag), `open`, `pairing`. No `order` event yet. |
| 4.7 | **`components` is the line's full selection, defaults the customer kept included. A default left out is a removal.** No `removedComponentIds`. Same contract as the till's own remote lines (`loadRemoteLine`). Issue codes: `ORDER_TYPE_NOT_ALLOWED`, `EMPTY_CART`, `ORDER_LIMIT`, `DUPLICATE_LINE_UID`, `QUANTITY_LIMIT`, `UNKNOWN_PRODUCT`, `PRODUCT_UNAVAILABLE`, `VARIANT_UNAVAILABLE`, `COMPONENT_UNAVAILABLE` (`componentIds`), `OPTIONS_REQUIRED`, `LINE_INVALID` (with a `message`, for logs). Totals: `{tvaAmount, total}`. |
| 4.8 | `clientOrderUid` 8-64 chars; `Idempotency-Key`, when sent, must equal it. A replay answers `200` with `Idempotent-Replay: true`. The order is saved `COMPLETED`, `source KIOSK`, `sourceId` = kiosk id, in the open shift with its #N; `customerName` and `tableTag` go into the order `reference`. Response: `status` is `UNPAID`, `lines` are what the till saved (each with `productId`, `variantId`, `note`, and `componentId` on its components, so the kiosk can print removals and skip included defaults), `ticket.footer` is the per-language map. Kitchen ticket and till order ticket follow the printers' rules for source `KIOSK`. |
| 4.11 | `status` is `UNPAID`, `PAID` or `CANCELED` (kitchen states later). |
| 4.12 | As specified; the Devices screen shows the screen and printer status. |
| assets | `GET /kiosk/v1/assets/media/{file}`, no auth: images and videos uploaded in the till's kiosk settings. `{file}` = first 16 hex of the file's sha256 + extension (`jpg`, `jpeg`, `png`, `webp`, `gif`, `mp4`, `webm`, `mov`, `m4v`), so a name never changes content: `Cache-Control: public, max-age=31536000, immutable`, cache it forever. Streams with `Content-Length`; one `Range: bytes=a-b` (or `a-`, `-n`) answers `206` with `Content-Range`, past the end `416`, a malformed range is ignored (`200`). Anything else `404 NOT_FOUND`. Stored on the till in `kiosk_media` next to the database (`C:\ProgramData\caisse212\data` on shared storage), max 300 MB per file; saving the settings deletes files nothing points at. |

---

## 1. The current kiosk app

### 1.1 Where it is

| | |
|---|---|
| Repo | `pos/kskecrea` (`github.com/el-aoutmanie/kskecrea`) |
| Stack | Flutter, Riverpod, Drift, `http`, `bonsoir`, `video_player` / `media_kit`, `flutter_thermal_printer`, `printing` |
| Size | about 16k lines, plus 15k generated (`database.g.dart`); `main_page.dart` (2.4k) and `config_page.dart` (2.6k) hold most of the logic |
| Original brief | `kskecrea/plan` |

### 1.2 Screens

`config` (password protected) → `idle` (media loop) → `start order` (dine-in / take-away + language) → `main` (categories + product grid + cart) → `payment` → `thanks` (3 s) → back to `idle`. There is also an `error` page.

Dialogs: variant selector, component selector, menu-pack selector.

### 1.3 Modes (`KioskType`)

| Mode | What it does |
|---|---|
| `standalone` | Saves orders in its own SQLite database only. Nothing is sent anywhere. |
| `posBased` | Gets the catalogue from the **cloud**, sends orders to the **till** over the LAN. This is the mode actually used. |
| `user` | Meant for waiters to take orders on a phone. Superseded by the waiter app. |

### 1.4 What it calls today

It talks to **two different servers**.

**Cloud backend (`/api/ksk/*`).** Used for login and the catalogue, from the config page only.

| Call | Purpose |
|---|---|
| `POST /api/ksk/login` | Logs in with a back-office username and password. Returns the access token and the tenant. |
| `GET /api/ksk/businesses?search=` | Lets the operator pick the business. |
| `GET /api/ksk/menu` | Gets the full menu (categories, products, menu packs, variants). |
| `GET /api/ksk/media` | Gets the idle-screen media. |
| `GET /api/ksk/component-groups/with-components` | Gets component groups with their components. |
| `GET /api/ksk/categories`, `/products`, `/components`, `/variants`, `/menus`, `/products/{id}/components`, `/products/{id}/variants` | Defined in `ApiService`, mostly unused (the menu call covers them). |
| `POST /api/ksk/kiosk/config`, `PUT /api/ksk/kiosk/{id}/config` | Defined in `ApiService`. Never called, and the backend does not serve them. |

The catalogue is copied into the kiosk's local Drift database by `DatabaseSeeder.seedFromApi`. It is only refreshed when someone opens the config page and reloads it.

**Till LAN server.** Used for orders.

| Call | Purpose |
|---|---|
| mDNS `_caisse212._tcp` | Finds tills on the LAN. Reads the `ip`, `port` and `name` attributes. |
| `GET /health` | Connection check on the idle, main and config pages. |
| `POST /orders` | Sends the order. |

The backend also has `/api/kiosks` (CRUD, `POST /{id}/heartbeat`, scheduled media with `startDate`/`endDate`, a `settings` JSON). The app does not use it.

### 1.5 Problems the rewrite must fix

**Catalogue and prices**
- **Two sources of truth.** The kiosk shows cloud prices, but the till re-prices every line from its own database when the order arrives. If the two differ (a catalogue sync the till hasn't done yet, a till-side change), the customer pays one price and the till records another. The kiosk never finds out.
- **Stale catalogue.** The catalogue only refreshes when an operator reloads it from the config page. A product the till marks unavailable ("86") stays orderable on the kiosk.
- **Missing catalogue rules.** Category scope, availability, per-product component-group overrides, conditional groups (`visibleWhenComponentIds`), free quantities and charge-on-removal all live on the till. The kiosk sees none of them.
- **Dead menu packs.** The kiosk sells "menu packs" (`/api/ksk/menus`, with `menuId`/`menuProducts` on each line). The till ignores those fields, and the Menu entity is dead (menus are now products with conditional modifier groups).

**Sending orders**
- **Password not sent.** `POST /orders` goes out without `X-Server-Password`. If the till has a server password, every kiosk order is rejected with 403.
- **No idempotency.** The order code is 8 random characters and there is a 10 s timeout. If the till saved the order but the reply was lost, a retry creates a duplicate.
- **Wrong status.** Orders are sent as `status: ONHOLD`. The till stores the status it is given. `ONHOLD` orders are skipped by the cloud order sync (`getOrdersForSync`), and it breaks the rule that orders are born `COMPLETED`.
- **Reply ignored.** The kiosk ignores the till's answer (`{id, code}`). The customer's ticket shows the kiosk's random code, not the till's order number (#N).
- **Payment never reaches the till.** "Card" payment is simulated: a local payment row with `REF-<timestamp>`. Nothing is sent to the till, so every kiosk order looks unpaid there.

**Till side (`POST /orders`)**
- Component prices are taken from the client (`extraPrice`). Only product and variant prices are re-read from the database.
- `source` is not set, so kiosk orders cannot be told apart from other orders in reports.
- No kitchen ticket is printed. KDS screens see the order only through their feed.

**Kiosk identity and config**
- **No identity.** The till has a `kiosks` table, but the LAN server never reads it. A kiosk is not registered, cannot be disabled, and is not shown on the Devices screen.
- **Config lives on each kiosk.** About 60 settings (branding, colours, card styles, timeouts, payment switch, max amount) are edited on each kiosk behind a local password. Nothing is managed centrally.

### 1.6 What to keep

- mDNS discovery on `_caisse212._tcp` (the till already advertises it).
- The screen flow (idle → order type → menu → payment → thanks) and the idle media loop.
- Thermal printing of the customer ticket on the kiosk's own printer.
- The layout options (card style, category position, navigation flow). They move from local settings into the kiosk profile (section 4.3).

---

## 2. Design principles

1. **The kiosk talks to the till only.** The catalogue, prices, availability, order numbers and payments all come from the till's LAN server. This works when the internet is down, and what the kiosk shows is what the till charges. The cloud reaches the kiosk only through the till's own sync.
2. **The till is the authority.** The kiosk computes a running total for display. The till re-computes every price and rule on verify and on create, and its answer wins.
3. **Every write is idempotent.** The kiosk creates a `clientOrderUid` (a UUID) before the first send and reuses it on every retry. The till answers a repeat with the original result.
4. **A dedicated, versioned namespace.** All routes live under `/kiosk/v1/`. The kiosk never calls `/orders` or `/waiters/*`.
5. **One device, one identity.** Each kiosk is paired with the till and gets its own token. The shared server password is not used.
6. **The kiosk app keeps no order history.** The till keeps the orders. The kiosk may keep a short outbox for retries.

---

## 3. Conventions

### 3.1 Base URL and headers

```
http://<till-ip>:<till-port>/kiosk/v1
```

The address comes from mDNS (`_caisse212._tcp`) or is entered by hand on the kiosk.

| Header | When | Value |
|---|---|---|
| `Authorization` | Every call except `health` and pairing | `Bearer <kioskToken>` from pairing |
| `X-Kiosk-Id` | Every call except `health` | Kiosk device id (stable, generated once on install) |
| `X-Kiosk-Version` | Every call | App version, e.g. `2.0.0+14` |
| `Accept-Language` | Optional | `fr`, `ar`, `en`. Picks catalogue translations if the till has them. |
| `Idempotency-Key` | `POST` writes | For orders: the `clientOrderUid` |
| `If-None-Match` | `GET /catalogue`, `GET /config` | Last `ETag` received |

### 3.2 Formats

- JSON, UTF-8.
- **Money** is a JSON number in the till's currency with up to 2 decimals. Prices are **tax included (TTC)** after catalogue discounts. Tax is reported as an amount (`tvaAmount`), not a rate.
- **Datetimes** are ISO 8601 with an offset, e.g. `2026-03-01T12:30:00+01:00`.
- **IDs** are the till's integer ids. A field with no value is omitted, never sent as `0`.

### 3.3 Errors

Every error has the same body:

```json
{
  "error": "PRODUCT_UNAVAILABLE",
  "message": "Tacos XL is no longer available.",
  "details": { }
}
```

`error` is a stable code the app switches on. `message` is for logs and is not shown to customers. The app shows its own translated text.

| HTTP | `error` | Meaning / what the kiosk does |
|---|---|---|
| 400 | `BAD_REQUEST` | Malformed body. A bug: log it. |
| 401 | `KIOSK_NOT_PAIRED` | Token missing, unknown or revoked. Go to the pairing screen. |
| 403 | `KIOSK_DISABLED` | Disabled on the till or in the back office. Show "out of service". |
| 404 | `NOT_FOUND` | Unknown order or resource. |
| 409 | `PRICE_CHANGED` | Total differs from `expectedTotal`. `details` holds the new quote: show it and ask the customer again. |
| 409 | `CART_INVALID` | Unavailable items or broken component rules. `details.issues` lists them per line. |
| 409 | `CATALOGUE_STALE` | The cart was built on an older catalogue. Reload the catalogue, then verify again. |
| 409 | `ORDER_NOT_HELD` | Pay or cancel sent for an order that is no longer held. Read the order to see why. |
| 409 | `IDEMPOTENCY_CONFLICT` | Same `Idempotency-Key` sent with a different body. A bug. |
| 410 | `HOLD_EXPIRED` | The hold timed out before payment was confirmed. Start again. |
| 422 | `ORDER_LIMIT` | Over `maxOrderAmount` or `maxLines`. |
| 423 | `ACCOUNT_DISABLED` | Tenant, business or terminal deactivated. Show "out of service". |
| 503 | `TILL_CLOSED` | No open cash session, or kiosk ordering is switched off on the till. Show "closed". |
| 500 | `INTERNAL` | Retry with backoff. Writes keep the same `Idempotency-Key`. |

---

## 4. Endpoints

### Summary

| # | Method | Path | Auth | Purpose |
|---|---|---|---|---|
| 4.1 | GET | `/kiosk/v1/health` | none | Is the till reachable, is this kiosk paired, is it open |
| 4.2 | POST | `/kiosk/v1/pairing/requests` | none | Start pairing *(logic later)* |
| 4.2 | GET | `/kiosk/v1/pairing/requests/{requestId}` | none | Poll pairing result *(logic later)* |
| 4.3 | GET | `/kiosk/v1/config` | token | Kiosk profile: behaviour, branding, media, payment modes |
| 4.4 | GET | `/kiosk/v1/catalogue` | token | Full menu in one bundle, with ETag |
| 4.5 | GET | `/kiosk/v1/availability` | token | Lightweight list of what is currently 86'd |
| 4.6 | GET | `/kiosk/v1/events` | token | Server push: catalogue, availability, config, order and pairing changes |
| 4.7 | POST | `/kiosk/v1/orders/verify` | token | Price and validate a cart. No side effects. |
| 4.8 | POST | `/kiosk/v1/orders` | token | Place the order (created as **held**) |
| 4.9 | POST | `/kiosk/v1/orders/{clientOrderUid}/payment` | token | Confirm a payment taken on the kiosk and release the hold |
| 4.10 | POST | `/kiosk/v1/orders/{clientOrderUid}/cancel` | token | Drop a held order (payment failed, customer walked away) |
| 4.11 | GET | `/kiosk/v1/orders/{clientOrderUid}` | token | Order status and number (for retries and the ticket) |
| 4.12 | POST | `/kiosk/v1/heartbeat` | token | Kiosk health report shown on the till's Devices screen |
| — | GET | `/kiosk/v1/assets/logo` | none | The business logo |
| — | GET | `/kiosk/v1/assets/media/{file}` | none | Uploaded idle-screen media and order-type photos (ranges supported) |

### Typical session

```
boot
 ├─ mDNS _caisse212._tcp (or saved address)
 ├─ GET  /health                      reachable? paired? open?
 ├─ (not paired) POST /pairing/requests → poll GET /pairing/requests/{id}
 ├─ GET  /config                      (ETag)
 ├─ GET  /catalogue                   (ETag)
 └─ GET  /events                      keep open; on drop, poll /availability every 30 s

customer
 ├─ builds the cart locally (running total from catalogue rules)
 ├─ POST /orders/verify               on "Checkout": authoritative prices and issues
 ├─ POST /orders                      → HELD, gets number #N
 │    ├─ pay at counter: print ticket "#N, pay at the counter" → done
 │    └─ pay at kiosk:  run card terminal
 │          ├─ approved → POST /orders/{uid}/payment → print ticket → done
 │          └─ declined / abandoned → POST /orders/{uid}/cancel
 └─ back to idle

every 60 s
 └─ POST /heartbeat
```

---

### 4.1 `GET /kiosk/v1/health`

No auth. Also works before pairing. Answers within a few hundred ms (the kiosk polls it for its "connection lost" banner).

**Response 200**

```json
{
  "status": "ok",
  "api": "kiosk/v1",
  "tillName": "Caisse 1",
  "tillVersion": "3.4.0+120",
  "paired": true,
  "kioskEnabled": true,
  "open": true,
  "closedReason": null,
  "catalogueVersion": "c-81",
  "configVersion": "k-12",
  "serverTime": "2026-03-01T12:30:00+01:00"
}
```

- `paired` is true only when the `X-Kiosk-Id` header matches a paired kiosk. Without the header it is `false`.
- `open: false` means orders are refused. `closedReason` is `NO_SESSION`, `KIOSK_ORDERING_OFF` or `ACCOUNT_DISABLED`.
- `catalogueVersion` and `configVersion` let the kiosk skip a reload when nothing changed.
- `serverTime` lets the kiosk spot clock drift. Order times are always stamped by the till.

---

### 4.2 Pairing *(endpoints reserved, logic to be designed later)*

Pairing links one kiosk to one till and gives it a revocable token. It replaces the shared server password and the cloud username/password the current app uses.

What is fixed now:
- The kiosk starts pairing without credentials, and a person on the till (or in the back office) approves it.
- On approval, the kiosk receives a `kioskToken` and its `kioskId` on the till (a row in the till's `kiosks` table).
- Unpairing or disabling a kiosk on the till makes every token call return `401 KIOSK_NOT_PAIRED` or `403 KIOSK_DISABLED`, and pushes a `pairing` event.

**Start: `POST /kiosk/v1/pairing/requests`**

```json
{
  "deviceId": "6f1c…",
  "deviceName": "Borne entrée",
  "platform": "android",
  "appVersion": "2.0.0+14"
}
```

**Response 202**

```json
{
  "requestId": "pr_7Hq2…",
  "code": "482 913",
  "expiresAt": "2026-03-01T12:35:00+01:00",
  "pollAfterSeconds": 2
}
```

The kiosk shows `code`. The person approving checks that the same code is on the till.

**Poll: `GET /kiosk/v1/pairing/requests/{requestId}`**

```json
{ "status": "PENDING" }
```

```json
{
  "status": "APPROVED",
  "kioskId": 3,
  "kioskToken": "kt_…",
  "kioskName": "Borne entrée"
}
```

`status` is one of `PENDING`, `APPROVED`, `REJECTED`, `EXPIRED`. The token is returned **once**. The kiosk stores it securely.

Still to decide: approval UI (till Devices screen and/or back office), token lifetime and rotation, re-pairing after reinstall, one kiosk on several tills, and binding the kiosk to the back-office `Kiosk` entity.

---

### 4.3 `GET /kiosk/v1/config`

The kiosk profile, managed centrally (back office, kept on the till by its sync). It replaces most of the local config page. What stays local on the kiosk: the till address, the pairing token, and hardware (printer, card terminal).

Supports `If-None-Match` → `304`.

**Response 200**

```json
{
  "version": "k-12",
  "kiosk": { "id": 3, "name": "Borne entrée" },
  "business": {
    "name": "Yani Sushi",
    "address": "12 Bd Zerktouni, Casablanca",
    "phone": "+212 5 22 00 00 00",
    "logoUrl": "https://…/logo.png"
  },
  "currency": { "code": "MAD", "symbol": "DH", "decimals": 2, "symbolPosition": "after" },
  "languages": { "default": "fr", "available": ["fr", "ar", "en"] },
  "ordering": {
    "orderTypes": ["DINE_IN", "TAKE_AWAY"],
    "askOrderType": true,
    "askCustomerName": false,
    "askTableTag": true,
    "maxOrderAmount": 2000,
    "maxLines": 40,
    "maxQuantityPerLine": 20,
    "allowLineNotes": false
  },
  "payment": {
    "modes": ["AT_COUNTER", "AT_KIOSK"],
    "kioskMethods": ["CARD"],
    "holdMinutes": 5,
    "kitchenFireOn": "PAID"
  },
  "timing": {
    "idleTimeoutSeconds": 60,
    "idleWarningSeconds": 15,
    "thanksSeconds": 5
  },
  "texts": {
    "welcome": { "fr": "Bienvenue", "ar": "مرحبا", "en": "Welcome" },
    "thanks":  { "fr": "Merci !", "ar": "شكرا", "en": "Thank you!" },
    "ticketFooter": { "fr": "Présentez ce ticket au comptoir" }
  },
  "theme": {
    "primaryColor": "#E63946",
    "secondaryColor": "#1D3557",
    "accentColor": "#F1FAEE",
    "backgroundImageUrl": "https://…/bg.jpg",
    "fontFamily": "Poppins",
    "productCardStyle": "overlay",
    "categoryTextPosition": "below",
    "navigationFlow": "categoriesFirst",
    "showProductDescription": true,
    "showPrepTime": false,
    "orderTypeImages": { "DINE_IN": "https://…", "TAKE_AWAY": "https://…" }
  },
  "media": [
    {
      "id": 41,
      "type": "video",
      "url": "https://…/promo.mp4",
      "durationSeconds": 15,
      "displayOrder": 1,
      "startDate": "2026-03-01T00:00:00+01:00",
      "endDate": null
    }
  ],
  "printing": {
    "printCustomerTicket": true,
    "paperWidthMm": 80
  }
}
```

- `payment.modes`: `AT_COUNTER` puts the order on the till to be paid at the counter. `AT_KIOSK` means the kiosk takes the payment itself (card terminal). Both can be offered.
- `payment.holdMinutes` is how long a held `AT_KIOSK` order waits for its payment confirmation (4.9) before the till cancels it. `AT_COUNTER` orders never expire on their own: a cashier deals with them.
- `payment.kitchenFireOn`: `PLACED` sends the order to the kitchen as soon as it is placed. `PAID` waits for payment. The kiosk only reads it, to word the ticket ("your order is being prepared" or "pay at the counter to start your order").
- `media` replaces the kiosk's local media table. The till only returns items active now (`startDate`/`endDate` applied). The kiosk downloads and caches the files.

---

### 4.4 `GET /kiosk/v1/catalogue`

The whole menu in one bundle, already filtered and merged by the till, so the kiosk does not re-implement the till's rules. It is fetched on boot and on a `catalogue` event, and supports `If-None-Match` → `304`.

What the till applies before sending:
- only active categories, products, variants and components, within the till's category scope;
- per-product group overrides merged over group defaults, field by field (the result is the effective rule);
- conditional groups kept, with their `visibleWhenComponentIds`;
- prices are final TTC after catalogue discounts.

Products marked unavailable ("86") are **sent** with `available: false` so the kiosk can grey them out.

**Response 200**

```json
{
  "version": "c-81",
  "generatedAt": "2026-03-01T12:00:00+01:00",
  "categories": [
    {
      "id": 2,
      "name": "Burgers",
      "description": null,
      "imageUrl": "https://…/burgers.png",
      "color": "#FFB703",
      "displayOrder": 1
    }
  ],
  "products": [
    {
      "id": 15,
      "categoryId": 2,
      "name": "Cheese Burger",
      "description": "Steak 150 g, cheddar, sauce maison",
      "imageUrl": "https://…/cheese.png",
      "color": null,
      "displayOrder": 3,
      "price": 55.00,
      "originalPrice": 60.00,
      "tvaAmount": 5.00,
      "prepMinutes": 8,
      "tags": ["best-seller"],
      "available": true,
      "variants": {
        "attributeGroups": [
          { "name": "Taille", "values": ["Simple", "Double"] }
        ],
        "items": [
          {
            "id": 101,
            "name": "Double",
            "attributes": { "Taille": "Double" },
            "price": 72.00,
            "tvaAmount": 6.55,
            "imageUrl": null,
            "available": true
          }
        ]
      },
      "componentGroups": [
        {
          "id": 7,
          "name": "Sauces",
          "displayOrder": 1,
          "selectionType": "MULTIPLE",
          "minSelection": 0,
          "maxSelection": 2,
          "freeQuantity": 1,
          "visibleWhenComponentIds": [],
          "components": [
            {
              "id": 70,
              "name": "Algérienne",
              "imageUrl": null,
              "price": 5.00,
              "defaultQuantity": 0,
              "minQuantity": 0,
              "maxQuantity": 2,
              "isRequired": false,
              "chargeOnRemoval": false,
              "available": true
            }
          ]
        }
      ]
    }
  ]
}
```

Field notes:
- `price` is what one unit costs before components. When there are variants, the chosen variant's `price` replaces it.
- `originalPrice` is only present when a catalogue discount applies (for the struck-through price).
- `selectionType`: `SINGLE` or `MULTIPLE`. `maxSelection` is omitted when unbounded.
- `freeQuantity`: the first N picks in the group cost nothing. The till decides which picks are free; the kiosk only shows the result from verify.
- `defaultQuantity > 0` means the component comes with the product. Removing it is allowed, and `chargeOnRemoval: true` means removing it does not lower the price.
- `visibleWhenComponentIds`: show the group only once one of these components is picked on the same line. This is how "menus" work (pick "Menu" → the drink and side groups appear).
- Translations: when the till has them, `name` and `description` come back in the `Accept-Language` language. Otherwise the default text is sent.

**Pricing in the app.** For display, the kiosk computes line prices with the same rules as the waiter app (`component_rules.dart`, vendored verbatim). Verify (4.7) is the final word.

---

### 4.5 `GET /kiosk/v1/availability`

The cheap way to follow "86" changes without reloading the catalogue. It is polled every 30 s while the event stream is down, and on every `availability` event.

**Response 200**

```json
{
  "catalogueVersion": "c-81",
  "unavailableProductIds": [15, 22],
  "unavailableVariantIds": [101],
  "unavailableComponentIds": [70]
}
```

If `catalogueVersion` differs from the kiosk's copy, the kiosk reloads `/catalogue`.

---

### 4.6 `GET /kiosk/v1/events`

Server-sent events. The kiosk keeps one connection open. The token can go in the header or, for clients that cannot set headers, in a one-time `?ticket=` (same pattern as the KDS stream). The till sends a heartbeat comment every 15 s; no event for 45 s means the connection is dead.

| `event` | `data` | What the kiosk does |
|---|---|---|
| `catalogue` | `{ "version": "c-82" }` | Reload `/catalogue`, applied when the kiosk is back on idle (never mid-order) |
| `availability` | `{ "catalogueVersion": "c-81" }` | Call `/availability`, grey out items at once (also in the cart) |
| `config` | `{ "version": "k-13" }` | Reload `/config`, applied on idle |
| `open` | `{ "open": false, "closedReason": "NO_SESSION" }` | Show or hide the "closed" screen |
| `order` | `{ "clientOrderUid": "…", "status": "IN_KITCHEN", "number": 42 }` | Optional. For an order-ready screen later. |
| `pairing` | `{ "status": "REVOKED" }` | Drop the token and go to the pairing screen |

Events carry no full payloads: they tell the kiosk what to fetch.

---

### 4.7 `POST /kiosk/v1/orders/verify`

Prices and validates a cart without creating anything. It is called when the customer opens the checkout screen, and again after any change made there. The till runs exactly the checks `POST /orders` runs, so a cart that verifies will place unless something changes in between.

**Request**

```json
{
  "catalogueVersion": "c-81",
  "type": "TAKE_AWAY",
  "lines": [
    {
      "lineUid": "l-1",
      "productId": 15,
      "variantId": 101,
      "quantity": 2,
      "components": [
        { "componentId": 70, "quantity": 1 },
        { "componentId": 71, "quantity": 1 }
      ],
      "removedComponentIds": [],
      "note": null
    }
  ]
}
```

- `lineUid` is chosen by the kiosk, unique within the order. Issues and prices refer to it.
- `components` lists what the customer **picked**, with quantities. Default components the customer kept are not listed. Removing a default one goes in `removedComponentIds`.
- The kiosk sends no prices: the till prices everything.

**Response 200**

```json
{
  "valid": true,
  "catalogueVersion": "c-81",
  "lines": [
    {
      "lineUid": "l-1",
      "unitPrice": 77.00,
      "quantity": 2,
      "total": 154.00,
      "tvaAmount": 14.00,
      "components": [
        { "componentId": 70, "quantity": 1, "unitPrice": 0.00, "free": true },
        { "componentId": 71, "quantity": 1, "unitPrice": 5.00, "free": false }
      ]
    }
  ],
  "totals": {
    "subtotal": 154.00,
    "discount": 0.00,
    "tvaAmount": 14.00,
    "total": 154.00
  },
  "issues": []
}
```

If something is wrong, the response is still `200` with `valid: false`. Each problem is listed in `issues`, and the lines that can be priced still are.

```json
{
  "valid": false,
  "issues": [
    { "lineUid": "l-1", "code": "PRODUCT_UNAVAILABLE", "productId": 15 },
    { "lineUid": "l-2", "code": "COMPONENT_UNAVAILABLE", "componentId": 70 },
    { "lineUid": "l-3", "code": "GROUP_MIN_NOT_MET", "componentGroupId": 9, "min": 1 },
    { "lineUid": "l-3", "code": "GROUP_MAX_EXCEEDED", "componentGroupId": 7, "max": 2 },
    { "lineUid": "l-4", "code": "QUANTITY_LIMIT", "max": 20 },
    { "lineUid": null,  "code": "ORDER_LIMIT", "maxOrderAmount": 2000 }
  ]
}
```

Issue codes: `PRODUCT_UNAVAILABLE`, `VARIANT_UNAVAILABLE`, `COMPONENT_UNAVAILABLE`, `UNKNOWN_PRODUCT`, `UNKNOWN_COMPONENT`, `GROUP_MIN_NOT_MET`, `GROUP_MAX_EXCEEDED`, `COMPONENT_QTY_OUT_OF_RANGE`, `GROUP_NOT_VISIBLE`, `QUANTITY_LIMIT`, `ORDER_LIMIT`, `ORDER_TYPE_NOT_ALLOWED`.

The till only answers `503 TILL_CLOSED` or `409 CATALOGUE_STALE` as errors here. Everything else is an issue.

---

### 4.8 `POST /kiosk/v1/orders`

Places the order. The order is created **held**: it exists on the till with its number, but is not yet confirmed as paid. Header: `Idempotency-Key: <clientOrderUid>`.

**Request**

```json
{
  "clientOrderUid": "0b9e6c1a-4a8e-4b3e-9a51-7f2b7c9e1d10",
  "catalogueVersion": "c-81",
  "type": "TAKE_AWAY",
  "paymentMode": "AT_KIOSK",
  "expectedTotal": 154.00,
  "language": "fr",
  "customerName": null,
  "tableTag": "17",
  "note": null,
  "lines": [ "… same shape as verify …" ]
}
```

- `paymentMode` must be one of the `config.payment.modes`.
- `expectedTotal` is the total the customer saw. If the till's total differs by more than 0.01, nothing is created and the till answers `409 PRICE_CHANGED` with the new verify response in `details`.
- `tableTag` is the number on the customer's table tent (dine-in), or a pager number. It is free text, not a till table id.
- `createdAt` is not sent: the till stamps the time, shift, Z day and order number.

**Response 201** (or `200` with the same body when replayed)

```json
{
  "clientOrderUid": "0b9e6c1a-4a8e-4b3e-9a51-7f2b7c9e1d10",
  "orderId": 9182,
  "number": 42,
  "code": "K3-0042",
  "status": "HELD",
  "paymentMode": "AT_KIOSK",
  "holdExpiresAt": "2026-03-01T12:35:00+01:00",
  "createdAt": "2026-03-01T12:30:02+01:00",
  "totals": { "subtotal": 154.00, "discount": 0.00, "tvaAmount": 14.00, "total": 154.00 },
  "lines": [ "… same shape as verify response lines …" ],
  "ticket": {
    "header": "Yani Sushi",
    "orderLabel": "#42",
    "footer": "Présentez ce ticket au comptoir"
  }
}
```

- `number` is the till's order number (#N, per its numbering mode). Print it big on the ticket.
- `holdExpiresAt` is only present for `AT_KIOSK`.
- `ticket` holds the strings the kiosk prints, so ticket wording is managed with the config.
- Failures: `CART_INVALID` (with issues), `PRICE_CHANGED`, `CATALOGUE_STALE`, `ORDER_LIMIT`, `TILL_CLOSED`, `ACCOUNT_DISABLED`, `KIOSK_DISABLED`.

**Retries.** On a timeout or network error, the kiosk sends the **same** request with the **same** key. It may instead call `GET /orders/{clientOrderUid}`: a `404` there means the order was never created.

**What the till does with it** (for whoever builds it):
- re-prices every product, variant **and component** from its own database (today's `POST /orders` trusts component prices);
- sets `source = 'KIOSK'` and `sourceId = kioskId`, so the orders screen, X/Z and reports can filter kiosk sales;
- attaches the open shift, Z day and order number, like an order rung up on the till;
- keeps the order row on the born-`COMPLETED` rule. "Held" and "paid" are kiosk-facing states derived from other fields (paid = has a ticket). They are **not** written to `order.status`, and the order must not be sent as `ONHOLD`;
- shows held `AT_COUNTER` orders in the till's resume/unpaid list, so the cashier can find #42 and take payment;
- sends the order to the kitchen (KDS and kitchen printer) according to `kitchenFireOn`;
- queues it for the cloud sync like any till order.

---

### 4.9 `POST /kiosk/v1/orders/{clientOrderUid}/payment`

Confirms a payment the kiosk took itself (`paymentMode: AT_KIOSK`) and releases the hold. The till records the payment and the ticket, and fires the kitchen if `kitchenFireOn` is `PAID`. Header: `Idempotency-Key: <clientOrderUid>:pay`.

**Request**

```json
{
  "method": "CARD",
  "amount": 154.00,
  "terminal": {
    "provider": "…",
    "transactionId": "TX-88213",
    "authCode": "123456",
    "maskedPan": "**** 4242",
    "approvedAt": "2026-03-01T12:31:10+01:00"
  }
}
```

**Response 200**

```json
{
  "clientOrderUid": "0b9e6c1a-…",
  "number": 42,
  "status": "PAID",
  "paidAt": "2026-03-01T12:31:11+01:00"
}
```

- `amount` must equal the order total (no partial payment from the kiosk).
- `409 ORDER_NOT_HELD`: the order is already paid (a replay with another key, or the cashier was faster) or cancelled. `details.status` says which.
- `410 HOLD_EXPIRED`: the till already cancelled the order. The card was charged, so the kiosk prints a "see the counter" slip with `transactionId` for a refund. Picking `holdMinutes` well matters here.

---

### 4.10 `POST /kiosk/v1/orders/{clientOrderUid}/cancel`

Drops a held, unpaid order: payment declined, customer cancelled at the terminal, or idle timeout while paying.

**Request**

```json
{ "reason": "PAYMENT_DECLINED" }
```

`reason` is one of `PAYMENT_DECLINED`, `PAYMENT_ABORTED`, `CUSTOMER_CANCELLED` or `IDLE_TIMEOUT`.

**Response 200**

```json
{ "clientOrderUid": "0b9e6c1a-…", "status": "CANCELED" }
```

- The order is cancelled, never deleted, with its reason logged.
- Allowed only while `HELD` and unpaid. A paid order cannot be cancelled from the kiosk (`409 ORDER_NOT_HELD`). Refunds are a cashier action on the till.
- Kitchen lines already fired (`kitchenFireOn: PLACED`) are cancelled on the KDS too.
- Cancelling an already cancelled order returns `200` with the same body.

---

### 4.11 `GET /kiosk/v1/orders/{clientOrderUid}`

Reads back an order this kiosk placed. It's used after a timeout to learn whether the order exists, and to reprint a ticket. A kiosk can only read its own orders.

**Response 200**

```json
{
  "clientOrderUid": "0b9e6c1a-…",
  "orderId": 9182,
  "number": 42,
  "status": "IN_KITCHEN",
  "paymentMode": "AT_COUNTER",
  "paid": false,
  "totals": { "total": 154.00 },
  "createdAt": "2026-03-01T12:30:02+01:00",
  "holdExpiresAt": null
}
```

Kiosk-facing `status` values:

| Status | Meaning |
|---|---|
| `HELD` | Placed, waiting for payment (at the counter or confirmation from the kiosk) |
| `PAID` | Paid, not yet in the kitchen |
| `IN_KITCHEN` | At least one line is being prepared |
| `READY` | All lines done |
| `COLLECTED` | Handed over |
| `CANCELED` | Cancelled (by the kiosk, the cashier or hold expiry) |

These are derived on the till from payment and kitchen line states. They are not a column.

---

### 4.12 `POST /kiosk/v1/heartbeat`

Sent every 60 s. The till shows the kiosk as online on the Devices screen and flags problems. It can also be forwarded to the back-office `POST /api/kiosks/{id}/heartbeat`.

**Request**

```json
{
  "appVersion": "2.0.0+14",
  "screen": "IDLE",
  "catalogueVersion": "c-81",
  "configVersion": "k-12",
  "printer": { "status": "OK" },
  "paymentTerminal": { "status": "OFFLINE" },
  "outboxSize": 0
}
```

- `screen` is one of `IDLE`, `ORDERING`, `PAYING` or `OUT_OF_SERVICE`.
- `printer.status` is one of `OK`, `PAPER_LOW`, `PAPER_OUT` or `OFFLINE`.

**Response 200**

```json
{ "ok": true, "serverTime": "2026-03-01T12:31:00+01:00" }
```

---

## 5. Kiosk behaviour the API relies on

- **Till offline.** If `/health` fails, the kiosk shows "temporarily unavailable" and does not take orders. It does not keep a local order queue to send later: an order the kitchen never saw, paid for at a kiosk, is worse than no order.
- **Mid-order changes.** `catalogue` and `config` events are applied only on idle. `availability` is applied at once: an item in the cart that becomes unavailable is flagged in the cart before checkout.
- **Idle timeout.** If a hold is open when the timeout fires, the kiosk calls cancel (`IDLE_TIMEOUT`) before going back to idle.
- **The outbox holds writes only.** A place, pay or cancel that got no answer is retried with its key until it gets one, then removed. Nothing else is stored.

---

## 6. Mapping from the current app

| Today | Rewrite |
|---|---|
| `POST /api/ksk/login` + business picker | Pairing (4.2) |
| Local config page (~60 settings) | `GET /config` (4.3); only address, token and hardware stay local |
| `GET /api/ksk/menu`, `/component-groups/with-components`, `/variants` into the local DB | `GET /catalogue` (4.4), cached as one JSON document |
| `GET /api/ksk/media` | `config.media` (4.3) |
| Menu packs (`/api/ksk/menus`, `menuId`/`menuProducts`) | Dropped: conditional component groups (`visibleWhenComponentIds`) |
| Catalogue reload from the config page | `catalogue` / `availability` events (4.6), plus polling fallback (4.5) |
| `GET /health` | `GET /kiosk/v1/health` (4.1) |
| `POST /orders` (random code, `ONHOLD`, no password) | `POST /kiosk/v1/orders/verify` + `POST /kiosk/v1/orders` with `clientOrderUid` (4.7, 4.8) |
| Simulated card payment saved locally | `POST /orders/{uid}/payment` (4.9) |
| Nothing | `cancel` (4.10), `GET` order (4.11), `heartbeat` (4.12) |
| Local `orders` / `payments` tables | Removed (the till is the record; only the outbox remains) |
| `standalone` and `user` modes | Dropped: the kiosk always works through a till |

---

## 7. Open questions

1. **Pairing**: approval on the till, in the back office, or both; token lifetime; reinstall; several tills.
2. **Card terminal**: which terminals and SDKs, and whether the kiosk or the till drives the terminal.
3. **Catalogue translations**: the till has no translated product names today. Should the back office add them, or should the kiosk stay single-language for catalogue text?
4. **Kiosk price list**: should a kiosk be bound to a sales channel (its own prices), as Glovo/Jumia are?
5. **Kitchen and printing**: does a kiosk order print on the till's kitchen printer, the KDS, or both? Is a customer copy also printed at the till?
6. **Order-ready screen**: does the `order` event / `GET` order also feed a pickup screen ("#42 ready")?
7. **Hold expiry**: should `holdMinutes` be per kiosk, and what happens on the till when an expired hold had already been fired to the kitchen?
8. **Upsell / promotions**: out of scope for v1. Needs a decision on whether it belongs in the catalogue or in a separate endpoint.
