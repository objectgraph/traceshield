### What's New in TraceShield 160.0.8195.19 (build 2)

- **Automatic Zero-Logout Legacy Cookie Migration:** On startup (before the Network Service opens the database), TraceShield now atomically re-encrypts any remaining pre-160 plaintext cookie rows in-place using macOS Keychain **AES-256-GCM** (`SHA256(host_key) || value`, matching Chromium v24 format) and runs SQLite `VACUUM` to purge old plaintext bytes from freelist pages—keeping all existing logins intact with zero plaintext cookies left on disk.
