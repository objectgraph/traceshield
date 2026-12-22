#ifndef CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_MANAGER_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_MANAGER_MAC_H_

namespace clean_engine {

class CleanWindow;

// Opens (or brings to front) the native macOS Bookmarks Manager window,
// binding opening actions to |source_window| (and its profile).
void ShowBookmarksManagerWindow(CleanWindow* source_window = nullptr);

// Refreshes the Bookmarks Manager window if it is currently open.
void RefreshBookmarksManagerWindow();

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_MANAGER_MAC_H_
