#ifndef CLEAN_ENGINE_ADBLOCK_CLEAN_ADBLOCK_MANAGER_H_
#define CLEAN_ENGINE_ADBLOCK_CLEAN_ADBLOCK_MANAGER_H_

#include <stdint.h>

#include <atomic>
#include <memory>
#include <set>
#include <string>
#include <string_view>

#include "base/no_destructor.h"
#include "base/synchronization/lock.h"
#include "traceshield/prebuilt/clean_adblock.h"
#include "url/gurl.h"

namespace clean_engine {

class CleanAdblockManager {
 public:
  struct CheckResult {
    bool should_block = false;
    GURL rewritten_url;
  };

  static CleanAdblockManager* Get();

  CleanAdblockManager(const CleanAdblockManager&) = delete;
  CleanAdblockManager& operator=(const CleanAdblockManager&) = delete;

  // Loads the local compiled filter snapshot (filters.dat) once at startup.
  // Never performs any network request.
  void Initialize();

  // Thread-safe network check against adblock-rust (EasyList + EasyPrivacy +
  // AdGuard + Peter Lowe).
  CheckResult CheckNetwork(const GURL& request_url,
                           const GURL& page_url,
                           std::string_view resource_type,
                           std::string_view method);

  // Returns domain-specific cosmetic CSS rules for |page_url|, or empty string.
  std::string GetCosmeticCSS(const GURL& page_url);

  // Global enable / disable.
  bool IsGlobalEnabled() const;
  void SetGlobalEnabled(bool enabled);

  // Per-host pause allowlist.
  bool IsHostPaused(std::string_view host) const;
  void SetHostPaused(std::string_view host, bool paused);

  bool IsActiveForUrl(const GURL& page_url) const;

  uint64_t total_blocked() const {
    return total_blocked_.load(std::memory_order_relaxed);
  }
  uint64_t rule_count() const {
    return rule_count_.load(std::memory_order_relaxed);
  }

 private:
  friend class base::NoDestructor<CleanAdblockManager>;

  struct EngineDeleter {
    void operator()(CleanAdblockEngine* ptr) const {
      clean_adblock_destroy(ptr);
    }
  };

  CleanAdblockManager();
  ~CleanAdblockManager();

  static GURL StripTrackingParams(const GURL& url);

  std::unique_ptr<CleanAdblockEngine, EngineDeleter> engine_;
  std::atomic<uint64_t> total_blocked_{0};
  std::atomic<uint64_t> rule_count_{0};

  mutable base::Lock lock_;
  bool global_enabled_ = true;
  std::set<std::string> paused_hosts_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_ADBLOCK_CLEAN_ADBLOCK_MANAGER_H_
