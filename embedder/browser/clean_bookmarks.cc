#include "traceshield/browser/clean_bookmarks.h"

#include <algorithm>
#include <optional>
#include <utility>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "traceshield/app/paths_mac.h"
#include "traceshield/browser/clean_window.h"

namespace clean_engine {

namespace {

base::FilePath BookmarksFilePath() {
  return GetUserDataDirectory().Append("bookmarks.json");
}

bool IsBookmarkableURL(const GURL& url) {
  return url.is_valid() &&
         (url.SchemeIs("https") || url.SchemeIs("http") || url.SchemeIs("file"));
}

}  // namespace

// static
CleanBookmarksStore* CleanBookmarksStore::Get() {
  static base::NoDestructor<CleanBookmarksStore> instance;
  return instance.get();
}

CleanBookmarksStore::CleanBookmarksStore() = default;
CleanBookmarksStore::~CleanBookmarksStore() = default;

void CleanBookmarksStore::EnsureLoaded() {
  if (loaded_) {
    return;
  }
  loaded_ = true;

  std::string raw;
  if (!base::ReadFileToString(BookmarksFilePath(), &raw)) {
    return;
  }
  std::optional<base::Value> parsed =
      base::JSONReader::Read(raw, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
  if (!parsed || !parsed->is_dict()) {
    return;
  }
  const base::DictValue& root = parsed->GetDict();
  if (std::optional<bool> vis = root.FindBool("bar_visible")) {
    bar_visible_ = *vis;
    bar_visibility_explicit_ = true;
  }
  if (const base::ListValue* list = root.FindList("items")) {
    for (const base::Value& entry : *list) {
      if (!entry.is_dict()) {
        continue;
      }
      const std::string* url_str = entry.GetDict().FindString("url");
      if (!url_str) {
        continue;
      }
      GURL url(*url_str);
      if (!IsBookmarkableURL(url)) {
        continue;
      }
      const std::string* title_str = entry.GetDict().FindString("title");
      std::u16string title =
          (title_str && !title_str->empty())
              ? base::UTF8ToUTF16(*title_str)
              : base::UTF8ToUTF16(url.GetHost().empty() ? url.spec()
                                                        : url.GetHost());
      items_.push_back(BookmarkItem{std::move(title), std::move(url)});
    }
  }
  if (!bar_visibility_explicit_ && !items_.empty()) {
    bar_visible_ = true;
  }
}

void CleanBookmarksStore::Save() {
  base::DictValue root;
  root.Set("version", 1);
  root.Set("bar_visible", bar_visible_);

  base::ListValue list;
  for (const auto& item : items_) {
    base::DictValue dict;
    dict.Set("title", base::UTF16ToUTF8(item.title));
    dict.Set("url", item.url.spec());
    list.Append(std::move(dict));
  }
  root.Set("items", std::move(list));

  std::string json;
  if (base::JSONWriter::WriteWithOptions(
          root, base::JSONWriter::OPTIONS_PRETTY_PRINT, &json)) {
    base::FilePath path = BookmarksFilePath();
    base::CreateDirectory(path.DirName());
    base::WriteFile(path, json);
  }
}

void CleanBookmarksStore::NotifyWindows() {
  for (CleanWindow* win : CleanWindow::windows()) {
    if (win) {
      win->OnBookmarksChanged();
    }
  }
}

const std::vector<BookmarkItem>& CleanBookmarksStore::items() {
  EnsureLoaded();
  return items_;
}

std::vector<BookmarkMatch> CleanBookmarksStore::Search(
    const std::string& raw_query,
    size_t max_results) {
  EnsureLoaded();
  std::string trimmed;
  base::TrimWhitespaceASCII(raw_query, base::TRIM_ALL, &trimmed);
  if (trimmed.empty() || max_results == 0) {
    return {};
  }
  const std::string q = base::ToLowerASCII(trimmed);

  struct Scored {
    int rank;
    size_t original_index;
    BookmarkMatch match;
  };
  std::vector<Scored> scored;
  scored.reserve(items_.size());

  for (size_t i = 0; i < items_.size(); ++i) {
    const BookmarkItem& item = items_[i];
    const std::string spec = item.url.spec();
    const std::string spec_lower = base::ToLowerASCII(spec);
    const std::string host = base::ToLowerASCII(item.url.GetHost());
    const std::string title_lower =
        base::ToLowerASCII(base::UTF16ToUTF8(item.title));

    std::string host_no_www = host;
    if (base::StartsWith(host_no_www, "www.")) {
      host_no_www.erase(0, 4);
    }

    // Build clean display string without scheme (and without leading www.)
    std::string display_no_scheme = spec;
    if (size_t pos = display_no_scheme.find("://"); pos != std::string::npos) {
      display_no_scheme.erase(0, pos + 3);
    }
    std::string display_no_www = display_no_scheme;
    if (base::StartsWith(base::ToLowerASCII(display_no_www), "www.")) {
      display_no_www.erase(0, 4);
    }
    // Strip trailing single "/" for clean root-domain completion.
    auto strip_trailing_root_slash = [](std::string s) {
      if (s.size() > 1 && s.back() == '/' &&
          s.find('/') == s.size() - 1) {
        s.pop_back();
      }
      return s;
    };
    const std::string clean_no_www = strip_trailing_root_slash(display_no_www);
    const std::string clean_no_scheme =
        strip_trailing_root_slash(display_no_scheme);

    int rank = -1;
    std::string inline_text;

    if (!host_no_www.empty() &&
        base::StartsWith(base::ToLowerASCII(clean_no_www), q)) {
      rank = 0;
      inline_text = clean_no_www;
    } else if (!host.empty() &&
               base::StartsWith(base::ToLowerASCII(clean_no_scheme), q)) {
      rank = 1;
      inline_text = clean_no_scheme;
    } else if (base::StartsWith(spec_lower, q)) {
      rank = 1;
      inline_text = spec;
    } else if (base::StartsWith(title_lower, q)) {
      rank = 2;
    } else if (host.find(q) != std::string::npos ||
               spec_lower.find(q) != std::string::npos ||
               title_lower.find(q) != std::string::npos) {
      rank = 3;
    }

    if (rank >= 0) {
      scored.push_back(Scored{rank, i, BookmarkMatch{item, inline_text}});
    }
  }

  std::stable_sort(scored.begin(), scored.end(),
                   [](const Scored& a, const Scored& b) {
                     if (a.rank != b.rank) {
                       return a.rank < b.rank;
                     }
                     return a.original_index < b.original_index;
                   });

  std::vector<BookmarkMatch> out;
  const size_t n = std::min(max_results, scored.size());
  out.reserve(n);
  for (size_t i = 0; i < n; ++i) {
    out.push_back(std::move(scored[i].match));
  }
  return out;
}

bool CleanBookmarksStore::IsBookmarked(const GURL& url) {
  EnsureLoaded();
  if (!IsBookmarkableURL(url)) {
    return false;
  }
  for (const auto& item : items_) {
    if (item.url == url) {
      return true;
    }
  }
  return false;
}

bool CleanBookmarksStore::ToggleBookmark(const std::u16string& title,
                                         const GURL& url) {
  EnsureLoaded();
  if (!IsBookmarkableURL(url)) {
    return false;
  }
  if (IsBookmarked(url)) {
    RemoveBookmarkByURL(url);
    return false;
  }
  AddBookmark(title, url);
  return true;
}

void CleanBookmarksStore::AddBookmark(const std::u16string& title,
                                      const GURL& url) {
  EnsureLoaded();
  if (!IsBookmarkableURL(url)) {
    return;
  }
  std::u16string clean_title =
      title.empty()
          ? base::UTF8ToUTF16(url.GetHost().empty() ? url.spec()
                                                    : url.GetHost())
          : title;

  for (auto& item : items_) {
    if (item.url == url) {
      item.title = clean_title;
      Save();
      NotifyWindows();
      return;
    }
  }

  items_.push_back(BookmarkItem{std::move(clean_title), url});
  if (!bar_visibility_explicit_) {
    bar_visible_ = true;
  }
  Save();
  NotifyWindows();
}

void CleanBookmarksStore::RemoveBookmarkByURL(const GURL& url) {
  EnsureLoaded();
  size_t before = items_.size();
  std::erase_if(items_,
                [&url](const BookmarkItem& item) { return item.url == url; });
  if (items_.size() != before) {
    Save();
    NotifyWindows();
  }
}

void CleanBookmarksStore::RemoveBookmarkAt(size_t index) {
  EnsureLoaded();
  if (index >= items_.size()) {
    return;
  }
  items_.erase(items_.begin() + static_cast<ptrdiff_t>(index));
  Save();
  NotifyWindows();
}

bool CleanBookmarksStore::IsBarVisible() {
  EnsureLoaded();
  return bar_visible_;
}

void CleanBookmarksStore::SetBarVisible(bool visible) {
  EnsureLoaded();
  bar_visible_ = visible;
  bar_visibility_explicit_ = true;
  Save();
  NotifyWindows();
}

void CleanBookmarksStore::ToggleBarVisible() {
  SetBarVisible(!IsBarVisible());
}

}  // namespace clean_engine
