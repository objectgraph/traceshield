#include "traceshield/browser/clean_download_manager_delegate.h"

#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/path_service.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/synchronization/lock.h"
#include "base/task/single_thread_task_runner.h"
#include "base/task/thread_pool.h"
#include "components/services/quarantine/public/mojom/quarantine.mojom.h"
#include "components/services/quarantine/quarantine.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/download_item_utils.h"
#include "mojo/public/cpp/bindings/self_owned_receiver.h"
#include "net/base/filename_util.h"
#include "traceshield/browser/clean_downloads_ui_mac.h"
#include "traceshield/browser/clean_settings.h"
#include "traceshield/browser/clean_window.h"

namespace clean_engine {

namespace {

constexpr base::TimeDelta kDownloadFloodWindow = base::Seconds(2);
constexpr size_t kMaxContentDownloadsPerWindow = 2;

std::map<content::BrowserContext*, CleanDownloadManagerDelegate*>&
DelegateRegistry() {
  static base::NoDestructor<
      std::map<content::BrowserContext*, CleanDownloadManagerDelegate*>>
      registry;
  return *registry;
}

// Guards in-flight reserved target and intermediate paths across ThreadPool
// workers using case-insensitive keys (matching macOS APFS default behavior).
struct ReservedPathsState {
  base::Lock lock;
  std::multiset<std::string> keys;
};

ReservedPathsState& GlobalReservedPaths() {
  static base::NoDestructor<ReservedPathsState> state;
  return *state;
}

std::string NormalizePathKey(const base::FilePath& path) {
  return base::ToLowerASCII(path.value());
}

void EraseReservedKeyLocked(ReservedPathsState& state, const std::string& key) {
  if (key.empty()) {
    return;
  }
  auto it = state.keys.find(key);
  if (it != state.keys.end()) {
    state.keys.erase(it);
  }
}

void ReleasePathPair(const base::FilePath& target_path,
                     const base::FilePath& intermediate_path) {
  auto& state = GlobalReservedPaths();
  base::AutoLock auto_lock(state.lock);
  EraseReservedKeyLocked(state, NormalizePathKey(target_path));
  EraseReservedKeyLocked(state, NormalizePathKey(intermediate_path));
}

base::FilePath MakeIntermediatePath(const base::FilePath& target_path) {
  if (target_path.MatchesExtension(FILE_PATH_LITERAL(".crdownload"))) {
    return target_path;
  }
  return target_path.AddExtension(FILE_PATH_LITERAL("crdownload"));
}

bool PathOccupiedOnDisk(const base::FilePath& path) {
  // Check both PathExists and lstat (IsLink) so dangling symlinks are never
  // treated as available target or intermediate paths.
  struct stat st;
  if (lstat(path.value().c_str(), &st) == 0) {
    return true;
  }
  return base::PathExists(path);
}

base::FilePath TruncateFilenameForDir(const base::FilePath& download_dir,
                                      const base::FilePath& base_name) {
  int max_len = base::GetMaximumPathComponentLength(download_dir);
  if (max_len <= 0 || max_len > 255) {
    max_len = 255;
  }
  // Leave room for " (1000)" + ".crdownload" (18 bytes) + safety margin.
  constexpr size_t kReserveBytes = 24;
  const size_t limit =
      static_cast<size_t>(max_len) > kReserveBytes + 8
          ? static_cast<size_t>(max_len) - kReserveBytes
          : 32;

  const std::string name = base_name.value();
  if (name.size() <= limit) {
    return base_name;
  }

  std::string ext = base_name.Extension();
  if (ext.size() > 24 || ext.size() >= limit) {
    ext.clear();
  }
  size_t stem_limit = limit - ext.size();
  std::string stem = name.substr(0, name.size() - ext.size());
  if (stem.size() > stem_limit) {
    stem.resize(stem_limit);
    // Avoid splitting a multi-byte UTF-8 sequence.
    while (!stem.empty() && (static_cast<unsigned char>(stem.back()) & 0xC0) == 0x80) {
      stem.pop_back();
    }
    if (!stem.empty() && (static_cast<unsigned char>(stem.back()) & 0x80) != 0) {
      stem.pop_back();
    }
  }
  if (stem.empty()) {
    stem = "download";
  }
  return base::FilePath(stem + ext);
}

struct GeneratedDownloadPaths {
  base::FilePath target_path;
  base::FilePath intermediate_path;
};

GeneratedDownloadPaths GenerateUniqueDownloadPathOnPool(
    const GURL& url,
    const std::string& content_disposition,
    const std::string& suggested_filename,
    const std::string& mime_type,
    const base::FilePath& download_dir) {
  if (!base::DirectoryExists(download_dir)) {
    base::CreateDirectory(download_dir);
  }

  base::FilePath generated = net::GenerateFileName(
      url, content_disposition, /*referrer_charset=*/std::string(),
      suggested_filename, mime_type, "download");
  base::FilePath base_name = generated.BaseName();
  if (base_name.empty() || base_name.value() == FILE_PATH_LITERAL(".") ||
      base_name.value() == FILE_PATH_LITERAL("..")) {
    base_name = base::FilePath(FILE_PATH_LITERAL("download"));
  }
  base_name = TruncateFilenameForDir(download_dir, base_name);

  auto& state = GlobalReservedPaths();
  base::AutoLock auto_lock(state.lock);

  auto is_available = [&](const base::FilePath& candidate,
                          const base::FilePath& intermediate) {
    const std::string tk = NormalizePathKey(candidate);
    const std::string ik = NormalizePathKey(intermediate);
    if (state.keys.contains(tk) || state.keys.contains(ik)) {
      return false;
    }
    if (PathOccupiedOnDisk(candidate) || PathOccupiedOnDisk(intermediate)) {
      return false;
    }
    return true;
  };

  auto reserve = [&](const base::FilePath& candidate) -> GeneratedDownloadPaths {
    base::FilePath intermediate = MakeIntermediatePath(candidate);
    state.keys.insert(NormalizePathKey(candidate));
    state.keys.insert(NormalizePathKey(intermediate));
    return {candidate, intermediate};
  };

  base::FilePath candidate = download_dir.Append(base_name);
  if (is_available(candidate, MakeIntermediatePath(candidate))) {
    return reserve(candidate);
  }

  for (int suffix = 1; suffix <= 1000; ++suffix) {
    base::FilePath numbered = download_dir.Append(
        base_name.InsertBeforeExtensionASCII(" (" + base::NumberToString(suffix) +
                                             ")"));
    if (is_available(numbered, MakeIntermediatePath(numbered))) {
      return reserve(numbered);
    }
  }

  base::FilePath fallback = download_dir.Append(
      base_name.InsertBeforeExtensionASCII(
          "-" + base::NumberToString(
                    base::Time::Now().ToDeltaSinceWindowsEpoch().InMicroseconds())));
  return reserve(fallback);
}

// In-process Quarantine Service implementation: ensures macOS
// com.apple.quarantine is ALWAYS set (even when launched outside LaunchServices
// such as CLI runs) and delegates metadata annotation to Chromium's
// quarantine::QuarantineFile on a blocking ThreadPool worker.
class CleanQuarantineService final : public quarantine::mojom::Quarantine {
 public:
  CleanQuarantineService() = default;
  ~CleanQuarantineService() override = default;

  void QuarantineFile(
      const base::FilePath& full_path,
      const GURL& source_url,
      const GURL& referrer_url,
      const std::optional<url::Origin>& request_initiator,
      const std::string& client_guid,
      quarantine::mojom::Quarantine::QuarantineFileCallback callback) override {
    scoped_refptr<base::TaskRunner> reply_runner =
        base::SingleThreadTaskRunner::GetCurrentDefault();
    base::ThreadPool::PostTask(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(
            [](base::FilePath path, GURL source, GURL referrer,
               std::optional<url::Origin> initiator, std::string guid,
               scoped_refptr<base::TaskRunner> runner,
               quarantine::mojom::Quarantine::QuarantineFileCallback cb) {
              EnsureMacQuarantineApplied(path);
              quarantine::QuarantineFile(
                  path, source, referrer, initiator, guid,
                  base::BindOnce(
                      [](scoped_refptr<base::TaskRunner> r,
                         quarantine::mojom::Quarantine::QuarantineFileCallback
                             done,
                         quarantine::mojom::QuarantineFileResult result) {
                        r->PostTask(FROM_HERE,
                                    base::BindOnce(std::move(done), result));
                      },
                      std::move(runner), std::move(cb)));
            },
            full_path, source_url, referrer_url, request_initiator, client_guid,
            std::move(reply_runner), std::move(callback)));
  }
};

void BindQuarantineReceiver(
    mojo::PendingReceiver<quarantine::mojom::Quarantine> receiver) {
  mojo::MakeSelfOwnedReceiver(std::make_unique<CleanQuarantineService>(),
                              std::move(receiver));
}

}  // namespace

CleanDownloadManagerDelegate::CleanDownloadManagerDelegate(
    content::BrowserContext* context)
    : context_(context) {
  if (context_) {
    DelegateRegistry()[context_] = this;
  }
}

CleanDownloadManagerDelegate::~CleanDownloadManagerDelegate() {
  Shutdown();
  if (context_) {
    auto& reg = DelegateRegistry();
    auto it = reg.find(context_);
    if (it != reg.end() && it->second == this) {
      reg.erase(it);
    }
  }
}

// static
CleanDownloadManagerDelegate* CleanDownloadManagerDelegate::FromBrowserContext(
    content::BrowserContext* context) {
  if (!context) {
    return nullptr;
  }
  auto& reg = DelegateRegistry();
  auto it = reg.find(context);
  return it == reg.end() ? nullptr : it->second;
}

// static
base::FilePath CleanDownloadManagerDelegate::GetDefaultDownloadsDirectory(
    content::BrowserContext* context) {
  base::FilePath configured = CleanSettings::Get()->GetDownloadDirectory();
  if (!configured.empty() && configured.IsAbsolute() &&
      !configured.ReferencesParent()) {
    struct stat st;
    if (stat(configured.value().c_str(), &st) == 0 && S_ISDIR(st.st_mode) &&
        access(configured.value().c_str(), W_OK | X_OK) == 0) {
      return configured;
    }
  }
  base::FilePath home;
  if (base::PathService::Get(base::DIR_HOME, &home) && !home.empty()) {
    return home.Append(FILE_PATH_LITERAL("Downloads"));
  }
  if (context && !context->GetPath().empty()) {
    return context->GetPath().Append(FILE_PATH_LITERAL("Downloads"));
  }
  base::FilePath temp_dir;
  if (base::GetTempDir(&temp_dir) && !temp_dir.empty()) {
    return temp_dir;
  }
  return base::FilePath();
}

// static
bool CleanDownloadManagerDelegate::IsDangerousDownloadPath(
    const base::FilePath& path) {
  if (path.empty()) {
    return false;
  }
  const std::string ext = base::ToLowerASCII(path.Extension());
  static const base::NoDestructor<std::set<std::string>> kDangerousExts({
      ".app",       ".pkg",         ".mpkg",         ".dmg",
      ".command",   ".tool",        ".sh",           ".bash",
      ".zsh",       ".csh",         ".ksh",          ".scpt",
      ".scptd",     ".applescript", ".terminal",     ".inetloc",
      ".webloc",    ".workflow",    ".action",       ".jar",
      ".jnlp",      ".mobileconfig", ".prefpane",    ".plugin",
      ".kext",      ".qlgenerator", ".saver",        ".osax",
      ".xpc",       ".dylib",       ".so",           ".py",
      ".rb",        ".pl",          ".js",           ".mjs",
      ".cjs",       ".html",        ".htm",          ".xhtml",
      ".svg",       ".mhtml",       ".appimage",     ".exe",
      ".msi",       ".bat",         ".cmd",          ".vbs",
      ".ps1",       ".hta",         ".iso",          ".img",
      ".sparseimage", ".sparsebundle",
  });
  if (kDangerousExts->contains(ext)) {
    return true;
  }
  struct stat st;
  if (lstat(path.value().c_str(), &st) == 0) {
    if (S_ISLNK(st.st_mode)) {
      return true;
    }
    if (S_ISREG(st.st_mode) && (st.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH))) {
      return true;
    }
  }
  return false;
}

// static
download::QuarantineConnectionCallback
CleanDownloadManagerDelegate::CreateQuarantineConnectionCallback() {
  return base::BindRepeating(&BindQuarantineReceiver);
}

void CleanDownloadManagerDelegate::EnsureAttached() {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (shut_down_ || !context_ || context_->ShutdownStarted()) {
    return;
  }
  if (download_manager_) {
    return;
  }
  content::DownloadManager* dm = context_->GetDownloadManager();
  if (!dm) {
    return;
  }
  download_manager_ = dm;
  download_manager_->AddObserver(this);
  content::DownloadManager::DownloadVector existing;
  download_manager_->GetAllDownloads(&existing);
  for (download::DownloadItem* item : existing) {
    ObserveItem(item);
  }
}

void CleanDownloadManagerDelegate::Shutdown() {
  if (shut_down_) {
    return;
  }
  shut_down_ = true;
  weak_factory_.InvalidateWeakPtrs();

  if (context_) {
    NotifyDownloadsContextWillBeDestroyed(context_);
  }

  for (download::DownloadItem* item : observed_items_) {
    item->RemoveObserver(this);
  }
  observed_items_.clear();
  completed_ids_.clear();

  {
    auto& state = GlobalReservedPaths();
    base::AutoLock auto_lock(state.lock);
    for (const auto& [_, pair] : reserved_paths_by_id_) {
      EraseReservedKeyLocked(state, pair.target_key);
      EraseReservedKeyLocked(state, pair.intermediate_key);
    }
  }
  reserved_paths_by_id_.clear();
  recent_content_downloads_.clear();

  if (download_manager_) {
    // Detach ourselves from DownloadManagerImpl BEFORE this delegate is
    // destroyed so ~BrowserContextImpl() -> DownloadManagerImpl::Shutdown()
    // never dereferences a freed delegate_ pointer.
    download_manager_->SetDelegate(nullptr);
    download_manager_->RemoveObserver(this);
    download_manager_ = nullptr;
  }
}

void CleanDownloadManagerDelegate::GetNextId(
    content::DownloadIdCallback callback) {
  static std::atomic<uint32_t> next_id{download::DownloadItem::kInvalidId + 1};
  std::move(callback).Run(next_id.fetch_add(1, std::memory_order_relaxed));
}

bool CleanDownloadManagerDelegate::DetermineDownloadTarget(
    download::DownloadItem* item,
    download::DownloadTargetCallback* callback) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  EnsureAttached();
  if (shut_down_ || !item) {
    download::DownloadTargetInfo empty;
    std::move(*callback).Run(std::move(empty));
    return true;
  }

  ObserveItem(item);

  // Resuming an interrupted download: reuse its existing target and
  // intermediate paths without re-uniquifying against its own .crdownload file
  // or re-prompting the save panel.
  if (!item->GetTargetFilePath().empty()) {
    base::FilePath target_path = item->GetTargetFilePath();
    base::FilePath intermediate_path =
        (!item->GetFullPath().empty() &&
         item->GetFullPath().DirName() == target_path.DirName())
            ? item->GetFullPath()
            : MakeIntermediatePath(target_path);
    ReservePathForDownload(item->GetId(), target_path, intermediate_path);

    download::DownloadTargetInfo target_info;
    target_info.target_path = target_path;
    target_info.intermediate_path = intermediate_path;
    target_info.display_name = target_path.BaseName();
    target_info.target_disposition =
        download::DownloadItem::TARGET_DISPOSITION_OVERWRITE;
    target_info.danger_type = download::DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS;
    std::move(*callback).Run(std::move(target_info));
    NotifyUI();
    return true;
  }

  // Explicit path chosen by the user (e.g., Save Link As… / Save Image As…).
  if (!item->GetForcedFilePath().empty()) {
    base::FilePath target_path = item->GetForcedFilePath();
    base::FilePath intermediate_path = MakeIntermediatePath(target_path);
    ReservePathForDownload(item->GetId(), target_path, intermediate_path);

    download::DownloadTargetInfo target_info;
    target_info.target_path = target_path;
    target_info.intermediate_path = intermediate_path;
    target_info.display_name = target_path.BaseName();
    target_info.target_disposition =
        download::DownloadItem::TARGET_DISPOSITION_OVERWRITE;
    target_info.danger_type = download::DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS;
    std::move(*callback).Run(std::move(target_info));
    NotifyUI();
    return true;
  }

  const base::FilePath download_dir = GetDefaultDownloadsDirectory(context_);
  const uint32_t download_id = item->GetId();
  // Use a non-WeakPtr reply wrapper so reserved paths are ALWAYS released even
  // if Shutdown() ran while GenerateUniqueDownloadPathOnPool was in flight.
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE,
      {base::MayBlock(), base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN,
       base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&GenerateUniqueDownloadPathOnPool, item->GetURL(),
                     item->GetContentDisposition(),
                     item->GetSuggestedFilename(), item->GetMimeType(),
                     download_dir),
      base::BindOnce(
          [](base::WeakPtr<CleanDownloadManagerDelegate> self,
             uint32_t dl_id,
             download::DownloadTargetCallback cb,
             GeneratedDownloadPaths paths) {
            if (!self || self->shut_down_) {
              ReleasePathPair(paths.target_path, paths.intermediate_path);
              download::DownloadTargetInfo empty;
              std::move(cb).Run(std::move(empty));
              return;
            }
            self->OnDownloadPathGenerated(dl_id, std::move(cb),
                                          paths.target_path,
                                          paths.intermediate_path);
          },
          weak_factory_.GetWeakPtr(), download_id, std::move(*callback)));
  return true;
}

void CleanDownloadManagerDelegate::OnDownloadPathGenerated(
    uint32_t download_id,
    download::DownloadTargetCallback callback,
    const base::FilePath& target_path,
    const base::FilePath& intermediate_path) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (shut_down_ || !download_manager_) {
    ReleasePathPair(target_path, intermediate_path);
    download::DownloadTargetInfo empty;
    std::move(callback).Run(std::move(empty));
    return;
  }

  download::DownloadItem* item = download_manager_->GetDownload(download_id);
  if (!item || item->GetState() != download::DownloadItem::IN_PROGRESS) {
    ReleasePathPair(target_path, intermediate_path);
    download::DownloadTargetInfo empty;
    std::move(callback).Run(std::move(empty));
    return;
  }

  if (CleanSettings::Get()->GetAskWhereToSave()) {
    ReleasePathPair(target_path, intermediate_path);
    content::WebContents* wc =
        content::DownloadItemUtils::GetWebContents(item);
    PromptForDownloadSavePath(
        context_, wc, target_path,
        base::BindOnce(
            [](base::WeakPtr<CleanDownloadManagerDelegate> self,
               uint32_t dl_id,
               download::DownloadTargetCallback cb,
               const base::FilePath& chosen_path) {
              if (!self || self->shut_down_ || !self->download_manager_ ||
                  chosen_path.empty()) {
                download::DownloadTargetInfo empty;
                std::move(cb).Run(std::move(empty));
                return;
              }
              download::DownloadItem* dl =
                  self->download_manager_->GetDownload(dl_id);
              if (!dl || dl->GetState() != download::DownloadItem::IN_PROGRESS) {
                download::DownloadTargetInfo empty;
                std::move(cb).Run(std::move(empty));
                return;
              }
              base::FilePath inter = MakeIntermediatePath(chosen_path);
              self->ReservePathForDownload(dl_id, chosen_path, inter);

              download::DownloadTargetInfo target_info;
              target_info.target_path = chosen_path;
              target_info.intermediate_path = inter;
              target_info.display_name = chosen_path.BaseName();
              target_info.target_disposition =
                  download::DownloadItem::TARGET_DISPOSITION_PROMPT;
              target_info.danger_type =
                  download::DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS;
              std::move(cb).Run(std::move(target_info));
              self->NotifyUI();
            },
            weak_factory_.GetWeakPtr(), download_id, std::move(callback)));
    return;
  }

  // Already inserted in GlobalReservedPaths by GenerateUniqueDownloadPathOnPool.
  ReleaseReservedPath(download_id);
  reserved_paths_by_id_[download_id] = {
      NormalizePathKey(target_path),
      NormalizePathKey(intermediate_path),
  };

  download::DownloadTargetInfo target_info;
  target_info.target_path = target_path;
  target_info.intermediate_path = intermediate_path;
  target_info.display_name = target_path.BaseName();
  target_info.target_disposition =
      download::DownloadItem::TARGET_DISPOSITION_OVERWRITE;
  target_info.danger_type = download::DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS;
  std::move(callback).Run(std::move(target_info));
  NotifyUI();
}

void CleanDownloadManagerDelegate::ReservePathForDownload(
    uint32_t download_id,
    const base::FilePath& target_path,
    const base::FilePath& intermediate_path) {
  ReleaseReservedPath(download_id);
  const std::string tk = NormalizePathKey(target_path);
  const std::string ik = NormalizePathKey(intermediate_path);
  {
    auto& state = GlobalReservedPaths();
    base::AutoLock auto_lock(state.lock);
    state.keys.insert(tk);
    state.keys.insert(ik);
  }
  reserved_paths_by_id_[download_id] = {tk, ik};
}

void CleanDownloadManagerDelegate::ReleaseReservedPath(uint32_t download_id) {
  auto it = reserved_paths_by_id_.find(download_id);
  if (it == reserved_paths_by_id_.end()) {
    return;
  }
  {
    auto& state = GlobalReservedPaths();
    base::AutoLock auto_lock(state.lock);
    EraseReservedKeyLocked(state, it->second.target_key);
    EraseReservedKeyLocked(state, it->second.intermediate_key);
  }
  reserved_paths_by_id_.erase(it);
}

bool CleanDownloadManagerDelegate::ShouldAutomaticallyOpenFile(
    const GURL& url,
    const base::FilePath& path) {
  return false;
}

bool CleanDownloadManagerDelegate::ShouldAutomaticallyOpenFileByPolicy(
    const GURL& url,
    const base::FilePath& path) {
  return false;
}

bool CleanDownloadManagerDelegate::ShouldOpenDownload(
    download::DownloadItem* item,
    content::DownloadOpenDelayedCallback callback) {
  return true;
}

void CleanDownloadManagerDelegate::GetSaveDir(
    content::BrowserContext* browser_context,
    base::FilePath* website_save_dir,
    base::FilePath* download_save_dir) {
  const base::FilePath dir = GetDefaultDownloadsDirectory(browser_context);
  if (website_save_dir) {
    *website_save_dir = dir;
  }
  if (download_save_dir) {
    *download_save_dir = dir;
  }
}

void CleanDownloadManagerDelegate::CheckDownloadAllowed(
    const content::WebContents::Getter& web_contents_getter,
    const GURL& url,
    const std::string& request_method,
    std::optional<url::Origin> request_initiator,
    bool from_download_cross_origin_redirect,
    bool content_initiated,
    const std::string& mime_type,
    std::optional<ui::PageTransition> page_transition,
    content::CheckDownloadAllowedCallback check_download_allowed_cb) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (shut_down_) {
    std::move(check_download_allowed_cb).Run(false);
    return;
  }
  // Always allow explicit user-initiated downloads (e.g. Save Link As…).
  if (!content_initiated) {
    std::move(check_download_allowed_cb).Run(true);
    return;
  }

  // Throttle rapid unprompted drive-by download floods per origin.
  std::string key;
  if (request_initiator.has_value() && !request_initiator->opaque()) {
    key = request_initiator->Serialize();
  } else if (url.is_valid()) {
    key = url.DeprecatedGetOriginAsURL().spec();
  } else {
    key = "unknown";
  }

  const base::TimeTicks now = base::TimeTicks::Now();
  auto& history = recent_content_downloads_[key];
  while (!history.empty() && now - history.front() > kDownloadFloodWindow) {
    history.pop_front();
  }
  if (history.size() >= kMaxContentDownloadsPerWindow) {
    LOG(WARNING) << "TraceShield throttled rapid drive-by download flood from "
                 << key;
    std::move(check_download_allowed_cb).Run(false);
    return;
  }
  history.push_back(now);
  std::move(check_download_allowed_cb).Run(true);
}

download::QuarantineConnectionCallback
CleanDownloadManagerDelegate::GetQuarantineConnectionCallback() {
  return CreateQuarantineConnectionCallback();
}

void CleanDownloadManagerDelegate::OnDownloadCreated(
    content::DownloadManager* manager,
    download::DownloadItem* item) {
  if (shut_down_ || !item) {
    return;
  }
  ObserveItem(item);
  NotifyUI();
}

void CleanDownloadManagerDelegate::ManagerGoingDown(
    content::DownloadManager* manager) {
  Shutdown();
}

void CleanDownloadManagerDelegate::OnDownloadUpdated(
    download::DownloadItem* download) {
  if (shut_down_ || !download) {
    return;
  }
  const auto state = download->GetState();
  if (state != download::DownloadItem::IN_PROGRESS) {
    ReleaseReservedPath(download->GetId());
    if (!download->IsTransient() &&
        state == download::DownloadItem::COMPLETE &&
        completed_ids_.insert(download->GetId()).second) {
      has_unseen_completion_ = true;
    }
  }
  NotifyUI();
}

void CleanDownloadManagerDelegate::OnDownloadRemoved(
    download::DownloadItem* download) {
  if (!download) {
    return;
  }
  ReleaseReservedPath(download->GetId());
  completed_ids_.erase(download->GetId());
  UnobserveItem(download);
  if (!shut_down_) {
    NotifyUI();
  }
}

void CleanDownloadManagerDelegate::OnDownloadDestroyed(
    download::DownloadItem* download) {
  if (!download) {
    return;
  }
  ReleaseReservedPath(download->GetId());
  completed_ids_.erase(download->GetId());
  UnobserveItem(download);
}

void CleanDownloadManagerDelegate::ObserveItem(download::DownloadItem* item) {
  if (!item || observed_items_.contains(item)) {
    return;
  }
  item->AddObserver(this);
  observed_items_.insert(item);
}

void CleanDownloadManagerDelegate::UnobserveItem(download::DownloadItem* item) {
  if (!item) {
    return;
  }
  auto it = observed_items_.find(item);
  if (it != observed_items_.end()) {
    item->RemoveObserver(this);
    observed_items_.erase(it);
  }
}

void CleanDownloadManagerDelegate::NotifyUI() {
  if (shut_down_ || !context_) {
    return;
  }
  NotifyDownloadsChanged(context_);
  for (CleanWindow* win : CleanWindow::windows()) {
    if (win && win->browser_context() == context_) {
      win->OnDownloadsChanged();
    }
  }
}

std::vector<DownloadSnapshot> CleanDownloadManagerDelegate::GetSnapshots()
    const {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  std::vector<DownloadSnapshot> out;
  if (shut_down_ || !download_manager_) {
    return out;
  }
  content::DownloadManager::DownloadVector items;
  download_manager_->GetAllDownloads(&items);
  out.reserve(items.size());
  for (download::DownloadItem* item : items) {
    if (!item || item->IsTransient()) {
      continue;
    }
    DownloadSnapshot s;
    s.id = item->GetId();
    base::FilePath report_name = item->GetFileNameToReportUser();
    if (report_name.empty()) {
      report_name = item->GetTargetFilePath().BaseName();
    }
    s.filename = report_name.empty() ? "Downloading…" : report_name.value();
    s.url = item->GetURL();
    s.target_path = item->GetTargetFilePath();
    if (s.target_path.empty()) {
      s.target_path = item->GetFullPath();
    }
    s.received_bytes = item->GetReceivedBytes();
    s.total_bytes = item->GetTotalBytes();
    s.speed_bytes_per_sec = item->CurrentSpeed();
    s.percent = item->PercentComplete();
    s.state = item->GetState();
    s.interrupt_reason = item->GetLastReason();
    s.is_paused = item->IsPaused();
    s.can_resume = item->CanResume();
    s.is_dangerous = IsDangerousDownloadPath(s.target_path);
    s.start_time = item->GetStartTime();
    out.push_back(std::move(s));
  }
  std::sort(out.begin(), out.end(),
            [](const DownloadSnapshot& a, const DownloadSnapshot& b) {
              if (a.start_time != b.start_time) {
                return a.start_time > b.start_time;
              }
              return a.id > b.id;
            });
  return out;
}

DownloadsSummary CleanDownloadManagerDelegate::GetSummary() const {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  DownloadsSummary sum;
  sum.has_unseen_completion = has_unseen_completion_;
  if (shut_down_ || !download_manager_) {
    return sum;
  }
  content::DownloadManager::DownloadVector items;
  download_manager_->GetAllDownloads(&items);
  int64_t known_received = 0;
  int64_t known_total = 0;
  bool any_indeterminate = false;
  for (download::DownloadItem* item : items) {
    if (!item || item->IsTransient()) {
      continue;
    }
    ++sum.total_count;
    if (item->GetState() == download::DownloadItem::IN_PROGRESS) {
      ++sum.active_count;
      if (item->GetTotalBytes() > 0) {
        known_received += std::clamp<int64_t>(item->GetReceivedBytes(), 0,
                                              item->GetTotalBytes());
        known_total += item->GetTotalBytes();
      } else {
        any_indeterminate = true;
      }
    }
  }
  if (sum.active_count == 0) {
    sum.active_progress = -2.0;
  } else if (known_total > 0 && !any_indeterminate) {
    sum.active_progress =
        std::clamp(static_cast<double>(known_received) /
                       static_cast<double>(known_total),
                   0.0, 1.0);
  } else {
    sum.active_progress = -1.0;
  }
  return sum;
}

void CleanDownloadManagerDelegate::MarkCompletionsSeen(bool notify_ui) {
  if (!has_unseen_completion_) {
    return;
  }
  has_unseen_completion_ = false;
  if (notify_ui) {
    NotifyUI();
  } else if (!shut_down_ && context_) {
    for (CleanWindow* win : CleanWindow::windows()) {
      if (win && win->browser_context() == context_) {
        win->OnDownloadsChanged();
      }
    }
  }
}

void CleanDownloadManagerDelegate::PauseDownload(uint32_t id) {
  if (shut_down_ || !download_manager_) {
    return;
  }
  if (download::DownloadItem* item = download_manager_->GetDownload(id)) {
    if (item->GetState() == download::DownloadItem::IN_PROGRESS &&
        !item->IsPaused()) {
      item->Pause();
    }
  }
}

void CleanDownloadManagerDelegate::ResumeDownload(uint32_t id) {
  if (shut_down_ || !download_manager_) {
    return;
  }
  if (download::DownloadItem* item = download_manager_->GetDownload(id)) {
    if (item->CanResume()) {
      item->Resume(/*user_resume=*/true);
    }
  }
}

void CleanDownloadManagerDelegate::CancelDownload(uint32_t id) {
  if (shut_down_ || !download_manager_) {
    return;
  }
  if (download::DownloadItem* item = download_manager_->GetDownload(id)) {
    if (item->GetState() == download::DownloadItem::IN_PROGRESS) {
      item->Cancel(/*user_cancel=*/true);
    }
  }
}

void CleanDownloadManagerDelegate::RemoveDownload(uint32_t id) {
  if (shut_down_ || !download_manager_) {
    return;
  }
  if (download::DownloadItem* item = download_manager_->GetDownload(id)) {
    if (item->GetState() != download::DownloadItem::IN_PROGRESS) {
      item->Remove();
    }
  }
}

void CleanDownloadManagerDelegate::ClearFinishedDownloads() {
  if (shut_down_ || !download_manager_) {
    return;
  }
  content::DownloadManager::DownloadVector items;
  download_manager_->GetAllDownloads(&items);
  std::vector<download::DownloadItem*> to_remove;
  for (download::DownloadItem* item : items) {
    if (item && !item->IsTransient() &&
        item->GetState() != download::DownloadItem::IN_PROGRESS) {
      to_remove.push_back(item);
    }
  }
  for (download::DownloadItem* item : to_remove) {
    item->Remove();
  }
  has_unseen_completion_ = false;
  NotifyUI();
}

}  // namespace clean_engine
