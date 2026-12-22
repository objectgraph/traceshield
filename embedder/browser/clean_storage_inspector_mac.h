#ifndef CLEAN_ENGINE_BROWSER_CLEAN_STORAGE_INSPECTOR_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_STORAGE_INSPECTOR_MAC_H_

#include <string>

namespace content {
class BrowserContext;
}

namespace clean_engine {

// Opens (or brings to front) the native macOS Cookies & Site Storage Inspector
// with an interactive global & per-site Squarified Treemap.
// If |focus_host| is non-empty, switches to the per-site view and selects that
// site's registrable domain once data loads.
void ShowStorageInspectorWindow(content::BrowserContext* browser_context,
                                const std::string& focus_host = {});

// Must be called from CleanBrowserContext::~CleanBrowserContext() before
// ShutdownStoragePartitions() so the inspector drops any raw reference to a
// closing (e.g. Incognito) BrowserContext and aborts any attached sheets.
void NotifyStorageInspectorContextWillBeDestroyed(
    content::BrowserContext* browser_context);

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_STORAGE_INSPECTOR_MAC_H_
