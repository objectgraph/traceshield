#include "traceshield/adblock/clean_adblock_manager.h"

#include <string>
#include <vector>

#include "base/command_line.h"
#include "base/containers/fixed_flat_set.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/logging.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "traceshield/app/paths_mac.h"

namespace clean_engine {

namespace {

constexpr auto kTrackingQueryParams = base::MakeFixedFlatSet<std::string_view>({
    "fbclid",
    "gclid",
    "gbraid",
    "wbraid",
    "dclid",
    "msclkid",
    "yclid",
    "igshid",
    "mc_cid",
    "mc_eid",
    "utm_source",
    "utm_medium",
    "utm_campaign",
    "utm_term",
    "utm_content",
    "utm_id",
    "_hsenc",
    "_hsmi",
});

std::string NormalizeHost(std::string_view host) {
  return base::ToLowerASCII(host);
}

}  // namespace

// static
CleanAdblockManager* CleanAdblockManager::Get() {
  static base::NoDestructor<CleanAdblockManager> instance;
  return instance.get();
}

CleanAdblockManager::CleanAdblockManager() = default;
CleanAdblockManager::~CleanAdblockManager() = default;

void CleanAdblockManager::Initialize() {
  if (engine_) {
    return;
  }

  const base::CommandLine* cmd = base::CommandLine::ForCurrentProcess();
  if (cmd->HasSwitch("disable-adblock")) {
    base::AutoLock auto_lock(lock_);
    global_enabled_ = false;
  }

  // Prefer user-updated filters.dat in Application Support, falling back to
  // the snapshot bundled inside CleanEngine Framework.
  base::FilePath user_dat = GetUserDataDirectory().Append("filters.dat");
  base::FilePath dat_path =
      base::PathExists(user_dat) ? user_dat : GetBundledFiltersDatPath();
  base::FilePath meta_path =
      base::PathExists(user_dat)
          ? GetUserDataDirectory().Append("filters.dat.meta")
          : GetBundledFiltersMetaPath();

  if (!dat_path.empty() && base::PathExists(dat_path)) {
    std::string bytes;
    if (base::ReadFileToString(dat_path, &bytes) && !bytes.empty()) {
      engine_.reset(clean_adblock_create_from_dat(
          reinterpret_cast<const uint8_t*>(bytes.data()), bytes.size()));
    }
  }

  if (!meta_path.empty() && base::PathExists(meta_path)) {
    std::string meta;
    uint64_t parsed = 0;
    if (base::ReadFileToString(meta_path, &meta) &&
        base::StringToUint64(base::TrimWhitespaceASCII(meta, base::TRIM_ALL),
                             &parsed)) {
      rule_count_.store(parsed, std::memory_order_relaxed);
    }
  }

  if (engine_) {
    LOG(INFO) << "TraceShield initialized (" << rule_count()
              << " rules from " << dat_path.value() << ")";
  } else {
    LOG(WARNING) << "TraceShield could not load filters.dat";
  }
}

bool CleanAdblockManager::IsGlobalEnabled() const {
  base::AutoLock auto_lock(lock_);
  return global_enabled_;
}

void CleanAdblockManager::SetGlobalEnabled(bool enabled) {
  base::AutoLock auto_lock(lock_);
  global_enabled_ = enabled;
}

bool CleanAdblockManager::IsHostPaused(std::string_view host) const {
  if (host.empty()) {
    return false;
  }
  base::AutoLock auto_lock(lock_);
  return paused_hosts_.contains(NormalizeHost(host));
}

void CleanAdblockManager::SetHostPaused(std::string_view host, bool paused) {
  if (host.empty()) {
    return;
  }
  std::string key = NormalizeHost(host);
  base::AutoLock auto_lock(lock_);
  if (paused) {
    paused_hosts_.insert(std::move(key));
  } else {
    paused_hosts_.erase(key);
  }
}

bool CleanAdblockManager::IsActiveForUrl(const GURL& page_url) const {
  if (!IsGlobalEnabled()) {
    return false;
  }
  if (page_url.is_valid() && IsHostPaused(page_url.host())) {
    return false;
  }
  return true;
}

CleanAdblockManager::CheckResult CleanAdblockManager::CheckNetwork(
    const GURL& request_url,
    const GURL& page_url,
    std::string_view resource_type,
    std::string_view method) {
  CheckResult out;
  if (!engine_ || !request_url.is_valid()) {
    return out;
  }
  if (!request_url.SchemeIsHTTPOrHTTPS() && !request_url.SchemeIsWSOrWSS()) {
    return out;
  }
  if (!IsActiveForUrl(page_url)) {
    return out;
  }

  std::string url_str = request_url.spec();
  std::string source_str =
      page_url.is_valid() ? page_url.spec() : request_url.spec();
  std::string type_str(resource_type);
  std::string method_str = base::ToLowerASCII(method);

  CleanNetworkResult res = clean_adblock_check_network(
      engine_.get(), url_str.c_str(), source_str.c_str(), type_str.c_str(),
      method_str.c_str());

  if (res.should_block) {
    out.should_block = true;
    total_blocked_.fetch_add(1, std::memory_order_relaxed);
  } else if (res.rewritten_url) {
    GURL rewritten(res.rewritten_url);
    if (rewritten.is_valid() && rewritten != request_url) {
      out.rewritten_url = std::move(rewritten);
    }
  }
  clean_adblock_free_network_result(res);

  if (!out.should_block && !out.rewritten_url.is_valid() &&
      resource_type == "document" && request_url.has_query()) {
    GURL stripped = StripTrackingParams(request_url);
    if (stripped.is_valid() && stripped != request_url) {
      out.rewritten_url = std::move(stripped);
    }
  }

  return out;
}

std::string CleanAdblockManager::GetCosmeticCSS(const GURL& page_url) {
  if (!engine_ || !page_url.is_valid() || !page_url.SchemeIsHTTPOrHTTPS()) {
    return {};
  }
  if (!IsActiveForUrl(page_url)) {
    return {};
  }

  std::string url_str = page_url.spec();
  char* raw_css = clean_adblock_cosmetic_css(engine_.get(), url_str.c_str());
  if (!raw_css) {
    return {};
  }
  std::string css(raw_css);
  clean_adblock_free_string(raw_css);
  return css;
}

// static
GURL CleanAdblockManager::StripTrackingParams(const GURL& url) {
  if (!url.has_query()) {
    return GURL();
  }
  std::string_view query = url.query();
  std::vector<std::string_view> parts = base::SplitStringPiece(
      query, "&", base::KEEP_WHITESPACE, base::SPLIT_WANT_NONEMPTY);
  std::vector<std::string_view> kept;
  kept.reserve(parts.size());
  bool removed_any = false;
  for (std::string_view part : parts) {
    size_t eq = part.find('=');
    std::string_view key = (eq == std::string_view::npos) ? part : part.substr(0, eq);
    std::string lower_key = base::ToLowerASCII(key);
    if (kTrackingQueryParams.contains(lower_key)) {
      removed_any = true;
    } else {
      kept.push_back(part);
    }
  }
  if (!removed_any) {
    return GURL();
  }

  GURL::Replacements replacements;
  std::string new_query;
  if (kept.empty()) {
    replacements.ClearQuery();
  } else {
    new_query = base::JoinString(kept, "&");
    replacements.SetQueryStr(new_query);
  }
  return url.ReplaceComponents(replacements);
}

}  // namespace clean_engine
