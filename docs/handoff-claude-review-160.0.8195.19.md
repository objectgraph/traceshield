# Code Review Handoff — TraceShield `160.0.8195.19` (Build 2 + Internal Fixes)

- **Author:** Antigravity
- **Date:** 2026-12-12
- **Repository:** `/Users/gavi/work/traceshield` (`objectgraph/traceshield`, private)
- **Baseline:** `4c78a90..9cda8c8` (first full review of the entire TraceShield codebase) **plus uncommitted internal-review fixes `I1`–`I7`** in the working tree.
- **Upstream Chromium:** `/Users/gavi/work/traceshield/chromium/src` at exact tag `160.0.8195.19` — **0 patches** (`git status --untracked-files=no` is clean).
- **Release note:** Do not commit, push, sign, or publish during review rounds unless Gavi asks. `scripts/sign-and-notarize.sh` and `scripts/publish-release.sh` publish to Cloudflare R2 and Sparkle `appcast.xml` only on Gavi's word.
- **Reviewer instructions:** **Write findings in the last section of this file; change no code unless asked.** Keep using this same file for rechecks.

---

## Read first

1. `README.md` — architecture, zero-Google-hook invariant, and release pipeline
2. `VERSION` — pinned Chromium Stable version (`160.0.8195.19`), build number, date
3. `config/args.gn` — hardened GN flags (`is_official_build`, `v8_enable_sandbox`, no Widevine/mDNS/Reporting/Remoting)
4. `config/TraceShield.entitlements` and `config/TraceShieldHelper.entitlements` — Hardened Runtime entitlements
5. `scripts/audit_egress.py` — automated zero-egress, adblock, surrogate, redirect, WebSocket, and AES-256-GCM storage audit

---

## The range

This is the first formal code review of TraceShield, so the range covers the entire tracked codebase from initial commit `4c78a90` through `9cda8c8`, **plus** the uncommitted internal-review fixes (`I1`–`I7`) currently in the working tree.

Inspect the tracked source files and uncommitted diff (excluding upstream `chromium/`, `depot_tools/`, `dist/`, `third_party/`, compiled prebuilts, filter binaries, and this handoff file):

```sh
cd /Users/gavi/work/traceshield

# Full commit log (code only)
git log --oneline --stat -- . \
  ':!chromium' ':!depot_tools' ':!dist' ':!embedder/prebuilt' \
  ':!filters/*.dat' ':!filters/resources.json' ':!third_party' ':!docs/handoff-*.md'

# Uncommitted internal-review fixes (I1–I7) on top of 9cda8c8
git diff -- . ':!docs/handoff-*.md'

# All tracked source files
git ls-files -- . ':!embedder/prebuilt' ':!third_party' ':!embedder/app/*.car' ':!embedder/app/*.icns'
```

To verify Chromium 160 upstream APIs referenced by `embedder/`, read directly from `/Users/gavi/work/traceshield/chromium/src/` (clean checkout at tag `160.0.8195.19`).

---

## What changed

### Commit history (`4c78a90..9cda8c8` + uncommitted `I1`–`I7`)

| Ref | Date | Summary |
| --- | --- | --- |
| `4c78a90` | 2026-12-08 | Initial TraceShield macOS browser on Chromium `159.0.8154.59` (`//content` embedder, `adblock-rust` C FFI, macOS UI, WebAuthn QR/USB/TouchID, Sparkle 2, `audit_egress.py`, notarization & R2 publish scripts) |
| `2e10e78` | 2026-12-08 | Update `adblock-rust` and filter lists automatically on Chrome Stable bumps (`scripts/update.sh`, workflows) |
| `a3a2a76` | 2026-12-08 | Build 3: HTML5 tab fullscreen, local bookmarks (`bookmarks.json`), Client Hints (`Google Chrome` brand), Google sign-in UA quirk (`accounts.google.com`) |
| `be9f0d0` | 2026-12-09 | Build 4: `CLIPBOARD_SANITIZED_WRITE` permission, tab favicons, pinned tabs (`pinned_tabs.json`), native page context menu |
| `1e7480f` | 2026-12-09 | Build 5: No-op `BadgeService` / `ShareService` Mojo binders (fixes Outlook/Teams renderer crash), per-site mic/camera prompts (`clean_site_permissions.*`, `clean_media_mac.*`), updated macOS app icon |
| `5fde4ec` | 2026-12-10 | Build 6: 12 uBlock/AdGuard filter lists (768k rules), 241 scriptlets & redirect surrogates (`assemble_resources.rs`), Mojo `CleanAdblockRenderer` bridge (`clean_content_renderer_client.*`), `$csp=` injection & `301`/`302` redirect interception (`AdblockProxyingURLLoader`), WebSocket blocking, tab splitting/drag-out, bookmark address-bar autofill, autofocus |
| `b8b7acc` | 2026-12-10 | Build 1 (`160.0.8195.19`): Chromium 160 upgrade, macOS Keychain AES-256-GCM cookie & HTTP cache encryption (`clean_storage_encryption.{h,mm}`), tightened entitlements, `terminate:` + `SIGTERM` graceful flush |
| `9cda8c8` | 2026-12-10 | Build 2 (`160.0.8195.19`): automatic zero-logout legacy plaintext cookie migration (`MigrateLegacyPlaintextCookies` + `VACUUM`), extended `audit_egress.py` |
| *uncommitted* | 2026-12-12 | Internal-review P1 fixes **`I1`–`I7`** (13 files, `+432/-157`): Keychain `kTemporarilyUnavailable` & transactional migration, WebSocket worker `site_for_cookies` + `User-Agent`, renderer `WeakPtr` UAF & procedural JS hardening, `$csp=` `parsed_headers` security-header preservation, deterministic shutdown & helper `SIGTERM` restore, `WeakPtr<CleanWindow>` for popover/context menu, background-tab sheet spoofing & Incognito media resurrection fixes |

### Tracked subsystem file map

- **App / startup / entitlements:** `embedder/app/{clean_main_mac.cc,clean_content_main.{h,cc},clean_main_delegate.{h,cc},paths_mac.{h,mm},app-Info.plist,framework-Info.plist,helper-Info.plist}`, `embedder/BUILD.gn`, `config/{args.gn,TraceShield.entitlements,TraceShieldHelper.entitlements}`
- **Storage encryption, network & lifecycle:** `embedder/browser/{clean_storage_encryption.{h,mm},clean_content_browser_client.{h,cc},clean_browser_context.{h,cc},clean_browser_main_parts.{h,cc},clean_browser_main_parts_mac.mm,clean_application_mac.{h,mm}}`
- **Adblock FFI, proxy & renderer:** `adblock_rs/{Cargo.toml,include/clean_adblock.h,src/lib.rs,src/bin/compile_filters.rs,src/bin/assemble_resources.rs}`, `embedder/adblock/{clean_adblock_manager.{h,cc},adblock_url_loader_factory.{h,cc}}`, `embedder/common/clean_adblock.mojom`, `embedder/renderer/clean_content_renderer_client.{h,cc}`
- **Windows, tabs, bookmarks, permissions, WebAuthn & updater:** `embedder/browser/{clean_window.{h,cc},clean_window_mac.mm,clean_bookmarks.{h,cc},clean_pinned_tabs.{h,cc},clean_site_permissions.{h,cc},clean_permission_manager.{h,cc},clean_media_mac.{h,mm},clean_webauthn_mac.{h,mm},clean_updater_mac.{h,mm},clean_about_mac.{h,mm}}`
- **Scripts & CI:** `scripts/{build.sh,audit_egress.py,update_filters.sh,update.sh,sync.sh,gn_gen.sh,fetch_sparkle.sh,sign-and-notarize.sh,publish-release.sh}`, `.github/workflows/{watch-chromium-stable.yml,build-release.yml}`

---

## What was checked

### Verified on the current working tree (`9cda8c8` + `I1`–`I7`)

1. **Full Release `arm64` build:** `bash scripts/build.sh` — compiled & linked cleanly (`0` errors, `TraceShield.app` `8195.19.2`, Sparkle 2 bundled).
2. **Automated zero-egress, adblock & encryption audit:** `python3 scripts/audit_egress.py --idle-seconds 8` — **PASSED**:
   - `Max multi-process count observed: 8`
   - `External HTTP/CONNECT proxy requests: 0`, `External sockets observed via lsof: 0`
   - Tracking query params stripped (`/?ok=1`), JS + WebGL + H.264/AAC verified, `geolocation`/`notifications`/`microphone`/`camera`/`midi` denied under `--deny-media-prompts`
   - Adblock: `gaSurrogateActive=true`, `doubleclick=blocked`, `redirectTracker=blocked`, `trackerWebSocket=blocked`, `benignLocalExecuted=true`
   - Storage encryption: `Legacy plaintext cookie zero-logout migration: sent_to_server=True, encrypted_on_disk=True`; `On-disk cookie encryption (ts1 AES-256-GCM): ok=True, plaintext_leak=False`; `On-disk HTTP cache encryption (EncryptedCache): files=8, plaintext_leak=False`
   - Graceful `SIGTERM` shutdown exited cleanly within the 5s window (verifying `I5`)
3. **Rust FFI & bundled filter smoke test:** `cargo test --release -- --nocapture` in `adblock_rs/` — **PASSED** (1/1 passed: YouTube 38 hide / 4 procedural / 88 KB scriptlets; X 44 hide / 42 KB; Reddit 657 hide / 33 KB; `analytics.js` & `adsbygoogle.js` surrogate data URLs).
4. **Upstream cleanliness:** `chromium/src` verified at exact tag `160.0.8195.19` with zero tracked modifications.
5. **Earlier live verification on `9cda8c8` (notarized DMG in `/Applications/TraceShield.app`):**
   - Real user profile `~/Library/Application Support/TraceShield/Cookies`: 490 rows, `0` plaintext, all encrypted (`ts1`); legacy `Cache/` removed; `EncryptedCache/` had ~4,948 files (`0` plaintext HTTP/HTML signatures across 500 sampled files).
   - Live site tests by Gavi: `adblock-tester.com` (96/100; 4 pts are intentional AdSense/GA stealth surrogates), EFF Cover Your Tracks (both tracker rows green), X & Reddit ads removed, Outlook/Teams stability, Google SSO, Wordle Share clipboard write.

### What was *not* checked

- Live fault-injection with a locked macOS Login Keychain (`errSecInteractionNotAllowed`) or denied Keychain ACL prompt.
- Concurrent launch of two `TraceShield.app` instances against the same profile directory.
- Hardware camera/microphone capture, live revocation, and USB/caBLE/Touch ID WebAuthn hand-tests after `I7`.
- Long-running memory/descriptor leak profiling (Instruments) or heavy SPA procedural-filter CPU profiling.
- Intel (`x86_64`) Macs — TraceShield targets Apple Silicon (`arm64`) only.

---

## Where to look hardest

1. **Storage encryption & Keychain failure modes (`clean_storage_encryption.mm`, `clean_content_browser_client.cc`):** Verify `I1`'s `KeyError::kTemporarilyUnavailable` handling against Chromium 160's `OSCryptAsync`, `SQLitePersistentCookieStore`, and `OSCryptCacheEncryptionDelegate` (including `cache_key.enc`, `unsandboxed_data_path` vs `trigger_migration`, and Network Service sandbox permissions).
2. **Shutdown, AppKit modal loops, and `NSWindow` / `CleanWindow` lifetimes (`clean_application_mac.mm`, `clean_browser_main_parts*.{cc,mm}`, `clean_window.{h,cc}`, `clean_window_mac.mm`):** Verify `I5`/`I6` for re-entrancy, sheet dismissal, `g_screen` teardown order, tab drag/detach/attach loops, and any remaining `raw_ptr<CleanWindow>` or `base::Unretained` hazards.
3. **Renderer injection & URLLoader proxying (`clean_content_renderer_client.cc`, `adblock_url_loader_factory.cc`, `adblock_rs/src/lib.rs`):** Verify `I3`/`I4` against Blink document lifecycle (`DidCommitProvisionalLoad`, `RunScriptsAtDocumentStart`, `document.open()`, BFCache), `NavigationURLLoaderImpl::ParseHeaders`, CORS/CORP/COEP on surrogate responses, and FlatBuffer / procedural-JSON trust boundaries.
4. **WebSocket interception (`clean_content_browser_client.cc`):** Verify `I2` against `WebSocketConnectorImpl::Connect()` for both frame and ServiceWorker/SharedWorker WebSockets, header forwarding, and per-site pause.
5. **Media permissions, WebAuthn, and Incognito isolation (`clean_media_mac.mm`, `clean_site_permissions.cc`, `clean_permission_manager.cc`, `clean_webauthn_mac.mm`, `clean_window.cc`):** Verify `I7` and check for cross-origin iframe bypasses, active-capture revocation, Incognito leaks to disk or global state, and background-tab spoofing.
6. **Hardening & supply chain (`clean_main_delegate.cc`, `config/*.entitlements`, `scripts/sign-and-notarize.sh`, `scripts/update_filters.sh`):** Verify helper entitlements, CLI flag blocking, and build-time filter/scriptlet ingestion.

---

## Internal review

A 3-way read-only internal review was run across (1) Storage/Security/Lifecycle, (2) Adblock/URLLoader/Renderer, and (3) Windows/Media/WebAuthn/Incognito, cross-checked directly against Chromium 160 in-tree sources and `adblock-0.13.6`.

### Fixed in internal review (`I1`–`I7`, uncommitted on top of `9cda8c8`)

- **I1 (P1) — Keychain failure ephemeral fallback & non-transactional cookie migration** (`embedder/browser/clean_storage_encryption.mm`):
  - *Was wrong:* On any Keychain lookup/store error (locked Keychain, user deny, `errSecDuplicateItem` race), `LoadOrCreateMacKeychainKey()` fell back to a random ephemeral key under the same tag `"ts1"`. `MigrateLegacyPlaintextCookies()` could then encrypt persistent plaintext cookies with that throwaway key and `VACUUM` them away permanently, and `OnEncryptorReadyForCache()` would overwrite `Network/cache_key.enc` with an ephemeral-wrapped key. Unexpected-size Keychain items were also silently deleted, and `SELECT` in `MigrateLegacyPlaintextCookies()` ran outside `sql::Transaction` with `exclusive_locking = true`.
  - *Fix:* Return `base::unexpected(KeyError::kTemporarilyUnavailable)` on Keychain errors (retry `SecItemCopyMatching` on `errSecDuplicateItem`; refuse to delete unexpected-size items); in `OnEncryptorReadyForCache()`, preserve `cache_key.enc` and return empty key when `!encryptor->IsEncryptionAvailable()` or `flags.temporarily_unavailable`; in `MigrateLegacyPlaintextCookies()`, open with `set_exclusive_locking(false)`, assert synchronous `GetInstance` completion via `CHECK(callback_invoked)`, and wrap `SELECT` + `UPDATE` inside a single `sql::Transaction`. (`--ephemeral-encryption-key` still uses an ephemeral key for isolated audit runs.)
  - *Verified:* `scripts/build.sh` + `scripts/audit_egress.py` passed (including pre-seeded legacy cookie migration and encrypted cache).

- **I2 (P1) — ServiceWorker/SharedWorker WebSocket adblock bypass & dropped `User-Agent`** (`embedder/browser/clean_content_browser_client.cc`):
  - *Was wrong:* When Chromium 160 calls `CreateWebSocket()` with `frame == nullptr` (ServiceWorker/SharedWorker), `page_url` was empty, so `CleanAdblockManager::CheckNetwork()` fell back to `source_str = request_url`, making every worker WebSocket look first-party and bypassing `$third-party` / `$domain=` rules. In addition, `CreateWebSocket()` passed empty `additional_headers`, dropping `user_agent` (which `WebSocketConnectorImpl::Connect()` delegates to `CreateWebSocket()` when `WillInterceptWebSocket()` returns `true`). Also null-checked `browser_context()` in `GetSandboxedStorageServiceDataDirectory()` and `GetNetworkContextsParentDirectory()`.
  - *Fix:* Fall back to `site_for_cookies.RepresentativeUrl()` when `frame == nullptr`, and forward `user_agent` as `net::HttpRequestHeaders::kUserAgent` in `additional_headers`; add null guards on `browser_context()`.
  - *Verified:* `scripts/build.sh` + `scripts/audit_egress.py` (`trackerWebSocket=blocked`).

- **I3 (P1) — Renderer UAF after MAIN-world `ExecuteScript`, raw JS splicing & stale frame resources** (`embedder/renderer/clean_content_renderer_client.cc`, `embedder/browser/clean_window.cc`):
  - *Was wrong:* `ApplyAtDocumentStart()` called `web_frame->ExecuteScript()` (MAIN-world scriptlets can synchronously detach/destroy the frame, triggering `OnDestruct()` -> `delete this`) and then read `this->pending_procedural_json_` and dereferenced dangling `web_frame`. `AddInterface` bound `base::Unretained(this)` without `RemoveInterface` on teardown. `BuildProceduralRunnerScript()` spliced raw `procedural_json` directly into JS, kept stateful `g`/`y` regex flags, self-triggered `MutationObserver` via `el.remove()`, appended `el.style.cssText` unboundedly, and lacked `try/catch` around `applyAction`. `ReadyToCommitNavigation()` skipped clearing renderer resources on non-HTTP(S)/error pages and used `web_contents()->GetLastCommittedURL()` for subframes.
  - *Fix:* Move pending payloads to locals and clear members before injection; guard `ExecuteScript` with `base::WeakPtr<CleanAdblockFrameObserver>` and re-fetch `render_frame()->GetWebFrame()`; match full origin (`DeprecatedGetOriginAsURL()`); bind Mojo interface with `WeakPtr` and call `RemoveInterface()` in `OnDestruct()`. Encode `procedural_json` as a JSON string literal via `base::JSONWriter::Write` into `JSON.parse(...)`; strip `g`/`y` regex flags; disconnect/re-observe `MutationObserver` around `runAll()`; deduplicate `style` actions per element via `WeakMap`; wrap `applyAction` in `try/catch` and split multi-class `remove-class`. In `ReadyToCommitNavigation()`, send empty resources on non-HTTP(S)/error navigations and use `rfh->GetOutermostMainFrame()->GetLastCommittedURL()`.
  - *Verified:* `scripts/build.sh` + `scripts/audit_egress.py`.

- **I4 (P1) — `$csp=` injection stripping real HTTP security headers when `parsed_headers` is null + redirect `source_url_` staleness** (`embedder/adblock/adblock_url_loader_factory.cc`):
  - *Was wrong:* In `AdblockProxyingURLLoader::OnReceiveResponse()`, when `head->parsed_headers` was null, allocating `network::mojom::ParsedHeaders::New()` with only the injected `$csp=` caused `NavigationURLLoaderImpl::ParseHeaders()` to skip parsing real HTTP security headers (site CSP, `X-Frame-Options`, COOP/COEP/CORP, `Clear-Site-Data`). Neither `csp` nor surrogate MIME was validated with `net::HttpUtil::IsValidHeaderValue()`, surrogate MIME parameters were not parsed with `ParseContentType()`, `Cross-Origin-Resource-Policy: cross-origin` was missing on surrogates, and `source_url_` was not updated on main-document redirects.
  - *Fix:* Validate `csp` with `net::HttpUtil::IsValidHeaderValue()`; only append to `head->parsed_headers` when it is already non-null (leaving null null so Chromium parses all headers together). Update `source_url_` on `is_main_doc_` redirects in `OnReceiveRedirect()` and `FollowRedirect()`. Parse surrogate `Content-Type` with `net::HttpUtil::ParseContentType()` + header validation and add `Cross-Origin-Resource-Policy: cross-origin`.
  - *Verified:* `scripts/build.sh` + `scripts/audit_egress.py` (`gaSurrogateActive=true`, `redirectTracker=blocked`).

- **I5 (P1) — Shutdown infinite loop on modal sheets, premature `PlatformShutdown()`, re-entrancy & helper `SIG_IGN` leak** (`embedder/browser/clean_application_mac.mm`, `embedder/browser/clean_browser_main_parts_mac.mm`, `embedder/browser/clean_browser_main_parts.cc`, `embedder/browser/clean_window.{h,cc}`, `embedder/browser/clean_window_mac.mm`, `embedder/app/clean_main_mac.cc`):
  - *Was wrong:* `CleanWindow::Shutdown()` spun `while (!windows().empty()) { windows().back()->Close(); }` calling `[window performClose:nil]`, which beeps and refuses to close when any modal sheet/alert is attached (100% CPU hang on ⌘Q/`SIGTERM`). `terminate:` called `Shutdown()` directly inside the running `RunLoop`, deleting `g_screen` and `g_window_map` before teardown finished and double-running `Shutdown()` in `PostMainMessageLoopRun()`. `sigterm_source` was never cancelled, and `signal(SIGTERM, SIG_IGN)` leaked into all spawned Helper processes.
  - *Fix:* Added idempotent `CleanWindow::RequestShutdown()` (called by `terminate:` after aborting any active modal, and `sigterm_source` cancels itself before calling `terminate:`) which snapshots windows via `WeakPtr`, force-dismisses sheets and closes windows via `[delegate detachAndCloseWindow]` + deterministic `delete this`, and runs `RunQuitClosure()` without deleting `g_screen`. Split `CleanWindow::ShutdownPlatform()` to run *after* `BrowserContext` teardown in `PostMainMessageLoopRun()`. Restored `signal(SIGTERM, SIG_DFL)` in `clean_main_mac.cc` under `HELPER_EXECUTABLE`.
  - *Verified:* `scripts/build.sh` + `scripts/audit_egress.py` (clean `SIGTERM` exit + flushed encrypted cookies/cache).

- **I6 (P1) — Dangling `raw_ptr<CleanWindow>` / UAF in Shield popover, page context menu & `CleanWindowDelegate`** (`embedder/browser/clean_window.{h,cc}`, `embedder/browser/clean_window_mac.mm`):
  - *Was wrong:* `CleanShieldPopoverController` and `CleanPageContextMenuHandler` held raw `raw_ptr<CleanWindow>` pointers that dangled when a window closed during async popover fade-out or nested `NSMenu` tracking (`window.close()` / `SIGTERM`). `CleanWindowDelegate::performAction:` and `toggleShieldPopover:` did not null-check `_owner`, `PlatformCleanUp()` did not detach the delegate, and `~CleanWindow()` did not null `fullscreen_web_contents_` before `tabs_.clear()`.
  - *Fix:* Exposed `CleanWindow::GetWeakPtr()`, switched `CleanShieldPopoverController` and `CleanPageContextMenuHandler` to `base::WeakPtr<CleanWindow>`, guarded `performAction:` and `toggleShieldPopover:`, called `[delegate detachAndCloseWindow]` in `PlatformCleanUp()`, and nulled `fullscreen_web_contents_` before `tabs_.clear()`.
  - *Verified:* `scripts/build.sh` + `scripts/audit_egress.py`.

- **I7 (P1) — Background-tab media/WebAuthn sheet spoofing, Incognito permission resurrection & abort-persisted `kDeny`** (`embedder/browser/clean_media_mac.mm`, `embedder/browser/clean_webauthn_mac.mm`):
  - *Was wrong:* Background tabs have detached `NSView`s (`view.window == nil`), so both `ShowSitePermissionPrompt()` and `HostWindowForRFH()` fell back to `NSApp.keyWindow ?: NSApp.mainWindow`, and `CleanWebAuthenticationDelegate::IsFocused()` unconditionally returned `true` — allowing background or cross-profile tabs to attach permission/passkey sheets to the user's focused window. Aborted media sheets (`NSModalResponseAbort`) persisted `kDeny` to `permissions.json`, closing an Incognito tab while a sheet was open resurrected the decision in `incognito_` after `ClearAll(true)`, and audio TCC completion prompted for camera TCC even after the tab closed.
  - *Fix:* Require `web_view.window != nil` in `ShowSitePermissionPrompt()` (no fallback to `NSApp.keyWindow`); ignore aborted responses and dead `web_contents` in `handle_response` before writing to `CleanSitePermissions`; check `p->web_contents` after audio TCC before prompting camera TCC; remove `NSApp.keyWindow` fallback in `HostWindowForRFH()`; implement real `CleanWebAuthenticationDelegate::IsFocused()` checking `CleanWindow::ActiveWindow()`, active tab identity, and `view.window.isKeyWindow`.
  - *Verified:* `scripts/build.sh` + `scripts/audit_egress.py`.

---

### Found in internal review, not yet fixed (open for Claude + Gavi)

#### S — Storage, Security, Sandbox & Supply Chain

- **S1 (P2) — Network Service sandbox granted RW access to entire user-data directory** (`embedder/browser/clean_content_browser_client.cc:249-251, 268-271`):
  `GetNetworkContextsParentDirectory()` returns `{browser_context()->GetPath()}` and `trigger_migration` is left `false`, so Chromium's `network_sandbox.cc` swaps `data_directory` back to `base_path` (`Cookies` lives at `base_path/Cookies` while `cache_key.enc` is at `base_path/Network/cache_key.enc`) and `network.sb` grants `(allow file* (subpath <user_data_dir>))`. A compromised Network Service can overwrite `filters.dat`, `resources.json`, `permissions.json`, `bookmarks.json`, `pinned_tabs.json`, and `webauthn_metadata_secret`. Needs a clean migration plan (`trigger_migration = true` or moving non-network files out of the network sandbox parent directory).
- **S2 (P2) — Over-privileged entitlements signed uniformly onto all three macOS Helper bundles** (`config/TraceShieldHelper.entitlements`, `scripts/sign-and-notarize.sh:71-80`):
  All helpers (`TraceShield Helper`, `(Renderer)`, `(GPU)`) receive `allow-jit`, `device.audio-input`, and `device.camera`. Renderer/GPU should not have mic/camera entitlements, and the default Helper (Network/Storage utility processes) should not have `allow-jit`.
- **S3 (P2) — Incomplete CLI security-invariant blocks & unpinned `update_filters.sh` JS execution** (`embedder/app/clean_main_delegate.cc:30-50`, `scripts/update_filters.sh:96-119`):
  `BasicStartupComplete()` blocks `--no-sandbox`, `--disable-gpu-sandbox`, `--single-process`, `--disable-site-isolation`, but does not block `--disable-web-security`, `--in-process-gpu`, `--ignore-certificate-errors`, `--allow-file-access-from-files`, or `--disable-features=NetworkServiceSandbox`. Separately, `scripts/update_filters.sh` downloads `gorhill/uBlock` `master` unpinned and `import()`s `scriptlets.js` in Node on the developer machine.
- **S4 (P2) — Cookie migration WAL/failed-`VACUUM` edge cases & missing `ProcessSingleton` lock** (`embedder/browser/clean_storage_encryption.mm:258-352`):
  No `ProcessSingleton` prevents two instances sharing one profile dir; opening with `wal_mode = false` does not checkpoint a pre-existing WAL DB; if `VACUUM` fails (e.g., low disk space), subsequent launches take the `COUNT(*) == 0` fast path and never retry `VACUUM`; synchronous UI-thread Keychain lookup could stall UI startup if macOS prompts.

#### A — Adblock Engine, URLLoader Proxy & Renderer

- **A1 (P2) — Unverified user-writable `filters.dat` FlatBuffer trust boundary & Rust FFI hardening** (`embedder/adblock/clean_adblock_manager.cc:70-100`, `adblock_rs/src/lib.rs:32-94, 151-175`, `adblock_rs/src/bin/assemble_resources.rs:29-43`):
  `adblock-0.13.6` skips FlatBuffer structural verification when header version + non-cryptographic SeaHash match (coupled with `panic = "abort"`, a corrupted user `filters.dat` can crash the browser process). In `lib.rs`, `build_cosmetic_css_and_procedural()` still pushes unparseable `procedural_actions` raw into `non_css_procedural` instead of rejecting and re-serializing `Vec<ProceduralOrActionFilter>`; `opt_string_to_c` drops entire payloads on embedded `\0`; no compile-time `Send + Sync` assertion on `CleanAdblockEngine`; `assemble_resources.rs` shares `seen_idents` between canonical names and aliases so an earlier alias can drop a later canonical resource.
- **A2 (P2) — `$removeparam=` / `StripTrackingParams` not applied on HTTP redirects & silent URL rewrite** (`embedder/adblock/adblock_url_loader_factory.cc:289-306, 413-425`, `embedder/adblock/clean_adblock_manager.cc:188-211`):
  `OnReceiveRedirect()` ignores `result.rewritten_url` (tracking params added on a `302` redirect survive); `CreateLoaderAndStart()` mutates `forwarded.url` silently without synthesizing a redirect so `document.location.href`, address bar, and History still contain the stripped tracking params; `CheckNetwork()` increments `total_blocked_` and skips `StripTrackingParams` when a main document matches a blocking rule even though `is_main_doc` is never blocked.
- **A3 (P2) — Surrogate response CORS/response_type metadata, single-shot data pipe & UI-thread `adblock-rust` blocking** (`embedder/adblock/adblock_url_loader_factory.cc:100-174, 220-233, 394-412`):
  Because `AdblockURLLoaderFactory` wraps outside `CorsURLLoaderFactory`, surrogates return `response_type = kDefault`, hardcode `ACAO: *`, leave `parsed_headers` null and `load_timing` zeroed, and allocate a single shared-memory data pipe of `max(body.size(), 4096)` (up to ~444 KB decoded) on the UI thread instead of streaming via `mojo::DataPipeProducer`. `CreateLoaderAndStart()` runs `adblock-rust` synchronously on the UI thread, and `AdblockProxyingURLLoader` has no disconnect handler on `target_loader_` (and does not send `OnComplete(ERR_FAILED)` if `target_client_receiver_` disconnects unexpectedly).
- **A4 (P3) — Procedural cosmetic runner performance & `:matches-attr` quoting** (`embedder/renderer/clean_content_renderer_client.cc:41-177`):
  `toMatcher()` recompiles regexes on every `rAF` tick and rescans `[document]` with synchronous `getComputedStyle` on heavy SPAs; `:matches-attr` splits on the first `=` without handling quoted values or `=` inside `/regex/`. Also `document.open()` creates a new document without `DidCommitProvisionalLoad`, leaving `applied_for_current_doc_ == true`.

#### W — Windows, Tabs, Media Permissions, WebAuthn & Incognito

- **W1 (P1/P2) — Revoking Mic/Camera does not stop active capture + cross-origin iframe permission bypass + concurrent sheet clashes** (`embedder/browser/clean_media_mac.mm:31-48, 245-341, 385-392`, `embedder/browser/clean_permission_manager.cc:90-105`, `embedder/browser/clean_window.cc:1104-1154`):
  (a) `CleanMediaStreamUI::OnStarted()` discards the `stop` closure, so toggling Mic/Camera OFF in the Shield popover does not stop an active stream despite the prompt promising instant revocation. (b) Media permission lookup keys only on `request.url_origin` / `requesting_origin` without checking `embedding_origin`, allowing a cross-origin `<iframe>` of a trusted origin to capture silently while the Shield popover shows OFF for the top-level host. (c) Two simultaneous `getUserMedia()` calls on the same window invoke `beginSheetModalForWindow:` concurrently without queueing.
- **W2 (P2) — `SelfDeletingRemovalObserver` teardown race when Incognito `BrowserContext` closes mid-clear** (`embedder/browser/clean_window.cc:93-119, 1161-1176, 1206-1237`):
  Closing the last Incognito window (or quitting) while `BrowsingDataRemover` is running destroys the remover while `SelfDeletingRemovalObserver` is still registered, leaking the observer with a dangling `raw_ptr<BrowsingDataRemover>`.
- **W3 (P2) — Tab drag/detach/attach state bugs & multi-window pinned-tab overwrite** (`embedder/browser/clean_window_mac.mm:389-490`, `embedder/browser/clean_window.cc:247, 602-608, 632, 726-743`):
  (a) Mid-drag tab closure shifts `currentIdx` (and pinned mismatch still updates `currentIdx = *targetIdx`), and switching apps mid-drag (`Cmd+Tab`) traps `nextEventMatchingMask:` until click/Esc. (b) Detaching/attaching a tab recreates `TabObserver` and resets `using_google_ua_quirk_ = false`, leaving the Firefox UA override stuck forever if moved from `accounts.google.com`. (c) `DetachTabEntry()` clears `fullscreen_web_contents_` without calling `ExitFullscreen()`. (d) `PersistPinnedTabs()` overwrites `pinned_tabs.json` with only `this->tabs_`, erasing pinned tabs in other open normal windows.
- **W4 (P2) — WebAuthn Incognito Keychain leak & hung PIN/account prompt when `HostWindowForRFH` is `nil`** (`embedder/browser/clean_webauthn_mac.mm:90-108, 447-458, 645-712, 772-795`):
  `GetTouchIdAuthenticatorConfig()` exposes the real `keychain_access_group` in Incognito while generating a brand-new random `metadata_secret` on every call (writing orphaned Touch ID credentials to persistent Keychain). If `HostWindowForRFH()` returns `nil` (e.g., minimized window), `CollectPIN()` and `SelectAccount()` leave their callbacks permanently uninvoked.
- **W5 (P2) — Incognito isolation gaps (global Shield pause, `Clear Browsing Data…` target, crash log URL, bookmarks)** (`embedder/browser/clean_window.cc:1085-1094, 1552-1554`, `embedder/browser/clean_application_mac.mm:66-89`, `embedder/browser/clean_browser_context.cc:18-20`):
  (a) Pausing Shield in Incognito mutates global `CleanAdblockManager::paused_hosts_` and is never wiped on Incognito close (`total_blocked_` is also global). (b) Triggering `Clear Browsing Data…` while an Incognito window is active promises to delete all local data on this Mac, but calls `ActiveWindow()->ClearAllBrowsingData()` which only clears the OTR context. (c) `OnTabRenderProcessGone()` logs `GetVisibleURL().spec()` via `LOG(ERROR)` even in Incognito. (d) `Cmd+D` / `Cmd+Shift+B` in Incognito persists to `bookmarks.json`. (e) OTR `CleanBrowserContext::GetPath()` returns the persistent user-data path.
- **W6 (P2) — Address bar `host:port` & `javascript:` parsing + bookmark autocomplete defects** (`embedder/browser/clean_window.cc:64-67, 987-1008`, `embedder/browser/clean_window_mac.mm:722-751, 2099-2119`):
  `GURL("localhost:8080")` has `has_scheme() == true` so bare `host:port` fails; `javascript:` and `chrome-untrusted://` pass `IsBlockedScheme()`. Leading whitespace breaks inline autocomplete substring slicing; missing `[textView hasMarkedText]` clobbers IME composition; `PlatformSetURL()` calls `hideAutocomplete` before the `if (editor) return;` check.
- **W7 (P2) — Media TCC shutdown task-runner safety, partial-device `OK`, `CheckMediaAccessPermission` & `RequestPermissionsFromCurrentDocument`** (`embedder/browser/clean_media_mac.mm:100-155, 180-243`, `embedder/browser/clean_window.cc:1367-1382`, `embedder/browser/clean_permission_manager.cc:81-84`):
  AVFoundation TCC completion handlers run on a background queue and call `GetUIThreadTaskRunner({})->PostTask(...)` without guarding against UI-thread teardown; `ResolveCaptureDevices()` returns `OK` if only one of two requested tracks (audio+video) is found; `CheckMediaAccessPermission()` ignores `--deny-media-prompts` and macOS TCC status; `RequestPermissionsFromCurrentDocument()` turns `ASK` directly into `DENIED` without prompting.
- **W8 (P3) — Minor UI/persistence polish:**
  Permission prompt displays `host` while storage keys on full `scheme://host:port` (`clean_media_mac.mm:255`); in-flight favicon download drops if tab moves windows (`clean_window.cc:1565-1590`); autocomplete `NSPanel` not clamped to screen bounds (`clean_window_mac.mm:557`); non-atomic `base::WriteFile` for `bookmarks.json`, `permissions.json`, `pinned_tabs.json`; tab context menu stores raw index in `.tag` (`clean_window_mac.mm:1241-1330`); WebAuthn account chooser lacks scrolling and doesn't clear `_pinField` immediately on submit (`clean_webauthn_mac.mm:308-313, 410-419`).

---

## Claude review — Round 1

*(Claude: append findings below as `C1, C2, ...` with P1–P3 severity, exact `file:line`, and concrete failing paths; verify `I1`–`I7` and flag anything missed or misclassified in `S`/`A`/`W`. Change no code unless asked.)*
