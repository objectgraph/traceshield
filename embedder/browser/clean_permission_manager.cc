#include "traceshield/browser/clean_permission_manager.h"

#include <utility>
#include <vector>

#include "base/functional/callback.h"
#include "content/public/browser/permission_descriptor_util.h"
#include "content/public/browser/permission_request_description.h"
#include "third_party/blink/public/mojom/permissions/permission_status.mojom.h"

namespace clean_engine {

CleanPermissionManager::CleanPermissionManager() = default;
CleanPermissionManager::~CleanPermissionManager() = default;

void CleanPermissionManager::RequestPermissionsFromCurrentDocument(
    content::RenderFrameHost* render_frame_host,
    const content::PermissionRequestDescription& request_description,
    base::OnceCallback<void(const std::vector<content::PermissionResult>&)>
        callback) {
  std::move(callback).Run(std::vector<content::PermissionResult>(
      request_description.permissions.size(),
      content::PermissionResult(blink::mojom::PermissionStatus::DENIED)));
}

blink::mojom::PermissionStatus CleanPermissionManager::GetPermissionStatus(
    const blink::mojom::PermissionDescriptorPtr& permission,
    const GURL& requesting_origin,
    const GURL& embedding_origin) {
  return blink::mojom::PermissionStatus::DENIED;
}

content::PermissionResult
CleanPermissionManager::GetPermissionResultForOriginWithoutContext(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    const url::Origin& requesting_origin,
    const url::Origin& embedding_origin) {
  return content::PermissionResult(blink::mojom::PermissionStatus::DENIED);
}

content::PermissionResult
CleanPermissionManager::GetPermissionResultForCurrentDocument(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    content::RenderFrameHost* render_frame_host,
    bool should_include_device_status) {
  return content::PermissionResult(blink::mojom::PermissionStatus::DENIED);
}

content::PermissionResult CleanPermissionManager::GetPermissionResultForWorker(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    content::RenderProcessHost* render_process_host,
    const GURL& worker_origin) {
  return content::PermissionResult(blink::mojom::PermissionStatus::DENIED);
}

void CleanPermissionManager::ResetPermission(blink::PermissionType permission,
                                             const GURL& requesting_origin,
                                             const GURL& embedding_origin) {}

}  // namespace clean_engine
