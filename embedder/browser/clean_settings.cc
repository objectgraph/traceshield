#include "traceshield/browser/clean_settings.h"

#include <algorithm>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/files/file_util.h"
#include "base/files/important_file_writer.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/escape.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/values.h"
#include "net/base/ip_address.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "traceshield/app/paths_mac.h"
#include "traceshield/browser/clean_downloads_ui_mac.h"
#include "traceshield/browser/clean_settings_mac.h"
#include "traceshield/browser/clean_window.h"

namespace clean_engine {

namespace {

constexpr size_t kMaxSettingsFileBytes = 256 * 1024;

base::FilePath SettingsFilePath() {
  return GetUserDataDirectory().Append(FILE_PATH_LITERAL("settings.json"));
}

bool HasWhitespaceOrBackslash(std::string_view input) {
  return input.find_first_of(" \t\r\n\\") != std::string_view::npos;
}

bool IsValidPortString(std::string_view port_part) {
  if (port_part.empty() || port_part.size() > 5 || port_part.front() == '0') {
    return false;
  }
  int port = 0;
  if (!base::StringToInt(port_part, &port)) {
    return false;
  }
  return port >= 1 && port <= 65535;
}

bool IsValidDnsLabelSequence(std::string_view host) {
  if (host.empty() || host.front() == '.' || host.back() == '.') {
    return false;
  }
  bool prev_dot = false;
  for (char c : host) {
    if (c == '.') {
      if (prev_dot) {
        return false;
      }
      prev_dot = true;
      continue;
    }
    prev_dot = false;
    const bool ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-';
    if (!ok) {
      return false;
    }
  }
  return true;
}

bool IsValidCustomSearchTemplate(std::string_view raw) {
  std::string trimmed;
  base::TrimWhitespaceASCII(raw, base::TRIM_ALL, &trimmed);
  if (trimmed.empty() || trimmed.find("%s") == std::string::npos) {
    return false;
  }
  std::string sample = trimmed;
  base::ReplaceSubstringsAfterOffset(&sample, 0, "%s", "test");
  GURL url(sample);
  return url.is_valid() && url.SchemeIsHTTPOrHTTPS();
}

bool IsBlockedInternalScheme(const GURL& url) {
  if (!url.is_valid()) {
    return false;
  }
  if (url.SchemeIs("view-source")) {
    return IsBlockedInternalScheme(GURL(url.GetContent()));
  }
  return url.SchemeIs("devtools") || url.SchemeIs("chrome-devtools") ||
         url.SchemeIs("chrome") || url.SchemeIs("chrome-untrusted") ||
         url.SchemeIs("javascript");
}

// Strict explicit-scheme detection so natural prose queries like
// "http: 502 bad gateway", "data: 2026 report", or "javascript: array map"
// fall through to search instead of being hijacked or executing script.
bool HasExplicitNavigableScheme(std::string_view input) {
  size_t colon = input.find(':');
  if (colon == std::string_view::npos || colon == 0) {
    return false;
  }
  std::string lower = base::ToLowerASCII(input.substr(0, colon));
  std::string_view rest = input.substr(colon + 1);

  if (lower == "http" || lower == "https" || lower == "file" ||
      lower == "ftp" || lower == "chrome" || lower == "devtools" ||
      lower == "chrome-devtools" || lower == "chrome-untrusted") {
    return rest.starts_with("//") &&
           input.find_first_of(" \t\r\n") == std::string_view::npos;
  }
  if (lower == "about" || lower == "view-source" || lower == "mailto") {
    return !rest.empty() &&
           input.find_first_of(" \t\r\n") == std::string_view::npos;
  }
  if (lower == "data") {
    return !rest.empty() && rest.front() != ' ' && rest.front() != '\t' &&
           rest.find(',') != std::string_view::npos;
  }
  return false;
}

// Matches localhost, *.localhost, *.local, dotted-quad IPv4, IPv6 (bracketed
// or bare), and returns the canonicalized http:// GURL if valid.
// Intentionally rejects bare "word:digits" (e.g. "12:30", "node:20", "err:500")
// and userinfo "@" / backslash "\" to avoid false positives & spoofing.
GURL TryBuildLocalOrIPURL(std::string_view input) {
  if (HasWhitespaceOrBackslash(input) ||
      input.find('@') != std::string_view::npos) {
    return GURL();
  }
  size_t end = input.find_first_of("/?#");
  std::string_view authority =
      (end == std::string_view::npos) ? input : input.substr(0, end);
  std::string_view suffix =
      (end == std::string_view::npos) ? std::string_view() : input.substr(end);
  if (authority.empty()) {
    return GURL();
  }

  // Bracketed IPv6 literal like [::1] or [::1]:8080 (no trailing garbage).
  if (authority.front() == '[') {
    size_t close = authority.find(']');
    if (close == std::string_view::npos) {
      return GURL();
    }
    std::string_view ip_str = authority.substr(1, close - 1);
    net::IPAddress ip;
    if (!ip.AssignFromIPLiteral(ip_str) || !ip.IsIPv6()) {
      return GURL();
    }
    std::string_view after = authority.substr(close + 1);
    if (!after.empty()) {
      if (after.front() != ':' || !IsValidPortString(after.substr(1))) {
        return GURL();
      }
    }
    GURL url("http://" + std::string(input));
    return url.is_valid() ? url : GURL();
  }

  // Unbracketed IPv6 literal (e.g. 2001:db8::1) -> wrap in brackets.
  {
    net::IPAddress raw_ip;
    if (raw_ip.AssignFromIPLiteral(authority) && raw_ip.IsIPv6()) {
      GURL url("http://[" + std::string(authority) + "]" + std::string(suffix));
      return url.is_valid() ? url : GURL();
    }
  }

  // Strip optional :port (must be strictly 1..65535).
  std::string_view host = authority;
  size_t colon = authority.rfind(':');
  if (colon != std::string_view::npos) {
    std::string_view port_part = authority.substr(colon + 1);
    if (!IsValidPortString(port_part)) {
      return GURL();
    }
    host = authority.substr(0, colon);
  }
  if (host.empty()) {
    return GURL();
  }

  std::string lower_host = base::ToLowerASCII(host);

  // localhost / *.localhost / *.local (with valid non-empty host label).
  if (lower_host == "localhost") {
    GURL url("http://" + std::string(input));
    return url.is_valid() ? url : GURL();
  }
  if ((base::EndsWith(lower_host, ".localhost") && lower_host.size() > 10) ||
      (base::EndsWith(lower_host, ".local") && lower_host.size() > 6)) {
    if (IsValidDnsLabelSequence(lower_host)) {
      GURL url("http://" + std::string(input));
      return url.is_valid() ? url : GURL();
    }
    return GURL();
  }

  // Strict dotted-quad IPv4 literal (e.g. 127.0.0.1 or 192.168.1.1:8080).
  net::IPAddress ip;
  if (ip.AssignFromIPLiteral(lower_host) && ip.IsIPv4()) {
    GURL url("http://" + std::string(input));
    return url.is_valid() ? url : GURL();
  }

  return GURL();
}

// Matches a scheme-less domain URL with a recognized public suffix (PSL),
// rejecting whitespace, backslashes, userinfo '@', and invalid ports.
GURL TryBuildWebDomainURL(std::string_view input) {
  if (HasWhitespaceOrBackslash(input) ||
      input.find('@') != std::string_view::npos) {
    return GURL();
  }
  size_t end = input.find_first_of("/?#");
  std::string_view authority =
      (end == std::string_view::npos) ? input : input.substr(0, end);
  if (authority.empty()) {
    return GURL();
  }
  if (size_t colon = authority.rfind(':'); colon != std::string_view::npos) {
    if (!IsValidPortString(authority.substr(colon + 1))) {
      return GURL();
    }
    authority = authority.substr(0, colon);
  }
  if (authority.empty() || authority.front() == '.' ||
      authority.back() == '.' ||
      authority.find('.') == std::string_view::npos) {
    return GURL();
  }

  GURL candidate("https://" + std::string(input));
  if (!candidate.is_valid() || candidate.has_username() ||
      candidate.has_password() || candidate.host().empty()) {
    return GURL();
  }
  const std::string_view host = candidate.host();
  if (host.front() == '.' || host.back() == '.') {
    return GURL();
  }

  // Require a recognized public suffix / TLD (via Chromium's PSL), so inputs
  // like "3.14", "v1.2", or "file.cpp" search instead of loading as hosts.
  const std::string reg_domain =
      net::registry_controlled_domains::GetDomainAndRegistry(
          candidate,
          net::registry_controlled_domains::EXCLUDE_PRIVATE_REGISTRIES);
  if (reg_domain.empty()) {
    return GURL();
  }
  return candidate;
}

}  // namespace

// static
CleanSettings* CleanSettings::Get() {
  static base::NoDestructor<CleanSettings> instance;
  return instance.get();
}

// static
const std::vector<SearchEngineInfo>& CleanSettings::BuiltinSearchEngines() {
  static const base::NoDestructor<std::vector<SearchEngineInfo>> engines({
      {"duckduckgo", "DuckDuckGo", "https://duckduckgo.com/?q=%s"},
      {"google", "Google", "https://www.google.com/search?q=%s"},
      {"bing", "Bing", "https://www.bing.com/search?q=%s"},
      {"brave", "Brave Search", "https://search.brave.com/search?q=%s"},
      {"startpage", "Startpage", "https://www.startpage.com/do/search?q=%s"},
      {"kagi", "Kagi", "https://kagi.com/search?q=%s"},
      {"custom", "Custom…", ""},
      {"none", "Off (Direct URL Only)", ""},
  });
  return *engines;
}

// static
const SearchEngineInfo* CleanSettings::FindSearchEngine(std::string_view id) {
  for (const auto& eng : BuiltinSearchEngines()) {
    if (id == eng.id) {
      return &eng;
    }
  }
  return nullptr;
}

CleanSettings::CleanSettings() = default;
CleanSettings::~CleanSettings() = default;

void CleanSettings::EnsureLoaded() {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  if (loaded_) {
    return;
  }
  loaded_ = true;

  std::string raw;
  base::FilePath path = SettingsFilePath();
  if (!base::PathExists(path) ||
      !base::ReadFileToStringWithMaxSize(path, &raw, kMaxSettingsFileBytes)) {
    return;
  }
  std::optional<base::Value> parsed =
      base::JSONReader::Read(raw, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
  if (!parsed || !parsed->is_dict()) {
    return;
  }
  const base::DictValue& dict = parsed->GetDict();

  if (const std::string* eng = dict.FindString("search_engine")) {
    if (FindSearchEngine(*eng)) {
      search_engine_id_ = *eng;
    }
  }
  if (const std::string* custom = dict.FindString("custom_search_url")) {
    if (IsValidCustomSearchTemplate(*custom)) {
      custom_search_url_ = *custom;
    }
  }
  if (const std::string* dl_dir = dict.FindString("download_directory")) {
    base::FilePath candidate(*dl_dir);
    if (!candidate.empty() && candidate.IsAbsolute() &&
        !candidate.ReferencesParent()) {
      download_directory_ = std::move(candidate);
    }
  }
  if (std::optional<bool> ask = dict.FindBool("ask_where_to_save")) {
    ask_where_to_save_ = *ask;
  }
  if (const std::string* home = dict.FindString("homepage_url")) {
    GURL u(*home);
    if (u.is_valid() && u.SchemeIsHTTPOrHTTPS()) {
      homepage_url_ = u.spec();
    }
  }
}

void CleanSettings::Save() {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  base::DictValue root;
  root.Set("version", 1);
  root.Set("search_engine", search_engine_id_);
  if (!custom_search_url_.empty()) {
    root.Set("custom_search_url", custom_search_url_);
  }
  if (!download_directory_.empty()) {
    root.Set("download_directory", download_directory_.value());
  }
  root.Set("ask_where_to_save", ask_where_to_save_);
  if (!homepage_url_.empty()) {
    root.Set("homepage_url", homepage_url_);
  }

  std::optional<std::string> json =
      base::WriteJsonWithOptions(root, base::OPTIONS_PRETTY_PRINT);
  if (!json.has_value()) {
    return;
  }
  base::FilePath path = SettingsFilePath();
  base::CreateDirectory(path.DirName());
  base::ImportantFileWriter::WriteFileAtomically(path, *json);
}

void CleanSettings::NotifyWindows() {
  for (CleanWindow* win : CleanWindow::windows()) {
    if (win) {
      win->OnSettingsChanged();
    }
  }
  NotifyDownloadsChanged(nullptr);
  RefreshSettingsWindow();
}

std::string CleanSettings::GetSearchEngineId() {
  EnsureLoaded();
  return search_engine_id_;
}

std::string CleanSettings::GetSearchEngineDisplayName() {
  EnsureLoaded();
  if (const SearchEngineInfo* info = FindSearchEngine(search_engine_id_)) {
    return info->name;
  }
  return "DuckDuckGo";
}

void CleanSettings::SetSearchEngineId(const std::string& id) {
  EnsureLoaded();
  if (!FindSearchEngine(id) || search_engine_id_ == id) {
    return;
  }
  search_engine_id_ = id;
  Save();
  NotifyWindows();
}

std::string CleanSettings::GetCustomSearchURL() {
  EnsureLoaded();
  return custom_search_url_;
}

bool CleanSettings::SetCustomSearchURL(const std::string& url_template) {
  EnsureLoaded();
  std::string trimmed;
  base::TrimWhitespaceASCII(url_template, base::TRIM_ALL, &trimmed);
  if (trimmed.empty()) {
    custom_search_url_.clear();
    Save();
    NotifyWindows();
    return true;
  }
  if (!IsValidCustomSearchTemplate(trimmed)) {
    return false;
  }
  custom_search_url_ = std::move(trimmed);
  Save();
  NotifyWindows();
  return true;
}

std::string CleanSettings::AddressBarPlaceholder() {
  EnsureLoaded();
  if (search_engine_id_ == "none") {
    return "https://... (direct URL only)";
  }
  if (search_engine_id_ == "custom") {
    if (IsValidCustomSearchTemplate(custom_search_url_)) {
      return "Search or enter URL";
    }
    return "https://... (configure Custom Search in Settings)";
  }
  return "Search with " + GetSearchEngineDisplayName() + " or enter URL";
}

GURL CleanSettings::ResolveAddressBarInput(std::string_view raw_input) {
  EnsureLoaded();
  std::string trimmed;
  base::TrimWhitespaceASCII(raw_input, base::TRIM_ALL, &trimmed);
  if (trimmed.empty()) {
    return GURL();
  }

  // 1. Explicit URL scheme (https://, http://, file://, about:, etc.)
  if (HasExplicitNavigableScheme(trimmed)) {
    GURL url(trimmed);
    if (IsBlockedInternalScheme(url)) {
      return GURL();
    }
    if (url.is_valid()) {
      return url;
    }
  }

  // 2. Localhost, IPv4/IPv6 literals, or *.local -> http://
  if (GURL local_url = TryBuildLocalOrIPURL(trimmed); local_url.is_valid()) {
    return local_url;
  }

  // 3. Domain with a valid public suffix (e.g. nytimes.com, github.com/foo) -> https://
  if (GURL web_url = TryBuildWebDomainURL(trimmed); web_url.is_valid()) {
    return web_url;
  }

  // 4. Bare search query: route to chosen search engine (or fall back to
  //    strict URL mode if Search Engine is set to "none").
  if (search_engine_id_ == "none") {
    if (HasWhitespaceOrBackslash(trimmed)) {
      return GURL();
    }
    GURL url("https://" + trimmed);
    return (url.is_valid() && !IsBlockedInternalScheme(url)) ? url : GURL();
  }

  std::string tmpl;
  if (search_engine_id_ == "custom") {
    tmpl = custom_search_url_;
  } else if (const SearchEngineInfo* info =
                 FindSearchEngine(search_engine_id_)) {
    tmpl = info->url_template;
  }
  if (!IsValidCustomSearchTemplate(tmpl)) {
    if (HasWhitespaceOrBackslash(trimmed)) {
      return GURL();
    }
    GURL url("https://" + trimmed);
    return (url.is_valid() && !IsBlockedInternalScheme(url)) ? url : GURL();
  }

  const std::string encoded =
      base::EscapeQueryParamValue(trimmed, /*use_plus=*/true);
  base::ReplaceSubstringsAfterOffset(&tmpl, 0, "%s", encoded);
  GURL search_url(tmpl);
  return (search_url.is_valid() && search_url.SchemeIsHTTPOrHTTPS())
             ? search_url
             : GURL();
}

base::FilePath CleanSettings::GetDownloadDirectory() {
  EnsureLoaded();
  return download_directory_;
}

void CleanSettings::SetDownloadDirectory(const base::FilePath& dir) {
  EnsureLoaded();
  if (!dir.empty() && (!dir.IsAbsolute() || dir.ReferencesParent())) {
    return;
  }
  if (download_directory_ == dir) {
    return;
  }
  download_directory_ = dir;
  Save();
  NotifyWindows();
}

bool CleanSettings::GetAskWhereToSave() {
  EnsureLoaded();
  return ask_where_to_save_;
}

void CleanSettings::SetAskWhereToSave(bool ask) {
  EnsureLoaded();
  if (ask_where_to_save_ == ask) {
    return;
  }
  ask_where_to_save_ = ask;
  Save();
  NotifyWindows();
}

std::string CleanSettings::GetHomepageURL() {
  EnsureLoaded();
  return homepage_url_;
}

bool CleanSettings::SetHomepageURL(const std::string& raw_url) {
  EnsureLoaded();
  std::string trimmed;
  base::TrimWhitespaceASCII(raw_url, base::TRIM_ALL, &trimmed);
  if (trimmed.empty()) {
    homepage_url_.clear();
    Save();
    NotifyWindows();
    return true;
  }
  if (HasWhitespaceOrBackslash(trimmed)) {
    return false;
  }
  GURL url;
  if (HasExplicitNavigableScheme(trimmed)) {
    url = GURL(trimmed);
  } else if (GURL local = TryBuildLocalOrIPURL(trimmed); local.is_valid()) {
    url = std::move(local);
  } else {
    url = GURL("https://" + trimmed);
  }
  if (!url.is_valid() || !url.SchemeIsHTTPOrHTTPS()) {
    return false;
  }
  homepage_url_ = url.spec();
  Save();
  NotifyWindows();
  return true;
}

}  // namespace clean_engine
