#include "traceshield/browser/clean_media_mac.h"

#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/functional/callback.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/time/time.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/media_capture_devices.h"
#include "content/public/browser/web_contents.h"
#include "third_party/blink/public/mojom/mediastream/media_stream.mojom.h"
#include "traceshield/browser/clean_site_permissions.h"
#include "traceshield/browser/clean_window.h"

namespace clean_engine {

namespace {

class CleanMediaStreamUI final : public content::MediaStreamUI {
 public:
  gfx::NativeViewId OnStarted(
      base::RepeatingClosure stop,
      SourceCallback source,
      const std::string& label,
      std::vector<content::DesktopMediaID> screen_capture_ids,
      StateChangeCallback state_change) override {
    return 0;
  }
  void OnDeviceStoppedForSourceChange(
      const std::string& label,
      const content::DesktopMediaID& old_media_id,
      const content::DesktopMediaID& new_media_id,
      bool captured_surface_control_active) override {}
  void OnDeviceStopped(const std::string& label,
                       const content::DesktopMediaID& media_id) override {}
};

struct PendingMediaRequest {
  base::WeakPtr<content::WebContents> web_contents;
  content::MediaStreamRequest request;
  content::MediaResponseCallback callback;
  bool want_audio = false;
  bool want_video = false;
  bool off_the_record = false;
  int device_retry_count = 0;

  PendingMediaRequest(base::WeakPtr<content::WebContents> wc,
                      const content::MediaStreamRequest& req,
                      content::MediaResponseCallback cb,
                      bool audio,
                      bool video,
                      bool otr)
      : web_contents(std::move(wc)),
        request(req),
        callback(std::move(cb)),
        want_audio(audio),
        want_video(video),
        off_the_record(otr) {}
};

void FinishWithError(std::unique_ptr<PendingMediaRequest> pending,
                     blink::mojom::MediaStreamRequestResult error) {
  if (pending && pending->callback) {
    std::move(pending->callback)
        .Run(blink::mojom::StreamDevicesSet(), error, nullptr);
  }
}

std::optional<blink::MediaStreamDevice> PickDevice(
    const blink::MediaStreamDevices& available,
    const std::vector<std::string>& requested_ids) {
  if (available.empty()) {
    return std::nullopt;
  }
  for (const std::string& id : requested_ids) {
    if (id.empty()) {
      continue;
    }
    for (const blink::MediaStreamDevice& dev : available) {
      if (dev.id == id) {
        return dev;
      }
    }
  }
  return available.front();
}

void ResolveCaptureDevices(std::unique_ptr<PendingMediaRequest> pending) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!pending || !pending->web_contents) {
    FinishWithError(std::move(pending),
                    blink::mojom::MediaStreamRequestResult::INVALID_STATE);
    return;
  }

  auto* devices_mgr = content::MediaCaptureDevices::GetInstance();
  const blink::MediaStreamDevices& audio_list =
      pending->want_audio ? devices_mgr->GetAudioCaptureDevices()
                          : blink::MediaStreamDevices();
  const blink::MediaStreamDevices& video_list =
      pending->want_video ? devices_mgr->GetVideoCaptureDevices()
                          : blink::MediaStreamDevices();

  const bool missing_audio = pending->want_audio && audio_list.empty();
  const bool missing_video = pending->want_video && video_list.empty();
  if ((missing_audio || missing_video) && pending->device_retry_count < 6) {
    ++pending->device_retry_count;
    content::GetUIThreadTaskRunner({})->PostDelayedTask(
        FROM_HERE, base::BindOnce(&ResolveCaptureDevices, std::move(pending)),
        base::Milliseconds(150));
    return;
  }

  blink::mojom::StreamDevicesSet devices_set;
  auto stream_devices = blink::mojom::StreamDevices::New();

  if (pending->want_audio) {
    auto picked =
        PickDevice(audio_list, pending->request.requested_audio_device_ids);
    if (picked.has_value()) {
      stream_devices->audio_device = *picked;
    }
  }
  if (pending->want_video) {
    auto picked =
        PickDevice(video_list, pending->request.requested_video_device_ids);
    if (picked.has_value()) {
      stream_devices->video_device = *picked;
    }
  }

  if (!stream_devices->audio_device.has_value() &&
      !stream_devices->video_device.has_value()) {
    FinishWithError(std::move(pending),
                    blink::mojom::MediaStreamRequestResult::NO_HARDWARE);
    return;
  }

  devices_set.stream_devices.push_back(std::move(stream_devices));
  std::move(pending->callback)
      .Run(devices_set, blink::mojom::MediaStreamRequestResult::OK,
           std::make_unique<CleanMediaStreamUI>());
}

void CheckMacOSVideoPermission(std::unique_ptr<PendingMediaRequest> pending);

void CheckMacOSAudioPermission(std::unique_ptr<PendingMediaRequest> pending) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!pending->want_audio) {
    CheckMacOSVideoPermission(std::move(pending));
    return;
  }

  AVAuthorizationStatus status =
      [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
  if (status == AVAuthorizationStatusAuthorized) {
    CheckMacOSVideoPermission(std::move(pending));
    return;
  }
  if (status == AVAuthorizationStatusDenied ||
      status == AVAuthorizationStatusRestricted) {
    FinishWithError(
        std::move(pending),
        blink::mojom::MediaStreamRequestResult::PERMISSION_DENIED_BY_SYSTEM);
    return;
  }

  __block std::unique_ptr<PendingMediaRequest> held = std::move(pending);
  [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                           completionHandler:^(BOOL granted) {
                             content::GetUIThreadTaskRunner({})->PostTask(
                                 FROM_HERE,
                                 base::BindOnce(
                                     [](std::unique_ptr<PendingMediaRequest> p,
                                        bool ok) {
                                       if (!p || !p->web_contents) {
                                         FinishWithError(
                                             std::move(p),
                                             blink::mojom::
                                                 MediaStreamRequestResult::
                                                     INVALID_STATE);
                                         return;
                                       }
                                       if (!ok) {
                                         FinishWithError(
                                             std::move(p),
                                             blink::mojom::
                                                 MediaStreamRequestResult::
                                                     PERMISSION_DENIED_BY_SYSTEM);
                                         return;
                                       }
                                       CheckMacOSVideoPermission(std::move(p));
                                     },
                                     std::move(held), granted == YES));
                           }];
}

void CheckMacOSVideoPermission(std::unique_ptr<PendingMediaRequest> pending) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!pending->want_video) {
    ResolveCaptureDevices(std::move(pending));
    return;
  }

  AVAuthorizationStatus status =
      [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
  if (status == AVAuthorizationStatusAuthorized) {
    ResolveCaptureDevices(std::move(pending));
    return;
  }
  if (status == AVAuthorizationStatusDenied ||
      status == AVAuthorizationStatusRestricted) {
    FinishWithError(
        std::move(pending),
        blink::mojom::MediaStreamRequestResult::PERMISSION_DENIED_BY_SYSTEM);
    return;
  }

  __block std::unique_ptr<PendingMediaRequest> held = std::move(pending);
  [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                           completionHandler:^(BOOL granted) {
                             content::GetUIThreadTaskRunner({})->PostTask(
                                 FROM_HERE,
                                 base::BindOnce(
                                     [](std::unique_ptr<PendingMediaRequest> p,
                                        bool ok) {
                                       if (!ok) {
                                         FinishWithError(
                                             std::move(p),
                                             blink::mojom::
                                                 MediaStreamRequestResult::
                                                     PERMISSION_DENIED_BY_SYSTEM);
                                         return;
                                       }
                                       ResolveCaptureDevices(std::move(p));
                                     },
                                     std::move(held), granted == YES));
                           }];
}

void ShowSitePermissionPrompt(std::unique_ptr<PendingMediaRequest> pending,
                              bool ask_audio,
                              bool ask_video) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!pending || !pending->web_contents) {
    FinishWithError(std::move(pending),
                    blink::mojom::MediaStreamRequestResult::INVALID_STATE);
    return;
  }

  std::string host = pending->request.url_origin.host();
  if (host.empty()) {
    host = pending->request.security_origin.spec();
  }
  NSString* host_ns = base::SysUTF8ToNSString(host);

  NSString* what = nil;
  if (ask_audio && ask_video) {
    what = @"Microphone and Camera";
  } else if (ask_audio) {
    what = @"Microphone";
  } else {
    what = @"Camera";
  }

  NSAlert* alert = [[NSAlert alloc] init];
  alert.alertStyle = NSAlertStyleInformational;
  alert.messageText =
      [NSString stringWithFormat:@"“%@” wants to use your %@", host_ns, what];
  alert.informativeText =
      pending->off_the_record
          ? @"Access applies to this Incognito session only and will be forgotten when you close Incognito."
          : @"You can change or revoke Microphone and Camera permissions for this site anytime from the Shield button.";
  [alert addButtonWithTitle:@"Allow"];
  [alert addButtonWithTitle:@"Deny"];

  NSButton* remember_box = nil;
  if (!pending->off_the_record) {
    remember_box =
        [NSButton checkboxWithTitle:@"Remember my decision for this site"
                             target:nil
                             action:nil];
    remember_box.state = NSControlStateValueOn;
    alert.accessoryView = remember_box;
  }

  // Only prompt on the NSWindow that actually hosts this visible tab; never
  // fall back to NSApp.keyWindow (prevents background tabs or cross-profile
  // tabs from spoofing a permission sheet onto another window).
  NSView* web_view = pending->web_contents->GetNativeView().GetNativeNSView();
  NSWindow* host_window = web_view ? web_view.window : nil;
  if (!host_window) {
    FinishWithError(std::move(pending),
                    blink::mojom::MediaStreamRequestResult::PERMISSION_DENIED);
    return;
  }

  auto handle_response = [remember_box, ask_audio, ask_video](
                             std::unique_ptr<PendingMediaRequest> p,
                             NSModalResponse resp) {
    // Ignore aborted/stopped sheets (e.g. window closed while prompt was open)
    // and tabs that already closed so we never persist a spurious kDeny or
    // resurrect an Incognito permission after ClearAll(true).
    if (!p || !p->web_contents ||
        (resp != NSAlertFirstButtonReturn &&
         resp != NSAlertSecondButtonReturn)) {
      FinishWithError(std::move(p),
                      blink::mojom::MediaStreamRequestResult::INVALID_STATE);
      return;
    }

    const bool allow = (resp == NSAlertFirstButtonReturn);
    const bool persist =
        !p->off_the_record && remember_box &&
        remember_box.state == NSControlStateValueOn;
    const PermissionDecision decision =
        allow ? PermissionDecision::kAllow : PermissionDecision::kDeny;

    auto* store = CleanSitePermissions::Get();
    if (ask_audio) {
      store->SetDecision(p->request.url_origin,
                         MediaPermissionKind::kMicrophone, decision,
                         p->off_the_record, persist);
    }
    if (ask_video) {
      store->SetDecision(p->request.url_origin, MediaPermissionKind::kCamera,
                         decision, p->off_the_record, persist);
    }

    if (CleanWindow* win =
            CleanWindow::FromWebContents(p->web_contents.get())) {
      win->OnSitePermissionsChanged();
    }

    if (!allow) {
      FinishWithError(
          std::move(p),
          blink::mojom::MediaStreamRequestResult::PERMISSION_DENIED);
      return;
    }
    CheckMacOSAudioPermission(std::move(p));
  };

  __block std::unique_ptr<PendingMediaRequest> held = std::move(pending);
  [alert beginSheetModalForWindow:host_window
                completionHandler:^(NSModalResponse resp) {
                  handle_response(std::move(held), resp);
                }];
}

}  // namespace

void HandleMediaAccessPermissionMac(content::WebContents* web_contents,
                                    const content::MediaStreamRequest& request,
                                    content::MediaResponseCallback callback) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);

  const bool want_audio =
      request.audio_type ==
      blink::mojom::MediaStreamType::DEVICE_AUDIO_CAPTURE;
  const bool want_video =
      request.video_type ==
      blink::mojom::MediaStreamType::DEVICE_VIDEO_CAPTURE;

  if (!web_contents || (!want_audio && !want_video)) {
    std::move(callback).Run(
        blink::mojom::StreamDevicesSet(),
        blink::mojom::MediaStreamRequestResult::NOT_SUPPORTED, nullptr);
    return;
  }

  if (base::CommandLine::ForCurrentProcess()->HasSwitch("deny-media-prompts")) {
    std::move(callback).Run(
        blink::mojom::StreamDevicesSet(),
        blink::mojom::MediaStreamRequestResult::PERMISSION_DENIED, nullptr);
    return;
  }

  // Warm up Chromium's capture device monitor now so devices are ready by the
  // time the user approves the prompt.
  auto* devices_mgr = content::MediaCaptureDevices::GetInstance();
  if (want_audio) {
    devices_mgr->GetAudioCaptureDevices();
  }
  if (want_video) {
    devices_mgr->GetVideoCaptureDevices();
  }

  const bool otr = web_contents->GetBrowserContext() &&
                   web_contents->GetBrowserContext()->IsOffTheRecord();
  auto* store = CleanSitePermissions::Get();

  const PermissionDecision mic_decision =
      want_audio ? store->GetDecision(request.url_origin,
                                      MediaPermissionKind::kMicrophone, otr)
                 : PermissionDecision::kAllow;
  const PermissionDecision cam_decision =
      want_video ? store->GetDecision(request.url_origin,
                                      MediaPermissionKind::kCamera, otr)
                 : PermissionDecision::kAllow;

  if (mic_decision == PermissionDecision::kDeny ||
      cam_decision == PermissionDecision::kDeny) {
    std::move(callback).Run(
        blink::mojom::StreamDevicesSet(),
        blink::mojom::MediaStreamRequestResult::PERMISSION_DENIED, nullptr);
    return;
  }

  auto pending = std::make_unique<PendingMediaRequest>(
      web_contents->GetWeakPtr(), request, std::move(callback), want_audio,
      want_video, otr);

  const bool ask_audio =
      want_audio && mic_decision == PermissionDecision::kAsk;
  const bool ask_video =
      want_video && cam_decision == PermissionDecision::kAsk;

  if (!ask_audio && !ask_video) {
    CheckMacOSAudioPermission(std::move(pending));
    return;
  }

  ShowSitePermissionPrompt(std::move(pending), ask_audio, ask_video);
}

}  // namespace clean_engine
