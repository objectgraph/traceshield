#include "traceshield/browser/clean_site_permissions.h"

#include <optional>
#include <string>
#include <utility>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/values.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "traceshield/app/paths_mac.h"

namespace clean_engine {

namespace {

base::FilePath PermissionsFilePath() {
  return GetUserDataDirectory().Append(FILE_PATH_LITERAL("permissions.json"));
}

const char* DecisionToString(PermissionDecision d) {
  switch (d) {
    case PermissionDecision::kAllow:
      return "allow";
    case PermissionDecision::kDeny:
      return "deny";
    case PermissionDecision::kAsk:
      return "ask";
  }
}

PermissionDecision StringToDecision(const std::string* s) {
  if (!s) {
    return PermissionDecision::kAsk;
  }
  if (*s == "allow") {
    return PermissionDecision::kAllow;
  }
  if (*s == "deny") {
    return PermissionDecision::kDeny;
  }
  return PermissionDecision::kAsk;
}

}  // namespace

// static
CleanSitePermissions* CleanSitePermissions::Get() {
  static base::NoDestructor<CleanSitePermissions> instance;
  return instance.get();
}

CleanSitePermissions::CleanSitePermissions() {
  base::AutoLock auto_lock(lock_);
  LoadLocked();
}

CleanSitePermissions::~CleanSitePermissions() = default;

// static
std::string CleanSitePermissions::OriginKey(const url::Origin& origin) {
  if (origin.opaque()) {
    return {};
  }
  return origin.Serialize();
}

void CleanSitePermissions::LoadLocked() {
  if (loaded_) {
    return;
  }
  loaded_ = true;
  persistent_.clear();

  base::FilePath path = PermissionsFilePath();
  std::string raw;
  if (!base::PathExists(path) || !base::ReadFileToString(path, &raw)) {
    return;
  }
  std::optional<base::Value> parsed =
      base::JSONReader::Read(raw, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
  if (!parsed || !parsed->is_dict()) {
    return;
  }
  const base::DictValue* origins = parsed->GetDict().FindDict("origins");
  if (!origins) {
    return;
  }
  for (const auto [key, val] : *origins) {
    if (!val.is_dict()) {
      continue;
    }
    Entry entry;
    entry.mic = StringToDecision(val.GetDict().FindString("microphone"));
    entry.cam = StringToDecision(val.GetDict().FindString("camera"));
    if (entry.mic != PermissionDecision::kAsk ||
        entry.cam != PermissionDecision::kAsk) {
      persistent_[key] = entry;
    }
  }
}

void CleanSitePermissions::SaveLocked() const {
  base::DictValue origins;
  for (const auto& [key, entry] : persistent_) {
    if (entry.mic == PermissionDecision::kAsk &&
        entry.cam == PermissionDecision::kAsk) {
      continue;
    }
    base::DictValue d;
    if (entry.mic != PermissionDecision::kAsk) {
      d.Set("microphone", DecisionToString(entry.mic));
    }
    if (entry.cam != PermissionDecision::kAsk) {
      d.Set("camera", DecisionToString(entry.cam));
    }
    origins.Set(key, std::move(d));
  }

  base::DictValue root;
  root.Set("version", 1);
  root.Set("origins", std::move(origins));

  std::optional<std::string> json =
      base::WriteJsonWithOptions(root, base::OPTIONS_PRETTY_PRINT);
  if (!json.has_value()) {
    return;
  }
  base::FilePath path = PermissionsFilePath();
  base::CreateDirectory(path.DirName());
  base::WriteFile(path, *json);
}

PermissionDecision CleanSitePermissions::GetDecision(
    const url::Origin& origin,
    MediaPermissionKind kind,
    bool off_the_record) const {
  std::string key = OriginKey(origin);
  if (key.empty()) {
    return PermissionDecision::kDeny;
  }
  base::AutoLock auto_lock(lock_);
  auto get_field = [kind](const Entry& e) {
    return kind == MediaPermissionKind::kMicrophone ? e.mic : e.cam;
  };
  if (off_the_record) {
    auto it = incognito_.find(key);
    return it == incognito_.end() ? PermissionDecision::kAsk
                                  : get_field(it->second);
  }
  auto sit = session_.find(key);
  if (sit != session_.end()) {
    PermissionDecision d = get_field(sit->second);
    if (d != PermissionDecision::kAsk) {
      return d;
    }
  }
  auto pit = persistent_.find(key);
  if (pit != persistent_.end()) {
    return get_field(pit->second);
  }
  return PermissionDecision::kAsk;
}

PermissionDecision CleanSitePermissions::GetDecisionForURL(
    const GURL& url,
    MediaPermissionKind kind,
    bool off_the_record) const {
  if (!url.is_valid()) {
    return PermissionDecision::kDeny;
  }
  return GetDecision(url::Origin::Create(url), kind, off_the_record);
}

void CleanSitePermissions::SetDecision(const url::Origin& origin,
                                       MediaPermissionKind kind,
                                       PermissionDecision decision,
                                       bool off_the_record,
                                       bool persist) {
  std::string key = OriginKey(origin);
  if (key.empty()) {
    return;
  }
  base::AutoLock auto_lock(lock_);
  auto assign = [kind, decision](Entry& e) {
    if (kind == MediaPermissionKind::kMicrophone) {
      e.mic = decision;
    } else {
      e.cam = decision;
    }
  };
  if (off_the_record) {
    assign(incognito_[key]);
    return;
  }
  if (persist) {
    assign(persistent_[key]);
    // Clear any conflicting session override.
    auto sit = session_.find(key);
    if (sit != session_.end()) {
      if (kind == MediaPermissionKind::kMicrophone) {
        sit->second.mic = PermissionDecision::kAsk;
      } else {
        sit->second.cam = PermissionDecision::kAsk;
      }
    }
    SaveLocked();
  } else {
    assign(session_[key]);
  }
}

// static
std::string CleanSitePermissions::SiteKeyForHost(std::string_view raw_host) {
  std::string host(raw_host);
  while (!host.empty() && host.front() == '.') {
    host.erase(host.begin());
  }
  host = base::ToLowerASCII(host);
  if (host.empty()) {
    return {};
  }
  std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
      host, net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
  return domain.empty() ? host : domain;
}

void CleanSitePermissions::ClearForHost(const std::string& host,
                                        bool off_the_record) {
  if (host.empty()) {
    return;
  }
  base::AutoLock auto_lock(lock_);
  auto erase_matching = [&host](std::map<std::string, Entry>& map) {
    for (auto it = map.begin(); it != map.end();) {
      GURL u(it->first);
      if (u.is_valid() && u.host() == host) {
        it = map.erase(it);
      } else {
        ++it;
      }
    }
  };
  if (off_the_record) {
    erase_matching(incognito_);
    return;
  }
  erase_matching(session_);
  erase_matching(persistent_);
  SaveLocked();
}

void CleanSitePermissions::ClearForSite(const std::string& host_or_site,
                                        bool off_the_record) {
  const std::string target = SiteKeyForHost(host_or_site);
  if (target.empty()) {
    return;
  }
  base::AutoLock auto_lock(lock_);
  auto erase_matching = [&target](std::map<std::string, Entry>& map) {
    for (auto it = map.begin(); it != map.end();) {
      GURL u(it->first);
      if (u.is_valid() && SiteKeyForHost(u.host()) == target) {
        it = map.erase(it);
      } else {
        ++it;
      }
    }
  };
  if (off_the_record) {
    erase_matching(incognito_);
    return;
  }
  erase_matching(session_);
  erase_matching(persistent_);
  SaveLocked();
}

void CleanSitePermissions::ClearAll(bool off_the_record) {
  base::AutoLock auto_lock(lock_);
  if (off_the_record) {
    incognito_.clear();
    return;
  }
  session_.clear();
  persistent_.clear();
  SaveLocked();
}

}  // namespace clean_engine
