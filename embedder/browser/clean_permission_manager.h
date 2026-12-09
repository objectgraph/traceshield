#ifndef CLEAN_ENGINE_BROWSER_CLEAN_PERMISSION_MANAGER_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_PERMISSION_MANAGER_H_

#include <vector>

#include "base/functional/callback_forward.h"
#include "content/public/browser/permission_controller_delegate.h"
#include "content/public/browser/permission_result.h"

namespace blink {
enum class PermissionType;
}

namespace clean_engine {

// Deny-by-default permission controller delegate. Unconditionally rejects all
// sensitive Web Platform permission queries and requests (geolocation, camera,
// microphone, notifications, MIDI, sensors, clipboard, etc.).
class CleanPermissionManager : public content::PermissionControllerDelegate {
 public:
  explicit CleanPermissionManager(bool off_the_record);
  CleanPermissionManager(const CleanPermissionManager&) = delete;
  CleanPermissionManager& operator=(const CleanPermissionManager&) = delete;
  ~CleanPermissionManager() override;

  // content::PermissionControllerDelegate:
  void RequestPermissionsFromCurrentDocument(
      content::RenderFrameHost* render_frame_host,
      const content::PermissionRequestDescription& request_description,
      base::OnceCallback<void(const std::vector<content::PermissionResult>&)>
          callback) override;
  blink::mojom::PermissionStatus GetPermissionStatus(
      const blink::mojom::PermissionDescriptorPtr& permission,
      const GURL& requesting_origin,
      const GURL& embedding_origin) override;
  content::PermissionResult GetPermissionResultForOriginWithoutContext(
      const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
      const url::Origin& requesting_origin,
      const url::Origin& embedding_origin) override;
  content::PermissionResult GetPermissionResultForCurrentDocument(
      const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
      content::RenderFrameHost* render_frame_host,
      bool should_include_device_status) override;
  content::PermissionResult GetPermissionResultForWorker(
      const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
      content::RenderProcessHost* render_process_host,
      const GURL& worker_origin) override;
  void ResetPermission(blink::PermissionType permission,
                       const GURL& requesting_origin,
                       const GURL& embedding_origin) override;

 private:
  bool off_the_record_ = false;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_PERMISSION_MANAGER_H_
