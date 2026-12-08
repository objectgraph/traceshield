# TraceShield

Minimal, hardened, zero-Google-hook macOS (`arm64`) multi-tab web browser built directly on upstream Chromium Stable (`//content` only — zero `//chrome`, DevTools, Crashpad, mDNS, Widevine, or Google telemetry) with an in-process **AdGuard / EasyList / EasyPrivacy** blocker powered by Brave's `adblock-rust`, native macOS Dark Mode, local-only cookies, Incognito mode, browsing data clearing, Passkey/WebAuthn support, and Sparkle 2 updates.

## Repository Layout (~150 KB tracked in Git)

Upstream `chromium/src` is **never patched and never committed**. Everything TraceShield-specific lives here:

- `VERSION` — pinned Chromium Stable tag, build number, and build date
- `config/` — hardened `args.gn` and Developer ID Hardened Runtime entitlements
- `embedder/` — C++/ObjC++ `//content` browser shell, macOS UI, adblock loader, WebAuthn QR/USB/TouchID delegate, About panel, Sparkle 2 updater wrapper
- `adblock_rs/` — Rust `cdylib` (`adblock-rust`) C FFI + FlatBuffer filter compiler
- `filters/custom.txt` — custom adblock rules (public lists fetched & compiled at build time)
- `scripts/` — sync, build, filter refresh, egress audit, Developer ID signing/notarization, and Sparkle 2 R2 publisher
- `.github/workflows/` — daily Chrome Stable macOS watcher + self-hosted Apple Silicon release workflow

## First-Time Setup (New Mac)

```bash
source VERSION
bash scripts/sync.sh "$CHROMIUM_VERSION"
bash scripts/update_filters.sh
bash scripts/fetch_sparkle.sh
bash scripts/build.sh
python3 scripts/audit_egress.py
```

## Updating to New Chrome Stable

```bash
# Auto-detect latest Chrome Stable (Mac), sync, refresh filters, rebuild & audit:
bash scripts/update.sh

# Or pin a specific tag:
bash scripts/update.sh 159.0.8154.60
```

## Signing, Notarizing & Publishing Sparkle 2 Updates

```bash
# Developer ID sign, Apple-notarize, staple, and build dist/releases/TraceShield-<ver>-arm64.dmg:
bash scripts/sign-and-notarize.sh

# Generate Sparkle 2 appcast.xml + binary .delta patches and upload to Cloudflare R2:
bash scripts/publish-release.sh --dry-run
bash scripts/publish-release.sh
```

By default, **automatic background update checks are OFF** (`SUEnableAutomaticChecks = false`) so TraceShield makes zero unsolicited network requests at idle. Users can click **TraceShield → Check for Updates…** or opt in inside **TraceShield → About TraceShield**.
