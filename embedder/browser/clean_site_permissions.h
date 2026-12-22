#ifndef CLEAN_ENGINE_BROWSER_CLEAN_SITE_PERMISSIONS_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_SITE_PERMISSIONS_H_

#include <map>
#include <string>
#include <string_view>

#include "base/no_destructor.h"
#include "base/synchronization/lock.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace clean_engine {

enum class MediaPermissionKind {
  kMicrophone,
  kCamera,
};

enum class PermissionDecision {
  kAsk,
  kAllow,
  kDeny,
};

// Local-only per-origin permission store for Microphone & Camera.
// Normal profiles persist to ~/Library/Application Support/TraceShield/permissions.json.
// Incognito profiles live strictly in memory and are wiped when Incognito closes.
class CleanSitePermissions {
 public:
  static CleanSitePermissions* Get();

  PermissionDecision GetDecision(const url::Origin& origin,
                                 MediaPermissionKind kind,
                                 bool off_the_record) const;
  PermissionDecision GetDecisionForURL(const GURL& url,
                                       MediaPermissionKind kind,
                                       bool off_the_record) const;

  void SetDecision(const url::Origin& origin,
                   MediaPermissionKind kind,
                   PermissionDecision decision,
                   bool off_the_record,
                   bool persist);

  // Private-registry-aware site key (eTLD+1 with lowercase host fallback),
  // shared across Shield, Storage Inspector, and permission cleanup.
  static std::string SiteKeyForHost(std::string_view raw_host);

  void ClearForHost(const std::string& host, bool off_the_record);
  void ClearForSite(const std::string& host_or_site, bool off_the_record);
  void ClearAll(bool off_the_record);

 private:
  struct Entry {
    PermissionDecision mic = PermissionDecision::kAsk;
    PermissionDecision cam = PermissionDecision::kAsk;
  };

  friend class base::NoDestructor<CleanSitePermissions>;
  CleanSitePermissions();
  ~CleanSitePermissions();

  void LoadLocked();
  void SaveLocked() const;
  static std::string OriginKey(const url::Origin& origin);

  mutable base::Lock lock_;
  bool loaded_ = false;
  // Persistent (on-disk) decisions for normal profile.
  std::map<std::string, Entry> persistent_;
  // Session-only (in-memory) decisions for normal profile (when "Remember" is unchecked).
  std::map<std::string, Entry> session_;
  // In-memory-only decisions for Incognito profile.
  std::map<std::string, Entry> incognito_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_SITE_PERMISSIONS_H_
