#include "traceshield/browser/clean_pinned_tabs.h"

#include <optional>
#include <utility>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "traceshield/app/paths_mac.h"

namespace clean_engine {

namespace {

base::FilePath PinnedTabsFilePath() {
  return GetUserDataDirectory().Append("pinned_tabs.json");
}

bool IsPersistableURL(const GURL& url) {
  return url.is_valid() &&
         (url.SchemeIs("https") || url.SchemeIs("http") || url.SchemeIs("file"));
}

}  // namespace

// static
CleanPinnedTabsStore* CleanPinnedTabsStore::Get() {
  static base::NoDestructor<CleanPinnedTabsStore> instance;
  return instance.get();
}

CleanPinnedTabsStore::CleanPinnedTabsStore() = default;
CleanPinnedTabsStore::~CleanPinnedTabsStore() = default;

void CleanPinnedTabsStore::EnsureLoaded() {
  if (loaded_) {
    return;
  }
  loaded_ = true;

  std::string raw;
  if (!base::ReadFileToString(PinnedTabsFilePath(), &raw)) {
    return;
  }
  std::optional<base::Value> parsed =
      base::JSONReader::Read(raw, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
  if (!parsed || !parsed->is_dict()) {
    return;
  }
  const base::ListValue* list = parsed->GetDict().FindList("items");
  if (!list) {
    return;
  }
  for (const base::Value& entry : *list) {
    if (!entry.is_dict()) {
      continue;
    }
    const std::string* url_str = entry.GetDict().FindString("url");
    if (!url_str) {
      continue;
    }
    GURL url(*url_str);
    if (!IsPersistableURL(url)) {
      continue;
    }
    const std::string* title_str = entry.GetDict().FindString("title");
    std::u16string title =
        (title_str && !title_str->empty())
            ? base::UTF8ToUTF16(*title_str)
            : base::UTF8ToUTF16(url.GetHost().empty() ? url.spec()
                                                      : url.GetHost());
    items_.push_back(PinnedTabRecord{std::move(title), std::move(url)});
  }
}

const std::vector<PinnedTabRecord>& CleanPinnedTabsStore::items() {
  EnsureLoaded();
  return items_;
}

void CleanPinnedTabsStore::SaveItems(std::vector<PinnedTabRecord> items) {
  loaded_ = true;
  items_.clear();
  for (auto& item : items) {
    if (IsPersistableURL(item.url)) {
      items_.push_back(std::move(item));
    }
  }

  base::DictValue root;
  root.Set("version", 1);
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
    base::FilePath path = PinnedTabsFilePath();
    base::CreateDirectory(path.DirName());
    base::WriteFile(path, json);
  }
}

}  // namespace clean_engine
