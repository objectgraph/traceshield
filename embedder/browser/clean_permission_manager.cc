#include "traceshield/browser/clean_permission_manager.h"

#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/functional/callback.h"
#include "content/public/browser/permission_descriptor_util.h"
#include "content/public/browser/permission_request_description.h"
#include "content/public/browser/render_frame_host.h"
#include "third_party/blink/public/common/permissions/permission_utils.h"
#include "third_party/blink/public/mojom/permissions/permission_status.mojom.h"
#include "traceshield/browser/clean_site_permissions.h"
#include "url/origin.h"

namespace clean_engine {

namespace {

blink::mojom::PermissionStatus StatusForDescriptorAndOrigin(
    const blink::mojom::PermissionDescriptorPtr& descriptor,
    const url::Origin& origin,
    bool off_the_record) {
  auto type = blink::MaybePermissionDescriptorToPermissionType(descriptor);
  if (!type.has_value()) {
    return blink::mojom::PermissionStatus::DENIED;
  }

  // Allow sanitized clipboard writes (user-gesture Copy / Share buttons).
  if (*type == blink::PermissionType::CLIPBOARD_SANITIZED_WRITE) {
    return blink::mojom::PermissionStatus::GRANTED;
  }

  // Per-site user-prompted Microphone & Camera permissions (denied in headless
  // audit runs via --deny-media-prompts).
  if (*type == blink::PermissionType::AUDIO_CAPTURE ||
      *type == blink::PermissionType::VIDEO_CAPTURE) {
    if (base::CommandLine::ForCurrentProcess()->HasSwitch(
            "deny-media-prompts")) {
      return blink::mojom::PermissionStatus::DENIED;
    }
    const MediaPermissionKind kind =
        (*type == blink::PermissionType::AUDIO_CAPTURE)
            ? MediaPermissionKind::kMicrophone
            : MediaPermissionKind::kCamera;
    switch (CleanSitePermissions::Get()->GetDecision(origin, kind,
                                                     off_the_record)) {
      case PermissionDecision::kAllow:
        return blink::mojom::PermissionStatus::GRANTED;
      case PermissionDecision::kDeny:
        return blink::mojom::PermissionStatus::DENIED;
      case PermissionDecision::kAsk:
        return blink::mojom::PermissionStatus::ASK;
    }
  }

  // Report standard "default"/"prompt" status for notifications on queries
  // (matching real desktop Chrome instead of headless-Chrome universal
  // "denied"), while RequestPermissionsFromCurrentDocument() still resolves
  // ASK -> DENIED silently and GetPlatformNotificationService() stays null.
  if (*type == blink::PermissionType::NOTIFICATIONS &&
      !base::CommandLine::ForCurrentProcess()->HasSwitch(
          "deny-media-prompts")) {
    return blink::mojom::PermissionStatus::ASK;
  }

  // Keep geolocation, MIDI, sensors, clipboard read, etc. strictly denied.
  return blink::mojom::PermissionStatus::DENIED;
}

}  // namespace

CleanPermissionManager::CleanPermissionManager(bool off_the_record)
    : off_the_record_(off_the_record) {}
CleanPermissionManager::~CleanPermissionManager() = default;

void CleanPermissionManager::RequestPermissionsFromCurrentDocument(
    content::RenderFrameHost* render_frame_host,
    const content::PermissionRequestDescription& request_description,
    base::OnceCallback<void(const std::vector<content::PermissionResult>&)>
        callback) {
  url::Origin origin = render_frame_host
                           ? render_frame_host->GetLastCommittedOrigin()
                           : url::Origin();
  std::vector<content::PermissionResult> results;
  results.reserve(request_description.permissions.size());
  for (const auto& descriptor : request_description.permissions) {
    auto status =
        StatusForDescriptorAndOrigin(descriptor, origin, off_the_record_);
    // Non-media ASK requests aren't prompted here; resolve them as DENIED.
    if (status == blink::mojom::PermissionStatus::ASK) {
      status = blink::mojom::PermissionStatus::DENIED;
    }
    results.emplace_back(status);
  }
  std::move(callback).Run(results);
}

blink::mojom::PermissionStatus CleanPermissionManager::GetPermissionStatus(
    const blink::mojom::PermissionDescriptorPtr& permission,
    const GURL& requesting_origin,
    const GURL& embedding_origin) {
  return StatusForDescriptorAndOrigin(
      permission, url::Origin::Create(requesting_origin), off_the_record_);
}

content::PermissionResult
CleanPermissionManager::GetPermissionResultForOriginWithoutContext(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    const url::Origin& requesting_origin,
    const url::Origin& embedding_origin) {
  return content::PermissionResult(StatusForDescriptorAndOrigin(
      permission_descriptor, requesting_origin, off_the_record_));
}

content::PermissionResult
CleanPermissionManager::GetPermissionResultForCurrentDocument(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    content::RenderFrameHost* render_frame_host,
    bool should_include_device_status) {
  url::Origin origin = render_frame_host
                           ? render_frame_host->GetLastCommittedOrigin()
                           : url::Origin();
  return content::PermissionResult(StatusForDescriptorAndOrigin(
      permission_descriptor, origin, off_the_record_));
}

content::PermissionResult CleanPermissionManager::GetPermissionResultForWorker(
    const blink::mojom::PermissionDescriptorPtr& permission_descriptor,
    content::RenderProcessHost* render_process_host,
    const GURL& worker_origin) {
  return content::PermissionResult(StatusForDescriptorAndOrigin(
      permission_descriptor, url::Origin::Create(worker_origin),
      off_the_record_));
}

void CleanPermissionManager::ResetPermission(blink::PermissionType permission,
                                             const GURL& requesting_origin,
                                             const GURL& embedding_origin) {
  if (permission == blink::PermissionType::AUDIO_CAPTURE) {
    CleanSitePermissions::Get()->SetDecision(
        url::Origin::Create(requesting_origin),
        MediaPermissionKind::kMicrophone, PermissionDecision::kAsk,
        off_the_record_, /*persist=*/true);
  } else if (permission == blink::PermissionType::VIDEO_CAPTURE) {
    CleanSitePermissions::Get()->SetDecision(
        url::Origin::Create(requesting_origin), MediaPermissionKind::kCamera,
        PermissionDecision::kAsk, off_the_record_, /*persist=*/true);
  }
}

}  // namespace clean_engine
