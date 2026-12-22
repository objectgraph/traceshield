#ifndef CLEAN_ENGINE_BROWSER_CLEAN_SETTINGS_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_SETTINGS_H_

#include <string>
#include <string_view>
#include <vector>

#include "base/files/file_path.h"
#include "base/no_destructor.h"
#include "base/sequence_checker.h"
#include "url/gurl.h"

namespace clean_engine {

struct SearchEngineInfo {
  const char* id;
  const char* name;
  // URL template containing "%s" for the escaped query (empty for "none"/"custom").
  const char* url_template;
};

// Local-only user settings persisted atomically to
// ~/Library/Application Support/TraceShield/settings.json.
// UI-thread only. Never sends telemetry or search suggestions while typing.
class CleanSettings {
 public:
  static CleanSettings* Get();

  // Built-in search engine catalog (ordered for UI display).
  static const std::vector<SearchEngineInfo>& BuiltinSearchEngines();
  static const SearchEngineInfo* FindSearchEngine(std::string_view id);

  // Search settings:
  std::string GetSearchEngineId();
  std::string GetSearchEngineDisplayName();
  void SetSearchEngineId(const std::string& id);

  std::string GetCustomSearchURL();
  bool SetCustomSearchURL(const std::string& url_template);

  // Placeholder shown in the address bar (e.g. "Search with Google or enter URL").
  std::string AddressBarPlaceholder();

  // Resolves user input from the address bar into either a direct URL or a
  // search URL using the configured engine. Never contacts the network.
  GURL ResolveAddressBarInput(std::string_view raw_input);

  // Downloads settings:
  base::FilePath GetDownloadDirectory();  // empty => default ~/Downloads
  void SetDownloadDirectory(const base::FilePath& dir);
  bool GetAskWhereToSave();
  void SetAskWhereToSave(bool ask);

  // Startup / New Tab settings:
  std::string GetHomepageURL();
  bool SetHomepageURL(const std::string& url);

 private:
  friend class base::NoDestructor<CleanSettings>;
  CleanSettings();
  ~CleanSettings();

  void EnsureLoaded();
  void Save();
  void NotifyWindows();

  SEQUENCE_CHECKER(sequence_checker_);
  bool loaded_ = false;
  std::string search_engine_id_ = "duckduckgo";
  std::string custom_search_url_;
  base::FilePath download_directory_;
  bool ask_where_to_save_ = false;
  std::string homepage_url_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_SETTINGS_H_
