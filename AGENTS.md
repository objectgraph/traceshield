# AGENTS.md — TraceShield (`/Users/gavi/work/traceshield`)

Shared instructions and build lessons for Claude Code, Codex, and Antigravity working on `objectgraph/traceshield`.

For shared ObjectGraph workspace rules (credentials, signing, git hygiene), see `~/work/apple/AGENTS.md` when available.

## Architecture & Non-Negotiable Invariants

- **Upstream `chromium/src` is 100% unpatched and never committed.** All TraceShield code lives in `embedder/`, `adblock_rs/`, `config/`, `filters/`, and `scripts/`.
- **Minimal `//content` macOS (`arm64`) embedder** with native AppKit ObjC++ UI — no `//chrome`, DevTools, Crashpad, mDNS, Widevine, PDFium, or Google telemetry/services.
- **Zero-egress invariant:** At idle and on local pages, `python3 scripts/audit_egress.py --idle-seconds 8` must report **0 external HTTP/CONNECT requests** and **0 external sockets**. Background Sparkle checks stay off by default (`SUEnableAutomaticChecks = false`).
- **Storage encryption:** Cookies (`ts1` AES-256-GCM via macOS Keychain) and HTTP disk cache (`EncryptedCache`) must remain encrypted at rest with zero plaintext leaks.
- **Incognito PDF isolation:** Inline PDFs (`PDFKit` / `CleanPdfContainerView`) and printed web pages stay strictly in memory (`NSData`) — never write PDF bytes to disk automatically (only on explicit user **Save as PDF…** or **Open in Preview**).
- **UI stack:** Keep the native macOS UI in ObjC++ / AppKit (`embedder/browser/*_mac.mm`), matching Chromium's macOS embedder layer directly without a SwiftUI bridge.

## Build & Release Checklist (Every Build)

`scripts/build.sh` is intentionally **offline** — it never hits the network. Before every release build (or Chromium bump):

1. **Check latest Chrome Stable (Mac) numerically:**
   Query `chromiumdash` with `num=5` and take the highest numeric version tuple (`latest > current`) — never blindly take `num=1` (see Lessons Learned below).
2. **Sync Chromium (if bumping):**
   `bash scripts/sync.sh <CHROMIUM_VERSION>` and update `VERSION`.
3. **Always update `adblock-rust` and refresh filter lists** (filters are compiled into `filters.dat` and bundled right into `TraceShield.app`):
   ```bash
   export PATH="$PWD/chromium/src/third_party/rust-toolchain/bin:$HOME/.cargo/bin:$PATH"
   cargo update -p adblock --manifest-path adblock_rs/Cargo.toml
   bash scripts/update_filters.sh
   ```
   *(Or run `bash scripts/update.sh <CHROMIUM_VERSION>`, which runs sync + filter refresh + build + audit.)*
4. **Build:**
   ```bash
   bash scripts/build.sh
   ```
5. **Verify before packaging/shipping:**
   - `python3 scripts/audit_egress.py --idle-seconds 8` (must pass: 0 external requests/sockets, encrypted cookies/cache, adblock + surrogates, WebGL).
   - `python3 scripts/test_challenge_page.py` (must pass).
   - Confirm 0 PDFium symbols linked:
     `strings "chromium/src/out/Release/TraceShield.app/Contents/Frameworks/TraceShield Framework.framework/TraceShield Framework" | grep -c "FPDF_InitLibrary\|pdfium"` must be `0`.
   - Confirm `chromium/src` is clean: `git -C chromium/src status --short --untracked-files=no` is empty.
6. **Package, sign, notarize & publish (only when asked):**
   - `bash scripts/sign-and-notarize.sh`
   - `bash scripts/publish-release.sh --dry-run` → `bash scripts/publish-release.sh`

## Lessons Learned (Do Not Repeat)

### Keychain ACL & Local Unsigned Testing (CRITICAL)
- **NEVER launch unsigned `out/Release/TraceShield.app` against the default profile (`~/Library/Application Support/TraceShield`).** The macOS Keychain master key (`com.traceshield.storage.v1` / `"TraceShield Safe Storage"`) is ACL-bound to the Developer ID–signed `/Applications/TraceShield.app`. Launching an unsigned build without `--user-data-dir` fails Keychain lookup (`kTemporarilyUnavailable`), causes Chromium's `SQLitePersistentCookieStore` to see undecryptable `ts1` rows (`ok = false`), and wipes the user's real cookies!
- **Always launch local unsigned test builds with an isolated temp profile:**
  ```bash
  open -n /Users/gavi/work/traceshield/chromium/src/out/Release/TraceShield.app --args --user-data-dir=/tmp/ts-dev-profile --ephemeral-encryption-key
  ```
- Signed Sparkle updates (`Developer ID Application: ObjectGraph LLC (PHKS4YZMLE)`) share the same Designated Requirement and keep full Keychain + cookie continuity.

### Adblock Engine & Bundled Filters
- **Always refresh `adblock-rust` + filter lists on every release build.** Because `filters.dat` and `resources.json` are bundled inside `TraceShield.app` and `scripts/build.sh` runs offline, skipping `cargo update -p adblock` and `bash scripts/update_filters.sh` ships stale blocklists and an older Rust engine.
- **Note on `cargo` PATH:** Use Chromium's bundled Rust toolchain (`chromium/src/third_party/rust-toolchain/bin`) when invoking `cargo` directly.

### Chromium Stable Watcher & GitHub Actions
- **`chromiumdash` `num=1` can return a downgrade.** `fetch_releases?channel=Stable&platform=Mac&num=1` returns the most *recently published* entry, which can be an older-milestone Extended Stable security backport (e.g. `159.0.8154.60` published after `160.0.8195.19`). Always fetch `num=5`, pick `max(..., key=ver_tuple)`, and require `ver_tuple(latest) > ver_tuple(current)`.
- **Use a single rolling PR branch (`chromium/stable-bump`).** Per-version branch names (`chromium/<version>`) stack open PRs whenever new point releases ship before an older PR is merged.

### Native macOS PDFKit Viewer & Web Page Printing
- **Keep PDFium out when using Skia PrintToPdf.** Linking `//components/services/print_compositor` pulls in `//pdf` (PDFium) unless `enterprise_watermark = false` is set in `config/args.gn`.
- **Bundle `components_strings_en-US.pak` and `components_resources.pak` in `repack("pak")`.** `PrintCompositeClient` launches the sandboxed `PrintCompositor` utility process with `IDS_PRINT_COMPOSITOR_SERVICE_DISPLAY_NAME` (resource ID `35503`). If that string is missing from `traceshield.pak`, `⌘P` / **Save as PDF…** on a web page traps immediately (`EXC_BREAKPOINT` / `SIGTRAP`) on `CrBrowserMain`.
- **Bundle Blink's `permission_element_generated_strings.pak` and `permission_element_strings_en-US.pak` in `repack("pak")`.** Sites like Google Search (for local queries) render Blink's `<geolocation>` element (`HTMLGeolocationElement::UpdateText()`), which calls `ui::ResourceBundle::GetLocalizedStringImpl()` and immediately `SIGTRAP`s `CrRendererMain` if those string packs are absent.
- **`PDFView` opens scrolled part-way down unless scrolled to top after window attach.** With `autoScales = YES`, `PDFView` recalculates scale when first added to the window and keeps its old viewport center. Scroll to the top of Page 1 (`goToDestination:` + `NSScrollView` clip view `topY`) once on the next main-queue turn after `viewDidMoveToWindow`, guarded by a one-time flag so switching tabs preserves the user's scroll position.
- **Fast HTTP PDFs beat synthetic placeholder HTML commit.** When clicking a cross-site or redirected PDF link (e.g., Google → `.ashx` returning `Content-Type: application/pdf`), `PdfResponseCollector` often finishes streaming before the synthetic `"Loading PDF…"` HTML commits, while `WebContents::GetVisibleURL()` still reflects the referring or pre-redirect URL. `OnPdfDocumentLoaded` must accept PDF bytes while `target_contents->IsLoading()` is true (navigating elsewhere still clears the PDF on commit in `OnTabPrimaryPageChanged`), and the synthetic placeholder HTML must send `Cache-Control: no-store` so BFCache never restores a stuck `"Loading PDF…"` page on Back/Forward.
- **Do not register `application/pdf` in `PluginService`.** Doing so prevents download fallback for subframes/attachments when PDFium is absent.

### Cloudflare Human Verification / Turnstile Compatibility
- Exempt `challenges.cloudflare.com`, `/cdn-cgi/challenge-platform/`, and `/cdn-cgi/bm/cv/` from adblock network/CSP filtering, and skip `$csp=` injection on responses with `CF-Mitigated: challenge`.
- Expose native V8 `window.chrome` (`loadTimes()`, `csi()`), shuffled 3-brand `Sec-CH-UA` via `embedder_support::GenerateBrandVersionList`, and consistent `Notification.permission === "default"` + `permissions.query({name:'notifications'}) === "prompt"` (backed by a no-op `CleanPlatformNotificationService` so `Notification.requestPermission()` still resolves `"denied"` silently).

### Chromium ObjC++ Compiler Pitfalls
- Chromium compiles `.mm` files with `-Werror -Wobjc-missing-property-synthesis`: explicitly `@synthesize` every `@property` in `@implementation` blocks.
- Include `<cmath>` explicitly for `std::round` / math helpers (`<algorithm>` alone is insufficient under Chromium's libc++).

## Git & Repo Rules

- Before any `git` command, run `git rev-parse --show-toplevel` and verify you are in `/Users/gavi/work/traceshield` (never inside `chromium/src`).
- Do NOT commit, push, sign/notarize, or publish to R2 unless Gavi asks.
- Never attribute commits to an AI tool or include `Co-Authored-By` lines.
