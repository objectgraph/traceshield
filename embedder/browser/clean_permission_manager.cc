#include "traceshield/browser/clean_permission_manager.h"

#include <utility>
#include <vector>

#include "base/functional/callback.h"
#include "content/public/browser/permission_descriptor_util.h"
#include "content/public/browser/permission_request_description.h"
#include "third_party/blink/public/common/permissions/permission_utils.h"
#include "third_party/blink/public/mojom/permissions/permission_status.mojom.h"

namespace clean_engine {

namespace {

blink::mojom::PermissionStatus StatusForDescriptor(
    const blink::mojom::PermissionDescriptorPtr& descriptor) {
  auto type = blink::MaybePermissionDescriptorToPermissionType(descriptor);
  // Allow sanitized clipboard writes (user-gesture Copy / Share buttons like
  // Wordle Share or code-block Copy). Keep clipboard reads and all sensitive
  // hardware/location/notification permissions strictly denied.
  if (type.has_value() &&
      *type == blink::PermissionType::CLIPBOARD_SANITIZED_WRITE) {
    return blink::mojom::PermissionStatus::GRANTED;
  }
  return blink::mojom::PermissionStatus::DENIED;
}

}  // namespace

CleanPermissionManager::CleanPermissionManager() = default;
CleanPermissionManager::~CleanPermissionManager() = default;

void CleanPermissionManager::RequestPermissionsFromCurrentDocument(
    content::RenderFrameHost* render_frame_host,
    const content::PermissionRequestDescription& request_description,
    base::OnceCallback<void(const std::vector<content::PermissionResult>&)>
        callback) {
  std::vector<content::PermissionResult> results;
  results.reserve(request_description.permissions.size());
  for (const auto& descriptor : request_description.permissions) {
    results.emplace_back(StatusForDescriptor(descriptor));
  }
  std::move(callback).Run(results);
}

blink::mojom::PermissionStatus CleanPermissionManager::GetPermissionStatus(
    const blink::mojom::PermissionDescriptorPtr& permission,
    const GURL& requesting_origin,
    const GURL& embedding_origin) {
  return StatusForDescriptor(permission);
}

content::PermissionResult
CleanPermissionManager::GetPermissionResultForOriginWithoutContext(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    const url::Origin& requesting_origin,
    const url::Origin& embedding_origin) {
  return content::PermissionResult(StatusForDescriptor(permission_descriptor));
}

content::PermissionResult
CleanPermissionManager::GetPermissionResultForCurrentDocument(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    content::RenderFrameHost* render_frame_host,
    bool should_include_device_status) {
  return content::PermissionResult(StatusForDescriptor(permission_descriptor));
}

content::PermissionResult CleanPermissionManager::GetPermissionResultForWorker(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    content::RenderProcessHost* render_process_host,
    const GURL& worker_origin) {
  return content::PermissionResult(StatusForDescriptor(permission_descriptor));
}

void CleanPermissionManager::ResetPermission(blink::PermissionType permission,
                                             const GURL& requesting_origin,
                                             const GURL& embedding_origin) {}

}  // namespace clean_engine
