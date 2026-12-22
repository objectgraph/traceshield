#ifndef CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_H_

#include <cstddef>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "url/gurl.h"

namespace clean_engine {

struct BookmarkItem {
  std::u16string title;
  GURL url;
  // Empty string means top-level (Bookmarks Bar); non-empty is a folder name.
  std::string folder;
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
  const std::vector<std::string>& folders();
  std::vector<BookmarkMatch> Search(const std::string& raw_query,
                                    size_t max_results = 6);
  bool IsBookmarked(const GURL& url);

  // Returns true if the URL is now bookmarked, false if it was removed.
  bool ToggleBookmark(const std::u16string& title, const GURL& url);
  void AddBookmark(const std::u16string& title,
                   const GURL& url,
                   const std::string& folder = {});
  bool UpdateBookmarkAt(size_t index,
                        const std::u16string& title,
                        const GURL& url,
                        const std::string& folder = {});
  bool SetBookmarkFolder(size_t index, const std::string& folder);
  bool SetBookmarksFolder(std::vector<size_t> indices,
                          const std::string& folder);
  bool MoveBookmark(size_t from_index, size_t to_index);
  bool MoveBookmarks(std::vector<size_t> from_indices, size_t insert_slot);
  void RemoveBookmarkByURL(const GURL& url);
  void RemoveBookmarkAt(size_t index);
  void RemoveBookmarksAt(std::vector<size_t> indices);

  // Folder management (local-only, persisted in bookmarks.json):
  bool CreateFolder(const std::string& raw_name);
  bool RenameFolder(const std::string& old_name, const std::string& raw_new_name);
  bool DeleteFolder(const std::string& name, bool delete_bookmarks);

  // Standard Netscape bookmarks.html import/export (Safari/Chrome/Firefox).
  // Returns number of newly imported bookmarks (or -1 on read error).
  int ImportFromHtmlFile(const base::FilePath& path);
  bool ExportToHtmlFile(const base::FilePath& path);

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
  std::vector<std::string> folders_;
  std::vector<BookmarkItem> items_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_BOOKMARKS_H_
