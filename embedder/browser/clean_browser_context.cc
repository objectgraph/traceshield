#include "traceshield/browser/clean_browser_context.h"

#include <memory>

#include "traceshield/app/paths_mac.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_permission_manager.h"
#include "base/functional/bind.h"
#include "components/client_hints/browser/in_memory_client_hints_controller_delegate.h"
#include "components/keyed_service/content/browser_context_dependency_manager.h"
#include "components/keyed_service/core/simple_dependency_manager.h"
#include "components/keyed_service/core/simple_factory_key.h"
#include "components/keyed_service/core/simple_key_map.h"
#include "content/public/browser/zoom_level_delegate.h"

namespace clean_engine {

CleanBrowserContext::CleanBrowserContext(bool off_the_record)
    : off_the_record_(off_the_record), path_(GetUserDataDirectory()) {
  key_ = std::make_unique<SimpleFactoryKey>(path_, off_the_record_);
  SimpleKeyMap::GetInstance()->Associate(this, key_.get());
  BrowserContextDependencyManager::GetInstance()->CreateBrowserContextServices(
      this);
}

CleanBrowserContext::~CleanBrowserContext() {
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
  return nullptr;
}

content::BrowserPluginGuestManager* CleanBrowserContext::GetGuestManager() {
  return nullptr;
}

storage::SpecialStoragePolicy* CleanBrowserContext::GetSpecialStoragePolicy() {
  return nullptr;
}

content::PlatformNotificationService*
CleanBrowserContext::GetPlatformNotificationService() {
  return nullptr;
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

content::ReduceAcceptLanguageControllerDelegate*
CleanBrowserContext::GetReduceAcceptLanguageControllerDelegate() {
  return nullptr;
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
