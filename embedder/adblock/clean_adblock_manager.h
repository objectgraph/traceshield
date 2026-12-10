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
    // data:<mime>;base64,... surrogate response body when a `$redirect=` or
    // `$redirect-rule=` rule matched a blocked request.
    std::string redirect_data_url;
    // Rewritten URL when a `$removeparam=` rule stripped tracking parameters.
    GURL rewritten_url;
  };

  struct CosmeticResources {
    std::string hide_css;
    std::string injected_script;
    std::string procedural_json;
    bool generichide = false;
  };

  static CleanAdblockManager* Get();

  CleanAdblockManager(const CleanAdblockManager&) = delete;
  CleanAdblockManager& operator=(const CleanAdblockManager&) = delete;

  // Loads the local compiled filter snapshot (filters.dat) and scriptlet /
  // surrogate bundle (resources.json) once at startup. Never performs any
  // network request.
  void Initialize();

  // Thread-safe network check against adblock-rust (EasyList + EasyPrivacy +
  // AdGuard + uBlock Origin + Peter Lowe).
  CheckResult CheckNetwork(const GURL& request_url,
                           const GURL& page_url,
                           std::string_view resource_type,
                           std::string_view method);

  // Returns comma-separated CSP directives (`$csp=` rules) to inject on
  // document/sub_frame responses, or empty string.
  std::string GetCspDirectives(const GURL& request_url,
                               const GURL& page_url,
                               std::string_view resource_type,
                               std::string_view method);

  // Returns domain-specific cosmetic CSS + MAIN-world document_start scriptlets
  // for |page_url|.
  CosmeticResources GetCosmeticResources(const GURL& page_url);

  // Legacy helper: returns only domain-specific cosmetic CSS rules.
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
  uint64_t resource_count() const {
    return resource_count_.load(std::memory_order_relaxed);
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
  std::atomic<uint64_t> resource_count_{0};

  mutable base::Lock lock_;
  bool global_enabled_ = true;
  std::set<std::string> paused_hosts_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_ADBLOCK_CLEAN_ADBLOCK_MANAGER_H_
