### What's New in TraceShield 160.0.8195.19 (build 3)

- **Cloudflare Human Verification Compatibility:** Fixed infinite reload loops on Cloudflare Managed Challenge and Turnstile verification pages by exempting challenge endpoints (`challenges.cloudflare.com`, `/cdn-cgi/challenge-platform/`, `/cdn-cgi/bm/cv/`) from adblock network/cosmetic/`$csp=` interference, exposing standard Chromium `window.chrome` timing bindings (`loadTimes`/`csi`), aligning `Sec-CH-UA` brand ordering with Chromium 160, syncing `navigator.languages`, and reporting consistent default notification permission state while keeping notifications blocked.
- **Security & Stability Hardening:**
  - Keychain lookup/store failures now report temporarily unavailable instead of falling back to an ephemeral key (protecting encrypted cookies and `cache_key.enc`), and legacy cookie migration runs inside a single SQLite transaction.
  - ServiceWorker/SharedWorker WebSockets now evaluate `$third-party` / `$domain=` rules against `site_for_cookies` and preserve `User-Agent`.
  - Hardened renderer scriptlet & procedural cosmetic execution (`WeakPtr` frame-teardown guard, `JSON.parse` runner, safe `$csp=` header merging).
  - Fixed clean shutdown with open modal sheets/dialogs, restored default `SIGTERM` handling in helper processes, switched popover/context-menu handlers to `WeakPtr`, and blocked background tabs from attaching media or passkey sheets to another window.
