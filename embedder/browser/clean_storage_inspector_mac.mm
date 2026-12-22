#include "traceshield/browser/clean_storage_inspector_mac.h"

#import <Cocoa/Cocoa.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback.h"
#include "base/functional/concurrent_callbacks.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/bind_post_task.h"
#include "base/task/thread_pool.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/browsing_data_filter_builder.h"
#include "content/public/browser/browsing_data_remover.h"
#include "content/public/browser/dom_storage_context.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/storage_usage_info.h"
#include "mojo/public/cpp/bindings/callback_helpers.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/cookies/canonical_cookie.h"
#include "services/network/public/mojom/cookie_manager.mojom.h"
#include "storage/browser/quota/quota_manager_impl.h"
#include "storage/browser/quota/quota_manager_proxy.h"
#include "third_party/blink/public/common/storage_key/storage_key.h"
#include "third_party/blink/public/mojom/quota/quota_types.mojom.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_site_permissions.h"
#include "traceshield/browser/clean_window.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace {

enum class StorageCategory {
  kHttpCache = 0,
  kCacheSw,
  kIndexedDb,
  kFileSystem,
  kLocalStorage,
  kCookies,
  kGpuCache,
  kOther,
};

struct QuotaEntry {
  blink::StorageKey storage_key;
  int64_t total_bytes = 0;
  int64_t indexed_db_bytes = 0;
  int64_t cache_sw_bytes = 0;
  int64_t file_system_bytes = 0;
  int64_t other_quota_bytes = 0;
};

struct SiteStorageRecord {
  std::string site_key;  // registrable domain (eTLD+1) or host/IP
  int64_t cache_sw_bytes = 0;
  int64_t indexed_db_bytes = 0;
  int64_t file_system_bytes = 0;
  int64_t local_storage_bytes = 0;
  int64_t cookie_bytes = 0;
  int64_t other_quota_bytes = 0;
  std::vector<net::CanonicalCookie> cookies;
  std::set<std::string> origins;

  int64_t total_storage_bytes() const {
    return cache_sw_bytes + indexed_db_bytes + file_system_bytes +
           local_storage_bytes + cookie_bytes + other_quota_bytes;
  }

  StorageCategory dominant_category() const {
    int64_t best = cache_sw_bytes;
    StorageCategory cat = StorageCategory::kCacheSw;
    if (indexed_db_bytes > best) {
      best = indexed_db_bytes;
      cat = StorageCategory::kIndexedDb;
    }
    if (file_system_bytes > best) {
      best = file_system_bytes;
      cat = StorageCategory::kFileSystem;
    }
    if (local_storage_bytes > best) {
      best = local_storage_bytes;
      cat = StorageCategory::kLocalStorage;
    }
    if (cookie_bytes > best) {
      best = cookie_bytes;
      cat = StorageCategory::kCookies;
    }
    if (other_quota_bytes > best) {
      best = other_quota_bytes;
      cat = StorageCategory::kOther;
    }
    if (best == 0 && !cookies.empty()) {
      return StorageCategory::kCookies;
    }
    return cat;
  }
};

struct GlobalBucketRecord {
  std::string key;
  std::string label;
  int64_t bytes = 0;
  StorageCategory category = StorageCategory::kOther;
  bool opens_sites_view = false;
};

struct TreemapItem {
  std::string id;
  std::string label;
  std::string subtitle;
  std::string tooltip;
  double value = 0.0;
  StorageCategory category = StorageCategory::kOther;
  bool is_global_bucket = false;
  bool opens_sites_view = false;
  NSRect rect = NSZeroRect;
};

struct StorageSnapshot {
  bool is_incognito = false;
  std::vector<SiteStorageRecord> sites;
  std::vector<GlobalBucketRecord> global_buckets;
  int64_t total_disk_bytes = 0;
  int64_t total_site_bytes = 0;
  int64_t http_cache_bytes = 0;
  size_t total_cookies = 0;
};

struct PendingMutation {
  base::WeakPtr<content::BrowserContext> ctx;
  uint64_t id = 0;
};

bool SameCookieIdentity(const net::CanonicalCookie& a,
                        const net::CanonicalCookie& b) {
  return a.Name() == b.Name() && a.Domain() == b.Domain() &&
         a.Path() == b.Path() && a.PartitionKey() == b.PartitionKey() &&
         a.CreationDate() == b.CreationDate();
}

std::string RegistrableSiteForHost(std::string_view raw_host) {
  std::string site = clean_engine::CleanSitePermissions::SiteKeyForHost(raw_host);
  return site.empty() ? "(local)" : site;
}

NSString* FormatBytes(int64_t bytes) {
  if (bytes < 0) {
    bytes = 0;
  }
  const double b = static_cast<double>(bytes);
  if (bytes < 1024) {
    return [NSString stringWithFormat:@"%lld B", bytes];
  }
  if (bytes < 1024LL * 1024LL) {
    return [NSString stringWithFormat:@"%.1f KB", b / 1024.0];
  }
  if (bytes < 1024LL * 1024LL * 1024LL) {
    return [NSString stringWithFormat:@"%.1f MB", b / (1024.0 * 1024.0)];
  }
  return [NSString stringWithFormat:@"%.2f GB", b / (1024.0 * 1024.0 * 1024.0)];
}

NSColor* ColorForCategory(StorageCategory cat) {
  switch (cat) {
    case StorageCategory::kHttpCache:
      return [NSColor colorWithSRGBRed:0.20 green:0.52 blue:0.86 alpha:1.0];
    case StorageCategory::kCacheSw:
      return [NSColor colorWithSRGBRed:0.13 green:0.65 blue:0.62 alpha:1.0];
    case StorageCategory::kIndexedDb:
      return [NSColor colorWithSRGBRed:0.44 green:0.40 blue:0.86 alpha:1.0];
    case StorageCategory::kFileSystem:
      return [NSColor colorWithSRGBRed:0.85 green:0.56 blue:0.18 alpha:1.0];
    case StorageCategory::kLocalStorage:
      return [NSColor colorWithSRGBRed:0.24 green:0.69 blue:0.42 alpha:1.0];
    case StorageCategory::kCookies:
      return [NSColor colorWithSRGBRed:0.86 green:0.35 blue:0.42 alpha:1.0];
    case StorageCategory::kGpuCache:
      return [NSColor colorWithSRGBRed:0.55 green:0.46 blue:0.64 alpha:1.0];
    case StorageCategory::kOther:
      return [NSColor colorWithSRGBRed:0.46 green:0.50 blue:0.56 alpha:1.0];
  }
}

// Bruls–Huizing–van Wijk Squarified Treemap layout (pure CoreGraphics coords).
double WorstAspectRatio(const std::vector<double>& areas, double side) {
  if (areas.empty() || side <= 0.0) {
    return std::numeric_limits<double>::infinity();
  }
  double sum = 0.0;
  double max_a = 0.0;
  double min_a = std::numeric_limits<double>::infinity();
  for (double a : areas) {
    sum += a;
    if (a > max_a) {
      max_a = a;
    }
    if (a < min_a) {
      min_a = a;
    }
  }
  if (sum <= 0.0 || min_a <= 0.0) {
    return std::numeric_limits<double>::infinity();
  }
  const double s2 = sum * sum;
  const double w2 = side * side;
  return std::max((w2 * max_a) / s2, s2 / (w2 * min_a));
}

void LayoutSquarifiedTreemap(std::vector<TreemapItem>& items, NSRect bounds) {
  for (auto& item : items) {
    item.rect = NSZeroRect;
  }
  if (items.empty() || NSWidth(bounds) <= 2.0 || NSHeight(bounds) <= 2.0) {
    return;
  }

  double total_val = 0.0;
  for (const auto& item : items) {
    if (std::isfinite(item.value) && item.value > 0.0) {
      total_val += item.value;
    }
  }
  if (total_val <= 0.0) {
    return;
  }

  // Sort indices descending by value.
  std::vector<size_t> order;
  order.reserve(items.size());
  for (size_t i = 0; i < items.size(); ++i) {
    if (std::isfinite(items[i].value) && items[i].value > 0.0) {
      order.push_back(i);
    }
  }
  std::sort(order.begin(), order.end(), [&](size_t a, size_t b) {
    return items[a].value > items[b].value;
  });

  const double total_area =
      static_cast<double>(NSWidth(bounds)) * static_cast<double>(NSHeight(bounds));
  std::vector<double> norm_areas(order.size());
  for (size_t i = 0; i < order.size(); ++i) {
    norm_areas[i] = (items[order[i]].value / total_val) * total_area;
  }

  double rx = bounds.origin.x;
  double ry = bounds.origin.y;
  double rw = bounds.size.width;
  double rh = bounds.size.height;

  size_t idx = 0;
  while (idx < order.size() && rw > 0.5 && rh > 0.5) {
    const bool horizontal_strip = (rw >= rh);
    const double short_side = horizontal_strip ? rh : rw;

    std::vector<size_t> row_indices;
    std::vector<double> row_areas;
    row_indices.push_back(order[idx]);
    row_areas.push_back(norm_areas[idx]);
    double current_worst = WorstAspectRatio(row_areas, short_side);
    ++idx;

    while (idx < order.size()) {
      row_areas.push_back(norm_areas[idx]);
      double next_worst = WorstAspectRatio(row_areas, short_side);
      if (next_worst <= current_worst) {
        row_indices.push_back(order[idx]);
        current_worst = next_worst;
        ++idx;
      } else {
        row_areas.pop_back();
        break;
      }
    }

    double row_sum = 0.0;
    for (double a : row_areas) {
      row_sum += a;
    }
    const double strip_thick = (short_side > 0.0) ? (row_sum / short_side) : 0.0;

    if (horizontal_strip) {
      // Lay out a vertical column on the left of width |strip_thick|, filling
      // from top to bottom (AppKit non-flipped y goes up, so place largest at top).
      double cur_top = ry + rh;
      for (size_t k = 0; k < row_indices.size(); ++k) {
        double tile_h = (strip_thick > 0.0) ? (row_areas[k] / strip_thick) : 0.0;
        cur_top -= tile_h;
        items[row_indices[k]].rect = NSMakeRect(rx, cur_top, strip_thick, tile_h);
      }
      rx += strip_thick;
      rw = std::max(0.0, rw - strip_thick);
    } else {
      // Lay out a horizontal row across the top of height |strip_thick|.
      double cur_x = rx;
      double tile_y = ry + rh - strip_thick;
      for (size_t k = 0; k < row_indices.size(); ++k) {
        double tile_w = (strip_thick > 0.0) ? (row_areas[k] / strip_thick) : 0.0;
        items[row_indices[k]].rect = NSMakeRect(cur_x, tile_y, tile_w, strip_thick);
        cur_x += tile_w;
      }
      rh = std::max(0.0, rh - strip_thick);
    }
  }
}

int64_t SafeDirOrFileSize(const base::FilePath& path) {
  if (base::DirectoryExists(path)) {
    return base::ComputeDirectorySize(path);
  }
  std::optional<int64_t> sz = base::GetFileSize(path);
  return sz.value_or(0);
}

std::vector<GlobalBucketRecord> ComputeProfileDiskBucketsOnPool(
    const base::FilePath& profile_dir) {
  std::vector<GlobalBucketRecord> out;
  if (profile_dir.empty() || !base::DirectoryExists(profile_dir)) {
    return out;
  }

  auto add_bucket = [&](const std::string& key, const std::string& label,
                        StorageCategory cat, bool opens_sites,
                        std::initializer_list<const char*> names) {
    int64_t sum = 0;
    for (const char* name : names) {
      sum += SafeDirOrFileSize(profile_dir.Append(name));
    }
    if (sum > 0) {
      out.push_back(GlobalBucketRecord{key, label, sum, cat, opens_sites});
    }
  };

  add_bucket("http_cache", "Encrypted HTTP Cache", StorageCategory::kHttpCache,
             false, {"EncryptedCache"});
  add_bucket("service_worker", "Service Workers & Cache",
             StorageCategory::kCacheSw, true,
             {"Service Worker", "WebStorage", "Shared Dictionary"});
  add_bucket("indexed_db", "IndexedDB", StorageCategory::kIndexedDb, true,
             {"IndexedDB"});
  add_bucket("file_system", "File System", StorageCategory::kFileSystem, true,
             {"File System", "blob_storage"});
  add_bucket("local_storage", "Local & Session Storage",
             StorageCategory::kLocalStorage, true,
             {"Local Storage", "Session Storage"});
  const base::FilePath net_dir = profile_dir.Append("Network");
  int64_t net_cookie_bytes =
      SafeDirOrFileSize(net_dir.Append("Cookies")) +
      SafeDirOrFileSize(net_dir.Append("Cookies-journal")) +
      SafeDirOrFileSize(net_dir.Append("Cookies-wal")) +
      SafeDirOrFileSize(net_dir.Append("Cookies-shm"));
  int64_t root_cookie_bytes =
      SafeDirOrFileSize(profile_dir.Append("Cookies")) +
      SafeDirOrFileSize(profile_dir.Append("Cookies-journal")) +
      SafeDirOrFileSize(profile_dir.Append("Cookies-wal")) +
      SafeDirOrFileSize(profile_dir.Append("Cookies-shm"));
  if (net_cookie_bytes + root_cookie_bytes > 0) {
    out.push_back(GlobalBucketRecord{"cookies", "Encrypted Cookies DB",
                                     net_cookie_bytes + root_cookie_bytes,
                                     StorageCategory::kCookies, true});
  }
  add_bucket("gpu_cache", "GPU & WebGPU Cache", StorageCategory::kGpuCache,
             false, {"DawnWebGPUCache", "GPUCache", "DawnGraphiteCache"});
  int64_t other_bytes =
      SafeDirOrFileSize(profile_dir.Append("DIPS")) +
      SafeDirOrFileSize(profile_dir.Append("DIPS-wal")) +
      SafeDirOrFileSize(profile_dir.Append("shared_proto_db")) +
      SafeDirOrFileSize(profile_dir.Append("Network Persistent State")) +
      SafeDirOrFileSize(profile_dir.Append("TransportSecurity")) +
      std::max<int64_t>(0, SafeDirOrFileSize(net_dir) - net_cookie_bytes);
  if (other_bytes > 0) {
    out.push_back(GlobalBucketRecord{"other", "Other Profile Data", other_bytes,
                                     StorageCategory::kOther, false});
  }
  return out;
}

class SelfDeletingInspectorRemover
    : public content::BrowsingDataRemover::Observer {
 public:
  SelfDeletingInspectorRemover(content::BrowsingDataRemover* remover,
                               base::OnceClosure done)
      : remover_(remover), done_(std::move(done)) {
    remover_->AddObserver(this);
  }
  ~SelfDeletingInspectorRemover() override {
    if (remover_) {
      remover_->RemoveObserver(this);
    }
  }
  void OnBrowsingDataRemoverDone(uint64_t failed_data_types) override {
    base::OnceClosure cb = std::move(done_);
    delete this;
    if (cb) {
      std::move(cb).Run();
    }
  }

 private:
  raw_ptr<content::BrowsingDataRemover> remover_;
  base::OnceClosure done_;
};

// Coordinates the 4 async sources (Cookies, Quota Breakdown, LocalStorage,
// and Profile Disk Sizes) and invokes |on_done| on the UI thread.
class SnapshotCollector : public base::RefCountedThreadSafe<SnapshotCollector> {
 public:
  using DoneCallback = base::OnceCallback<void(StorageSnapshot)>;

  static void Collect(content::BrowserContext* context, DoneCallback on_done) {
    auto collector = base::WrapRefCounted(new SnapshotCollector(
        context ? context->IsOffTheRecord() : false, std::move(on_done)));
    collector->Start(context);
  }

 private:
  friend class base::RefCountedThreadSafe<SnapshotCollector>;

  SnapshotCollector(bool is_incognito, DoneCallback on_done)
      : is_incognito_(is_incognito), on_done_(std::move(on_done)) {}
  ~SnapshotCollector() = default;

  void Start(content::BrowserContext* context) {
    if (!context) {
      FinishIfDone();
      return;
    }
    content::StoragePartition* partition = context->GetDefaultStoragePartition();
    if (!partition) {
      FinishIfDone();
      return;
    }

    pending_tasks_ = 4;

    // 1. Live Cookies
    if (auto* cm = partition->GetCookieManagerForBrowserProcess()) {
      cm->GetAllCookies(mojo::WrapCallbackWithDefaultInvokeIfNotRun(
          base::BindOnce(&SnapshotCollector::OnCookies, this),
          std::vector<net::CanonicalCookie>{}));
    } else {
      OnCookies({});
    }

    // 2. LocalStorage per origin
    if (auto* dom = partition->GetDOMStorageContext()) {
      dom->GetLocalStorageUsage(mojo::WrapCallbackWithDefaultInvokeIfNotRun(
          base::BindOnce(&SnapshotCollector::OnLocalStorage, this),
          std::vector<content::StorageUsageInfo>{}));
    } else {
      OnLocalStorage({});
    }

    // 3. Quota usage breakdown per StorageKey (IndexedDB, CacheStorage, SW, FS)
    if (auto* proxy = partition->GetQuotaManagerProxy()) {
      auto quota_cb = mojo::WrapCallbackWithDefaultInvokeIfNotRun(
          base::BindPostTaskToCurrentDefault(
              base::BindOnce(&SnapshotCollector::OnQuotaEntries, this)),
          std::vector<QuotaEntry>{});
      proxy->PostTaskWithQuotaManager(base::BindOnce(
          [](base::OnceCallback<void(std::vector<QuotaEntry>)> cb,
             base::WeakPtr<storage::QuotaManagerImpl> qm) {
            if (!qm) {
              std::move(cb).Run({});
              return;
            }
            qm->GetAllStorageKeys(base::BindOnce(
                [](base::WeakPtr<storage::QuotaManagerImpl> qm_inner,
                   base::OnceCallback<void(std::vector<QuotaEntry>)> cb_inner,
                   const std::set<blink::StorageKey>& keys) {
                  if (!qm_inner || keys.empty()) {
                    std::move(cb_inner).Run({});
                    return;
                  }
                  base::ConcurrentCallbacks<QuotaEntry> aggregator;
                  for (const blink::StorageKey& key : keys) {
                    const std::string& scheme = key.origin().scheme();
                    if (scheme != "http" && scheme != "https") {
                      continue;
                    }
                    qm_inner->GetStorageKeyUsageWithBreakdown(
                        key,
                        base::BindOnce(
                            [](blink::StorageKey sk, int64_t usage,
                               blink::mojom::UsageBreakdownPtr bd) {
                              QuotaEntry e;
                              e.storage_key = std::move(sk);
                              e.total_bytes = std::max<int64_t>(0, usage);
                              if (bd) {
                                e.indexed_db_bytes =
                                    std::max<int64_t>(0, bd->indexedDatabase);
                                e.cache_sw_bytes =
                                    std::max<int64_t>(0, bd->serviceWorkerCache) +
                                    std::max<int64_t>(0, bd->serviceWorker);
                                e.file_system_bytes =
                                    std::max<int64_t>(0, bd->fileSystem);
                                int64_t accounted = e.indexed_db_bytes +
                                                    e.cache_sw_bytes +
                                                    e.file_system_bytes;
                                e.other_quota_bytes = std::max<int64_t>(
                                    0, e.total_bytes - accounted);
                              } else {
                                e.other_quota_bytes = e.total_bytes;
                              }
                              return e;
                            },
                            key)
                            .Then(aggregator.CreateCallback()));
                  }
                  std::move(aggregator).Done(std::move(cb_inner));
                },
                qm, std::move(cb)));
          },
          std::move(quota_cb)));
    } else {
      OnQuotaEntries({});
    }

    // 4. Global on-disk profile breakdown (off UI thread)
    if (!is_incognito_ && !context->GetPath().empty()) {
      base::ThreadPool::PostTaskAndReplyWithResult(
          FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
          base::BindOnce(&ComputeProfileDiskBucketsOnPool, context->GetPath()),
          base::BindOnce(&SnapshotCollector::OnDiskBuckets, this));
    } else {
      OnDiskBuckets({});
    }
  }

  void OnCookies(const std::vector<net::CanonicalCookie>& cookies) {
    cookies_ = cookies;
    --pending_tasks_;
    FinishIfDone();
  }

  void OnLocalStorage(const std::vector<content::StorageUsageInfo>& infos) {
    local_storage_ = infos;
    --pending_tasks_;
    FinishIfDone();
  }

  void OnQuotaEntries(std::vector<QuotaEntry> entries) {
    quota_entries_ = std::move(entries);
    --pending_tasks_;
    FinishIfDone();
  }

  void OnDiskBuckets(std::vector<GlobalBucketRecord> buckets) {
    disk_buckets_ = std::move(buckets);
    --pending_tasks_;
    FinishIfDone();
  }

  void FinishIfDone() {
    if (pending_tasks_ > 0) {
      return;
    }

    StorageSnapshot snap;
    snap.is_incognito = is_incognito_;
    std::map<std::string, SiteStorageRecord> by_site;

    for (const auto& cookie : cookies_) {
      std::string site = RegistrableSiteForHost(cookie.Domain());
      auto& rec = by_site[site];
      rec.site_key = site;
      rec.cookie_bytes +=
          static_cast<int64_t>(cookie.Name().size() + cookie.Value().size());
      rec.cookies.push_back(cookie);
    }

    for (const auto& ls : local_storage_) {
      std::string host(ls.storage_key.origin().host());
      if (host.empty()) {
        continue;
      }
      std::string site = RegistrableSiteForHost(host);
      auto& rec = by_site[site];
      rec.site_key = site;
      rec.local_storage_bytes += std::max<int64_t>(0, ls.total_size_bytes);
      rec.origins.insert(ls.storage_key.origin().Serialize());
    }

    for (const auto& q : quota_entries_) {
      std::string host(q.storage_key.origin().host());
      if (host.empty()) {
        continue;
      }
      std::string site = RegistrableSiteForHost(host);
      auto& rec = by_site[site];
      rec.site_key = site;
      rec.cache_sw_bytes += q.cache_sw_bytes;
      rec.indexed_db_bytes += q.indexed_db_bytes;
      rec.file_system_bytes += q.file_system_bytes;
      rec.other_quota_bytes += q.other_quota_bytes;
      rec.origins.insert(q.storage_key.origin().Serialize());
    }

    // Calibrate per-site Cache/SW bytes against actual on-disk Service Worker
    // usage when Chromium's Quota API inflates cross-origin opaque responses
    // with anti-XS-Leak padding (which can report 10x actual disk size).
    if (!is_incognito_) {
      int64_t real_sw_disk_bytes = 0;
      for (const auto& b : disk_buckets_) {
        if (b.key == "service_worker") {
          real_sw_disk_bytes = b.bytes;
          break;
        }
      }
      int64_t reported_sw_bytes = 0;
      for (const auto& [_, rec] : by_site) {
        reported_sw_bytes += rec.cache_sw_bytes;
      }
      if (real_sw_disk_bytes > 0 && reported_sw_bytes > real_sw_disk_bytes) {
        const double scale = static_cast<double>(real_sw_disk_bytes) /
                             static_cast<double>(reported_sw_bytes);
        for (auto& [_, rec] : by_site) {
          if (rec.cache_sw_bytes > 0) {
            rec.cache_sw_bytes = std::max<int64_t>(
                1, static_cast<int64_t>(std::llround(
                       static_cast<double>(rec.cache_sw_bytes) * scale)));
          }
        }
      }
    }

    for (auto& [site_key, rec] : by_site) {
      std::sort(rec.cookies.begin(), rec.cookies.end(),
                [](const net::CanonicalCookie& a, const net::CanonicalCookie& b) {
                  if (a.Name() != b.Name()) {
                    return a.Name() < b.Name();
                  }
                  return a.Domain() < b.Domain();
                });
      snap.total_site_bytes += rec.total_storage_bytes();
      snap.total_cookies += rec.cookies.size();
      snap.sites.push_back(std::move(rec));
    }

    snap.global_buckets = std::move(disk_buckets_);
    for (const auto& b : snap.global_buckets) {
      snap.total_disk_bytes += b.bytes;
      if (b.key == "http_cache") {
        snap.http_cache_bytes = b.bytes;
      }
    }

    // In Incognito (no disk buckets), synthesize in-memory global buckets.
    if (snap.is_incognito && snap.global_buckets.empty()) {
      int64_t sw = 0, idb = 0, fs = 0, ls = 0, ck = 0, oth = 0;
      for (const auto& s : snap.sites) {
        sw += s.cache_sw_bytes;
        idb += s.indexed_db_bytes;
        fs += s.file_system_bytes;
        ls += s.local_storage_bytes;
        ck += s.cookie_bytes;
        oth += s.other_quota_bytes;
      }
      auto add_mem = [&](const char* k, const char* lbl, int64_t val,
                         StorageCategory c) {
        if (val > 0) {
          snap.global_buckets.push_back({k, lbl, val, c, true});
          snap.total_disk_bytes += val;
        }
      };
      add_mem("sw", "In-Memory Cache & SW", sw, StorageCategory::kCacheSw);
      add_mem("idb", "In-Memory IndexedDB", idb, StorageCategory::kIndexedDb);
      add_mem("fs", "In-Memory File System", fs, StorageCategory::kFileSystem);
      add_mem("ls", "In-Memory Local Storage", ls,
              StorageCategory::kLocalStorage);
      add_mem("cookies", "In-Memory Cookies", ck, StorageCategory::kCookies);
      add_mem("oth", "Other In-Memory Data", oth, StorageCategory::kOther);
    }

    if (on_done_) {
      std::move(on_done_).Run(std::move(snap));
    }
  }

  bool is_incognito_ = false;
  DoneCallback on_done_;
  int pending_tasks_ = 0;
  std::vector<net::CanonicalCookie> cookies_;
  std::vector<content::StorageUsageInfo> local_storage_;
  std::vector<QuotaEntry> quota_entries_;
  std::vector<GlobalBucketRecord> disk_buckets_;
};

}  // namespace

@protocol CleanTreemapViewDelegate <NSObject>
- (void)treemapDidSelectItemWithId:(NSString*)itemId
                    isGlobalBucket:(BOOL)isGlobal
                    opensSitesView:(BOOL)opensSitesView;
@end

@interface CleanTreemapView : NSView
- (void)setDelegate:(id<CleanTreemapViewDelegate>)delegate;
- (void)setItems:(std::vector<TreemapItem>)items
      selectedId:(const std::string&)selectedId
       emptyText:(NSString*)emptyText;
- (void)setSelectedId:(const std::string&)selectedId;
@end

@implementation CleanTreemapView {
  __weak id<CleanTreemapViewDelegate> _delegate;
  std::vector<TreemapItem> _items;
  std::string _selectedId;
  NSString* __strong _emptyText;
  NSInteger _hoveredIndex;
  NSTrackingArea* __strong _trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    _hoveredIndex = -1;
    _emptyText = @"Loading storage data…";
    self.wantsLayer = YES;
    self.layer.cornerRadius = 8.0;
    self.layer.masksToBounds = YES;
  }
  return self;
}

- (void)setDelegate:(id<CleanTreemapViewDelegate>)delegate {
  _delegate = delegate;
}

- (void)setItems:(std::vector<TreemapItem>)items
      selectedId:(const std::string&)selectedId
       emptyText:(NSString*)emptyText {
  _items = std::move(items);
  _selectedId = selectedId;
  _emptyText = emptyText ?: @"No storage data recorded yet.";
  _hoveredIndex = -1;
  self.toolTip = nil;
  [self relayout];
  [self setNeedsDisplay:YES];
}

- (void)setSelectedId:(const std::string&)selectedId {
  _selectedId = selectedId;
  [self setNeedsDisplay:YES];
}

- (void)relayout {
  NSRect inner = NSInsetRect(self.bounds, 4.0, 4.0);
  LayoutSquarifiedTreemap(_items, inner);
}

- (void)setFrameSize:(NSSize)newSize {
  [super setFrameSize:newSize];
  [self relayout];
  [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  if (_trackingArea) {
    [self removeTrackingArea:_trackingArea];
  }
  _trackingArea = [[NSTrackingArea alloc]
      initWithRect:self.bounds
           options:(NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                    NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect)
             owner:self
          userInfo:nil];
  [self addTrackingArea:_trackingArea];
}

- (NSInteger)hitTestIndexAtPoint:(NSPoint)pt {
  for (size_t i = 0; i < _items.size(); ++i) {
    if (NSWidth(_items[i].rect) >= 2.0 && NSHeight(_items[i].rect) >= 2.0 &&
        NSPointInRect(pt, _items[i].rect)) {
      return static_cast<NSInteger>(i);
    }
  }
  return -1;
}

- (void)mouseMoved:(NSEvent*)event {
  NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
  NSInteger idx = [self hitTestIndexAtPoint:pt];
  if (idx != _hoveredIndex) {
    _hoveredIndex = idx;
    if (idx >= 0 && static_cast<size_t>(idx) < _items.size()) {
      self.toolTip =
          base::SysUTF8ToNSString(_items[static_cast<size_t>(idx)].tooltip);
    } else {
      self.toolTip = nil;
    }
    [self setNeedsDisplay:YES];
  }
}

- (void)mouseExited:(NSEvent*)event {
  if (_hoveredIndex != -1) {
    _hoveredIndex = -1;
    self.toolTip = nil;
    [self setNeedsDisplay:YES];
  }
}

- (void)mouseDown:(NSEvent*)event {
  NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
  NSInteger idx = [self hitTestIndexAtPoint:pt];
  if (idx >= 0 && static_cast<size_t>(idx) < _items.size()) {
    const auto& item = _items[static_cast<size_t>(idx)];
    if (!item.id.empty()) {
      _selectedId = item.id;
      [self setNeedsDisplay:YES];
      [_delegate treemapDidSelectItemWithId:base::SysUTF8ToNSString(item.id)
                             isGlobalBucket:item.is_global_bucket ? YES : NO
                             opensSitesView:item.opens_sites_view ? YES : NO];
    }
  }
}

- (void)drawRect:(NSRect)dirtyRect {
  [super drawRect:dirtyRect];

  [[NSColor controlBackgroundColor] setFill];
  NSRectFill(self.bounds);

  [[[NSColor separatorColor] colorWithAlphaComponent:0.6] setStroke];
  NSBezierPath* outer =
      [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5)
                                      xRadius:8.0
                                      yRadius:8.0];
  outer.lineWidth = 1.0;
  [outer stroke];

  if (_items.empty()) {
    NSDictionary* attrs = @{
      NSFontAttributeName : [NSFont systemFontOfSize:13],
      NSForegroundColorAttributeName : [NSColor secondaryLabelColor],
    };
    NSSize sz = [_emptyText sizeWithAttributes:attrs];
    NSPoint p = NSMakePoint((NSWidth(self.bounds) - sz.width) / 2.0,
                            (NSHeight(self.bounds) - sz.height) / 2.0);
    [_emptyText drawAtPoint:p withAttributes:attrs];
    return;
  }

  NSMutableParagraphStyle* trunc = [[NSMutableParagraphStyle alloc] init];
  trunc.lineBreakMode = NSLineBreakByTruncatingTail;

  for (size_t i = 0; i < _items.size(); ++i) {
    const auto& item = _items[i];
    if (NSWidth(item.rect) < 2.0 || NSHeight(item.rect) < 2.0) {
      continue;
    }
    NSRect tile = NSInsetRect(item.rect, 1.5, 1.5);
    if (NSWidth(tile) < 1.5 || NSHeight(tile) < 1.5) {
      tile = item.rect;
    }

    const BOOL isHovered = (static_cast<NSInteger>(i) == _hoveredIndex);
    const BOOL isSelected = (!item.id.empty() && item.id == _selectedId);

    NSColor* baseColor = ColorForCategory(item.category);
    CGFloat alpha = isSelected ? 0.96 : (isHovered ? 0.92 : 0.78);
    NSColor* fillColor = [baseColor colorWithAlphaComponent:alpha];

    CGFloat radius = std::min<CGFloat>(6.0, std::min(NSWidth(tile), NSHeight(tile)) * 0.25);
    NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:tile
                                                         xRadius:radius
                                                         yRadius:radius];
    [fillColor setFill];
    [path fill];

    if (isSelected) {
      [[NSColor labelColor] setStroke];
      path.lineWidth = 2.0;
      [path stroke];
    } else if (isHovered) {
      [[[NSColor whiteColor] colorWithAlphaComponent:0.75] setStroke];
      path.lineWidth = 1.25;
      [path stroke];
    }

    // Draw crisp label + subtitle inside tiles that have room.
    const CGFloat tw = NSWidth(tile);
    const CGFloat th = NSHeight(tile);
    if (tw >= 48.0 && th >= 22.0) {
      NSString* titleStr = base::SysUTF8ToNSString(item.label);
      NSDictionary* titleAttrs = @{
        NSFontAttributeName :
            [NSFont systemFontOfSize:(tw > 120.0 && th > 48.0 ? 12.0 : 10.5)
                              weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName : [NSColor whiteColor],
        NSParagraphStyleAttributeName : trunc,
      };
      CGFloat textPadX = 6.0;
      CGFloat titleH = (tw > 120.0 && th > 48.0) ? 16.0 : 14.0;
      NSRect titleRect = NSMakeRect(tile.origin.x + textPadX,
                                    NSMaxY(tile) - titleH - 5.0,
                                    tw - textPadX * 2.0, titleH);
      [titleStr drawInRect:titleRect withAttributes:titleAttrs];

      if (th >= 38.0 && !item.subtitle.empty()) {
        NSString* subStr = base::SysUTF8ToNSString(item.subtitle);
        NSDictionary* subAttrs = @{
          NSFontAttributeName :
              [NSFont monospacedDigitSystemFontOfSize:10.0
                                               weight:NSFontWeightMedium],
          NSForegroundColorAttributeName :
              [[NSColor whiteColor] colorWithAlphaComponent:0.86],
          NSParagraphStyleAttributeName : trunc,
        };
        NSRect subRect = NSMakeRect(tile.origin.x + textPadX,
                                    titleRect.origin.y - 14.0,
                                    tw - textPadX * 2.0, 14.0);
        [subStr drawInRect:subRect withAttributes:subAttrs];
      }
    }
  }
}

@end

@interface CleanBreakdownBarView : NSView
- (void)setCacheSw:(int64_t)sw
         indexedDb:(int64_t)idb
        fileSystem:(int64_t)fs
      localStorage:(int64_t)ls
           cookies:(int64_t)ck
             other:(int64_t)other;
@end

@implementation CleanBreakdownBarView {
  int64_t _sw;
  int64_t _idb;
  int64_t _fs;
  int64_t _ls;
  int64_t _ck;
  int64_t _other;
}

- (void)setCacheSw:(int64_t)sw
         indexedDb:(int64_t)idb
        fileSystem:(int64_t)fs
      localStorage:(int64_t)ls
           cookies:(int64_t)ck
             other:(int64_t)other {
  _sw = sw;
  _idb = idb;
  _fs = fs;
  _ls = ls;
  _ck = ck;
  _other = other;
  [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
  [super drawRect:dirtyRect];
  NSBezierPath* bg =
      [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:4.0 yRadius:4.0];
  [[[NSColor separatorColor] colorWithAlphaComponent:0.35] setFill];
  [bg fill];

  const int64_t total = _sw + _idb + _fs + _ls + _ck + _other;
  if (total <= 0) {
    return;
  }

  [NSGraphicsContext saveGraphicsState];
  [bg addClip];

  struct Seg {
    int64_t bytes;
    StorageCategory cat;
  };
  const Seg segs[] = {
      {_sw, StorageCategory::kCacheSw},
      {_idb, StorageCategory::kIndexedDb},
      {_fs, StorageCategory::kFileSystem},
      {_ls, StorageCategory::kLocalStorage},
      {_ck, StorageCategory::kCookies},
      {_other, StorageCategory::kOther},
  };
  CGFloat x = 0.0;
  const CGFloat w = NSWidth(self.bounds);
  const CGFloat h = NSHeight(self.bounds);
  int non_zero = 0;
  for (const auto& s : segs) {
    if (s.bytes > 0) {
      ++non_zero;
    }
  }
  const CGFloat min_px = 2.0;
  const CGFloat reserved = min_px * static_cast<CGFloat>(non_zero);
  const CGFloat distributable = std::max<CGFloat>(0.0, w - reserved);
  for (const auto& s : segs) {
    if (s.bytes <= 0) {
      continue;
    }
    CGFloat segW =
        min_px + (static_cast<double>(s.bytes) / static_cast<double>(total)) *
                     distributable;
    [ColorForCategory(s.cat) setFill];
    NSRectFill(NSMakeRect(x, 0, segW, h));
    x += segW;
  }

  [NSGraphicsContext restoreGraphicsState];
}

@end

@interface CleanStorageInspectorController
    : NSObject <NSWindowDelegate,
                NSTableViewDataSource,
                NSTableViewDelegate,
                NSSearchFieldDelegate,
                CleanTreemapViewDelegate>
- (void)showForContext:(content::BrowserContext*)context
             focusHost:(const std::string&)focusHost;
- (void)contextWillBeDestroyed:(content::BrowserContext*)context;
@end

@implementation CleanStorageInspectorController {
  NSWindow* __strong _window;
  base::WeakPtr<content::BrowserContext> _context;
  std::string _focusedSiteRequest;

  NSTextField* __strong _summaryLabel;
  NSTextField* __strong _encryptionBadge;
  NSSegmentedControl* __strong _modeControl;
  NSButton* __strong _refreshBtn;
  NSButton* __strong _clearCacheBtn;
  NSButton* __strong _clearAllBtn;

  CleanTreemapView* __strong _treemapView;
  NSTextField* __strong _legendLabel;

  NSBox* __strong _midSep;

  NSSearchField* __strong _siteSearchField;
  NSScrollView* __strong _sitesScroll;
  NSTableView* __strong _sitesTable;

  NSTextField* __strong _detailTitleLabel;
  NSTextField* __strong _detailMetaLabel;
  CleanBreakdownBarView* __strong _breakdownBar;
  NSTextField* __strong _breakdownLabel;
  NSButton* __strong _clearSiteCookiesBtn;
  NSButton* __strong _clearSiteAllBtn;

  NSScrollView* __strong _cookiesScroll;
  NSTableView* __strong _cookiesTable;
  NSButton* __strong _deleteCookieBtn;
  NSTextField* __strong _cookieHintLabel;

  StorageSnapshot _snapshot;
  std::vector<size_t> _sortedSiteIndices;
  std::string _selectedSiteKey;
  std::optional<net::CanonicalCookie> _selectedCookie;
  NSInteger _mode;  // 0 = Global Storage, 1 = Sites by Storage, 2 = Sites by Cookies
  uint64_t _loadGeneration;
  uint64_t _nextMutationId;
  std::vector<PendingMutation> _pendingMutations;
  BOOL _scanInFlight;
  BOOL _suppressSelectionEvents;
}

- (void)ensureWindow {
  if (_window) {
    return;
  }
  constexpr CGFloat kWidth = 1040.0;
  constexpr CGFloat kHeight = 700.0;
  _window = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, kWidth, kHeight)
                styleMask:(NSWindowStyleMaskTitled |
                           NSWindowStyleMaskClosable |
                           NSWindowStyleMaskMiniaturizable |
                           NSWindowStyleMaskResizable)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  _window.title = @"Cookies & Site Storage";
  _window.minSize = NSMakeSize(820, 560);
  _window.releasedWhenClosed = NO;
  _window.delegate = self;

  NSView* root = _window.contentView;

  _summaryLabel = [NSTextField labelWithString:@"Scanning cookies & storage…"];
  _summaryLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  [root addSubview:_summaryLabel];

  _encryptionBadge = [NSTextField labelWithString:@""];
  _encryptionBadge.font = [NSFont systemFontOfSize:11];
  _encryptionBadge.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_encryptionBadge];

  _modeControl = [NSSegmentedControl
      segmentedControlWithLabels:@[
        @"Global Storage", @"Sites by Storage", @"Sites by Cookies"
      ]
                    trackingMode:NSSegmentSwitchTrackingSelectOne
                          target:self
                          action:@selector(modeChanged:)];
  _modeControl.selectedSegment = 1;
  _mode = 1;
  [root addSubview:_modeControl];

  _refreshBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _refreshBtn.bezelStyle = NSBezelStyleRounded;
  _refreshBtn.title = @"Refresh";
  _refreshBtn.target = self;
  _refreshBtn.action = @selector(refreshClicked:);
  [root addSubview:_refreshBtn];

  _clearCacheBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _clearCacheBtn.bezelStyle = NSBezelStyleRounded;
  _clearCacheBtn.title = @"Clear HTTP Cache";
  _clearCacheBtn.toolTip =
      @"Clear encrypted HTTP disk cache without signing out of websites";
  _clearCacheBtn.target = self;
  _clearCacheBtn.action = @selector(clearHttpCacheClicked:);
  [root addSubview:_clearCacheBtn];

  _clearAllBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _clearAllBtn.bezelStyle = NSBezelStyleRounded;
  _clearAllBtn.title = @"Clear All…";
  _clearAllBtn.target = self;
  _clearAllBtn.action = @selector(clearAllClicked:);
  [root addSubview:_clearAllBtn];

  _treemapView = [[CleanTreemapView alloc] initWithFrame:NSZeroRect];
  [_treemapView setDelegate:self];
  [root addSubview:_treemapView];

  _legendLabel = [NSTextField labelWithString:@""];
  _legendLabel.font = [NSFont systemFontOfSize:10.5];
  _legendLabel.textColor = [NSColor secondaryLabelColor];
  [self updateLegendAttributedString];
  [root addSubview:_legendLabel];

  _midSep = [[NSBox alloc] initWithFrame:NSZeroRect];
  _midSep.boxType = NSBoxSeparator;
  [root addSubview:_midSep];

  // Left: Sites search + table
  _siteSearchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
  _siteSearchField.placeholderString = @"Filter sites…";
  _siteSearchField.delegate = self;
  _siteSearchField.target = self;
  _siteSearchField.action = @selector(siteSearchChanged:);
  [root addSubview:_siteSearchField];

  _sitesScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _sitesScroll.hasVerticalScroller = YES;
  _sitesScroll.borderType = NSBezelBorder;

  _sitesTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
  _sitesTable.dataSource = self;
  _sitesTable.delegate = self;
  _sitesTable.allowsEmptySelection = YES;
  _sitesTable.usesAlternatingRowBackgroundColors = YES;
  _sitesTable.rowHeight = 24.0;
  _sitesTable.columnAutoresizingStyle =
      NSTableViewFirstColumnOnlyAutoresizingStyle;

  NSTableColumn* siteCol = [[NSTableColumn alloc] initWithIdentifier:@"site"];
  siteCol.title = @"Site";
  siteCol.width = 185;
  siteCol.minWidth = 110;
  [_sitesTable addTableColumn:siteCol];

  NSTableColumn* sizeCol = [[NSTableColumn alloc] initWithIdentifier:@"size"];
  sizeCol.title = @"Storage";
  sizeCol.width = 82;
  sizeCol.minWidth = 66;
  [_sitesTable addTableColumn:sizeCol];

  NSTableColumn* ckCol = [[NSTableColumn alloc] initWithIdentifier:@"cookies"];
  ckCol.title = @"Cookies";
  ckCol.width = 62;
  ckCol.minWidth = 54;
  [_sitesTable addTableColumn:ckCol];

  _sitesScroll.documentView = _sitesTable;
  [root addSubview:_sitesScroll];

  // Right: Selected site detail + breakdown bar + cookies table
  _detailTitleLabel = [NSTextField labelWithString:@"Select a site"];
  _detailTitleLabel.font =
      [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
  [root addSubview:_detailTitleLabel];

  _detailMetaLabel = [NSTextField labelWithString:@""];
  _detailMetaLabel.font = [NSFont systemFontOfSize:11];
  _detailMetaLabel.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_detailMetaLabel];

  _clearSiteCookiesBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _clearSiteCookiesBtn.bezelStyle = NSBezelStyleRounded;
  _clearSiteCookiesBtn.title = @"Clear Cookies";
  _clearSiteCookiesBtn.font = [NSFont systemFontOfSize:11];
  _clearSiteCookiesBtn.target = self;
  _clearSiteCookiesBtn.action = @selector(clearSiteCookiesClicked:);
  [root addSubview:_clearSiteCookiesBtn];

  _clearSiteAllBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _clearSiteAllBtn.bezelStyle = NSBezelStyleRounded;
  _clearSiteAllBtn.title = @"Clear Site Data";
  _clearSiteAllBtn.font = [NSFont systemFontOfSize:11];
  _clearSiteAllBtn.target = self;
  _clearSiteAllBtn.action = @selector(clearSiteAllClicked:);
  [root addSubview:_clearSiteAllBtn];

  _breakdownBar = [[CleanBreakdownBarView alloc] initWithFrame:NSZeroRect];
  [root addSubview:_breakdownBar];

  _breakdownLabel = [NSTextField labelWithString:@""];
  _breakdownLabel.font = [NSFont systemFontOfSize:10.5];
  _breakdownLabel.textColor = [NSColor secondaryLabelColor];
  _breakdownLabel.lineBreakMode = NSLineBreakByTruncatingTail;
  [root addSubview:_breakdownLabel];

  _cookiesScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _cookiesScroll.hasVerticalScroller = YES;
  _cookiesScroll.borderType = NSBezelBorder;

  _cookiesTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
  _cookiesTable.dataSource = self;
  _cookiesTable.delegate = self;
  _cookiesTable.usesAlternatingRowBackgroundColors = YES;
  _cookiesTable.rowHeight = 22.0;
  _cookiesTable.columnAutoresizingStyle =
      NSTableViewFirstColumnOnlyAutoresizingStyle;

  auto add_cookie_col = [&](NSString* ident, NSString* title, CGFloat w) {
    NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:ident];
    col.title = title;
    col.width = w;
    col.minWidth = 48;
    [_cookiesTable addTableColumn:col];
  };
  add_cookie_col(@"cname", @"Cookie Name", 170);
  add_cookie_col(@"chost", @"Domain", 145);
  add_cookie_col(@"cflags", @"Flags", 110);
  add_cookie_col(@"cexp", @"Expires", 105);
  add_cookie_col(@"csize", @"Size", 58);

  _cookiesScroll.documentView = _cookiesTable;
  [root addSubview:_cookiesScroll];

  _deleteCookieBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _deleteCookieBtn.bezelStyle = NSBezelStyleRounded;
  _deleteCookieBtn.title = @"Delete Selected Cookie";
  _deleteCookieBtn.font = [NSFont systemFontOfSize:11];
  _deleteCookieBtn.enabled = NO;
  _deleteCookieBtn.target = self;
  _deleteCookieBtn.action = @selector(deleteSelectedCookieClicked:);
  [root addSubview:_deleteCookieBtn];

  _cookieHintLabel = [NSTextField
      labelWithString:@"Cookie values stay hidden to protect active sessions."];
  _cookieHintLabel.font = [NSFont systemFontOfSize:10.5];
  _cookieHintLabel.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_cookieHintLabel];

  [self layoutControls];
  [_window center];
}

- (void)updateLegendAttributedString {
  NSMutableAttributedString* attr = [[NSMutableAttributedString alloc] init];
  struct Entry {
    StorageCategory cat;
    NSString* name;
  };
  const Entry entries[] = {
      {StorageCategory::kHttpCache, @"HTTP Cache"},
      {StorageCategory::kCacheSw, @"Service Workers & Cache"},
      {StorageCategory::kIndexedDb, @"IndexedDB"},
      {StorageCategory::kFileSystem, @"File System"},
      {StorageCategory::kLocalStorage, @"Local Storage"},
      {StorageCategory::kCookies, @"Cookies"},
      {StorageCategory::kGpuCache, @"GPU Cache"},
  };
  NSFont* font = [NSFont systemFontOfSize:10.5];
  bool first = true;
  for (const auto& entry : entries) {
    if (!first) {
      [attr appendAttributedString:[[NSAttributedString alloc]
                                       initWithString:@"   "
                                           attributes:@{
                                             NSFontAttributeName : font,
                                           }]];
    }
    first = false;
    [attr appendAttributedString:[[NSAttributedString alloc]
                                     initWithString:@"● "
                                         attributes:@{
                                           NSFontAttributeName : font,
                                           NSForegroundColorAttributeName :
                                               ColorForCategory(entry.cat),
                                         }]];
    [attr appendAttributedString:[[NSAttributedString alloc]
                                     initWithString:entry.name
                                         attributes:@{
                                           NSFontAttributeName : font,
                                           NSForegroundColorAttributeName :
                                               [NSColor secondaryLabelColor],
                                         }]];
  }
  _legendLabel.attributedStringValue = attr;
}

- (void)layoutControls {
  if (!_window) {
    return;
  }
  NSRect b = _window.contentView.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 16.0;

  // Row 1 (top): Summary + action buttons
  const CGFloat topY = h - 36.0;
  _clearAllBtn.frame = NSMakeRect(w - pad - 86.0, topY - 2.0, 86.0, 26.0);
  _clearCacheBtn.frame =
      NSMakeRect(NSMinX(_clearAllBtn.frame) - 8.0 - 128.0, topY - 2.0, 128.0, 26.0);
  _refreshBtn.frame =
      NSMakeRect(NSMinX(_clearCacheBtn.frame) - 8.0 - 72.0, topY - 2.0, 72.0, 26.0);
  const CGFloat summaryW =
      std::max<CGFloat>(200.0, NSMinX(_refreshBtn.frame) - pad - 12.0);
  _summaryLabel.frame = NSMakeRect(pad, topY + 2.0, summaryW, 18.0);

  // Row 2: Mode segmented control (left) + encryption badge (right)
  const CGFloat row2Y = topY - 30.0;
  _modeControl.frame = NSMakeRect(pad, row2Y, 370.0, 24.0);
  _encryptionBadge.frame =
      NSMakeRect(pad + 382.0, row2Y + 4.0, w - pad * 2.0 - 382.0, 16.0);
  _encryptionBadge.alignment = NSTextAlignmentRight;

  // Treemap pane (~36% of height, clamped 190..280)
  const CGFloat treemapH =
      std::clamp<CGFloat>(std::round(h * 0.34), 180.0, 270.0);
  const CGFloat treemapY = row2Y - 10.0 - treemapH;
  _treemapView.frame = NSMakeRect(pad, treemapY, w - pad * 2.0, treemapH);

  // Legend right below treemap
  const CGFloat legendY = treemapY - 20.0;
  _legendLabel.frame = NSMakeRect(pad, legendY, w - pad * 2.0, 16.0);

  const CGFloat sepY = legendY - 8.0;
  _midSep.frame = NSMakeRect(pad, sepY, w - pad * 2.0, 1.0);

  // Bottom split pane: left = sites list, right = site detail & cookies
  const CGFloat bottomTop = sepY - 10.0;
  const CGFloat leftW = std::clamp<CGFloat>(std::round(w * 0.35), 310.0, 390.0);
  const CGFloat rightX = pad + leftW + 14.0;
  const CGFloat rightW = std::max<CGFloat>(300.0, w - pad - rightX);

  _siteSearchField.frame = NSMakeRect(pad, bottomTop - 24.0, leftW, 24.0);
  _sitesScroll.frame =
      NSMakeRect(pad, pad, leftW, std::max<CGFloat>(100.0, bottomTop - 32.0 - pad));

  // Right header + buttons
  _clearSiteAllBtn.frame =
      NSMakeRect(w - pad - 108.0, bottomTop - 24.0, 108.0, 24.0);
  _clearSiteCookiesBtn.frame =
      NSMakeRect(NSMinX(_clearSiteAllBtn.frame) - 6.0 - 98.0, bottomTop - 24.0,
                 98.0, 24.0);
  const CGFloat titleW =
      std::max<CGFloat>(100.0, NSMinX(_clearSiteCookiesBtn.frame) - rightX - 8.0);
  _detailTitleLabel.frame = NSMakeRect(rightX, bottomTop - 18.0, titleW, 18.0);
  _detailMetaLabel.frame = NSMakeRect(rightX, bottomTop - 35.0, rightW, 15.0);

  _breakdownBar.frame = NSMakeRect(rightX, bottomTop - 49.0, rightW, 8.0);
  _breakdownLabel.frame = NSMakeRect(rightX, bottomTop - 68.0, rightW, 15.0);

  const CGFloat cookieFooterY = pad;
  _deleteCookieBtn.frame = NSMakeRect(rightX, cookieFooterY, 154.0, 24.0);
  _cookieHintLabel.frame =
      NSMakeRect(rightX + 164.0, cookieFooterY + 4.0,
                 std::max<CGFloat>(80.0, rightW - 164.0), 15.0);

  const CGFloat cookiesY = cookieFooterY + 32.0;
  const CGFloat cookiesH =
      std::max<CGFloat>(80.0, bottomTop - 76.0 - cookiesY);
  _cookiesScroll.frame = NSMakeRect(rightX, cookiesY, rightW, cookiesH);
}

- (void)windowDidResize:(NSNotification*)notification {
  [self layoutControls];
}

- (content::BrowserContext*)activeContext {
  return (_context && !_context->ShutdownStarted()) ? _context.get() : nullptr;
}

- (BOOL)hasPendingMutationForContext:(content::BrowserContext*)ctx {
  std::erase_if(_pendingMutations, [](const PendingMutation& m) {
    return !m.ctx || m.ctx->ShutdownStarted();
  });
  if (!ctx) {
    return NO;
  }
  for (const auto& m : _pendingMutations) {
    if (m.ctx.get() == ctx) {
      return YES;
    }
  }
  return NO;
}

- (BOOL)actionsAllowed {
  content::BrowserContext* ctx = [self activeContext];
  return (ctx != nullptr) && !_scanInFlight &&
         ![self hasPendingMutationForContext:ctx];
}

- (uint64_t)beginMutationForContext:(content::BrowserContext*)ctx {
  // Advance scan generation so any pre-mutation scan still in flight is
  // discarded and cannot re-enable buttons on stale data before removal finishes.
  ++_loadGeneration;
  _scanInFlight = NO;
  const uint64_t mutId = ++_nextMutationId;
  _pendingMutations.push_back(PendingMutation{ctx->GetWeakPtr(), mutId});
  _summaryLabel.stringValue = @"Clearing site storage…";
  [self updateActionButtonStates];
  return mutId;
}

- (void)finishMutation:(uint64_t)mutId
            forContext:(base::WeakPtr<content::BrowserContext>)ctxWeak {
  std::erase_if(_pendingMutations, [mutId](const PendingMutation& m) {
    return m.id == mutId || !m.ctx || m.ctx->ShutdownStarted();
  });
  if (!ctxWeak || ctxWeak->ShutdownStarted()) {
    return;
  }
  if (_context.get() == ctxWeak.get() &&
      ![self hasPendingMutationForContext:ctxWeak.get()]) {
    [self reloadSnapshot];
  }
}

- (const SiteStorageRecord*)visibleSelectedSiteRecord {
  if (_selectedSiteKey.empty()) {
    return nullptr;
  }
  for (size_t idx : _sortedSiteIndices) {
    if (idx < _snapshot.sites.size() &&
        _snapshot.sites[idx].site_key == _selectedSiteKey) {
      return &_snapshot.sites[idx];
    }
  }
  return nullptr;
}

- (void)updateActionButtonStates {
  content::BrowserContext* ctx = [self activeContext];
  const BOOL mutating = [self hasPendingMutationForContext:ctx];
  const BOOL ready = (ctx != nullptr) && !_scanInFlight && !mutating;
  _refreshBtn.enabled = (ctx != nullptr) && !mutating;
  _clearCacheBtn.enabled = ready && !ctx->IsOffTheRecord();
  _clearAllBtn.enabled = ready;

  const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
  _clearSiteCookiesBtn.enabled = ready && site && !site->cookies.empty();
  _clearSiteAllBtn.enabled = ready && (site != nullptr);

  NSInteger ckRow = _cookiesTable.selectedRow;
  BOOL validCookie =
      ready && site && _selectedCookie.has_value() && ckRow >= 0 &&
      static_cast<size_t>(ckRow) < site->cookies.size() &&
      SameCookieIdentity(site->cookies[static_cast<size_t>(ckRow)],
                         *_selectedCookie);
  _deleteCookieBtn.enabled = validCookie;
}

- (void)contextWillBeDestroyed:(content::BrowserContext*)context {
  if (!context) {
    return;
  }
  std::erase_if(_pendingMutations, [context](const PendingMutation& m) {
    return !m.ctx || m.ctx.get() == context || m.ctx->ShutdownStarted();
  });
  if (_context.get() != context) {
    return;
  }
  ++_loadGeneration;
  _scanInFlight = NO;
  _context.reset();
  _focusedSiteRequest.clear();
  _selectedSiteKey.clear();
  _selectedCookie.reset();
  _snapshot = StorageSnapshot();
  _sortedSiteIndices.clear();
  if (_window) {
    for (NSWindow* sheet in [_window.sheets copy]) {
      [_window endSheet:sheet returnCode:NSModalResponseAbort];
    }
    _window.title = @"Cookies & Site Storage";
    _summaryLabel.stringValue = @"";
    _encryptionBadge.stringValue = @"";
    _siteSearchField.stringValue = @"";
    _suppressSelectionEvents = YES;
    [_sitesTable reloadData];
    [_sitesTable deselectAll:nil];
    [_cookiesTable reloadData];
    [_cookiesTable deselectAll:nil];
    _suppressSelectionEvents = NO;
    [_treemapView setItems:{} selectedId:"" emptyText:@""];
    [self updateDetailPane];
    [self updateActionButtonStates];
    [_window orderOut:nil];
  }
}

- (void)showForContext:(content::BrowserContext*)context
             focusHost:(const std::string&)focusHost {
  [self ensureWindow];
  if (!context) {
    if (auto* client = clean_engine::CleanContentBrowserClient::Get()) {
      context = client->browser_context();
    }
  }
  if (!context || context->ShutdownStarted()) {
    return;
  }
  const bool contextChanged = (_context.get() != context);
  _context = context->GetWeakPtr();
  if (contextChanged) {
    for (NSWindow* sheet in [_window.sheets copy]) {
      [_window endSheet:sheet returnCode:NSModalResponseAbort];
    }
    ++_loadGeneration;
    _scanInFlight = NO;
    _snapshot = StorageSnapshot();
    _sortedSiteIndices.clear();
    _selectedSiteKey.clear();
    _selectedCookie.reset();
    _focusedSiteRequest.clear();
    _siteSearchField.stringValue = @"";
    _encryptionBadge.stringValue = @"";
    _suppressSelectionEvents = YES;
    [_sitesTable reloadData];
    [_sitesTable deselectAll:nil];
    [_cookiesTable reloadData];
    [_cookiesTable deselectAll:nil];
    _suppressSelectionEvents = NO;
    [_treemapView setItems:{} selectedId:"" emptyText:@"Loading storage data…"];
    [self updateDetailPane];
  }
  if (!focusHost.empty()) {
    _siteSearchField.stringValue = @"";
    _focusedSiteRequest = RegistrableSiteForHost(focusHost);
    _mode = 1;
    _modeControl.selectedSegment = 1;
  } else {
    _focusedSiteRequest.clear();
  }
  _window.title =
      context->IsOffTheRecord() ? @"Cookies & Site Storage (Incognito)"
                                : @"Cookies & Site Storage";
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
  [self reloadSnapshot];
}

- (void)reloadSnapshot {
  content::BrowserContext* ctx = [self activeContext];
  if (!ctx) {
    return;
  }
  // If a removal is still in flight on this context, defer the scan until
  // finishMutation: triggers a fresh reload on completion.
  if ([self hasPendingMutationForContext:ctx]) {
    _summaryLabel.stringValue = @"Clearing site storage…";
    [self updateActionButtonStates];
    return;
  }
  _scanInFlight = YES;
  const uint64_t gen = ++_loadGeneration;
  base::WeakPtr<content::BrowserContext> ctxWeak = ctx->GetWeakPtr();
  _summaryLabel.stringValue = @"Scanning cookies & site storage…";
  [self updateActionButtonStates];

  __weak CleanStorageInspectorController* weakSelf = self;
  SnapshotCollector::Collect(
      ctx,
      base::BindOnce(
          [](__weak CleanStorageInspectorController* ws,
             base::WeakPtr<content::BrowserContext> expected_ctx,
             uint64_t expected_gen, StorageSnapshot snap) {
            CleanStorageInspectorController* self = ws;
            if (!self || expected_gen != self->_loadGeneration ||
                !expected_ctx || expected_ctx->ShutdownStarted() ||
                self->_context.get() != expected_ctx.get() ||
                [self hasPendingMutationForContext:expected_ctx.get()]) {
              return;
            }
            self->_scanInFlight = NO;
            [self applySnapshot:std::move(snap)];
          },
          weakSelf, ctxWeak, gen));
}

- (void)applySnapshot:(StorageSnapshot)snap {
  _snapshot = std::move(snap);
  _selectedCookie.reset();

  int64_t headlineBytes =
      _snapshot.total_disk_bytes > 0 ? _snapshot.total_disk_bytes
                                     : _snapshot.total_site_bytes;
  _summaryLabel.stringValue = [NSString
      stringWithFormat:@"%@ total  ·  %zu site%s  ·  %zu cookie%s",
                       FormatBytes(headlineBytes), _snapshot.sites.size(),
                       _snapshot.sites.size() == 1 ? "" : "s",
                       _snapshot.total_cookies,
                       _snapshot.total_cookies == 1 ? "" : "s"];

  if (_snapshot.is_incognito) {
    _encryptionBadge.stringValue = @"In-Memory Incognito · Zero disk writes";
  } else {
    const bool ephemeral = base::CommandLine::ForCurrentProcess()->HasSwitch(
        "ephemeral-encryption-key");
    _encryptionBadge.stringValue = [NSString
        stringWithFormat:@"AES-256-GCM · %@  ·  HTTP Cache: %@",
                         ephemeral ? @"Ephemeral (Dev)" : @"Keychain",
                         FormatBytes(_snapshot.http_cache_bytes)];
  }

  // Keep _focusedSiteRequest pinned across refreshes and post-delete rescans
  // until the user explicitly selects another site or edits search.
  if (!_focusedSiteRequest.empty()) {
    bool found = false;
    for (const auto& s : _snapshot.sites) {
      if (s.site_key == _focusedSiteRequest) {
        found = true;
        break;
      }
    }
    _selectedSiteKey = found ? _focusedSiteRequest : "";
  }

  [self rebuildSortedSitesAndViews];
}

- (void)rebuildSortedSitesAndViews {
  std::string q = base::SysNSStringToUTF8(_siteSearchField.stringValue ?: @"");
  std::string trimmed;
  base::TrimWhitespaceASCII(q, base::TRIM_ALL, &trimmed);
  q = base::ToLowerASCII(trimmed);

  _sortedSiteIndices.clear();
  _sortedSiteIndices.reserve(_snapshot.sites.size());
  for (size_t i = 0; i < _snapshot.sites.size(); ++i) {
    if (q.empty() ||
        _snapshot.sites[i].site_key.find(q) != std::string::npos) {
      _sortedSiteIndices.push_back(i);
    }
  }

  const bool sort_by_cookies = (_mode == 2);
  std::sort(_sortedSiteIndices.begin(), _sortedSiteIndices.end(),
            [&](size_t a, size_t b) {
              const auto& sa = _snapshot.sites[a];
              const auto& sb = _snapshot.sites[b];
              if (sort_by_cookies) {
                if (sa.cookies.size() != sb.cookies.size()) {
                  return sa.cookies.size() > sb.cookies.size();
                }
                if (sa.total_storage_bytes() != sb.total_storage_bytes()) {
                  return sa.total_storage_bytes() > sb.total_storage_bytes();
                }
              } else {
                if (sa.total_storage_bytes() != sb.total_storage_bytes()) {
                  return sa.total_storage_bytes() > sb.total_storage_bytes();
                }
                if (sa.cookies.size() != sb.cookies.size()) {
                  return sa.cookies.size() > sb.cookies.size();
                }
              }
              return sa.site_key < sb.site_key;
            });

  // Reconcile selection against visible rows. When pinned to a requested site
  // (_focusedSiteRequest), select it if visible or leave selection empty rather
  // than silently falling back to an unrelated site.
  if (!_focusedSiteRequest.empty()) {
    bool focus_visible = false;
    for (size_t idx : _sortedSiteIndices) {
      if (_snapshot.sites[idx].site_key == _focusedSiteRequest) {
        focus_visible = true;
        break;
      }
    }
    _selectedSiteKey = focus_visible ? _focusedSiteRequest : "";
  } else {
    bool selected_visible = false;
    if (!_selectedSiteKey.empty()) {
      for (size_t idx : _sortedSiteIndices) {
        if (_snapshot.sites[idx].site_key == _selectedSiteKey) {
          selected_visible = true;
          break;
        }
      }
    }
    if (!selected_visible) {
      if (!_sortedSiteIndices.empty()) {
        _selectedSiteKey = _snapshot.sites[_sortedSiteIndices[0]].site_key;
      } else {
        _selectedSiteKey.clear();
      }
    }
  }

  _suppressSelectionEvents = YES;
  [_sitesTable reloadData];
  if (_selectedSiteKey.empty()) {
    [_sitesTable deselectAll:nil];
  } else {
    for (size_t r = 0; r < _sortedSiteIndices.size(); ++r) {
      if (_snapshot.sites[_sortedSiteIndices[r]].site_key == _selectedSiteKey) {
        [_sitesTable selectRowIndexes:[NSIndexSet indexSetWithIndex:r]
                 byExtendingSelection:NO];
        [_sitesTable scrollRowToVisible:static_cast<NSInteger>(r)];
        break;
      }
    }
  }
  _suppressSelectionEvents = NO;

  [self rebuildTreemap];
  [self updateDetailPane];
  [self updateActionButtonStates];
}

- (void)rebuildTreemap {
  std::vector<TreemapItem> items;
  if (_mode == 0) {
    // Global Storage buckets
    for (const auto& b : _snapshot.global_buckets) {
      if (b.bytes <= 0) {
        continue;
      }
      TreemapItem t;
      t.id = b.key;
      t.label = b.label;
      t.subtitle = base::SysNSStringToUTF8(FormatBytes(b.bytes));
      double pct = _snapshot.total_disk_bytes > 0
                       ? (100.0 * static_cast<double>(b.bytes) /
                          static_cast<double>(_snapshot.total_disk_bytes))
                       : 0.0;
      t.tooltip = base::SysNSStringToUTF8([NSString
          stringWithFormat:@"%@ · %@ (%.1f%%)%@",
                           base::SysUTF8ToNSString(b.label), FormatBytes(b.bytes),
                           pct,
                           b.opens_sites_view
                               ? @" — Click to view per-site breakdown"
                               : @""]);
      // Perceptual power scaling (bytes^0.42) keeps smaller categories (e.g.
      // 400 KB Cookies DB next to 1.2 GB HTTP Cache) visible and clickable
      // while preserving true rank order and exact byte labels/percentages.
      t.value = std::pow(static_cast<double>(b.bytes), 0.42);
      t.category = b.category;
      t.is_global_bucket = true;
      t.opens_sites_view = b.opens_sites_view;
      items.push_back(std::move(t));
    }
    [_treemapView setItems:std::move(items)
                selectedId:""
                 emptyText:@"No profile storage used yet."];
    return;
  }

  const bool by_cookies = (_mode == 2);
  // Keep treemap readable: top 40 sites individually, group tiny tail into "Other".
  constexpr size_t kMaxIndividualTiles = 40;
  int64_t tail_bytes = 0;
  size_t tail_cookies = 0;
  size_t tail_count = 0;

  for (size_t i = 0; i < _sortedSiteIndices.size(); ++i) {
    const auto& s = _snapshot.sites[_sortedSiteIndices[i]];
    double val = by_cookies ? static_cast<double>(s.cookies.size())
                            : static_cast<double>(std::max<int64_t>(
                                  s.total_storage_bytes(),
                                  s.cookies.empty() ? 0 : 128));
    if (val <= 0.0) {
      continue;
    }
    if (items.size() >= kMaxIndividualTiles) {
      tail_bytes += s.total_storage_bytes();
      tail_cookies += s.cookies.size();
      ++tail_count;
      continue;
    }
    TreemapItem t;
    t.id = s.site_key;
    t.label = s.site_key;
    t.subtitle = by_cookies
                     ? base::SysNSStringToUTF8([NSString
                           stringWithFormat:@"%zu cookie%s", s.cookies.size(),
                                            s.cookies.size() == 1 ? "" : "s"])
                     : base::SysNSStringToUTF8(
                           FormatBytes(s.total_storage_bytes()));
    t.tooltip = base::SysNSStringToUTF8([NSString
        stringWithFormat:@"%@ · %@ · %zu cookie%s\nCache/SW: %@ · IndexedDB: %@ · LocalStorage: %@ · FS: %@",
                         base::SysUTF8ToNSString(s.site_key),
                         FormatBytes(s.total_storage_bytes()), s.cookies.size(),
                         s.cookies.size() == 1 ? "" : "s",
                         FormatBytes(s.cache_sw_bytes),
                         FormatBytes(s.indexed_db_bytes),
                         FormatBytes(s.local_storage_bytes),
                         FormatBytes(s.file_system_bytes)]);
    t.value = by_cookies ? val : std::pow(val, 0.40);
    t.category = by_cookies ? StorageCategory::kCookies : s.dominant_category();
    items.push_back(std::move(t));
  }

  if (tail_count > 0) {
    TreemapItem other;
    other.id = "";
    other.label = base::SysNSStringToUTF8([NSString
        stringWithFormat:@"%zu other site%s", tail_count,
                         tail_count == 1 ? "" : "s"]);
    other.subtitle =
        by_cookies
            ? base::SysNSStringToUTF8([NSString
                  stringWithFormat:@"%zu cookie%s", tail_cookies,
                                   tail_cookies == 1 ? "" : "s"])
            : base::SysNSStringToUTF8(FormatBytes(tail_bytes));
    other.tooltip = other.label + " · " + other.subtitle;
    double raw_tail = by_cookies
                          ? static_cast<double>(tail_cookies)
                          : static_cast<double>(std::max<int64_t>(tail_bytes, 128));
    other.value = by_cookies ? raw_tail : std::pow(raw_tail, 0.40);
    other.category = StorageCategory::kOther;
    items.push_back(std::move(other));
  }

  [_treemapView setItems:std::move(items)
              selectedId:_selectedSiteKey
               emptyText:by_cookies ? @"No cookies stored."
                                    : @"No per-site storage recorded yet."];
}

- (void)updateDetailPane {
  _selectedCookie.reset();
  const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
  if (!site) {
    if (!_focusedSiteRequest.empty()) {
      _detailTitleLabel.stringValue =
          base::SysUTF8ToNSString(_focusedSiteRequest);
      _detailMetaLabel.stringValue =
          @"No stored cookies or site data for this site.";
    } else {
      _detailTitleLabel.stringValue = @"No site selected";
      _detailMetaLabel.stringValue =
          @"Click a tile in the treemap or select a site on the left.";
    }
    [_breakdownBar setCacheSw:0
                    indexedDb:0
                   fileSystem:0
                 localStorage:0
                      cookies:0
                        other:0];
    _breakdownLabel.stringValue = @"";
    _suppressSelectionEvents = YES;
    [_cookiesTable reloadData];
    [_cookiesTable deselectAll:nil];
    _suppressSelectionEvents = NO;
    [self updateActionButtonStates];
    return;
  }

  _detailTitleLabel.stringValue = base::SysUTF8ToNSString(site->site_key);
  _detailMetaLabel.stringValue = [NSString
      stringWithFormat:@"%@ site storage  ·  %zu cookie%s",
                       FormatBytes(site->total_storage_bytes()),
                       site->cookies.size(),
                       site->cookies.size() == 1 ? "" : "s"];

  [_breakdownBar setCacheSw:site->cache_sw_bytes
                  indexedDb:site->indexed_db_bytes
                 fileSystem:site->file_system_bytes
               localStorage:site->local_storage_bytes
                    cookies:site->cookie_bytes
                      other:site->other_quota_bytes];

  NSMutableArray<NSString*>* parts = [NSMutableArray array];
  if (site->cache_sw_bytes > 0) {
    [parts addObject:[NSString stringWithFormat:@"Cache/SW %@",
                                                FormatBytes(site->cache_sw_bytes)]];
  }
  if (site->indexed_db_bytes > 0) {
    [parts addObject:[NSString stringWithFormat:@"IndexedDB %@",
                                                FormatBytes(site->indexed_db_bytes)]];
  }
  if (site->file_system_bytes > 0) {
    [parts addObject:[NSString stringWithFormat:@"File System %@",
                                                FormatBytes(site->file_system_bytes)]];
  }
  if (site->local_storage_bytes > 0) {
    [parts addObject:[NSString stringWithFormat:@"LocalStorage %@",
                                                FormatBytes(site->local_storage_bytes)]];
  }
  if (site->cookie_bytes > 0) {
    [parts addObject:[NSString stringWithFormat:@"Cookies %@",
                                                FormatBytes(site->cookie_bytes)]];
  }
  if (site->other_quota_bytes > 0) {
    [parts addObject:[NSString stringWithFormat:@"Other %@",
                                                FormatBytes(site->other_quota_bytes)]];
  }
  _breakdownLabel.stringValue =
      parts.count > 0 ? [parts componentsJoinedByString:@"  ·  "]
                      : @"Metadata only (0 B)";

  _suppressSelectionEvents = YES;
  [_cookiesTable reloadData];
  [_cookiesTable deselectAll:nil];
  _suppressSelectionEvents = NO;
  [self updateActionButtonStates];
}

// CleanTreemapViewDelegate:
- (void)treemapDidSelectItemWithId:(NSString*)itemId
                    isGlobalBucket:(BOOL)isGlobal
                    opensSitesView:(BOOL)opensSitesView {
  if (isGlobal) {
    if (opensSitesView) {
      _mode = ([itemId isEqualToString:@"cookies"]) ? 2 : 1;
      _modeControl.selectedSegment = _mode;
      [self rebuildSortedSitesAndViews];
    }
    return;
  }
  std::string key = base::SysNSStringToUTF8(itemId ?: @"");
  if (key.empty()) {
    return;
  }
  _focusedSiteRequest.clear();
  _selectedSiteKey = key;
  _suppressSelectionEvents = YES;
  for (size_t r = 0; r < _sortedSiteIndices.size(); ++r) {
    if (_snapshot.sites[_sortedSiteIndices[r]].site_key == _selectedSiteKey) {
      [_sitesTable selectRowIndexes:[NSIndexSet indexSetWithIndex:r]
               byExtendingSelection:NO];
      [_sitesTable scrollRowToVisible:static_cast<NSInteger>(r)];
      break;
    }
  }
  _suppressSelectionEvents = NO;
  [self updateDetailPane];
}

// NSTableViewDataSource / NSTableViewDelegate:
- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
  if (tableView == _sitesTable) {
    return static_cast<NSInteger>(_sortedSiteIndices.size());
  }
  const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
  return site ? static_cast<NSInteger>(site->cookies.size()) : 0;
}

- (NSView*)tableView:(NSTableView*)tableView
    viewForTableColumn:(NSTableColumn*)tableColumn
                   row:(NSInteger)row {
  NSString* ident = tableColumn.identifier;
  NSTableCellView* cell = [tableView makeViewWithIdentifier:ident owner:self];
  if (!cell) {
    cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 120, 22)];
    cell.identifier = ident;
    NSTextField* tf = [NSTextField labelWithString:@""];
    tf.lineBreakMode = NSLineBreakByTruncatingTail;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:tf];
    cell.textField = tf;
    [NSLayoutConstraint activateConstraints:@[
      [tf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
      [tf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
      [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
  }

  if (tableView == _sitesTable) {
    if (row < 0 || static_cast<size_t>(row) >= _sortedSiteIndices.size()) {
      return cell;
    }
    const auto& s = _snapshot.sites[_sortedSiteIndices[static_cast<size_t>(row)]];
    if ([ident isEqualToString:@"site"]) {
      cell.textField.stringValue = base::SysUTF8ToNSString(s.site_key);
      cell.textField.font =
          [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
      cell.textField.textColor = [NSColor labelColor];
      cell.textField.alignment = NSTextAlignmentLeft;
    } else if ([ident isEqualToString:@"size"]) {
      cell.textField.stringValue = FormatBytes(s.total_storage_bytes());
      cell.textField.font =
          [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
      cell.textField.textColor = [NSColor secondaryLabelColor];
      cell.textField.alignment = NSTextAlignmentRight;
    } else {
      cell.textField.stringValue =
          [NSString stringWithFormat:@"%zu", s.cookies.size()];
      cell.textField.font =
          [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
      cell.textField.textColor = [NSColor secondaryLabelColor];
      cell.textField.alignment = NSTextAlignmentRight;
    }
    return cell;
  }

  // Cookies detail table
  const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
  if (!site || row < 0 || static_cast<size_t>(row) >= site->cookies.size()) {
    return cell;
  }
  const net::CanonicalCookie& ck = site->cookies[static_cast<size_t>(row)];
  cell.textField.font = [NSFont systemFontOfSize:11];
  cell.textField.textColor = [NSColor labelColor];
  cell.textField.alignment = NSTextAlignmentLeft;

  if ([ident isEqualToString:@"cname"]) {
    cell.textField.stringValue = base::SysUTF8ToNSString(ck.Name());
    cell.textField.font =
        [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightMedium];
  } else if ([ident isEqualToString:@"chost"]) {
    cell.textField.stringValue = base::SysUTF8ToNSString(ck.Domain());
    cell.textField.textColor = [NSColor secondaryLabelColor];
  } else if ([ident isEqualToString:@"cflags"]) {
    NSMutableArray<NSString*>* flags = [NSMutableArray array];
    if (ck.SecureAttribute()) {
      [flags addObject:@"Sec"];
    }
    if (ck.IsHttpOnly()) {
      [flags addObject:@"Http"];
    }
    if (ck.IsPartitioned()) {
      [flags addObject:@"Part"];
    }
    switch (ck.SameSite()) {
      case net::CookieSameSite::STRICT_MODE:
        [flags addObject:@"Strict"];
        break;
      case net::CookieSameSite::LAX_MODE:
        [flags addObject:@"Lax"];
        break;
      case net::CookieSameSite::NO_RESTRICTION:
        [flags addObject:@"None"];
        break;
      default:
        break;
    }
    cell.textField.stringValue = [flags componentsJoinedByString:@"·"];
    cell.textField.font =
        [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightRegular];
    cell.textField.textColor = [NSColor secondaryLabelColor];
  } else if ([ident isEqualToString:@"cexp"]) {
    if (!ck.IsPersistent() || ck.ExpiryDate().is_null()) {
      cell.textField.stringValue = @"Session";
    } else {
      static NSDateFormatter* fmt = nil;
      if (!fmt) {
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateStyle = NSDateFormatterShortStyle;
        fmt.timeStyle = NSDateFormatterNoStyle;
      }
      NSDate* d = [NSDate
          dateWithTimeIntervalSince1970:ck.ExpiryDate()
                                            .InSecondsFSinceUnixEpoch()];
      cell.textField.stringValue = [fmt stringFromDate:d] ?: @"";
    }
    cell.textField.textColor = [NSColor secondaryLabelColor];
  } else {
    int64_t bytes =
        static_cast<int64_t>(ck.Name().size() + ck.Value().size());
    cell.textField.stringValue = FormatBytes(bytes);
    cell.textField.font =
        [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightRegular];
    cell.textField.textColor = [NSColor secondaryLabelColor];
    cell.textField.alignment = NSTextAlignmentRight;
  }
  return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification {
  if (_suppressSelectionEvents) {
    return;
  }
  if (notification.object == _sitesTable) {
    NSInteger row = _sitesTable.selectedRow;
    if (row >= 0 && static_cast<size_t>(row) < _sortedSiteIndices.size()) {
      _focusedSiteRequest.clear();
      _selectedSiteKey =
          _snapshot.sites[_sortedSiteIndices[static_cast<size_t>(row)]].site_key;
      [_treemapView setSelectedId:_selectedSiteKey];
      [self updateDetailPane];
    } else {
      _selectedSiteKey.clear();
      [_treemapView setSelectedId:""];
      [self updateDetailPane];
    }
  } else if (notification.object == _cookiesTable) {
    const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
    NSInteger row = _cookiesTable.selectedRow;
    if (site && row >= 0 && static_cast<size_t>(row) < site->cookies.size()) {
      _selectedCookie = site->cookies[static_cast<size_t>(row)];
    } else {
      _selectedCookie.reset();
    }
    [self updateActionButtonStates];
  }
}

// Actions:
- (void)modeChanged:(id)sender {
  _mode = _modeControl.selectedSegment;
  [self rebuildSortedSitesAndViews];
}

- (void)siteSearchChanged:(id)sender {
  _focusedSiteRequest.clear();
  [self rebuildSortedSitesAndViews];
}

- (void)controlTextDidChange:(NSNotification*)obj {
  if (obj.object == _siteSearchField) {
    _focusedSiteRequest.clear();
    [self rebuildSortedSitesAndViews];
  }
}

- (void)refreshClicked:(id)sender {
  [self reloadSnapshot];
}

- (void)clearHttpCacheClicked:(id)sender {
  content::BrowserContext* ctx = [self activeContext];
  if (![self actionsAllowed] || !ctx || ctx->IsOffTheRecord()) {
    return;
  }
  content::BrowsingDataRemover* remover = ctx->GetBrowsingDataRemover();
  if (!remover) {
    return;
  }
  const uint64_t mutId = [self beginMutationForContext:ctx];
  base::WeakPtr<content::BrowserContext> expected_ctx = ctx->GetWeakPtr();
  __weak CleanStorageInspectorController* weakSelf = self;
  auto* obs = new SelfDeletingInspectorRemover(
      remover,
      base::BindOnce(
          [](__weak CleanStorageInspectorController* ws,
             base::WeakPtr<content::BrowserContext> ctxWeak,
             uint64_t mid) {
            if (CleanStorageInspectorController* self = ws) {
              [self finishMutation:mid forContext:ctxWeak];
            }
          },
          weakSelf, expected_ctx, mutId));
  remover->RemoveAndReply(
      base::Time(), base::Time::Max(),
      content::BrowsingDataRemover::DATA_TYPE_CACHE,
      content::BrowsingDataRemover::ORIGIN_TYPE_UNPROTECTED_WEB |
          content::BrowsingDataRemover::ORIGIN_TYPE_PROTECTED_WEB,
      obs);
}

- (void)clearAllClicked:(id)sender {
  content::BrowserContext* ctx = [self activeContext];
  if (![self actionsAllowed] || !ctx) {
    return;
  }
  const uint64_t expected_gen = _loadGeneration;
  const bool wasIncognito = ctx->IsOffTheRecord();
  base::WeakPtr<content::BrowserContext> expected_ctx = ctx->GetWeakPtr();
  NSAlert* alert = [[NSAlert alloc] init];
  alert.alertStyle = NSAlertStyleWarning;
  alert.messageText = @"Clear All Browsing Data?";
  alert.informativeText =
      @"This removes all cookies, local storage, IndexedDB, service workers, "
      @"and cached files for this profile. Bookmarks and pinned tabs are kept.";
  [alert addButtonWithTitle:@"Clear All Data"];
  [alert addButtonWithTitle:@"Cancel"];
  __weak CleanStorageInspectorController* weakSelf = self;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  CleanStorageInspectorController* strongSelf = weakSelf;
                  if (resp != NSAlertFirstButtonReturn || !strongSelf ||
                      ![strongSelf actionsAllowed] || !expected_ctx ||
                      expected_ctx->ShutdownStarted() ||
                      strongSelf->_context.get() != expected_ctx.get() ||
                      strongSelf->_loadGeneration != expected_gen) {
                    return;
                  }
                  const uint64_t mutId =
                      [strongSelf beginMutationForContext:expected_ctx.get()];
                  clean_engine::CleanSitePermissions::Get()->ClearAll(
                      wasIncognito);
                  clean_engine::CleanWindow::ClearAllDataForContext(
                      expected_ctx.get(),
                      base::BindOnce(
                          [](__weak CleanStorageInspectorController* ws,
                             base::WeakPtr<content::BrowserContext> ctxWeak,
                             uint64_t mid) {
                            if (CleanStorageInspectorController* s = ws) {
                              [s finishMutation:mid forContext:ctxWeak];
                            }
                          },
                          weakSelf, expected_ctx, mutId));
                }];
}

- (void)deleteLocalHostlessCookiesForSite:(const SiteStorageRecord*)site
                                inContext:(content::BrowserContext*)ctx {
  auto* partition = ctx->GetDefaultStoragePartition();
  auto* cm = partition ? partition->GetCookieManagerForBrowserProcess() : nullptr;
  if (!cm || site->cookies.empty()) {
    return;
  }
  const uint64_t mutId = [self beginMutationForContext:ctx];
  base::WeakPtr<content::BrowserContext> expected_ctx = ctx->GetWeakPtr();
  base::ConcurrentCallbacks<bool> aggregator;
  for (const auto& ck : site->cookies) {
    cm->DeleteCanonicalCookie(
        ck, mojo::WrapCallbackWithDefaultInvokeIfNotRun(
                aggregator.CreateCallback(), false));
  }
  __weak CleanStorageInspectorController* weakSelf = self;
  std::move(aggregator)
      .Done(base::BindOnce(
          [](__weak CleanStorageInspectorController* ws,
             base::WeakPtr<content::BrowserContext> ctxWeak,
             uint64_t mid,
             std::vector<bool> /*results*/) {
            if (CleanStorageInspectorController* self = ws) {
              [self finishMutation:mid forContext:ctxWeak];
            }
          },
          weakSelf, expected_ctx, mutId));
}

- (void)clearSiteCookiesClicked:(id)sender {
  content::BrowserContext* ctx = [self activeContext];
  const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
  if (![self actionsAllowed] || !ctx || !site || site->site_key.empty()) {
    return;
  }
  if (site->site_key == "(local)") {
    [self deleteLocalHostlessCookiesForSite:site inContext:ctx];
    return;
  }
  content::BrowsingDataRemover* remover = ctx->GetBrowsingDataRemover();
  if (!remover) {
    return;
  }
  const uint64_t mutId = [self beginMutationForContext:ctx];
  base::WeakPtr<content::BrowserContext> expected_ctx = ctx->GetWeakPtr();
  auto filter = content::BrowsingDataFilterBuilder::Create(
      content::BrowsingDataFilterBuilder::Mode::kDelete,
      content::BrowsingDataFilterBuilder::OriginMatchingMode::
          kOriginAndThirdParty);
  filter->AddRegisterableDomain(site->site_key);

  __weak CleanStorageInspectorController* weakSelf = self;
  auto* obs = new SelfDeletingInspectorRemover(
      remover,
      base::BindOnce(
          [](__weak CleanStorageInspectorController* ws,
             base::WeakPtr<content::BrowserContext> ctxWeak,
             uint64_t mid) {
            if (CleanStorageInspectorController* self = ws) {
              [self finishMutation:mid forContext:ctxWeak];
            }
          },
          weakSelf, expected_ctx, mutId));
  remover->RemoveWithFilterAndReply(
      base::Time(), base::Time::Max(),
      content::BrowsingDataRemover::DATA_TYPE_COOKIES,
      content::BrowsingDataRemover::ORIGIN_TYPE_UNPROTECTED_WEB |
          content::BrowsingDataRemover::ORIGIN_TYPE_PROTECTED_WEB,
      std::move(filter), obs);
}

- (void)clearSiteAllClicked:(id)sender {
  content::BrowserContext* ctx = [self activeContext];
  const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
  if (![self actionsAllowed] || !ctx || !site || site->site_key.empty()) {
    return;
  }
  if (site->site_key == "(local)") {
    [self deleteLocalHostlessCookiesForSite:site inContext:ctx];
    return;
  }
  const uint64_t mutId = [self beginMutationForContext:ctx];
  base::WeakPtr<content::BrowserContext> expected_ctx = ctx->GetWeakPtr();
  __weak CleanStorageInspectorController* weakSelf = self;
  // Share the exact site-removal implementation, data-type mask, filter scope,
  // and permission cleanup with Shield's Clear Site Data.
  clean_engine::CleanWindow::ClearSiteDataForContext(
      ctx, site->site_key,
      base::BindOnce(
          [](__weak CleanStorageInspectorController* ws,
             base::WeakPtr<content::BrowserContext> ctxWeak,
             uint64_t mid) {
            if (CleanStorageInspectorController* self = ws) {
              [self finishMutation:mid forContext:ctxWeak];
            }
          },
          weakSelf, expected_ctx, mutId));
}

- (void)deleteSelectedCookieClicked:(id)sender {
  content::BrowserContext* ctx = [self activeContext];
  const SiteStorageRecord* site = [self visibleSelectedSiteRecord];
  NSInteger row = _cookiesTable.selectedRow;
  if (![self actionsAllowed] || !ctx || !site || !_selectedCookie.has_value() ||
      row < 0 || static_cast<size_t>(row) >= site->cookies.size()) {
    return;
  }
  const net::CanonicalCookie& candidate =
      site->cookies[static_cast<size_t>(row)];
  if (!SameCookieIdentity(candidate, *_selectedCookie)) {
    _selectedCookie.reset();
    [self updateActionButtonStates];
    return;
  }
  auto* partition = ctx->GetDefaultStoragePartition();
  auto* cm = partition ? partition->GetCookieManagerForBrowserProcess() : nullptr;
  if (!cm) {
    return;
  }
  net::CanonicalCookie target = candidate;
  _selectedCookie.reset();
  const uint64_t mutId = [self beginMutationForContext:ctx];
  base::WeakPtr<content::BrowserContext> expected_ctx = ctx->GetWeakPtr();
  __weak CleanStorageInspectorController* weakSelf = self;
  cm->DeleteCanonicalCookie(
      target,
      mojo::WrapCallbackWithDefaultInvokeIfNotRun(
          base::BindOnce(
              [](__weak CleanStorageInspectorController* ws,
                 base::WeakPtr<content::BrowserContext> ctxWeak,
                 uint64_t mid,
                 bool /*deleted*/) {
                if (CleanStorageInspectorController* self = ws) {
                  [self finishMutation:mid forContext:ctxWeak];
                }
              },
              weakSelf, expected_ctx, mutId),
          false));
}

@end

namespace clean_engine {

namespace {

CleanStorageInspectorController* g_storage_inspector = nil;

CleanStorageInspectorController* GetOrCreateStorageInspector() {
  if (!g_storage_inspector) {
    g_storage_inspector = [[CleanStorageInspectorController alloc] init];
  }
  return g_storage_inspector;
}

}  // namespace

void ShowStorageInspectorWindow(content::BrowserContext* browser_context,
                                const std::string& focus_host) {
  [GetOrCreateStorageInspector() showForContext:browser_context
                                      focusHost:focus_host];
}

void NotifyStorageInspectorContextWillBeDestroyed(
    content::BrowserContext* browser_context) {
  if (g_storage_inspector) {
    [g_storage_inspector contextWillBeDestroyed:browser_context];
  }
}

}  // namespace clean_engine
