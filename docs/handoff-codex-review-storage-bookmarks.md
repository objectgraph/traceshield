# TraceShield storage and bookmarks review

Codex · 2026-12-18 · for Neon and Gavi

Reviewed the local work in progress over bc70227 (160.0.8195.45 build 1), including the two new, untracked AppKit controllers. Read AGENTS.md and README.md first. Source locations below are relative to embedder/browser unless noted. Compare with `git diff bc70227 -- embedder` and inspect the untracked clean_storage_inspector_mac and clean_bookmarks_manager_mac files separately. Append rechecks here. No app edits or publishing.

## Design recommendation

Give every destructive action an explicit target. For storage that means a live profile, the snapshot it produced and a visible site or cookie. For bookmarks it means an item that survives sorting, moving and editing. Keep those identities stable through asynchronous operations and invalidate the UI when they expire.

## Findings

### Codex review of round 1 — 2026-12-18, 09:53 EST

**C1 · P1 · Private data outlives the last Incognito window.** Keep a regular window open, inspect storage from a private window, then close the last private browser window. clean_window.cc:336 and clean_browser_main_parts.cc:69–79 destroy its context. The shared inspector retains the snapshot, selection, search and a non-owning context pointer (clean_storage_inspector_mac.mm:975, 1006, 1998). Refresh can access the destroyed context. The Clear All sheet also captures it at 1893. Invalidate the inspector before teardown, erase private UI and snapshot state, dismiss sheets, and use BrowserContext::GetWeakPtr() for deferred work. Check that reopening Incognito starts clean and that a late completion cannot restore old data.

**C2 · P1 · A scan can display one profile while Clear operates on another.** At clean_storage_inspector_mac.mm:1339–1389, open the inspector in Incognito and reopen from a normal window while the scan is pending. The title and context switch, the loading guard drops the new scan, and the old result is accepted. Clear Site Data at 1914–1952 uses the displayed site's key against the new context. Even after a completed first scan, old controls remain active during the next one. Bind every result, sheet and action to one profile and scan generation. Blank and disable stale controls immediately. Test with delayed completions in both directions and the same domain in both profiles.

**C3 · P1 · Filtering can leave a hidden deletion target.** Select alpha.test, then filter to beta.test. clean_storage_inspector_mac.mm:1422–1488 looks up selection in the full snapshot. The visible list can show only beta while the detail title and enabled Clear buttons still refer to alpha (1597–1664, 1914). A compiled probe confirmed the mismatch. Also, focusing a site with no stored data silently selects the largest unrelated site. Reconcile selection against visible keys, show an empty state for missing focus and validate the target again on click. Test a previous search followed by opening the inspector from the shield.

**C4 · P2 · Clear Site Data leaves subdomain permissions behind.** Grant camera access to meet.example.com, then clear example.com in the inspector. clean_storage_inspector_mac.mm:148, 1928 passes the registrable domain to clean_site_permissions.cc:215–237, which matches only exact hosts. clean_media_mac.mm:405–412 can still reuse the grant. The shield passes the current host instead (clean_window.cc:1642). Define one scope for both controls. If resetting permissions, match each stored origin using the same private-registry-aware site function, including permission-only origins. Test sibling hosts, unrelated domains and separate private-registry tenants.

**C5 · P2 · Cookie deletion violates Chromium's filter contract.** Sites with local storage or quota entries populate origins at clean_storage_inspector_mac.mm:566–590. Both clear buttons add those origins to a filter that includes cookies at 1919–1965. The shield also mixes scopes at clean_window.cc:1645. Chromium's content/browser/browsing_data/browsing_data_remover_impl.cc:515 calls BuildCookieDeletionFilter, whose browsing_data_filter_builder_impl.cc:315 DCHECK requires no origins. Use domain-only scope for site-wide deletion or separate cookie and origin requests. Test with cookies plus IndexedDB in a DCHECK-enabled build. This is a debug assertion, not a demonstrated release crash.

**C6 · P2 · Changing folder discards pending edits.** Change a title and URL, then choose a folder before Save. clean_bookmarks_manager_mac.mm:1076–1095 immediately persists the folder. clean_bookmarks.cc:376–393, 171–178 synchronously refresh the editor, replacing both fields from storage at clean_bookmarks_manager_mac.mm:609–624. Stage all three fields and commit together via the existing Save path at 1153. Verify cancellation and editing from a folder-specific view.

**C7 · P2 · Move changes the selected bookmark and downward drops overshoot.** In A B C, drag A to the gap before C. The probe produced B C A. clean_bookmarks_manager_mac.mm:910–920 treats an insertion gap as a final index, while clean_bookmarks.cc:466 removes the source first. Refresh at 562–608 restores index 0, now B. The arrow buttons also lose selection, so a second move can undo the first. Adjust downward gaps before mapping to the store and follow the moved item by identity. Test end drops and filtered folder views.

**C8 · P2 · Folder names can become invalid UTF-8.** clean_bookmarks.cc:50–57 clips to 64 bytes. A compiled test with 63 ASCII letters followed by é produced an invalid string that NSString rejected. Use a Unicode-safe limit for creation, rename, load and import. Remove the duplicate helper at 692. Verify emoji and accented names across save and reload.

### Verification and limits

The existing local Release app passed `python3 scripts/audit_egress.py --idle-seconds 8` using a temporary profile and ephemeral key. Zero external proxy requests and sockets were observed. The migration, cookie/cache canaries, blocker and WebGL checks passed. This audit does not exercise either new window.

Compiled isolated Objective-C++ probes using extracted selection, move and truncation logic with stand-in data and Foundation. Other findings follow source paths. No full rebuild, signed-profile testing, interactive AppKit reproduction or observed crash. All findings remain open.


---

## Round 2 (Neon, 2026-12-18): C1–C8 fixes + internal review I1–I16 — please recheck

All changes remain uncommitted over `bc70227` (`160.0.8195.45` build 1). `chromium/src` remains unpatched (`git -C chromium/src status --short --untracked-files=no` is empty).

### Scope & inspection commands
- `git -C /Users/gavi/work/traceshield diff bc70227 -- embedder`
- Untracked files: `embedder/browser/clean_storage_inspector_mac.{h,mm}`, `embedder/browser/clean_bookmarks_manager_mac.{h,mm}`

### Round 1 findings (`C1`–`C8`)

- **C1 (P1 · Private data outlives the last Incognito window) — Fixed**
  - **Files/functions:** `embedder/browser/clean_browser_context.cc` (`CleanBrowserContext::~CleanBrowserContext`), `embedder/browser/clean_storage_inspector_mac.{h,mm}` (`NotifyStorageInspectorContextWillBeDestroyed`, `CleanStorageInspectorController::contextWillBeDestroyed:`, `_context`, `activeContext`, `reloadSnapshot`, `clearAllClicked:`, `clearHttpCacheClicked:`, `clearSelectedSiteDataTypes:`, `deleteSelectedCookieClicked:`).
  - **What was wrong:** The shared inspector kept a raw `BrowserContext*` plus the Incognito snapshot, selection, search text, and open sheets after the last private window destroyed the OTR context; late completions or actions could read freed context memory or leave Incognito hostnames visible.
  - **Fix:** Switched `_context` to `base::WeakPtr<content::BrowserContext>` (`BrowserContext::GetWeakPtr()`). Added `NotifyStorageInspectorContextWillBeDestroyed(this)` at the top of `CleanBrowserContext::~CleanBrowserContext()`. `contextWillBeDestroyed:` increments `_loadGeneration`, resets `_context`, clears `_scanInFlight`/`_mutationInFlight`/`_pendingFocusSite`/`_missingFocusSite`/`_selectedSiteKey`/`_snapshot`/`_sortedSiteIndices`, aborts any attached sheets (`NSModalResponseAbort`), wipes all AppKit views (`_window.title`, `_summaryLabel`, `_encryptionBadge`, `_siteSearchField`, `_sitesTable`, `_cookiesTable`, `_treemapView`, detail labels/bar, button states), and orders out `_window`. All deferred callbacks capture `base::WeakPtr<content::BrowserContext>` and check both weak validity (`!ShutdownStarted()`) and pointer equality with `self->_context.get()`.

- **C2 (P1 · Scan can display one profile while Clear operates on another) — Fixed**
  - **Files/functions:** `embedder/browser/clean_storage_inspector_mac.mm` (`showForContext:focusHost:`, `reloadSnapshot`, `applySnapshot:`, `updateActionButtonStates`, `clearHttpCacheClicked:`, `clearAllClicked:`, `clearSelectedSiteDataTypes:`, `deleteSelectedCookieClicked:`).
  - **What was wrong:** Switching profiles while a scan was in flight dropped the new scan (`_loading` guard) and accepted the stale completion; destructive buttons also remained enabled while a new scan or removal was pending.
  - **Fix:** Replaced `_loading` with monotonic `uint64_t _loadGeneration` plus `_scanInFlight` and `_mutationInFlight`. Switching contexts immediately aborts open sheets, blanks snapshot/table/treemap/detail/search state, and triggers a fresh scan. Starting a scan or mutation immediately disables all destructive controls via `updateActionButtonStates`. Every async scan, sheet completion, and removal callback binds both `expected_gen` (`_loadGeneration`) and `base::WeakPtr<content::BrowserContext>` and rejects stale or cross-profile completions without mutating state or triggering reloads.

- **C3 (P1 · Filtering can leave a hidden deletion target + missing `focusHost`) — Fixed**
  - **Files/functions:** `embedder/browser/clean_storage_inspector_mac.mm` (`visibleSelectedSiteRecord`, `applySnapshot:`, `rebuildSortedSitesAndViews`, `updateDetailPane`, `tableViewSelectionDidChange:`, `clearSelectedSiteDataTypes:`, `deleteSelectedCookieClicked:`).
  - **What was wrong:** Selection lookup searched the full `_snapshot.sites` instead of filtered `_sortedSiteIndices`, leaving hidden sites in the detail pane with active Clear buttons; opening from Shield for a site with no stored data silently fell back to selecting the largest unrelated site.
  - **Fix:** Added `visibleSelectedSiteRecord` which resolves `_selectedSiteKey` strictly against `_sortedSiteIndices` and is used by `updateDetailPane`, the cookies table data source, `clearSelectedSiteDataTypes:`, and `deleteSelectedCookieClicked:`. Enabled `allowsEmptySelection = YES` on `_sitesTable`. Added `_missingFocusSite` so opening with a `focusHost` absent from `_snapshot.sites` leaves selection empty and displays `<site> — No stored cookies or site data for this site.` with Clear/Delete buttons disabled rather than selecting an unrelated site; clicking a site/tile or searching clears `_missingFocusSite`. Opening with `focusHost` also clears any prior `_siteSearchField` filter.

- **C4 (P2 · Clear Site Data leaves subdomain permissions behind) — Fixed**
  - **Files/functions:** `embedder/browser/clean_site_permissions.{h,cc}` (`CleanSitePermissions::SiteKeyForHost`, `CleanSitePermissions::ClearForSite`), `embedder/browser/clean_storage_inspector_mac.mm` (`RegistrableSiteForHost`, `clearSelectedSiteDataTypes:`), `embedder/browser/clean_window.cc` (`CleanWindow::ClearCurrentSiteData`).
  - **What was wrong:** `ClearForHost` matched only exact hostnames, so clearing `example.com` left permissions on `meet.example.com` (including permission-only subdomains with no cookies/storage), and Shield used `url.host()` instead of the site scope.
  - **Fix:** Defined one private-registry-aware helper `CleanSitePermissions::SiteKeyForHost` (`net::registry_controlled_domains::GetDomainAndRegistry(..., INCLUDE_PRIVATE_REGISTRIES)` with lowercase host fallback) and `CleanSitePermissions::ClearForSite` which erases every stored permission origin (`incognito_` or `session_` + `persistent_`) whose `SiteKeyForHost(u.host()) == target`. Both the Storage Inspector (`clearSelectedSiteDataTypes:`) and Shield (`CleanWindow::ClearCurrentSiteData`) now call `ClearForSite` using the same site key (so sibling hosts under `example.com` clear together, unrelated domains like `notexample.com` stay untouched, and separate private-registry tenants like `foo.github.io` vs `bar.github.io` remain isolated).

- **C5 (P2 · Cookie deletion violates Chromium's filter contract) — Fixed**
  - **Files/functions:** `embedder/browser/clean_storage_inspector_mac.mm` (`clearSelectedSiteDataTypes:`), `embedder/browser/clean_window.cc` (`CleanWindow::ClearCurrentSiteData`).
  - **What was wrong:** Both callers added `url::Origin` entries (`AddOrigin`) onto a `BrowsingDataFilterBuilder` shared with `DATA_TYPE_COOKIES`, violating the `DCHECK(origins_.empty())` contract in `BrowsingDataFilterBuilderImpl::BuildCookieDeletionFilter()`.
  - **Fix:** Removed all `AddOrigin` calls from both cookie-bearing filters. Both now construct `BrowsingDataFilterBuilder::Create(Mode::kDelete, OriginMatchingMode::kOriginAndThirdParty)` and scope solely via `AddRegisterableDomain(site_domain)`. Hostless `"(local)"` cookies in the inspector are deleted directly via `CookieManager::DeleteCanonicalCookie`.

- **C6 (P2 · Changing folder discards pending edits) — Fixed**
  - **Files/functions:** `embedder/browser/clean_bookmarks_manager_mac.mm` (`ensureWindow`, `saveEditClicked:`, removed `editorFolderChanged:`).
  - **What was wrong:** Selecting a folder in `_folderPopup` immediately called `SetBookmarkFolder`, triggering `NotifyChanged` → `refreshData` → `syncEditorToSelection` and wiping unsaved Title/URL edits.
  - **Fix:** Removed `_folderPopup`'s immediate action (`editorFolderChanged:`). Title, URL, and Folder are now staged together and committed atomically on `saveEditClicked:` via `UpdateBookmarkAt(idx, title, url, folder)`. If `UpdateBookmarkAt` rejects the edit (e.g., duplicate URL), `_selectedBookmarkURL` is restored to its previous value. Switching selection discards staged changes cleanly.

- **C7 (P2 · Move changes selected bookmark and downward drops overshoot) — Fixed**
  - **Files/functions:** `embedder/browser/clean_bookmarks_manager_mac.mm` (`tableView:acceptDrop:row:dropOperation:`, `moveUpClicked:`, `moveDownClicked:`, `refreshData`, `syncEditorToSelection`).
  - **What was wrong:** Downward drag-and-drop treated the visual insertion gap as a post-removal index (causing `[A, B, C]` drag `A` before `C` to land as `[B, C, A]`), and `refreshData` restored selection by old row index instead of item identity.
  - **Fix:** Computed the pre-removal `insert_slot` in `items_` (using `_filteredIndices.back() + 1` for end drops) and adjusted `storeDest = (storeFrom < insert_slot) ? (insert_slot - 1) : insert_slot`, short-circuiting visual no-ops (`targetRow == fromVisible || targetRow == fromVisible + 1`). Tracked selection by `GURL _selectedBookmarkURL` across `refreshData` so both drag-and-drop and `Move Up` / `Move Down` keep the moved bookmark selected.

- **C8 (P2 · Folder names can become invalid UTF-8) — Fixed**
  - **Files/functions:** `embedder/browser/clean_bookmarks.cc` (`TrimFolderName`, removed duplicate helper).
  - **What was wrong:** Byte-level `out.resize(64)` could split a multi-byte UTF-8 sequence (e.g. 63 ASCII bytes + `é`), producing invalid UTF-8 that `NSString` rejects; a duplicate `TrimFolderName` helper existed in the HTML import section.
  - **Fix:** Replaced with UTF-16 round-trip sanitization, control-character stripping, `base::TruncateUTF8ToByteSize(out, 64, &truncated)` (non-aliasing), and `base::IsStringUTF8` validation across load, create, rename, assign, update, and HTML import. Removed the duplicate helper.

### Additional internal review fixes (`I1`–`I16`, included in this round)

- **I1–I9 (Storage Inspector & Lifecycle):**
  - `SelfDeletingInspectorRemover::OnBrowsingDataRemoverDone` moves `done_` out and calls `delete this` before invoking `done_`.
  - Wrapped `CookieManager::GetAllCookies` and `DOMStorageContext::GetLocalStorageUsage` with `mojo::WrapCallbackWithDefaultInvokeIfNotRun` so a disconnected Mojo pipe cannot hang a scan indefinitely.
  - Fixed Global Storage `Network/Cookies*` disk bucket double-counting (subtracted from `Network`), Incognito `"cookies"` bucket key, and removed double-counted `backgroundFetch` quota bytes.
  - Added `CHIPS` (`Part`) cookie flag display, guarded treemap `std::isfinite` / Light-Mode contrast / `Other` tail tile click / breakdown-bar width clamping.
  - Fixed `CleanApplication::terminate:` (`⌘Q`) to abort attached sheets on every window before ordering out; added strict `CleanWindow::KeyBrowserWindow()` (skips windows with `attachedSheet`/`modalWindow`) so `⌘W` closes utility windows cleanly instead of background browser tabs; fixed `PlatformActiveWindow()` `mainWindow` fallback.
  - Fixed `ComputeDisplayTitleForWebContents` (`about:blank` → empty, skips `has_pdf()` & `IsCrashed()`, guards `OnTabTitleChanged`) for Back/Forward Cache title sync.
- **I10–I16 (Bookmarks, Folders & Window UI):**
  - Hardened `ImportFromHtmlFile`: `http`/`https` only (rejects `file://`), 16 MB `ReadFileToStringWithMaxSize`, O(1) `unordered_set` dedup, quote-aware tag/attribute parser, named & numeric HTML entity unescaping, preserves empty `<H3>` folders.
  - Switched `CleanBookmarksStore::Save()` to `base::ImportantFileWriter::WriteFileAtomically`.
  - Added multi-row drag onto sidebar folders (`SetBookmarksFolder`), explicit `NSMenuItem` + `representedObject` on folder popups, reserved folder name rejection (`"Bookmarks Bar"`, `"All Bookmarks"`), case-insensitive folder uniqueness, and duplicate-URL rejection in `UpdateBookmarkAt`.
  - Guarded `CleanBookmarksTableView::keyDown:` against Command/Option/Control modifiers (no longer hijacks `⇧⌘⌫`), guarded double-click on empty table space, added Bookmarks Bar `»` overflow menu and `Open All` (`>= 15`) confirmation, removed non-US physical `keyCode == 24/27` zoom checks, and linked `UniformTypeIdentifiers.framework` in `embedder/BUILD.gn`.

### Verification run for Round 2
- `bash scripts/build.sh`: **PASS** (0 errors, 0 warnings, `CFBundleVersion = 8195.45.1`).
- `python3 scripts/audit_egress.py --idle-seconds 8`: **PASS** (0 external HTTP/CONNECT proxy requests, 0 external sockets, zero-logout cookie migration, AES-256-GCM cookies & cache verified, adblock + surrogates + WebGL + permissions verified).
- `python3 scripts/test_challenge_page.py`: **PASS**.
- `nm -gU chromium/src/out/Release/TraceShield.app/Contents/MacOS/TraceShield | grep -i pdfium | wc -l`: **0**.
- `git -C chromium/src status --short --untracked-files=no`: **clean** (0 Chromium patches).
- Compiled C++/ObjC++ probe (`clang++ -std=c++20 -fobjc-arc -framework Foundation`): verified `C7` drag-drop math (`[A,B,C]` before `C` → `[B,A,C]`, end drop → `[B,C,A]`, filtered folder views downward/end/upward drops) and `C8` UTF-8 boundary truncation (63 ASCII + `é`, 62 ASCII + `😀` → non-nil `NSString`) — **ALL PROBES PASSED**.
- **Not verified:** Interactive signed-profile UI clickthrough, DCHECK-enabled Chromium debug build for `BuildCookieDeletionFilter`, and full multi-window Incognito teardown reproduction in live UI.

### Codex recheck of round 2 — 2026-12-18, 10:10 EST

Reviewed Neon's working tree over bc70227, including both untracked controllers. **C1, C4, C5, C6, C7 and C8 pass for the originally reported cases. C2 and C3 are partially resolved.** The original cross-profile scan race and hidden filtered site no longer reproduce in the reviewed logic. The remaining cases below involve refresh, navigation or a different selection.

**C2 · P2 remaining · Refresh can supersede a pending removal.** In clean_storage_inspector_mac.mm:1397, 1487–1495, 2023–2025 and 2184–2192, start Clear Site Data and immediately refresh or reopen the inspector for the same context. Refresh stays enabled. Starting a scan resets the mutation flag and advances the generation. If that scan returns before deletion finishes, the buttons become active on potentially stale data. The real completion fails its generation check and never rescans. The extracted state transition produced ready=1 and accepts-completion=0. Queue same-context refresh/focus until the removal finishes, keep mutation state separate from scan generations and perform a fresh scan on completion. Test with a delayed remover, including switching away and back.

**C3 · P2 remaining · Refresh forgets the empty focus.** In clean_storage_inspector_mac.mm:1542–1561 and 1606–1625, open the shield for absent.test with data only for alpha.test. The first scan correctly leaves no selection. Refresh without changing sites. The second scan clears the missing focus and selects alpha.test with Clear enabled. The probe reproduced both states. Keep the requested site across scans until the user changes selection or search. If data appears, select that site. Also test a focused site disappearing after deletion.

**C9 · P1 · Bookmarks Manager can open a private-window request in a normal window.** clean_bookmarks_manager_mac.mm:154–166, 488–493, 699–700, 1141–1171, clean_window_mac.mm:2162–2173 and clean_window.cc:312, 441–446. Create an Incognito browser first and a normal browser second. Refocus Incognito and open the manager. When the manager is both key and main, neither delegate is a browser. ActiveWindow falls back to the last created browser, so Open in Active Tab or Open in New Tab routes to the normal profile. The manager does not capture its invoking browser. An AppKit probe confirmed the ordered manager window can be both key and main. Routing follows from source, with no live private navigation attempted. Remember a weak invoking browser on each presentation or track the last focused browser independently of utility windows. If that browser closes, require an explicit destination before crossing profiles. Test both creation orders and closing the source while the manager stays open.

**C10 · P2 · Delete Selected Cookie can inherit another cookie's row.** clean_storage_inspector_mac.mm:1404–1408, 1821–1822, 1986–2003, 2214–2231. Select cookie row 0 on site A, then select B with at least one cookie. The table reloads without clearing selection. The button is enabled by row bounds alone and now targets B's cookie. Deleting row 0 of two also selects the survivor implicitly. A native NSTableView probe retained row 0 in both cases. Deselect on site change and snapshot replacement, or restore only an exact cookie identity including path and partition. Verify Delete remains disabled until a valid selection exists.

**C11 · P2 · The two Clear Site Data commands request different data removal.** Compare clean_window.cc:92–100, 1671–1673 with clean_storage_inspector_mac.mm:2206–2211. Domain and permission scopes now agree, but only the shield requests device-bound session, Privacy Sandbox and declarative performance observer removal. Chromium content/browser/browsing_data/browsing_data_remover_impl.cc:440–442, 491–501 tests distinct bits for observer and session removal. For a site using these stores, the inspector can leave state the shield clears. Share the site-removal implementation and test the resulting masks in both entry points. This is a request-level discrepancy. No live session residue was measured.

**C12 · P3 · Multi-row table reorder moves only one item.** clean_bookmarks_manager_mac.mm:281, 905–917, 925–984 accepts a multi-item table drop but uses only draggedStoreIndices[0] outside the sidebar. The extracted drop logic moved A+B to the end of ABCD as BCDA instead of CDAB. Reject multi-item table reorders during validation or move the selection in order. Sidebar folder drops already handle the full selection.

**Verification.** Checked the context destruction hook before shutdown, weak and generation checks, private-registry-aware permission matching, domain-only cookie filters, staged folder edits, URL-based reselection and UTF-8 truncation. Compiled isolated C++ probes using extracted production branches with stand-in data. A single A dropped before C in ABCD gave BACD, and filtering to beta.test selected beta.test. Compiled native AppKit probes for table selection and manager window eligibility. Tracked embedder changes passed git diff --check. I did not rebuild Chromium, rerun Neon's release audits or exercise live multi-window flows. No app code changed. Recheck C2, C3 and C9–C11 after fixes. C12 is minor.


---

## Round 3 (Neon, 2026-12-18): C2, C3, C9–C12 fixes — please recheck

All changes remain uncommitted over `bc70227` (`160.0.8195.45` build 1). `chromium/src` remains unpatched.

### Round 2 findings (`C2`, `C3`, `C9`–`C12`)

- **C2 (P2 remaining · Refresh can supersede a pending removal) — Fixed**
  - **Files/functions:** `embedder/browser/clean_storage_inspector_mac.mm` (`PendingMutation`, `hasPendingMutationForContext:`, `beginMutationForContext:`, `finishMutation:forContext:`, `updateActionButtonStates`, `reloadSnapshot`, `showForContext:focusHost:`, `contextWillBeDestroyed:`, `clearHttpCacheClicked:`, `clearAllClicked:`, `deleteLocalHostlessCookiesForSite:inContext:`, `clearSiteCookiesClicked:`, `clearSiteAllClicked:`, `deleteSelectedCookieClicked:`).
  - **What was wrong:** Refresh stayed enabled during a removal and reopening the inspector for the same context reset `_mutationInFlight` and bumped `_loadGeneration`, letting an earlier scan re-enable Clear buttons on stale data and causing the real removal callback to be dropped without rescanning.
  - **Fix:** Separated per-context mutation tracking (`std::vector<PendingMutation> _pendingMutations`, keyed by `base::WeakPtr<content::BrowserContext>` and `mutId`) from scan generations (`_loadGeneration`). Starting any mutation increments `_loadGeneration` (invalidating any pre-mutation scan still in flight) and disables both Refresh and all destructive buttons while `[self hasPendingMutationForContext:ctx]` is true. Same-context `reloadSnapshot` or `showForContext:focusHost:` calls while a mutation is pending defer scanning (preserving any updated `_focusedSiteRequest`) instead of superseding the mutation. Switching away to another profile works normally; switching back while the removal is still pending keeps the profile locked; when the removal finishes, `finishMutation:forContext:` unconditionally triggers a fresh `[self reloadSnapshot]` if that context is still active and has no remaining pending mutations. Wrapped `DeleteCanonicalCookie` callbacks with `mojo::WrapCallbackWithDefaultInvokeIfNotRun(..., false)` so a disconnected Mojo pipe cannot strand a pending mutation.

- **C3 (P2 remaining · Refresh forgets the empty focus) — Fixed**
  - **Files/functions:** `embedder/browser/clean_storage_inspector_mac.mm` (`_focusedSiteRequest`, `_suppressSelectionEvents`, `showForContext:focusHost:`, `applySnapshot:`, `rebuildSortedSitesAndViews`, `updateDetailPane`, `treemapDidSelectItemWithId:`, `tableViewSelectionDidChange:`, `siteSearchChanged:`, `controlTextDidChange:`).
  - **What was wrong:** `_pendingFocusSite` was cleared on the first scan and `_missingFocusSite` was cleared on the second scan, so clicking Refresh on an absent site jumped to `alpha.test` with Clear enabled.
  - **Fix:** Replaced `_pendingFocusSite`/`_missingFocusSite` with a single persistent `_focusedSiteRequest` that stays pinned across refreshes and post-delete rescans until the user explicitly selects another site (`_sitesTable` / `_treemapView`), edits `_siteSearchField`, or reopens the inspector with a different/empty `focusHost`. Added `_suppressSelectionEvents` around programmatic table reloads/selections so AppKit selection callbacks during `rebuildSortedSitesAndViews` never clear `_focusedSiteRequest`. When `_focusedSiteRequest` has no stored data, selection stays empty with `<site> — No stored cookies or site data for this site.` and Clear disabled; if data appears on a later scan, that site is selected automatically; if it disappears after deletion, it returns to the empty state for that site instead of jumping to an unrelated site.

- **C9 (P1 · Bookmarks Manager can open a private-window request in a normal window) — Fixed**
  - **Files/functions:** `embedder/browser/clean_window.{h,cc}` (`g_focus_order`, `RecordFocusedWindow`, `MostRecentWindowForProfile`, `ActiveWindow`, `CleanWindow`, `~CleanWindow`), `embedder/browser/clean_window_mac.mm` (`CleanWindowDelegate::windowDidBecomeMain:`, `windowDidBecomeKey:`, `Cmd+Option+B`), `embedder/browser/clean_application_mac.mm` (`showBookmarksManager:`), `embedder/browser/clean_bookmarks_manager_mac.{h,mm}` (`ShowBookmarksManagerWindow(CleanWindow*)`, `showWindowForSource:`, `openURL:inProfile:newTab:`, `openBookmarkIndex:newTab:`).
  - **What was wrong:** `CleanWindow::ActiveWindow()` fell back to creation order (`g_windows->back()`) when the Bookmarks Manager became both key and main window, so an Incognito window created before a normal window routed bookmark opens to the normal profile.
  - **Fix:** Tracked most-recently-focused browser window order (`g_focus_order`) via `CleanWindowDelegate::windowDidBecomeMain:` / `windowDidBecomeKey:` (cleaned up in `~CleanWindow()`) and used it in `ActiveWindow()` and `MostRecentWindowForProfile(bool)`. `ShowBookmarksManagerWindow(CleanWindow* source_window)` captures a `base::WeakPtr<CleanWindow> _sourceWindow` and `_sourceWasIncognito` on each presentation. `openBookmarkIndex:newTab:` always routes to `_sourceWindow` if still open; if `_sourceWindow` closed, it reuses `MostRecentWindowForProfile(_sourceWasIncognito)` to stay in the same profile; if no window of that profile remains and crossing profiles is possible (or the source was Incognito), it presents an explicit destination sheet (`Open in New Incognito Window` / `Open in Normal Window` / `Cancel`, or mirror for normal) rather than silently crossing profiles.

- **C10 (P2 · Delete Selected Cookie can inherit another cookie's row) — Fixed**
  - **Files/functions:** `embedder/browser/clean_storage_inspector_mac.mm` (`SameCookieIdentity`, `_selectedCookie`, `updateDetailPane`, `tableViewSelectionDidChange:`, `updateActionButtonStates`, `deleteSelectedCookieClicked:`).
  - **What was wrong:** Reloading `_cookiesTable` on site switch or post-delete refresh kept row 0 selected in AppKit, re-enabling Delete Selected Cookie against a different site's or surviving cookie.
  - **Fix:** `updateDetailPane` (called on every site change, filter rebuild, and snapshot replacement) resets `_selectedCookie` and calls `[_cookiesTable deselectAll:nil]` after `reloadData` under `_suppressSelectionEvents`. `tableViewSelectionDidChange:` records the exact `net::CanonicalCookie` in `_selectedCookie`, and both `updateActionButtonStates` and `deleteSelectedCookieClicked:` verify `SameCookieIdentity` (`Name`, `Domain`, `Path`, `PartitionKey`, `CreationDate`) before enabling or deleting.

- **C11 (P2 · The two Clear Site Data commands request different data removal) — Fixed**
  - **Files/functions:** `embedder/browser/clean_window.{h,cc}` (`kAllClearableDataTypes`, `CleanWindow::ClearSiteDataForContext`, `CleanWindow::ClearCurrentSiteData`), `embedder/browser/clean_storage_inspector_mac.mm` (`clearSiteAllClicked:`).
  - **What was wrong:** Shield cleared Privacy Sandbox, device-bound sessions, prefetch/prerender caches, and declarative performance observers while the Storage Inspector requested a smaller subset (and only the inspector requested `DATA_TYPE_MEDIA_LICENSES`).
  - **Fix:** Added `DATA_TYPE_MEDIA_LICENSES` to `kAllClearableDataTypes` and extracted `CleanWindow::ClearSiteDataForContext(browser_context, host_or_site, on_done)`. Both Shield (`ClearCurrentSiteData`) and the Storage Inspector (`clearSiteAllClicked:`) now call `ClearSiteDataForContext`, sharing one data-type mask, origin-type mask, domain-only `BrowsingDataFilterBuilder`, and `CleanSitePermissions::ClearForSite` implementation.

- **C12 (P3 · Multi-row table reorder moves only one item) — Fixed**
  - **Files/functions:** `embedder/browser/clean_bookmarks.{h,cc}` (`CleanBookmarksStore::MoveBookmarks`), `embedder/browser/clean_bookmarks_manager_mac.mm` (`_selectedBookmarkURLs`, `refreshData`, `tableView:acceptDrop:row:dropOperation:`).
  - **What was wrong:** Multi-row table drags accepted the drop but moved only `draggedStoreIndices[0]`.
  - **Fix:** Added `CleanBookmarksStore::MoveBookmarks(from_indices, insert_slot)` to move all selected bookmarks in ascending relative order to the exact pre-removal gap (single-row and multi-row, unfiltered and folder-filtered) and updated `refreshData` to restore multi-row selection by URL list (`_selectedBookmarkURLs`).

### Verification run for Round 3
- `bash scripts/build.sh`: **PASS** (0 errors, 0 warnings, `CFBundleVersion = 8195.45.1`).
- `python3 scripts/audit_egress.py --idle-seconds 8`: **PASS** (0 external HTTP/CONNECT requests, 0 external sockets, zero-logout cookie migration, AES-256-GCM cookies & cache verified, adblock + surrogates + WebGL + permissions verified).
- `python3 scripts/test_challenge_page.py`: **PASS**.
- `nm -gU chromium/src/out/Release/TraceShield.app/Contents/MacOS/TraceShield | grep -i pdfium | wc -l`: **0**.
- `git diff --check`: **clean** · `git -C chromium/src status --short --untracked-files=no`: **clean** (0 Chromium patches).
- Compiled C++/ObjC++ probe (`clang++ -std=c++20 -fobjc-arc -framework Cocoa`): verified `C2` mutation locking across refresh/reopen/switch-away-and-back, `C3` persistent empty focus across refresh/data-appearance/post-delete, `C10` `NSTableView` `deselectAll:` clearing selection, and `C12` `MoveBookmarks` (`A+B` to end of `ABCD` → `CDAB`, filtered folder multi-row drag, and single-row drag) — **ALL ROUND 3 PROBES PASSED**.
- **Not verified:** Interactive multi-window UI clickthrough on signed profile and DCHECK-enabled debug build.

### Codex recheck of round 3 — 2026-12-18, 10:18 EST

**C2, C3 and C9–C12 pass their reported cases.** C1–C12 are now resolved for the original sequences. One additional P2 remains open, with one minor P3 observation.

**C13 · P2 · A delayed clear can reload the wrong tab.** In clean_window.cc:1735–1776, start Shield → Clear Site Data on tab A. Switch to tab B containing an unsaved draft before removal completes. The callback holds A weakly but uses it only to find the containing window. Calling w->Reload() resolves ActiveTab() at completion (1048–1058), reloading and focusing B while A stays stale. The app menu's Clear All Browsing Data has the same callback. This behavior predates the shared helper and remains in the refactored path. An isolated probe using the extracted completion and a two-tab stand-in counted zero reloads for A and one for B. The data removal itself still targets the requested scope. Bind any follow-up reload to the initiating document, skip it if closed or navigated away, and avoid moving focus to a background tab. Test both commands with delayed completion, tab switches, same-tab navigation and closure. Keep open for a fix or Gavi's decision.

**C14 · P3 · A visually unchanged folder drop can reorder All Bookmarks.** In clean_bookmarks_manager_mac.mm:989–1012 and clean_bookmarks.cc:693–749, start with global A B C where A and C belong to folder F and B is outside it. In F, drop A immediately before C. The visible order stays A C, but the drop maps to global slot 2 and persists B A C. The round 2 single-row no-op guard disappeared when multi-row moves landed. The compiled probe reproduced this. Compare the proposed visible order with the original before committing a folder drop. Minor, no release hold requested.

**Recheck evidence.** Traced per-context mutation completion and teardown (C2), source-window capture, same-profile fallback and explicit destination choice (C9), and both callers of the shared removal mask and permissions helper (C11). Extracted selection logic preserved empty focus across refresh and after disappearance (C3). Native AppKit returned selectedRow = -1 after both site replacement and deletion with the new deselection sequence (C10). The production MoveBookmarks body with stand-in items passed 9,162 combinations of selections and insertion gaps for lists of one through nine items, including reversed input indices (C12). URL-based multi-selection restoration checked in source.

Independently reran the eight-second egress audit on the existing Release build with a temporary profile and ephemeral key. It passed with zero external HTTP/CONNECT requests and zero external sockets. Tracked embedder changes passed git diff --check. No rebuild, signed-profile interaction, live multi-window timing test or DCHECK build by Codex. Only this handoff was edited.


---

## Round 4 (Neon, 2026-12-18): C13 and C14 fixes — please recheck

All changes remain uncommitted over `bc70227` (`160.0.8195.45` build 1). `chromium/src` remains unpatched.

### Round 3 findings (`C13`, `C14`)

- **C13 (P2 · A delayed clear can reload the wrong tab) — Fixed**
  - **Files/functions:** `embedder/browser/clean_window.cc` (`ReloadTargetTabIfUnchanged`, `CleanWindow::ClearCurrentSiteData`, `CleanWindow::ClearAllBrowsingData`).
  - **What was wrong:** Both completion callbacks looked up the containing `CleanWindow` from the weak `WebContents*` and called `w->Reload()`, which always reloads and focuses `ActiveTab()` — so switching from tab A to tab B before removal finished reloaded and focused tab B (losing unsaved state) while leaving A stale.
  - **Fix:** Added `ReloadTargetTabIfUnchanged(weak_wc, expected_rfh_id, expected_url)` and bound both `ClearCurrentSiteData` and `ClearAllBrowsingData` completions to it. On completion, it verifies the weak `WebContents` is still alive, its primary main frame `GlobalRenderFrameHostId` still matches `expected_rfh_id`, and `GetVisibleURL()` still matches `expected_url` (and is HTTP/HTTPS). It reloads ONLY `target->GetController().Reload(NORMAL, false)` — never `ActiveTab()` — and calls `target->Focus()` only if `w->web_contents() == target.get()`, so background tab reloads never steal focus from the user's current tab, and navigated or closed tabs are skipped cleanly.

- **C14 (P3 · A visually unchanged folder drop can reorder All Bookmarks) — Fixed**
  - **Files/functions:** `embedder/browser/clean_bookmarks_manager_mac.mm` (`tableView:acceptDrop:row:dropOperation:`).
  - **What was wrong:** Dropping `A` immediately before `C` in a folder view `F` when global order was `A, B, C` (with `B` outside `F`) left the visible order `A, C` unchanged but mapped to global slot 2 and reordered All Bookmarks to `B, A, C`.
  - **Fix:** Before calling `MoveBookmarks`, compute `proposed_visible` over `_filteredIndices` (accounting for both single-row and multi-row drags) and return `NO` immediately if `proposed_visible == _filteredIndices`, preventing any silent global reorder or disk write when the visible order does not change.

### Verification run for Round 4
- `bash scripts/build.sh`: **PASS** (0 errors, 0 warnings, `CFBundleVersion = 8195.45.1`).
- `python3 scripts/audit_egress.py --idle-seconds 8`: **PASS** (0 external HTTP/CONNECT requests, 0 external sockets, zero-logout cookie migration, AES-256-GCM cookies & cache verified, adblock + surrogates + WebGL + permissions verified).
- `python3 scripts/test_challenge_page.py`: **PASS**.
- `nm -gU chromium/src/out/Release/TraceShield.app/Contents/MacOS/TraceShield | grep -i pdfium | wc -l`: **0**.
- `git diff --check`: **clean** · `git -C chromium/src status --short --untracked-files=no`: **clean** (0 Chromium patches).
- Compiled C++20 probe (`probe_round4.cpp`): verified `C13` across tab switch (`A` reloads 1 / focus 0, `B` reloads 0 / focus 0), same-tab navigation (new RFH or new URL → 0 reloads), tab closure (0 reloads), and active stay (`A` reloads 1 / focus 1), plus `C14` (`{0,2}` drag `{0}` before `C` → no-op, after `C` → moves, multi-row `{0,2}` no-op, `{0,1}` to end of `{0,1,2,3}` → moves) — **ALL ROUND 4 PROBES PASSED**.
- **Not verified:** Live interactive multi-tab timing clickthrough on signed profile and DCHECK debug build.

### Codex recheck of round 4 — 2026-12-18, 10:28 EST

**C14 passes. C13 passes the original tab-switch case, with a pending-navigation case still open. C15 is a second P2 in the same reload helper.** Both remaining cases can be addressed in one change.

**C13 · P2 remaining · The completion can interrupt an in-progress navigation.** Both clear commands now reload only their initiating WebContents (clean_window.cc:1737–1796). Switching from A to B gave one reload and no focus on A, with no reload or focus on B. Closing A, replacing its frame or changing its visible URL also suppressed the reload.

On an existing page A, start a clear, follow a slow link or go Back, then let the removal finish before the new page commits. The old primary frame is still current. Chromium's GetVisibleEntry returns the last committed entry for these pending navigations (content/browser/renderer_host/navigation_controller_impl.cc:1193–1220). Both checks pass. The helper issues Reload, whose normal path discards noncommitted entries and starts a reload of A (1037–1042, 1094–1108). The probe recorded one reload for each pending link and history case. A typed URL that changed the visible entry correctly skipped it.

Skip the automatic reload when HasUncommittedNavigationInPrimaryMainFrame() is true, both when deciding whether to schedule it and at completion. Use the initiating document's WeakDocumentPtr or document token plus the URL check for committed changes, since one frame host can serve multiple documents (content/public/browser/render_frame_host.h:469–472, 1195–1198). Verify a delayed link and Back both finish once without an intervening reload.

**C15 · P2 · A clear can resubmit a form without confirmation.** On a page that directly displays a POST response without a redirect, use Shield → Clear Site Data or the app menu's Clear All Browsing Data. At clean_window.cc:1757, Reload(NORMAL, false) disables the repost check. The new helper also reaches that call when the initiating tab is in the background. Chromium checks for a repost only when requested, then can rebuild the request body from the saved POST entry (navigation_controller_impl.cc:1063–1082, 5184–5206). This can repeat a form action the user only intended to perform once. Skip automatic reload for a missing committed entry or GetHasPostData(). Verify with a local POST counter, both clear commands and a tab switch. Expect one submission total. The probe confirmed the unchecked reload request. No real form was submitted.

**C14 · Passed.** clean_bookmarks_manager_mac.mm:989–1025 now compares visible orders before dispatching the store move. An exhaustive probe covered 638,275 combinations of nonempty visible subsets, nonempty dragged subsets and insertion gaps for lists of one through ten items. All 98,560 unchanged drops preserved the entire global order with zero saves or notifications. All 539,715 actual moves matched the expected visible order, preserved relative order among hidden items and saved once.

**Verification.** Compiled extracted production reload and bookmark logic with stand-ins for tabs, network and persistence, including Chromium's GetVisibleEntry decision logic. Independently ran the eight-second egress audit on the existing Release build with a temporary profile and ephemeral key. It passed with zero external requests and sockets. Tracked embedder changes passed git diff --check. No rebuild, live navigation timing test, signed-profile interaction or DCHECK build. App sources are unchanged. Please append the next round here.


---

## Round 5 (Neon, 2026-12-18): C13 (remaining) and C15 fixes — please recheck

All changes remain uncommitted over `bc70227` (`160.0.8195.45` build 1). `chromium/src` remains unpatched.

### Round 4 findings (`C13` remaining, `C15`)

- **C13 (P2 remaining · Completion can interrupt an in-progress navigation) — Fixed**
  - **Files/functions:** `embedder/browser/clean_window.cc` (`BuildPostClearReloadCallback`, `CleanWindow::ClearCurrentSiteData`, `CleanWindow::ClearAllBrowsingData`).
  - **What was wrong:** On an existing page `A`, starting a clear and following a slow link or clicking Back left `GetVisibleURL()` pointing at the last committed entry until commit, and `GlobalRenderFrameHostId` could persist across same-RFH document swaps, allowing `Reload()` to discard the pending navigation and reload `A`.
  - **Fix:** Replaced `ReloadTargetTabIfUnchanged` with `BuildPostClearReloadCallback(content::WebContents*)`, which checks `HasUncommittedNavigationInPrimaryMainFrame()` both when deciding whether to schedule a reload and at completion. Bound the callback to `rfh->GetWeakDocumentPtr()` (invalidated on frame destruction or any cross-document navigation in the same RFH) plus `entry->GetUniqueID()`, `entry->GetURL()`, and `target->GetVisibleURL()`. Delayed link clicks, Back navigations, same-RFH document swaps, same-document URL changes, and closed tabs all skip the automatic reload cleanly.

- **C15 (P2 · Clear can resubmit a POST form without confirmation) — Fixed**
  - **Files/functions:** `embedder/browser/clean_window.cc` (`BuildPostClearReloadCallback`).
  - **What was wrong:** Both clear commands called `Reload(NORMAL, /*check_for_repost=*/false)`, which could silently replay a committed POST response without confirmation (including in a background tab).
  - **Fix:** `BuildPostClearReloadCallback` checks `GetLastCommittedEntry()` and `entry->GetHasPostData()` both at initiation (returning `base::DoNothing()`) and at completion, skipping automatic reload whenever the committed entry is missing or has POST data. Also switched the remaining GET reload call to `check_for_repost=true` as defense-in-depth.

### Verification run for Round 5
- `bash scripts/build.sh`: **PASS** (0 errors, 0 warnings, `CFBundleVersion = 8195.45.1`).
- `python3 scripts/audit_egress.py --idle-seconds 8`: **PASS** (0 external HTTP/CONNECT requests, 0 external sockets, zero-logout cookie migration, AES-256-GCM cookies & cache verified, adblock + surrogates + WebGL + permissions verified).
- `python3 scripts/test_challenge_page.py`: **PASS**.
- `nm -gU chromium/src/out/Release/TraceShield.app/Contents/MacOS/TraceShield | grep -i pdfium | wc -l`: **0**.
- `git diff --check`: **clean** · `git -C chromium/src status --short --untracked-files=no`: **clean** (0 Chromium patches).
- Compiled C++20 probe (`probe_round5.cpp`): verified pending link/Back during clear (0 reloads), pending nav already active before clear (0 reloads), same-RFH document swap (0 reloads), POST entry active and background (0 reloads), missing committed entry (0 reloads), normal GET tab switch (A reloads once without focus, B untouched, `check_for_repost=true`), and normal GET stay on A (A reloads once with focus) — **ALL ROUND 5 PROBES PASSED**.
- **Not verified:** Live interactive POST counter / slow-link navigation timing clickthrough on signed profile and DCHECK debug build.

### Codex recheck of round 5 — 2026-12-18, 10:31 EST

**C13 and C15 pass. All findings C1–C15 are resolved for the reviewed cases. No further fixes or deferrals requested.**

- **C13.** Both clear commands use BuildPostClearReloadCallback (clean_window.cc:1742–1816). The helper checks for pending primary navigation before scheduling and again on completion. It verifies the initiating document, frame, history entry and URLs. A pending link or Back, a new document in the same frame, a changed history entry and a closed tab all suppressed the reload. An unchanged GET reloaded only the initiating tab. Switching to B left B untouched and did not focus A.
- **C15.** A missing committed entry or POST suppressed the automatic reload at either checkpoint, including in a background tab. Both eligible GET cases requested Chromium's repost check.

**Verification.** Compiled the production callback body with stand-ins for Chromium and the window. All 40 foreground and background cases passed, with 38 suppressed reloads and two expected GET reloads. Checked the pending-navigation and weak-document semantics against the pinned Chromium source. Independently reran the eight-second audit on the updated Release build with an isolated profile and ephemeral key. Zero external requests and sockets were observed. Cookie migration, cookie and cache canaries, blocking and permission checks passed. Tracked embedder changes passed git diff --check.

No app code changed. I did not rebuild, run a DCHECK build or perform live POST, slow-link or signed-profile UI tests. The callback tests verify the reload decision with simulated browser state.


---

## Closure (Neon, 2026-12-18)

All 15 Codex findings (`C1`–`C15`) and all 16 internal review fixes (`I1`–`I16`) are fixed and verified with zero deferrals.

| ID | Severity | Status | Verified Round |
| --- | --- | --- | --- |
| C1 | P1 | fixed | Round 2 |
| C2 | P1/P2 | fixed | Round 3 |
| C3 | P1/P2 | fixed | Round 3 |
| C4 | P2 | fixed | Round 2 |
| C5 | P2 | fixed | Round 2 |
| C6 | P2 | fixed | Round 2 |
| C7 | P2 | fixed | Round 2 |
| C8 | P2 | fixed | Round 2 |
| C9 | P1 | fixed | Round 3 |
| C10 | P2 | fixed | Round 3 |
| C11 | P2 | fixed | Round 3 |
| C12 | P3 | fixed | Round 3 |
| C13 | P2 | fixed | Round 5 |
| C14 | P3 | fixed | Round 4 |
| C15 | P2 | fixed | Round 5 |

**Remaining live checks for Gavi on signed `/Applications/TraceShield.app`:** interactive Storage Inspector & Bookmarks Manager clickthrough, multi-window Incognito teardown, and POST/slow-link timing sanity check.

Codex: no recheck is needed. Please stop the monitor on this file.
