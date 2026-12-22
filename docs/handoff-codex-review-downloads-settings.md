# TraceShield Downloads, Settings, Address Bar Search & Geolocation Fix — Review Handoff

Antigravity · 2026-12-22 · for Codex and Gavi

Previous Codex review closed cleanly at `docs/handoff-codex-review-storage-bookmarks.md` (shipped as `160.0.8195.45` build 2, `CFBundleVersion = 8195.45.2`). All work below remains uncommitted over `bc70227` on `main` (do not commit or push; pushes trigger Xcode Cloud / release pipelines). Write findings in the last section of this file; change no app code unless asked.

## Read first

- `AGENTS.md` (critical: never run unsigned builds against `~/Library/Application Support/TraceShield`, always pass `--user-data-dir=<tmp> --ephemeral-encryption-key`; keep `chromium/src` unpatched; 0 PDFium; 0 unsolicited external egress)
- `README.md`
- `docs/handoff-codex-review-storage-bookmarks.md` (prior closed review covering Storage Inspector + Bookmarks Manager)

## The range

Inspect the new changes in `/Users/gavi/work/traceshield`:

- New files (untracked):
  - `embedder/browser/clean_download_manager_delegate.h`
  - `embedder/browser/clean_download_manager_delegate.cc`
  - `embedder/browser/clean_downloads_ui_mac.h`
  - `embedder/browser/clean_downloads_ui_mac.mm`
  - `embedder/browser/clean_settings.h`
  - `embedder/browser/clean_settings.cc`
  - `embedder/browser/clean_settings_mac.h`
  - `embedder/browser/clean_settings_mac.mm`
- Modified files (new delta on top of Build 2):
  - `git -C /Users/gavi/work/traceshield diff bc70227 -- AGENTS.md config/args.gn embedder/BUILD.gn embedder/browser/clean_application_mac.mm embedder/browser/clean_bookmarks.cc embedder/browser/clean_browser_context.h embedder/browser/clean_browser_context.cc embedder/browser/clean_browser_main_parts.h embedder/browser/clean_browser_main_parts.cc embedder/browser/clean_browser_main_parts_mac.mm embedder/browser/clean_content_browser_client.h embedder/browser/clean_content_browser_client.cc embedder/browser/clean_storage_encryption.h embedder/browser/clean_storage_encryption.mm embedder/browser/clean_window.h embedder/browser/clean_window.cc embedder/browser/clean_window_mac.mm`
- **Exclude:** unrelated untracked docs `docs/product-exploration.md` and `docs/quiet-start.html` (do not review, modify, or revert).

## What changed

| Area | Files | Summary |
| --- | --- | --- |
| `<geolocation>` crash fix & SDK build | `embedder/BUILD.gn`, `config/args.gn`, `AGENTS.md` | Added missing `permission_element_generated_strings.pak`, `permission_element_strings_en-US.pak`, `auto_image_annotation_strings_en-US.pak`, `fido_strings_en-US.pak` to fix Google Search `HTMLGeolocationElement::UpdateText()` `SIGTRAP`; set `v8_use_metagen = false` in `config/args.gn` so clean SDK builds stay zero-PDFium and zero-upstream-patch. |
| Native macOS Downloads | `clean_download_manager_delegate.{h,cc}`, `clean_downloads_ui_mac.{h,mm}`, `clean_browser_context.{h,cc}`, `clean_content_browser_client.{h,cc}`, `clean_window*.{h,cc,mm}`, `clean_application_mac.mm`, `clean_browser_main_parts_mac.mm` | Per-`BrowserContext` download delegate, macOS Quarantine service (`CleanQuarantineService` + `EnsureMacQuarantineApplied`), drive-by flood throttle (`CheckDownloadAllowed`), dangerous-executable open protection, queued profile-isolated `NSSavePanel` sheets (no `runModal`), reusable `CleanDownloadRowView` with in-place progress updates, toolbar circular progress ring, popover + `⌥⌘L` Downloads window, **Save Link As…** / **Save Image As…** with sanitized referrer policy. |
| Native Settings (`⌘,`) & Address Bar Search | `clean_settings.{h,cc}`, `clean_settings_mac.{h,mm}`, `clean_window*.{h,cc,mm}`, `clean_browser_main_parts.{h,cc}`, `clean_application_mac.mm`, `clean_bookmarks.cc`, `clean_storage_encryption.{h,mm}` | Local atomic `settings.json`, configurable search engines (DuckDuckGo default, Google, Bing, Brave, Startpage, Kagi, Custom `%s`, Direct URL Only), zero-keystroke-leak PSL/IP/local address bar resolver, optional New Tab / startup homepage (normal profile only), 5-pane native Settings window (`Search`, `General`, `Privacy & Shield`, `Downloads`, `Updates`), full dual-profile `Clear Browsing Data…`, live Keychain status reporting. |

## What was checked

- **Release build:** `bash scripts/build.sh` — exit 0, zero warnings/errors.
- **Egress & security audit:** `python3 scripts/audit_egress.py --idle-seconds 8` — PASS (0 external HTTP/CONNECT proxy requests, 0 external sockets, AES-256-GCM cookies & HTTP cache, adblock + surrogates + WebGL verified).
- **Cloudflare challenge test:** `python3 scripts/test_challenge_page.py` — PASS.
- **Live Settings + Downloads + Quarantine + Flood Throttle + `<geolocation>` test:** Pre-populated `settings.json` with custom `download_directory` and `homepage_url`; verified startup loaded homepage, `<geolocation>` rendered with zero renderer crashes, 4 rapid drive-by downloads were throttled to 2 (`audit-file.bin` + `audit-file (1).bin`), SHA-256 matched, `com.apple.quarantine` xattr (`TraceShield`) was applied even on direct CLI execution, and `SIGTERM` exited cleanly with code `0`.
- **Live Incognito isolation & teardown test:** Verified `--incognito` did NOT fetch normal-profile `homepage_url` (`hits=[]`), downloaded `incog-secret.bin` with matching SHA-256, applied `com.apple.quarantine` (`TraceShield`) while omitting `com.apple.metadata:kMDItemWhereFroms`, and tore down cleanly with exit code `0` (verifying `CleanDownloadManagerDelegate` detachment).
- **Binary & repo hygiene:** `0` PDFium strings in `TraceShield Framework`, `chromium/src` has `0` modified tracked files, `git diff --check` clean.
- **Not yet checked:** Interactive AppKit stress testing of queued `NSSavePanel` sheets across multi-window Normal + Incognito teardown, resuming an interrupted multi-megabyte transfer over a real dropped TCP connection, and VoiceOver navigation in Settings/Downloads.

## Where to look hardest

1. **`CleanDownloadManagerDelegate` lifetime & path reservation (`clean_download_manager_delegate.cc`):** `Shutdown()` detachment (`SetDelegate(nullptr)`), `DetermineDownloadTarget` resumption path vs forced path vs `AskWhereToSave`, case-insensitive `GlobalReservedPaths` multiset paired target/intermediate cleanup when pool tasks finish after shutdown.
2. **macOS Quarantine & executable opening (`clean_download_manager_delegate.cc`, `clean_downloads_ui_mac.mm`):** `CleanQuarantineService` + `EnsureMacQuarantineApplied`, `IsDangerousDownloadPath` + `SafeOpenDownloadedFile` symlink/executable handling, Incognito `kMDItemWhereFroms` omission.
3. **Queued `NSSavePanel` sheets (`clean_downloads_ui_mac.mm`):** `PromptForDownloadSavePath` / `PumpNextSavePrompt` / `AbortSavePromptsForContext` when a host window closes, another sheet is attached, or the last Incognito window closes mid-prompt.
4. **Address bar URL vs. search parsing (`clean_settings.cc`, `clean_window.cc`):** `HasExplicitNavigableScheme`, `IsBlockedScheme` / `IsBlockedInternalScheme` (`view-source:` recursion, `javascript:`, `chrome-untrusted:`), `TryBuildLocalOrIPURL`, `TryBuildWebDomainURL` (`@`, `\`, ports, IPv6, IDN, PSL), `SetHomepageURL`.
5. **Dual-profile `Clear Browsing Data…` & Settings state sync (`clean_application_mac.mm`, `clean_settings_mac.mm`):** Clearing both persistent and active Incognito contexts without lazily creating OTR, `NSTextFieldDelegate` Return-only saving without focus-loss beeps, live sync across windows.

## Internal review (two independent read-only reviewers, 2026-12-22)

All 23 findings below were verified against the code and fixed before this handoff:

### Downloads & Quarantine (`I1`–`I12`)

- **I1 (P1 · Deterministic UAF on `CleanDownloadManagerDelegate` at `CleanBrowserContext` teardown) — Fixed:** `~CleanBrowserContext()` previously destroyed `download_manager_delegate_` before `~BrowserContextImpl()` ran `download_manager_->Shutdown()`, which dereferenced freed `delegate_`. Now `CleanBrowserContext::GetDownloadManagerDelegate()` eagerly calls `EnsureAttached()`, `CleanDownloadManagerDelegate::Shutdown()` calls `download_manager_->SetDelegate(nullptr)` before detaching, and `~CleanBrowserContext()` explicitly calls `Shutdown()` + `reset()`. Verified clean exit 0 on both Normal and Incognito download teardown.
- **I2 (P1 · Missing `GetQuarantineConnectionCallback` / CLI Gatekeeper bypass) — Fixed:** Wired `//components/services/quarantine` in `embedder/BUILD.gn`, implemented `CleanQuarantineService` + `EnsureMacQuarantineApplied` (guaranteeing `com.apple.quarantine` even outside LaunchServices), and overrode `GetQuarantineConnectionCallback()` on both `CleanDownloadManagerDelegate` and `CleanContentBrowserClient`. Verified via `xattr -p com.apple.quarantine` on both Normal and Incognito CLI downloads (with `kMDItemWhereFroms` omitted in Incognito).
- **I3 (P1 · One-click execution of dangerous/executable downloads) — Fixed:** Added `IsDangerousDownloadPath()` (macOS executables, bundles, `.dmg`/`.pkg`, shell/AppleScript, `.inetloc`/`.webloc`, `.html`/`.svg`, symlinks, and POSIX `+x` files). Double-click on dangerous files now reveals in Finder; clicking Open shows a warning `NSAlert` defaulting to **Show in Finder**; symlinks are never executed directly.
- **I4 (P2 · Unthrottled drive-by floods + nested `[panel runModal]` + cross-profile sheet leak) — Fixed:** Overrode `CheckDownloadAllowed()` to throttle rapid content-initiated downloads (>2 in 2s per origin, live-verified). Replaced `[panel runModal]` with per-profile FIFO queued sheets (`PromptForDownloadSavePath` / `PumpNextSavePrompt`) scoped to `MostRecentWindowForProfile`, aborted cleanly by `AbortSavePromptsForContext` on teardown, and routed `saveURLWithPanel:` through the same queue.
- **I5 (P2 · `Save Link As…` / `Save Image As…` leaked full page URL as `Referer`) — Fixed:** Captured `params.frame_url` (falling back to `params.page_url`) and `params.referrer_policy` in `CleanPageContextMenuHandler`, capped cross-origin policy at `kStrictOriginWhenCrossOrigin`, and sanitized via `content::Referrer::SanitizeForRequest`.
- **I6 (P2 · Path reservation & uniqueness bugs: APFS case collisions, `.crdownload` collisions, shutdown leak, `NAME_MAX`, dangling symlinks, `/tmp` fallback) — Fixed:** Normalized reservation keys case-insensitively, reserved both target and `.crdownload` intermediate paths, wrapped `PostTaskAndReplyWithResult` reply without `WeakPtr` drop so paths release even after shutdown, truncated long filenames for `NAME_MAX`, added `lstat()` symlink checks, reserved forced/prompted/resumed paths, and replaced `/tmp` fallback with `base::GetTempDir()`.
- **I7 (P2 · Resuming interrupted download renamed to `(1)` and re-prompted) — Fixed:** `DetermineDownloadTarget()` now reuses non-empty `item->GetTargetFilePath()` and existing intermediate path directly without re-uniquifying or re-prompting.
- **I8 (P2 · `NSTableView reloadData` rebuilt row buttons on every progress tick, dropping clicks) — Fixed:** Introduced reusable `CleanDownloadRowView : NSTableCellView` and updated existing rows in place when the ordered download ID list is unchanged.
- **I9 (P3 · Circular progress ring swept counter-clockwise from 6 o'clock on flipped `NSButton`) — Fixed:** Corrected flipped-coordinate arc angles (`-90°` to `-90° + 360° * frac`, `clockwise: NO`).
- **I10 (P3 · Unchecked `nil` `NSString*` passed to `[NSURL fileURLWithPath:]`) — Fixed:** Replaced with `base::apple::FilePathToNSURL(...)` + nil checks across `clean_downloads_ui_mac.mm`, `clean_settings_mac.mm`, and `clean_window_mac.mm`.
- **I11 (P3 · Unseen-completion badge glitches & re-entrant double refresh) — Fixed:** Marked seen on initial Downloads window creation and visible-controller refreshes, ignored `IsTransient()` downloads in `OnDownloadUpdated`, added `_isRefreshing` re-entrancy guard and `MarkCompletionsSeen(bool notify_ui)`.
- **I12 (P3 · `-dealloc` hash-table removal, unclamped aggregate progress, hardcoded `~/Downloads` tooltip/empty text, UI-thread `CreateDirectory`) — Fixed:** Removed unsafe `-dealloc`, clamped `received_bytes` to `total_bytes`, updated tooltip/empty labels dynamically, and moved `CreateDirectory` in `openDownloadsFolderClicked:` to `ThreadPool`.

### Settings, Address Bar Search & Build (`I13`–`I23`)

- **I13 (P1 · `Clear Browsing Data…` only wiped last-focused profile) — Fixed:** Added `existing_off_the_record_browser_context()` (non-lazy) and updated `clearBrowsingData:` to clear both persistent on-disk data/permissions and any active Incognito session, refreshing Shield UI on all windows.
- **I14 (P1 · `view-source:chrome://` / `chrome-untrusted://` bypass & `javascript:` execution/URL spoofing) — Fixed:** Recursive `view-source:` unwrapping + `chrome-untrusted` + `javascript` added to `IsBlockedScheme` / `IsBlockedInternalScheme`; removed `"javascript"` from `HasExplicitNavigableScheme`.
- **I15 (P1 · Incognito `⌘T` / `+` leaked normal-profile Homepage URL) — Fixed:** Guarded `AddNewBlankTab()` homepage lookup with `if (!is_incognito())` (startup & `⌘N` also stay `about:blank` in Incognito; live-verified).
- **I16 (P2 · `@` userinfo spoofing & `\` backslash authority confusion in domain parser) — Fixed:** Rejected `@` and `\` in `TryBuildLocalOrIPURL` and `TryBuildWebDomainURL`, parsed canonical `GURL` before PSL lookup, and rejected `has_username()` / `has_password()`.
- **I17 (P2 · `HasExplicitScheme` hijacked prose queries like `http: 502` or `data: 2026`) — Fixed:** Required `://` + no whitespace for hierarchical schemes and strict non-whitespace / `,` syntax for opaque schemes; invalid explicit schemes fall through to search (blocked internal schemes return empty `GURL`).
- **I18 (P2 · `LooksLikeLocalOrHostPort` misclassified `12:30` / `node:20`, dropped invalid ports `>65535`, broke bare IPv6 and `.local`) — Fixed:** Enforced integer port `1..65535`, strict post-`]` IPv6 checks, bracketed bare IPv6, valid non-empty DNS labels before `.local`/`.localhost`, strict dotted-quad IPv4, and dropped ambiguous bare `word:digits`.
- **I19 (P2 · Settings text fields fired `Save`/`NSBeep()` on focus loss & showed stale status text) — Fixed:** Set `sendsActionOnEndEditing = NO` with `NSTextFieldDelegate` Return handling, distinct cleared-custom-search message, and status resets on pane/engine change.
- **I20 (P2 · Settings window went out of sync; `RefreshSettingsWindow()` had 0 callers; Global Shield didn't reset/reload; Downloads footer stayed stale) — Fixed:** Wired `RefreshSettingsWindow()` from `CleanSettings::NotifyWindows()`, `CleanBookmarksStore::NotifyWindows()`, `CleanWindow::SetGlobalShieldEnabled()`, and `windowDidBecomeKey:` (preserving active text edits); routed `globalShieldChanged:` through `SetGlobalShieldEnabled()`; called `NotifyDownloadsChanged(nullptr)` from `CleanSettings::NotifyWindows()`.
- **I21 (P2 · Unvalidated `download_directory`, unbounded `settings.json` read, unguarded `NSOpenPanel` sheet) — Fixed:** Validated `IsAbsolute() && !ReferencesParent()` and writable directory check with `~/Downloads` fallback; capped `settings.json` read at 256 KB; guarded `_window.attachedSheet`.
- **I22 (P3 · `SetHomepageURL` rejected `localhost:3000`; AppKit tab loop, `⌘W` on sheet, Keychain status accuracy, `SEQUENCE_CHECKER`) — Fixed:** Fixed `SetHomepageURL` for local/IP `host:port`, enabled `autorecalculatesKeyViewLoop`, guarded `keyWin.isSheet` in `closeCurrentTab:`, tracked real `CleanStorageEncryption::CurrentStatus()`, and added `SEQUENCE_CHECKER` to `CleanSettings`.
- **I23 (P3 · Stale `metagen` comment in `config/args.gn`) — Fixed:** Updated comment to accurately describe `enterprise_watermark = false` + `v8_use_metagen = false`.
- **Deferred (P3 · `B1`):** `components_resources.pak` adds ~513 KB of Chrome-only static assets inside `traceshield.pak` (`PrintCompositeClient` likely only needs `components_strings_en-US.pak`). Left in place for now pending dedicated print (`⌘P`/`⌘S`) regression testing.

---

## Codex findings

*(Codex: please append your review rounds below.)*
