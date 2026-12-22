#ifndef CLEAN_ENGINE_BROWSER_CLEAN_DOWNLOAD_MANAGER_DELEGATE_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_DOWNLOAD_MANAGER_DELEGATE_H_

#include <cstdint>
#include <deque>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/files/file_path.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/time/time.h"
#include "components/download/public/common/download_interrupt_reasons.h"
#include "components/download/public/common/download_item.h"
#include "components/download/public/common/download_target_info.h"
#include "content/public/browser/download_manager.h"
#include "content/public/browser/download_manager_delegate.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace content {
class BrowserContext;
}

namespace clean_engine {

struct DownloadSnapshot {
  uint32_t id = 0;
  std::string filename;
  GURL url;
  base::FilePath target_path;
  int64_t received_bytes = 0;
  int64_t total_bytes = 0;
  int64_t speed_bytes_per_sec = 0;
  int percent = -1;
  download::DownloadItem::DownloadState state =
      download::DownloadItem::IN_PROGRESS;
  download::DownloadInterruptReason interrupt_reason =
      download::DOWNLOAD_INTERRUPT_REASON_NONE;
  bool is_paused = false;
  bool can_resume = false;
  bool is_dangerous = false;
  base::Time start_time;
};

struct DownloadsSummary {
  size_t active_count = 0;
  size_t total_count = 0;
  // 0.0..1.0 when total bytes are known for active downloads; -1.0 for
  // indeterminate active downloads; -2.0 when no active downloads.
  double active_progress = -2.0;
  bool has_unseen_completion = false;
};

// Per-BrowserContext DownloadManagerDelegate that saves downloads collision-
// safely, applies macOS Quarantine, throttles drive-by floods, never auto-opens
// executables, observes live progress, and isolates Incognito downloads.
class CleanDownloadManagerDelegate
    : public content::DownloadManagerDelegate,
      public content::DownloadManager::Observer,
      public download::DownloadItem::Observer {
 public:
  explicit CleanDownloadManagerDelegate(content::BrowserContext* context);
  CleanDownloadManagerDelegate(const CleanDownloadManagerDelegate&) = delete;
  CleanDownloadManagerDelegate& operator=(const CleanDownloadManagerDelegate&) =
      delete;
  ~CleanDownloadManagerDelegate() override;

  static CleanDownloadManagerDelegate* FromBrowserContext(
      content::BrowserContext* context);
  static base::FilePath GetDefaultDownloadsDirectory(
      content::BrowserContext* context);
  static bool IsDangerousDownloadPath(const base::FilePath& path);
  static download::QuarantineConnectionCallback
  CreateQuarantineConnectionCallback();

  // Attaches to |context_->GetDownloadManager()| if not already attached.
  void EnsureAttached();

  // content::DownloadManagerDelegate:
  void Shutdown() override;
  void GetNextId(content::DownloadIdCallback callback) override;
  bool DetermineDownloadTarget(
      download::DownloadItem* item,
      download::DownloadTargetCallback* callback) override;
  bool ShouldAutomaticallyOpenFile(const GURL& url,
                                   const base::FilePath& path) override;
  bool ShouldAutomaticallyOpenFileByPolicy(const GURL& url,
                                           const base::FilePath& path) override;
  bool ShouldOpenDownload(
      download::DownloadItem* item,
      content::DownloadOpenDelayedCallback callback) override;
  void GetSaveDir(content::BrowserContext* browser_context,
                  base::FilePath* website_save_dir,
                  base::FilePath* download_save_dir) override;
  void CheckDownloadAllowed(
      const content::WebContents::Getter& web_contents_getter,
      const GURL& url,
      const std::string& request_method,
      std::optional<url::Origin> request_initiator,
      bool from_download_cross_origin_redirect,
      bool content_initiated,
      const std::string& mime_type,
      std::optional<ui::PageTransition> page_transition,
      content::CheckDownloadAllowedCallback check_download_allowed_cb) override;
  download::QuarantineConnectionCallback GetQuarantineConnectionCallback()
      override;

  // content::DownloadManager::Observer:
  void OnDownloadCreated(content::DownloadManager* manager,
                         download::DownloadItem* item) override;
  void ManagerGoingDown(content::DownloadManager* manager) override;

  // download::DownloadItem::Observer:
  void OnDownloadUpdated(download::DownloadItem* download) override;
  void OnDownloadRemoved(download::DownloadItem* download) override;
  void OnDownloadDestroyed(download::DownloadItem* download) override;

  // Snapshot & user actions (all called on UI thread):
  std::vector<DownloadSnapshot> GetSnapshots() const;
  DownloadsSummary GetSummary() const;
  void MarkCompletionsSeen(bool notify_ui = true);

  void PauseDownload(uint32_t id);
  void ResumeDownload(uint32_t id);
  void CancelDownload(uint32_t id);
  void RemoveDownload(uint32_t id);
  void ClearFinishedDownloads();

 private:
  struct ReservedPair {
    std::string target_key;
    std::string intermediate_key;
  };

  void OnDownloadPathGenerated(uint32_t download_id,
                               download::DownloadTargetCallback callback,
                               const base::FilePath& target_path,
                               const base::FilePath& intermediate_path);
  void ReservePathForDownload(uint32_t download_id,
                              const base::FilePath& target_path,
                              const base::FilePath& intermediate_path);
  void ReleaseReservedPath(uint32_t download_id);
  void ObserveItem(download::DownloadItem* item);
  void UnobserveItem(download::DownloadItem* item);
  void NotifyUI();

  raw_ptr<content::BrowserContext> context_ = nullptr;
  raw_ptr<content::DownloadManager> download_manager_ = nullptr;
  bool shut_down_ = false;
  bool has_unseen_completion_ = false;
  std::set<raw_ptr<download::DownloadItem>> observed_items_;
  std::set<uint32_t> completed_ids_;
  std::map<uint32_t, ReservedPair> reserved_paths_by_id_;
  std::map<std::string, std::deque<base::TimeTicks>> recent_content_downloads_;
  base::WeakPtrFactory<CleanDownloadManagerDelegate> weak_factory_{this};
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_DOWNLOAD_MANAGER_DELEGATE_H_
