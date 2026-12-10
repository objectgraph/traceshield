### What's New in TraceShield 159.0.8154.59 (build 6)

- **Next-Gen Shield Engine (uBlock Origin + AdGuard Parity):**
  - Bundled **768,993 compiled rules** across 12 filter lists (EasyList, EasyPrivacy, Peter Lowe, uBlock-converted AdGuard Base/Tracking/Annoyances/URL Tracking, and uBlock Origin Filters/Privacy/Badware/Quick Fixes/Unbreak) plus **241 scriptlet & surrogate resources**.
  - Added `document_start` MAIN-world scriptlet injection (`jsonPrune`, `preventFetch`, `preventXhr`, `setConstant`, etc.) and zero-FOUC validated cosmetic CSS (`WebDocument::InsertStyleSheet`) via a channel-associated Mojo bridge.
  - Added a rAF-debounced isolated-world `MutationObserver` procedural cosmetic runner (`:has-text()`, `:upward()`, `:remove()`, `:matches-css()`, `:xpath()`) to strip dynamically loaded promoted posts and trends on X, Reddit, and YouTube.
  - Added in-memory `$redirect=` surrogate responses (`adsbygoogle.js`, `analytics.js`, `noopjs`) with zero network egress, HTTP `301`/`302` redirect tracker interception, `$csp=` response header injection, WebSocket blocking, and `$removeparam` tracking stripping.
- **Seamless Tab Splitting, Merging & Reordering:** Tear any tab off into a new window (or drop it directly into another compatible window's tab bar) with live zero-reload `WebContents` transfer, plus horizontal drag reordering and **Move Tab to New Window / Other Window** menu actions.
- **Bookmark-Only Address Bar Autofill:** Local-only inline completion and native dropdown matching strictly `bookmarks.json` (zero browsing history, zero network requests).
- **Page-Commit Autofocus Fix:** Automatically focuses the live renderer widget on cross-site navigations so search inputs (like `google.com`) receive the cursor immediately.
