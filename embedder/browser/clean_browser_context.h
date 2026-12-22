#ifndef CLEAN_ENGINE_BROWSER_CLEAN_BROWSER_CONTEXT_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_BROWSER_CONTEXT_H_

#include <memory>

#include "base/files/file_path.h"
#include "content/public/browser/browser_context.h"

class SimpleFactoryKey;

namespace client_hints {
class InMemoryClientHintsControllerDelegate;
}

namespace clean_engine {

class CleanDownloadManagerDelegate;
class CleanPermissionManager;

class CleanBrowserContext : public content::BrowserContext {
 public:
  explicit CleanBrowserContext(bool off_the_record);
  CleanBrowserContext(const CleanBrowserContext&) = delete;
  CleanBrowserContext& operator=(const CleanBrowserContext&) = delete;
  ~CleanBrowserContext() override;

  // content::BrowserContext:
  base::FilePath GetPath() const override;
  std::unique_ptr<content::ZoomLevelDelegate> CreateZoomLevelDelegate(
      const base::FilePath& partition_path) override;
  bool IsOffTheRecord() override;
  content::DownloadManagerDelegate* GetDownloadManagerDelegate() override;
  content::BrowserPluginGuestManager* GetGuestManager() override;
  storage::SpecialStoragePolicy* GetSpecialStoragePolicy() override;
  content::PlatformNotificationService* GetPlatformNotificationService()
      override;
  content::PushMessagingService* GetPushMessagingService() override;
  content::StorageNotificationService* GetStorageNotificationService() override;
  content::SSLHostStateDelegate* GetSSLHostStateDelegate() override;
  content::PermissionControllerDelegate* GetPermissionControllerDelegate()
      override;
  content::ClientHintsControllerDelegate* GetClientHintsControllerDelegate()
      override;
  content::BackgroundFetchDelegate* GetBackgroundFetchDelegate() override;
  content::BackgroundSyncController* GetBackgroundSyncController() override;
  content::BrowsingDataRemoverDelegate* GetBrowsingDataRemoverDelegate()
      override;

 private:
  const bool off_the_record_;
  base::FilePath path_;
  std::unique_ptr<SimpleFactoryKey> key_;
  std::unique_ptr<CleanDownloadManagerDelegate> download_manager_delegate_;
  std::unique_ptr<CleanPermissionManager> permission_manager_;
  std::unique_ptr<content::PlatformNotificationService>
      platform_notification_service_;
  std::unique_ptr<client_hints::InMemoryClientHintsControllerDelegate>
      client_hints_delegate_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_BROWSER_CONTEXT_H_
