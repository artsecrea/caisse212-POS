# Sales channels: provider prices on the POS (bms V214_15)

Copied from the backend's `docs/pos-sales-channels.md`, sections 1–6, plus the backend's answers
to the POS questions (2026-12-09).

**Backend status:** V214_15 is on bms branch `feature/agenda-staff-helper`. It is uncommitted and
not deployed.

**POS decisions (user, 2026-12-09):**
- The channel picker comes right after choosing Delivery, and it can also be reached from the order
  type chooser.
- Changing the channel re-prices:
  - the unpaid lines;
  - the product grid prices;
  - the component prices in the product dialog.
- Settings: a switch for the X/Z "by channel" band. Channels themselves are managed in the back
  office only.
- No per-component overrides in v1: `adjustModifiers` covers add-ons. Component overrides are in
  the backend's V2 notes.

## Backend answers

1. **Sync.**
   - `GET /api/pos/sales-channels` returns the full list, not a delta.
   - Upsert by id, delete local channels whose id is absent, and replace each channel's `prices[]`
     as a whole.
   - SSE: the `pos-command` event `{"type":"sales_channels_updated"}`.
2. **Order push fields.**
   - `salesChannelId`: null means unchanged, 0 means clear, an id links the order.
   - `salesChannelName`: a snapshot, at most 80 characters.
   - There is no per-line base price field. The backend never validates or recomputes prices and
     never rejects an order because of the channel.
3. **Rounding and matching.**
   - Rounding applies to the unit price, before × qty.
   - A variant line uses only the exact (productId, variantId) row. A product-level row never
     applies to a variant.
   - A sale in another unit never takes an override: the rule applies to that unit's price.
4. **orderType** only filters which channels are offered (null means every type). If the order type
   changes to one the channel doesn't allow, clear the channel after confirming.
5. **Permissions:** there is no server token. Gate it locally if wanted.
6. **Reports:** the session email and the Z payload expect nothing about channels. The X/Z band is
   built locally from the orders.

## 1. What it is

Some restaurants sell through a delivery provider that has no API integration with us (for example
Glovo without the integration, Jumia, or a phone line). Those providers have their own prices,
usually the house price plus a markup.

A sales channel is one of those providers. When the cashier sets the order type (usually DELIVERY),
the till offers a channel picker. Picking a channel re-prices the ticket locally. The server never
re-prices anything: the line prices the till pushes are what the order is worth.

## 2. Pricing rule (the till computes this)

For each line, the channel price is resolved in this order:
1. An explicit override from `prices[]` matching (productId, variantId) → use it.
2. Otherwise, the channel rule applied to the base price → adjust, then round.
3. No channel → the base price, as today.

The base price is what the till charges today without a channel: the variant price, else the
product price, or the unit price for a sale unit (`units[].price`, else base × factor).

Matching overrides:
- A product without a variant, sold in its base unit → the row with productId = P and
  variantId = null.
- A variant line → the row with productId = P and variantId = V. A product-level row (variantId =
  null) never applies to a variant line.
- Sold in another unit (box, dozen…) → no override, since overrides are per base unit. Apply the
  rule to that unit's price.

The rule (adjustMode, adjustValue, roundingStep, roundingMode):

```
adjusted = PERCENT → base × (1 + adjustValue / 100)
           FIXED   → base + adjustValue   (per unit; may be negative)
           NONE    → base                 (rounding is ignored for NONE)
if roundingStep == null or adjustMode == NONE:
    price = round(adjusted, 2 decimals, HALF_UP)
else:
    price = roundTo(adjusted / roundingStep, 0 decimals, mode) × roundingStep
            mode: NEAREST = HALF_UP, UP = CEILING, DOWN = FLOOR
price = max(price, 0)
```

Use decimal arithmetic. Never use double for this: 34.50 × 1.18 must give 40.71 exactly.

Reference cases (base | rule | step/mode → result), all in the backend test suite:

| Base | Rule | Step / mode | Result |
|---|---|---|---|
| 50 | PERCENT 20 | – | 60.00 |
| 34.50 | PERCENT 18 | 1 / UP | 41.00 |
| 34.50 | PERCENT 18 | 0.5 / NEAREST | 40.50 |
| 34.50 | PERCENT 18 | 1 / DOWN | 40.00 |
| 50 | FIXED 5 | – | 55.00 |
| 3 | FIXED -5 | – | 0.00 |
| 34.50 | NONE | 1 / UP | 34.50 |
| 50 | PERCENT -10 | – | 45.00 |

- **Modifiers (options):** if `adjustModifiers` is true, apply the rule to each option price. There
  are no per-option overrides. If it is false, option prices are unchanged.
- **Menu packs:** apply the rule to the pack price. The children inside a pack stay as today,
  because the pack price governs.
- **Manual prices:** a line whose price the cashier typed by hand keeps it. Don't re-price it.
- **Discounts:** line and ticket percentages apply on top of the channel price, as they do on house
  prices today.
- **Delivery fee:** unchanged and separate. It is never part of the line prices.

## 3. Picking and changing the channel on a ticket

- Offer only channels where `isActive` is true and `orderType` is null or equals the ticket's type
  (DINE_IN / TAKE_AWAY / DELIVERY). Sort by sortOrder, then by name.
- "No channel" must always be an option. It means house prices.
- Picking or changing the channel re-prices every existing line that was not priced by hand. Every
  line added afterwards uses the channel too.
- If the ticket already has a payment, do not allow the channel to change: the paid amount was
  computed on the old prices. Ask the cashier to cancel the payment first.
- Changing the order type to one the channel doesn't allow should clear the channel. Ask the
  cashier to confirm, because the lines go back to house prices.
- Print the channel name on the receipt and the kitchen ticket header, for example "GLOVO · #A123".

## 4. Sync

`GET /api/pos/sales-channels` takes the same headers as the other catalogue pulls: Authorization,
X-POS-Name, X-Tenant-ID. It returns the channels of the terminal's business plus the shared ones
(`businessId` = null).

```json
{
  "channels": [
    {
      "id": 12, "code": "GLOVO", "name": "Glovo", "color": "#FFC244",
      "orderType": "DELIVERY",
      "adjustMode": "PERCENT", "adjustValue": 20.00,
      "roundingStep": 1.00, "roundingMode": "UP",
      "adjustModifiers": false,
      "sortOrder": 0, "isActive": true, "businessId": 4,
      "prices": [
        { "productId": 931, "variantId": null, "price": 55.00 },
        { "productId": 940, "variantId": 1207, "price": 89.00 }
      ]
    }
  ]
}
```

Field notes:
- `orderType`: null means the channel is offered for every type.
- `adjustValue`: 0 when `adjustMode` is NONE.
- `roundingStep`: null means round to cents.
- `isActive`: false means keep the row locally but don't offer it.
- `prices[]`: only live products and variants, never priced in another unit.

When to pull:
- with every catalogue sync, alongside /products and /variants;
- immediately when the SSE `pos-command` event `{"type":"sales_channels_updated"}` arrives. It is
  sent after every back-office change to a channel or its prices. Product and variant deletes don't
  send it: their overrides go away on the next regular sync, and the till ignores overrides for
  products it no longer has.

How to store it:
- The list is full: upsert by id, and delete local channels whose id is absent. Replace each
  channel's prices as a whole (natural key channelId + productId + variantId).
- Keep the previous local copy when the request fails (network, 5xx). Never wipe the table on an
  error or on a truncated response.
- Ignore `prices[]` entries whose product or variant you don't have locally. Don't treat them as an
  error.
- The pull is served from a server cache, so it is cheap to call.

## 5. Pushing the order

The order push (v1 or v2, single or bulk) gains two optional fields:

```json
{ "code": "A123", "type": "DELIVERY", "salesChannelId": 12, "salesChannelName": "Glovo",
  "products": [ { "productId": 931, "unitaryPrice": 55.0 } ] }
```

`salesChannelId`:
- absent or null → unchanged (on create: no channel);
- 0 → clear the channel from the order;
- an id → link the order. The server keeps `salesChannelName` as the snapshot, or uses its own
  name if the field is absent.

Other rules:
- `unitaryPrice` and the option price must be the channel prices the till computed. The server
  stores them as sent.
- The server never rejects an order because of the channel. If the id is unknown, belongs to
  another business or comes from another tenant, the order is saved without the link and keeps
  `salesChannelName` as text. A channel deleted after the sale still links, so late pushes of old
  orders work.
- Store `salesChannelId` and `salesChannelName` on the local order too. Don't rely on a join to the
  local channel table: the row disappears when the channel is deleted (absence means delete), and
  old receipts would then show nothing.

Order reads (`GET /pos/orders/{code}`, `/pos/sessions/{code}/orders` and the web order APIs) now
return `salesChannelId` and `salesChannelName`.

## 6. Edge cases

- **Product deleted in the back office:** the server purges its overrides. The next pull no longer
  lists them, and the product sync removes the product.
- **Variants re-created by a product save (new variant ids):** the server moves the overrides to
  the new ids. The pull after the product sync has them.
- **Channel deactivated:** it stays in the pull with `isActive` false. Hide it from the picker. Open
  tickets on it keep their prices until changed.
- **Channel deleted:** it is absent from the pull, so delete it locally. Orders keep their snapshot.
- **Price changed while a ticket is open:** don't re-price open tickets silently. New lines use the
  new price.
- **Offline:** use the local copy and push later, as usual.
- **Old till build without this feature:** it sends no `salesChannelId`. Nothing changes for it.

## POS as built (schema v69, 2026-12-09)

- **Storage:** `sales_channels` and `sales_channel_prices` are replaced whole by each pull. A 404 or
  an error keeps the local copy. The order keeps a `sales_channel_id` / `sales_channel_name`
  snapshot.
- **Sync:** `DataSyncService.syncSalesChannels()` runs with `syncAllData` and on the SSE event
  `sales_channels_updated`.
- **Pricing:**
  - `SalesChannel.applyRule` does exact integer arithmetic and is checked against every reference
    case in `test/sales_channel_test.dart`.
  - `repriceItems` moves a line or an option only when its price is what the previous channel (or
    house) charges for it today. Hand-typed prices, free-allowance options and catalogue changes
    made while the ticket was open stay as they are.
  - TVA is scaled at the catalogue rate.
- **UI:**
  - The channel step comes after Delivery in the order-type chooser. The step is skipped when no
    channel is offered.
  - The order-type button reads "Delivery · Glovo".
  - A tappable channel line sits in the order panel header.
  - A type change that the channel doesn't allow asks before going back to house prices.
  - A ticket with any payment refuses a channel change.
- **Grid and dialog:**
  - Tile prices, variant prices and option prices (through `pricedProductComponentsProvider`)
    follow the ticket's channel.
  - Barcode adds and quick-create adds use the channel too.
- **Printing:** the order ticket, the kitchen ticket and the payment receipts print
  "Type: Delivery · Glovo".
- **X/Z:** a "Sales by channel" band (`ZReportSection.byChannel`) is shown by default and can be
  switched off in Settings → Z report sections. It prints only when the period has a channel order,
  and it uses the same money basis as the tag band (line nets).
- **Session details:** the same split appears under the payment summary, plus the expenses line.
- **Push:** `salesChannelId` is always sent (0 = no channel), along with `salesChannelName`. The
  pull keeps the local value when the server omits the field.
- **Not covered in v1:**
  - Weighed (scale) lines and removal charges stay at house prices.
  - Picking a table (which forces DINE_IN) doesn't clear a DELIVERY-only channel.
- **KDS (2026-12-10):** the KDS feed carries `salesChannelName`. The KDS app shows it as a
  storefront chip in the ticket header (pos/kds, uncommitted), and the POS kitchen board shows it
  next to the table or type.
