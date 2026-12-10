### What's New in TraceShield 160.0.8195.19 (build 1)

- **Chromium Stable 160.0.8195.19 Security Update:** Rebuilt on the latest upstream Chromium 160 Stable release (`160.0.8195.19`) with all latest V8, Blink, and sandbox security fixes, plus refreshed adblock filter lists (768,986 rules) and 241 scriptlet/surrogate resources.
- **macOS Keychain AES-256-GCM Cookie & HTTP Cache Encryption:**
  - Generates a 256-bit master key stored in your macOS Login Keychain (`TraceShield Safe Storage`).
  - Encrypts all on-disk cookies (`enable_encrypted_cookies = true`) and all on-disk HTTP cache entries & keys (`enable_encrypted_http_cache = true` into `EncryptedCache/`) using AES-256-GCM, and automatically removes legacy unencrypted `Cache/` folders on startup.
- **Tightened Hardened Runtime Entitlements:** Removed `allow-jit` and `allow-unsigned-executable-memory` from the main browser process, and removed `allow-unsigned-executable-memory` from helper processes (keeping `allow-jit` strictly for V8 `MAP_JIT`).
- **Clean Shutdown Persistence:** Overrode `terminate:` and `SIGTERM` handling to unwind Chromium's `RunLoop` cleanly so encrypted SQLite cookies and HTTP cache metadata always flush cleanly to disk on `⌘Q` and Sparkle restarts.
