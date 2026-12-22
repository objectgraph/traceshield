#include "traceshield/browser/clean_browser_context.h"

#include <memory>

#include "traceshield/app/paths_mac.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_download_manager_delegate.h"
#include "traceshield/browser/clean_downloads_ui_mac.h"
#include "traceshield/browser/clean_permission_manager.h"
#include "traceshield/browser/clean_storage_inspector_mac.h"
#include "base/functional/bind.h"
#include "base/functional/callback.h"
#include "components/client_hints/browser/in_memory_client_hints_controller_delegate.h"
#include "components/keyed_service/content/browser_context_dependency_manager.h"
#include "components/keyed_service/core/simple_dependency_manager.h"
#include "components/keyed_service/core/simple_factory_key.h"
#include "components/keyed_service/core/simple_key_map.h"
#include "content/public/browser/platform_notification_service.h"
#include "content/public/browser/zoom_level_delegate.h"

namespace clean_engine {

namespace {

// Minimal no-op PlatformNotificationService so BlinkNotificationServiceImpl
// queries CleanPermissionManager (making Notification.permission === "default"
// match navigator.permissions.query({name: "notifications"}) === "prompt")
// while never displaying any desktop notifications.
class CleanPlatformNotificationService final
    : public content::PlatformNotificationService {
 public:
  void DisplayNotification(
      const std::string& notification_id,
      const GURL& origin,
      const GURL& document_url,
      const blink::PlatformNotificationData& notification_data,
      const blink::NotificationResources& notification_resources) override {}
  void DisplayPersistentNotification(
      const std::string& notification_id,
      const GURL& service_worker_origin,
      const GURL& origin,
      const blink::PlatformNotificationData& notification_data,
      const blink::NotificationResources& notification_resources) override {}
  void CloseNotification(const std::string& notification_id) override {}
  void ClosePersistentNotification(
      const std::string& notification_id) override {}
  void GetDisplayedNotifications(
      DisplayedNotificationsCallback callback) override {
    std::move(callback).Run({}, /*supports_synchronization=*/false);
  }
  void GetDisplayedNotificationsForOrigin(
      const GURL& origin,
      DisplayedNotificationsCallback callback) override {
    std::move(callback).Run({}, /*supports_synchronization=*/false);
  }
  void ScheduleTrigger(base::Time timestamp) override {}
  base::Time ReadNextTriggerTimestamp() override { return base::Time::Max(); }
  int64_t ReadNextPersistentNotificationId() override { return ++next_id_; }
  void RecordNotificationUkmEvent(
      const content::NotificationDatabaseData& data) override {}

 private:
  int64_t next_id_ = 0;
};

}  // namespace

CleanBrowserContext::CleanBrowserContext(bool off_the_record)
    : off_the_record_(off_the_record), path_(GetUserDataDirectory()) {
  key_ = std::make_unique<SimpleFactoryKey>(path_, off_the_record_);
  SimpleKeyMap::GetInstance()->Associate(this, key_.get());
  BrowserContextDependencyManager::GetInstance()->CreateBrowserContextServices(
      this);
}

CleanBrowserContext::~CleanBrowserContext() {
  NotifyStorageInspectorContextWillBeDestroyed(this);
  NotifyDownloadsContextWillBeDestroyed(this);
  if (download_manager_delegate_) {
    download_manager_delegate_->Shutdown();
    download_manager_delegate_.reset();
  }
  NotifyWillBeDestroyed();
  DependencyManager::PerformInterlockedTwoPhaseShutdown(
      BrowserContextDependencyManager::GetInstance(), this,
      SimpleDependencyManager::GetInstance(), key_.get());
  SimpleKeyMap::GetInstance()->Dissociate(this);
  ShutdownStoragePartitions();
}

base::FilePath CleanBrowserContext::GetPath() const {
  return path_;
}

std::unique_ptr<content::ZoomLevelDelegate>
CleanBrowserContext::CreateZoomLevelDelegate(const base::FilePath&) {
  return nullptr;
}

bool CleanBrowserContext::IsOffTheRecord() {
  return off_the_record_;
}

content::DownloadManagerDelegate*
CleanBrowserContext::GetDownloadManagerDelegate() {
  if (!download_manager_delegate_) {
    download_manager_delegate_ =
        std::make_unique<CleanDownloadManagerDelegate>(this);
    download_manager_delegate_->EnsureAttached();
  }
  return download_manager_delegate_.get();
}

content::BrowserPluginGuestManager* CleanBrowserContext::GetGuestManager() {
  return nullptr;
}

storage::SpecialStoragePolicy* CleanBrowserContext::GetSpecialStoragePolicy() {
  return nullptr;
}

content::PlatformNotificationService*
CleanBrowserContext::GetPlatformNotificationService() {
  if (!platform_notification_service_) {
    platform_notification_service_ =
        std::make_unique<CleanPlatformNotificationService>();
  }
  return platform_notification_service_.get();
}

content::PushMessagingService* CleanBrowserContext::GetPushMessagingService() {
  return nullptr;
}

content::StorageNotificationService*
CleanBrowserContext::GetStorageNotificationService() {
  return nullptr;
}

content::SSLHostStateDelegate* CleanBrowserContext::GetSSLHostStateDelegate() {
  return nullptr;
}

content::PermissionControllerDelegate*
CleanBrowserContext::GetPermissionControllerDelegate() {
  if (!permission_manager_) {
    permission_manager_ =
        std::make_unique<CleanPermissionManager>(off_the_record_);
  }
  return permission_manager_.get();
}

content::ClientHintsControllerDelegate*
CleanBrowserContext::GetClientHintsControllerDelegate() {
  if (!client_hints_delegate_) {
    client_hints_delegate_ =
        std::make_unique<client_hints::InMemoryClientHintsControllerDelegate>(
            /*network_quality_tracker=*/nullptr,
            base::BindRepeating([](const GURL&) { return true; }),
            CleanContentBrowserClient::Get()->GetUserAgentMetadata());
  }
  return client_hints_delegate_.get();
}

content::BackgroundFetchDelegate*
CleanBrowserContext::GetBackgroundFetchDelegate() {
  return nullptr;
}

content::BackgroundSyncController*
CleanBrowserContext::GetBackgroundSyncController() {
  return nullptr;
}

content::BrowsingDataRemoverDelegate*
CleanBrowserContext::GetBrowsingDataRemoverDelegate() {
  return nullptr;
}

}  // namespace clean_engine
