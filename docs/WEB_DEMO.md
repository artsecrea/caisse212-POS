# Web demo

The browser build of the POS is always a demo (`kWebDemo` in
`lib/demo/web_demo.dart` is `kIsWeb`). A prospect opens a link and uses the real
till screens on a sample restaurant; nothing reaches a server or a printer.

## What the visitor gets

- Login screen with two accounts: **Gérant** (PIN/password `1234`, every
  permission) and **Caissier** (`0000`, cashier permissions).
- "Café Démo": 9 categories, ~45 products in DH with 10 % TVA included, option
  groups (sucre, sauce, suppléments, taille, cuisson), 14 tables in Salle and
  Terrasse, 2 waiters, 3 customers (`lib/demo/demo_catalogue.dart`).
- Every print (receipt, kitchen ticket, X/Z reports) opens on screen as a
  paper preview (`lib/demo/demo_ticket_preview.dart`).
- A banner on every screen says it is a demo, with **Réinitialiser la démo**.

Each browser keeps its own database (OPFS or IndexedDB), so visitors never see
each other's orders, and a reload keeps the visitor's work. Reset (or a full
logout from Settings) switches to a fresh database generation and seeds again;
rows are never deleted, because closed-Z orders are locked by triggers.

## How it is wired

| Till | Web demo |
|---|---|
| SQLite file through ffi | SQLite WebAssembly: `web/sqlite3.wasm` + `web/drift_worker.js` (`lib/platform/db_connection_web.dart`) |
| `dart:io` `Platform` | `AppPlatform` (`lib/platform/app_platform.dart`): all `is*` false on web |
| Backend API | `ApiService` rejects every request at once as offline |
| Sync job, SSE, LAN server, mDNS, updater, network watch | not started |
| Thermal printers | `PrintingService.screenSink` → on-screen preview |
| Windows-only ffi (printer queues, process kill, remote SQL) | web stubs picked by conditional imports |

Hidden on web: exit-to-tenant, fullscreen, sync, server config and issue report
on the login screen; the "Mettre à jour" button, Agenda, "Signaler un problème"
and "Quitter l'application" in the top bar.

## Build and host

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tool\web\build_demo.ps1
```

Upload `build\web` to any static host over HTTPS (Cloudflare Pages, Netlify,
an nginx folder). Browsers only give storage to secure origins, so plain `http://`
works on `localhost` only. To serve under a sub-path, add
`--base-href /demo/` to the build command in the script.

After upgrading **drift** or **sqlite3**, refresh the two runtime files:

- `web/sqlite3.wasm`: from the sqlite3.dart release matching the `sqlite3`
  version in `pubspec.lock` (`https://github.com/simolus3/sqlite3.dart/releases`)
- `web/drift_worker.js`:
  `dart compile js -O4 -o web/drift_worker.js tool/web/drift_worker.dart`

`test/web_demo_catalogue_test.dart` fails when a schema change breaks the
sample data.
