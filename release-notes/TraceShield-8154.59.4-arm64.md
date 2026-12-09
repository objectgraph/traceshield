### What's New in TraceShield 159.0.8154.59 (build 4)

- **Right-Click Web Page Context Menu:** Native macOS context menu for selected text (**Copy**, **Cut**, **Paste**, **Paste and Match Style**, **Select All**, **Undo/Redo**), links (**Open Link in New Tab**, **Open Link in Incognito Window**, **Copy Link Address**), images (**Open Image in New Tab**, **Copy Image**, **Copy Image Address**), and page navigation (**Back**, **Forward**, **Reload**, **Bookmark**, **Copy Page URL**).
- **Tab Favicons:** Every tab now displays the site's favicon via Chromium's sandboxed image decoder (cookie-free downloads).
- **Pinned Tabs:** Right-click any tab (or use **Window → Pin / Unpin Tab**) to pin it as a compact icon-only tab on the left side of the tab strip. Pinned tabs persist locally in `pinned_tabs.json` and automatically reopen on launch (skipped in Incognito). Also added **Duplicate Tab** to the tab right-click menu.
- **Clipboard Copy / Share Fix:** Enabled `clipboard-write` (`CLIPBOARD_SANITIZED_WRITE`) for user-initiated Copy and Share buttons (e.g., Wordle Share, GitHub copy) while keeping `clipboard-read` and all hardware/location/notification permissions strictly denied.
