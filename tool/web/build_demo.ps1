# Builds the browser demo into build\web, ready to upload to any static host.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\web\build_demo.ps1
# Serve the folder over HTTPS (or localhost): the demo stores its database in
# the browser, which browsers only allow on secure origins.
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..\..')

# --pwa-strategy=none: no service worker, so a redeploy reaches visitors on
#   their next visit instead of after a stale cached copy.
# --no-web-resources-cdn: CanvasKit is served from this host, not gstatic.com.
flutter build web --release --pwa-strategy=none --no-web-resources-cdn
if ($LASTEXITCODE -ne 0) { throw "flutter build web failed ($LASTEXITCODE)" }

# The till's pre-built KDS bundle (11 MB) is never fetched by the browser demo.
Remove-Item -Force -ErrorAction SilentlyContinue build\web\assets\assets\kds_web.zip

# Netlify / Cloudflare Pages headers: correct type for the SQLite module, and
# long caching only for the files whose names never change between builds.
@'
/*.wasm
  Content-Type: application/wasm
/canvaskit/*
  Cache-Control: public, max-age=604800
/*
  X-Content-Type-Options: nosniff
'@ | Set-Content -Encoding ascii build\web\_headers

$size = (Get-ChildItem build\web -Recurse | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("Web demo ready in build\web ({0:N1} MB)" -f $size)
