#include "traceshield/browser/clean_bookmarks.h"

#include <algorithm>
#include <cstdint>
#include <optional>
#include <unordered_set>
#include <utility>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/files/important_file_writer.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/escape.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversion_utils.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "traceshield/app/paths_mac.h"
#include "traceshield/browser/clean_bookmarks_manager_mac.h"
#include "traceshield/browser/clean_settings_mac.h"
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

bool IsImportableURL(const GURL& url) {
  return url.is_valid() && (url.SchemeIs("https") || url.SchemeIs("http"));
}

bool IsReservedFolderName(const std::string& name) {
  const std::string lower = base::ToLowerASCII(name);
  return lower == "bookmarks bar" || lower == "all bookmarks";
}

std::string UnescapeBasicHtmlEntities(std::string_view input) {
  std::string out;
  out.reserve(input.size());
  size_t i = 0;
  while (i < input.size()) {
    if (input[i] == '&') {
      size_t semi = input.find(';', i + 1);
      if (semi != std::string_view::npos && semi - i <= 12) {
        std::string_view ent = input.substr(i + 1, semi - i - 1);
        std::string ent_l = base::ToLowerASCII(ent);
        if (ent_l == "amp") {
          out.push_back('&');
          i = semi + 1;
          continue;
        }
        if (ent_l == "lt") {
          out.push_back('<');
          i = semi + 1;
          continue;
        }
        if (ent_l == "gt") {
          out.push_back('>');
          i = semi + 1;
          continue;
        }
        if (ent_l == "quot") {
          out.push_back('"');
          i = semi + 1;
          continue;
        }
        if (ent_l == "apos") {
          out.push_back('\'');
          i = semi + 1;
          continue;
        }
        if (ent_l == "nbsp") {
          out.push_back(' ');
          i = semi + 1;
          continue;
        }
        if (!ent.empty() && ent[0] == '#') {
          uint32_t cp = 0;
          bool ok = false;
          if (ent.size() > 2 && (ent[1] == 'x' || ent[1] == 'X')) {
            ok = base::HexStringToUInt(ent.substr(2), &cp);
          } else if (ent.size() > 1) {
            ok = base::StringToUint(ent.substr(1), &cp);
          }
          if (ok && cp > 0 && cp <= 0x10FFFF && !(cp >= 0xD800 && cp <= 0xDFFF)) {
            base::WriteUnicodeCharacter(static_cast<base_icu::UChar32>(cp),
                                        &out);
            i = semi + 1;
            continue;
          }
        }
      }
    }
    out.push_back(input[i]);
    ++i;
  }
  return out;
}

std::string TrimFolderName(const std::string& raw) {
  // Round-trip via UTF-16 so invalid byte sequences (e.g. non-UTF-8 HTML
  // exports) are replaced safely rather than crashing base::Value / NSString.
  std::string valid_utf8 = base::UTF16ToUTF8(base::UTF8ToUTF16(raw));
  std::string cleaned;
  cleaned.reserve(valid_utf8.size());
  for (unsigned char c : valid_utf8) {
    if (c < 0x20 || c == 0x7F) {
      cleaned.push_back(' ');
    } else {
      cleaned.push_back(static_cast<char>(c));
    }
  }
  std::string out;
  base::TrimWhitespaceASCII(cleaned, base::TRIM_ALL, &out);
  if (out.size() > 64) {
    std::string truncated;
    base::TruncateUTF8ToByteSize(out, 64, &truncated);
    base::TrimWhitespaceASCII(truncated, base::TRIM_ALL, &out);
  }
  if (!base::IsStringUTF8(out)) {
    return {};
  }
  return out;
}

std::string FindCanonicalFolderMatch(const std::vector<std::string>& folders,
                                     const std::string& name) {
  const std::string target_l = base::ToLowerASCII(name);
  for (const auto& existing : folders) {
    if (base::ToLowerASCII(existing) == target_l) {
      return existing;
    }
  }
  return {};
}

// Quote-aware scan for the closing '>' of an HTML tag starting at |lt|.
size_t FindTagEnd(std::string_view html, size_t lt) {
  char quote = 0;
  for (size_t i = lt + 1; i < html.size(); ++i) {
    char c = html[i];
    if (quote) {
      if (c == quote) {
        quote = 0;
      }
    } else {
      if (c == '"' || c == '\'') {
        quote = c;
      } else if (c == '>') {
        return i;
      }
    }
  }
  return std::string_view::npos;
}

// Extracts an HTML attribute value (e.g. "href") from a tag body [start, end),
// respecting attribute name boundaries, optional whitespace around '=', and
// quoted/unquoted values.
std::optional<std::string> ExtractHtmlAttribute(std::string_view tag_raw,
                                                std::string_view attr_name_l) {
  size_t i = 0;
  // Skip '<' and tag name.
  if (i < tag_raw.size() && tag_raw[i] == '<') {
    ++i;
  }
  while (i < tag_raw.size() &&
         !base::IsAsciiWhitespace(tag_raw[i]) && tag_raw[i] != '>') {
    ++i;
  }
  while (i < tag_raw.size()) {
    while (i < tag_raw.size() &&
           (base::IsAsciiWhitespace(tag_raw[i]) || tag_raw[i] == '/')) {
      ++i;
    }
    if (i >= tag_raw.size() || tag_raw[i] == '>') {
      break;
    }
    size_t name_start = i;
    while (i < tag_raw.size() && !base::IsAsciiWhitespace(tag_raw[i]) &&
           tag_raw[i] != '=' && tag_raw[i] != '>') {
      ++i;
    }
    std::string_view name = tag_raw.substr(name_start, i - name_start);
    while (i < tag_raw.size() && base::IsAsciiWhitespace(tag_raw[i])) {
      ++i;
    }
    std::string_view val;
    if (i < tag_raw.size() && tag_raw[i] == '=') {
      ++i;
      while (i < tag_raw.size() && base::IsAsciiWhitespace(tag_raw[i])) {
        ++i;
      }
      if (i < tag_raw.size() && (tag_raw[i] == '"' || tag_raw[i] == '\'')) {
        char q = tag_raw[i++];
        size_t val_start = i;
        while (i < tag_raw.size() && tag_raw[i] != q) {
          ++i;
        }
        val = tag_raw.substr(val_start, i - val_start);
        if (i < tag_raw.size() && tag_raw[i] == q) {
          ++i;
        }
      } else {
        size_t val_start = i;
        while (i < tag_raw.size() && !base::IsAsciiWhitespace(tag_raw[i]) &&
               tag_raw[i] != '>') {
          ++i;
        }
        val = tag_raw.substr(val_start, i - val_start);
      }
    }
    if (base::EqualsCaseInsensitiveASCII(name, attr_name_l)) {
      return std::string(val);
    }
  }
  return std::nullopt;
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
  if (const base::ListValue* flist = root.FindList("folders")) {
    for (const base::Value& entry : *flist) {
      if (const std::string* name = entry.GetIfString()) {
        std::string clean = TrimFolderName(*name);
        if (!clean.empty() &&
            std::find(folders_.begin(), folders_.end(), clean) ==
                folders_.end()) {
          folders_.push_back(std::move(clean));
        }
      }
    }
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
      std::string folder;
      if (const std::string* folder_str = entry.GetDict().FindString("folder")) {
        folder = TrimFolderName(*folder_str);
        if (!folder.empty() &&
            std::find(folders_.begin(), folders_.end(), folder) ==
                folders_.end()) {
          folders_.push_back(folder);
        }
      }
      items_.push_back(
          BookmarkItem{std::move(title), std::move(url), std::move(folder)});
    }
  }
  if (!bar_visibility_explicit_ && (!items_.empty() || !folders_.empty())) {
    bar_visible_ = true;
  }
}

void CleanBookmarksStore::Save() {
  base::DictValue root;
  root.Set("version", 2);
  root.Set("bar_visible", bar_visible_);

  base::ListValue flist;
  for (const auto& f : folders_) {
    flist.Append(f);
  }
  root.Set("folders", std::move(flist));

  base::ListValue list;
  for (const auto& item : items_) {
    base::DictValue dict;
    dict.Set("title", base::UTF16ToUTF8(item.title));
    dict.Set("url", item.url.spec());
    if (!item.folder.empty()) {
      dict.Set("folder", item.folder);
    }
    list.Append(std::move(dict));
  }
  root.Set("items", std::move(list));

  std::string json;
  if (base::JSONWriter::WriteWithOptions(
          root, base::JSONWriter::OPTIONS_PRETTY_PRINT, &json)) {
    base::FilePath path = BookmarksFilePath();
    base::CreateDirectory(path.DirName());
    base::ImportantFileWriter::WriteFileAtomically(path, json);
  }
}

void CleanBookmarksStore::NotifyWindows() {
  for (CleanWindow* win : CleanWindow::windows()) {
    if (win) {
      win->OnBookmarksChanged();
    }
  }
  RefreshBookmarksManagerWindow();
  RefreshSettingsWindow();
}

const std::vector<BookmarkItem>& CleanBookmarksStore::items() {
  EnsureLoaded();
  return items_;
}

const std::vector<std::string>& CleanBookmarksStore::folders() {
  EnsureLoaded();
  return folders_;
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
                                      const GURL& url,
                                      const std::string& raw_folder) {
  EnsureLoaded();
  if (!IsBookmarkableURL(url)) {
    return;
  }
  std::u16string clean_title =
      title.empty()
          ? base::UTF8ToUTF16(url.GetHost().empty() ? url.spec()
                                                    : url.GetHost())
          : title;
  std::string folder = TrimFolderName(raw_folder);
  if (IsReservedFolderName(folder)) {
    folder.clear();
  }
  if (!folder.empty()) {
    std::string existing = FindCanonicalFolderMatch(folders_, folder);
    if (!existing.empty()) {
      folder = existing;
    } else {
      folders_.push_back(folder);
    }
  }

  for (auto& item : items_) {
    if (item.url == url) {
      item.title = clean_title;
      item.folder = folder;
      Save();
      NotifyWindows();
      return;
    }
  }

  items_.push_back(BookmarkItem{std::move(clean_title), url, std::move(folder)});
  if (!bar_visibility_explicit_) {
    bar_visible_ = true;
  }
  Save();
  NotifyWindows();
}

bool CleanBookmarksStore::UpdateBookmarkAt(size_t index,
                                           const std::u16string& title,
                                           const GURL& url,
                                           const std::string& raw_folder) {
  EnsureLoaded();
  if (index >= items_.size() || !IsBookmarkableURL(url)) {
    return false;
  }
  // Reject duplicate URLs so ToggleBookmark / RemoveBookmarkByURL remain 1:1.
  for (size_t j = 0; j < items_.size(); ++j) {
    if (j != index && items_[j].url == url) {
      return false;
    }
  }
  std::u16string clean_title =
      title.empty()
          ? base::UTF8ToUTF16(url.GetHost().empty() ? url.spec()
                                                    : url.GetHost())
          : title;
  std::string folder = TrimFolderName(raw_folder);
  if (IsReservedFolderName(folder)) {
    folder.clear();
  }
  if (!folder.empty()) {
    std::string existing = FindCanonicalFolderMatch(folders_, folder);
    if (!existing.empty()) {
      folder = existing;
    } else {
      folders_.push_back(folder);
    }
  }
  items_[index].title = std::move(clean_title);
  items_[index].url = url;
  items_[index].folder = std::move(folder);
  Save();
  NotifyWindows();
  return true;
}

bool CleanBookmarksStore::SetBookmarkFolder(size_t index,
                                            const std::string& raw_folder) {
  return SetBookmarksFolder({index}, raw_folder);
}

bool CleanBookmarksStore::SetBookmarksFolder(std::vector<size_t> indices,
                                             const std::string& raw_folder) {
  EnsureLoaded();
  if (indices.empty()) {
    return false;
  }
  std::string folder = TrimFolderName(raw_folder);
  if (IsReservedFolderName(folder)) {
    folder.clear();
  }
  if (!folder.empty()) {
    std::string existing = FindCanonicalFolderMatch(folders_, folder);
    if (!existing.empty()) {
      folder = existing;
    } else {
      folders_.push_back(folder);
    }
  }
  bool changed = false;
  for (size_t idx : indices) {
    if (idx < items_.size() && items_[idx].folder != folder) {
      items_[idx].folder = folder;
      changed = true;
    }
  }
  if (changed) {
    Save();
    NotifyWindows();
  }
  return changed;
}

bool CleanBookmarksStore::CreateFolder(const std::string& raw_name) {
  EnsureLoaded();
  std::string name = TrimFolderName(raw_name);
  if (name.empty() || IsReservedFolderName(name)) {
    return false;
  }
  if (!FindCanonicalFolderMatch(folders_, name).empty()) {
    return false;
  }
  folders_.push_back(std::move(name));
  if (!bar_visibility_explicit_) {
    bar_visible_ = true;
  }
  Save();
  NotifyWindows();
  return true;
}

bool CleanBookmarksStore::RenameFolder(const std::string& old_name_in,
                                       const std::string& raw_new_name) {
  EnsureLoaded();
  const std::string old_name = old_name_in;
  std::string new_name = TrimFolderName(raw_new_name);
  if (old_name.empty() || new_name.empty() || IsReservedFolderName(new_name) ||
      old_name == new_name) {
    return false;
  }
  auto it = std::find(folders_.begin(), folders_.end(), old_name);
  if (it == folders_.end()) {
    return false;
  }
  std::string conflict = FindCanonicalFolderMatch(folders_, new_name);
  if (!conflict.empty() && conflict != old_name) {
    return false;
  }
  *it = new_name;
  for (auto& item : items_) {
    if (item.folder == old_name) {
      item.folder = new_name;
    }
  }
  Save();
  NotifyWindows();
  return true;
}

bool CleanBookmarksStore::DeleteFolder(const std::string& name_in,
                                       bool delete_bookmarks) {
  EnsureLoaded();
  const std::string name = name_in;
  if (name.empty()) {
    return false;
  }
  auto it = std::find(folders_.begin(), folders_.end(), name);
  if (it == folders_.end()) {
    return false;
  }
  folders_.erase(it);
  if (delete_bookmarks) {
    std::erase_if(items_, [&name](const BookmarkItem& item) {
      return item.folder == name;
    });
  } else {
    for (auto& item : items_) {
      if (item.folder == name) {
        item.folder.clear();
      }
    }
  }
  Save();
  NotifyWindows();
  return true;
}

bool CleanBookmarksStore::MoveBookmark(size_t from_index, size_t to_index) {
  EnsureLoaded();
  if (from_index >= items_.size() || to_index >= items_.size() ||
      from_index == to_index) {
    return false;
  }
  BookmarkItem moved = std::move(items_[from_index]);
  items_.erase(items_.begin() + static_cast<ptrdiff_t>(from_index));
  items_.insert(items_.begin() + static_cast<ptrdiff_t>(to_index),
                std::move(moved));
  Save();
  NotifyWindows();
  return true;
}

bool CleanBookmarksStore::MoveBookmarks(std::vector<size_t> from_indices,
                                        size_t insert_slot) {
  EnsureLoaded();
  if (from_indices.empty() || items_.empty()) {
    return false;
  }
  std::sort(from_indices.begin(), from_indices.end());
  from_indices.erase(std::unique(from_indices.begin(), from_indices.end()),
                     from_indices.end());
  std::erase_if(from_indices,
                [this](size_t idx) { return idx >= items_.size(); });
  if (from_indices.empty()) {
    return false;
  }
  insert_slot = std::min(insert_slot, items_.size());

  std::vector<bool> is_moved(items_.size(), false);
  size_t before_count = 0;
  for (size_t idx : from_indices) {
    is_moved[idx] = true;
    if (idx < insert_slot) {
      ++before_count;
    }
  }

  std::vector<BookmarkItem> moved;
  moved.reserve(from_indices.size());
  std::vector<BookmarkItem> remaining;
  remaining.reserve(items_.size());
  for (size_t i = 0; i < items_.size(); ++i) {
    if (is_moved[i]) {
      moved.push_back(items_[i]);
    } else {
      remaining.push_back(items_[i]);
    }
  }

  const size_t dest = insert_slot - before_count;
  remaining.insert(remaining.begin() + static_cast<ptrdiff_t>(dest),
                   std::make_move_iterator(moved.begin()),
                   std::make_move_iterator(moved.end()));

  bool changed = false;
  for (size_t i = 0; i < items_.size(); ++i) {
    if (items_[i].url != remaining[i].url) {
      changed = true;
      break;
    }
  }
  if (!changed) {
    return false;
  }

  items_ = std::move(remaining);
  Save();
  NotifyWindows();
  return true;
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

void CleanBookmarksStore::RemoveBookmarksAt(std::vector<size_t> indices) {
  EnsureLoaded();
  if (indices.empty()) {
    return;
  }
  std::sort(indices.begin(), indices.end());
  indices.erase(std::unique(indices.begin(), indices.end()), indices.end());
  bool changed = false;
  for (auto it = indices.rbegin(); it != indices.rend(); ++it) {
    if (*it < items_.size()) {
      items_.erase(items_.begin() + static_cast<ptrdiff_t>(*it));
      changed = true;
    }
  }
  if (changed) {
    Save();
    NotifyWindows();
  }
}

int CleanBookmarksStore::ImportFromHtmlFile(const base::FilePath& path) {
  EnsureLoaded();
  constexpr size_t kMaxImportBytes = 16u * 1024u * 1024u;
  std::string html;
  if (!base::ReadFileToStringWithMaxSize(path, &html, kMaxImportBytes)) {
    return -1;
  }
  std::unordered_set<std::string> seen_urls;
  seen_urls.reserve(items_.size() + 256);
  for (const auto& item : items_) {
    seen_urls.insert(item.url.spec());
  }

  const std::string_view html_sv(html);
  int imported = 0;
  bool folders_added = false;
  std::vector<std::string> folder_stack;
  std::string pending_folder;

  size_t pos = 0;
  while (pos < html_sv.size()) {
    size_t lt = html_sv.find('<', pos);
    if (lt == std::string_view::npos) {
      break;
    }
    // Skip HTML comments <!-- ... -->
    if (html_sv.substr(lt, 4) == "<!--") {
      size_t end_comment = html_sv.find("-->", lt + 4);
      if (end_comment == std::string_view::npos) {
        break;
      }
      pos = end_comment + 3;
      continue;
    }
    size_t gt = FindTagEnd(html_sv, lt);
    if (gt == std::string_view::npos) {
      break;
    }
    std::string_view tag_raw = html_sv.substr(lt, gt - lt + 1);
    // Extract tag name (letters, digits, leading '/')
    size_t tname_start = 1;
    size_t tname_end = tname_start;
    while (tname_end < tag_raw.size() &&
           !base::IsAsciiWhitespace(tag_raw[tname_end]) &&
           tag_raw[tname_end] != '>' && tag_raw[tname_end] != '/') {
      ++tname_end;
    }
    if (tname_start < tag_raw.size() && tag_raw[tname_start] == '/') {
      tname_end = tname_start + 1;
      while (tname_end < tag_raw.size() &&
             !base::IsAsciiWhitespace(tag_raw[tname_end]) &&
             tag_raw[tname_end] != '>') {
        ++tname_end;
      }
    }
    std::string_view tname = tag_raw.substr(tname_start, tname_end - tname_start);

    if (base::EqualsCaseInsensitiveASCII(tname, "h3")) {
      size_t next_lt = html_sv.find('<', gt + 1);
      size_t text_end = (next_lt == std::string_view::npos) ? html_sv.size()
                                                            : next_lt;
      std::string name = TrimFolderName(
          UnescapeBasicHtmlEntities(html_sv.substr(gt + 1, text_end - gt - 1)));
      std::string name_l = base::ToLowerASCII(name);
      if (name_l == "bookmarks bar" || name_l == "bookmarks toolbar" ||
          name_l == "favorites" || name_l == "bookmarks menu" ||
          name_l == "other bookmarks" || name_l == "mobile bookmarks" ||
          name_l == "all bookmarks" || name_l == "traceshield bookmarks" ||
          IsReservedFolderName(name)) {
        pending_folder.clear();
      } else {
        pending_folder = std::move(name);
      }
      pos = text_end;
      continue;
    }

    if (base::EqualsCaseInsensitiveASCII(tname, "dl")) {
      if (!pending_folder.empty()) {
        std::string canonical =
            FindCanonicalFolderMatch(folders_, pending_folder);
        if (!canonical.empty()) {
          pending_folder = canonical;
        } else {
          folders_.push_back(pending_folder);
          folders_added = true;
        }
      }
      folder_stack.push_back(pending_folder);
      pending_folder.clear();
      pos = gt + 1;
      continue;
    }

    if (base::EqualsCaseInsensitiveASCII(tname, "/dl")) {
      if (!folder_stack.empty()) {
        folder_stack.pop_back();
      }
      pending_folder.clear();
      pos = gt + 1;
      continue;
    }

    if (base::EqualsCaseInsensitiveASCII(tname, "a")) {
      size_t next_lt = html_sv.find('<', gt + 1);
      size_t text_end = (next_lt == std::string_view::npos) ? html_sv.size()
                                                            : next_lt;
      std::optional<std::string> href = ExtractHtmlAttribute(tag_raw, "href");
      if (href.has_value()) {
        GURL url(UnescapeBasicHtmlEntities(*href));
        // Restrict untrusted HTML imports to http/https only (never file://).
        if (IsImportableURL(url) && !seen_urls.contains(url.spec())) {
          seen_urls.insert(url.spec());
          std::string raw_title = UnescapeBasicHtmlEntities(
              html_sv.substr(gt + 1, text_end - gt - 1));
          std::string trimmed_title;
          base::TrimWhitespaceASCII(raw_title, base::TRIM_ALL, &trimmed_title);
          std::u16string title =
              trimmed_title.empty()
                  ? base::UTF8ToUTF16(url.GetHost().empty() ? url.spec()
                                                            : url.GetHost())
                  : base::UTF8ToUTF16(trimmed_title);
          std::string cur_folder;
          for (auto it = folder_stack.rbegin(); it != folder_stack.rend();
               ++it) {
            if (!it->empty()) {
              cur_folder = *it;
              break;
            }
          }
          items_.push_back(BookmarkItem{std::move(title), std::move(url),
                                        std::move(cur_folder)});
          ++imported;
        }
      }
      pos = text_end;
      continue;
    }

    pos = gt + 1;
  }
  if (imported > 0 || folders_added) {
    if (!bar_visibility_explicit_) {
      bar_visible_ = true;
    }
    Save();
    NotifyWindows();
  }
  return imported;
}

bool CleanBookmarksStore::ExportToHtmlFile(const base::FilePath& path) {
  EnsureLoaded();
  std::string out =
      "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n"
      "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n"
      "<TITLE>TraceShield Bookmarks</TITLE>\n"
      "<H1>TraceShield Bookmarks</H1>\n"
      "<DL><p>\n";
  // Export folders first
  for (const auto& folder : folders_) {
    out += "    <DT><H3>";
    out += base::EscapeForHTML(folder);
    out += "</H3>\n    <DL><p>\n";
    for (const auto& item : items_) {
      if (item.folder == folder) {
        out += "        <DT><A HREF=\"";
        out += base::EscapeForHTML(item.url.spec());
        out += "\">";
        out += base::EscapeForHTML(base::UTF16ToUTF8(item.title));
        out += "</A>\n";
      }
    }
    out += "    </DL><p>\n";
  }
  // Then top-level Bookmarks Bar items
  for (const auto& item : items_) {
    if (item.folder.empty()) {
      out += "    <DT><A HREF=\"";
      out += base::EscapeForHTML(item.url.spec());
      out += "\">";
      out += base::EscapeForHTML(base::UTF16ToUTF8(item.title));
      out += "</A>\n";
    }
  }
  out += "</DL><p>\n";
  return base::WriteFile(path, out);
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
