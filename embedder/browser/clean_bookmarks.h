#ifndef CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_H_

#include <cstddef>
#include <string>
#include <vector>

#include "url/gurl.h"

namespace clean_engine {

struct BookmarkItem {
  std::u16string title;
  GURL url;
};

struct BookmarkMatch {
  BookmarkItem item;
  // Optional inline completion string when the query is a strict prefix of the
  // bookmark's host or URL (empty when matched only by title or substring).
  std::string inline_text;
};

// Local-only bookmark store persisted to
// ~/Library/Application Support/TraceShield/bookmarks.json (zero cloud sync).
class CleanBookmarksStore {
 public:
  static CleanBookmarksStore* Get();

  CleanBookmarksStore();
  CleanBookmarksStore(const CleanBookmarksStore&) = delete;
  CleanBookmarksStore& operator=(const CleanBookmarksStore&) = delete;
  ~CleanBookmarksStore();

  const std::vector<BookmarkItem>& items();
  std::vector<BookmarkMatch> Search(const std::string& raw_query,
                                    size_t max_results = 6);
  bool IsBookmarked(const GURL& url);

  // Returns true if the URL is now bookmarked, false if it was removed.
  bool ToggleBookmark(const std::u16string& title, const GURL& url);
  void AddBookmark(const std::u16string& title, const GURL& url);
  void RemoveBookmarkByURL(const GURL& url);
  void RemoveBookmarkAt(size_t index);

  bool IsBarVisible();
  void SetBarVisible(bool visible);
  void ToggleBarVisible();

 private:
  void EnsureLoaded();
  void Save();
  void NotifyWindows();

  bool loaded_ = false;
  bool bar_visible_ = false;
  bool bar_visibility_explicit_ = false;
  std::vector<BookmarkItem> items_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_H_
