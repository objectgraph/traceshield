#ifndef CLEAN_ENGINE_BROWSER_CLEAN_MEDIA_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_MEDIA_MAC_H_

#include "content/public/browser/media_stream_request.h"

namespace content {
class WebContents;
}

namespace clean_engine {

// Handles getUserMedia() microphone & camera permission prompts on macOS:
//  1. Checks local per-origin decisions (CleanSitePermissions).
//  2. Prompts the user via a native macOS sheet when undecided.
//  3. Requests macOS AVFoundation TCC access if not yet determined.
//  4. Resolves requested audio/video capture devices and invokes `callback`.
void HandleMediaAccessPermissionMac(content::WebContents* web_contents,
                                    const content::MediaStreamRequest& request,
                                    content::MediaResponseCallback callback);

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_MEDIA_MAC_H_
