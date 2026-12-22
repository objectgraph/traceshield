#ifndef CLEAN_ENGINE_BROWSER_CLEAN_DOWNLOADS_UI_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_DOWNLOADS_UI_MAC_H_

#include "base/files/file_path.h"
#include "base/functional/callback.h"

#ifdef __OBJC__
@class NSButton;
@class NSViewController;
#endif

namespace content {
class BrowserContext;
class WebContents;
}

namespace clean_engine {

#ifdef __OBJC__
// Creates the toolbar Downloads button with a live circular progress ring.
NSButton* CreateDownloadsToolbarButton(id target, SEL action);

// Updates the toolbar Downloads button's progress ring, icon, and tooltip from
// |context|'s CleanDownloadManagerDelegate.
void UpdateDownloadsToolbarButton(NSButton* button,
                                  content::BrowserContext* context);

// Creates an NSViewController suitable for embedding inside an NSPopover
// anchored to a browser window's Downloads toolbar button.
NSViewController* CreateDownloadsPopoverController(
    content::BrowserContext* context);

// Refreshes an existing Downloads popover controller (and marks completions seen).
void RefreshDownloadsPopoverController(NSViewController* controller);
#endif

// Opens (or brings to front) the standalone Downloads window (Option+Cmd+L).
void ShowDownloadsWindow(content::BrowserContext* context);

// Shows a queued, profile-isolated native macOS Save panel sheet for a download
// (never uses nested runModal and never crosses Normal/Incognito windows).
// Invokes |callback| with the chosen path, or empty path if cancelled.
void PromptForDownloadSavePath(
    content::BrowserContext* context,
    content::WebContents* web_contents,
    const base::FilePath& suggested_path,
    base::OnceCallback<void(const base::FilePath&)> callback);

// Ensures macOS com.apple.quarantine xattr is applied on |path| (even when
// TraceShield is launched outside LaunchServices). Safe to call on a worker
// thread.
void EnsureMacQuarantineApplied(const base::FilePath& path);

// Called by CleanDownloadManagerDelegate whenever downloads update.
void NotifyDownloadsChanged(content::BrowserContext* context);

// Called before a BrowserContext is destroyed (e.g., last Incognito window
// closes) so all Downloads UI and active/queued save panels for that context
// are wiped/dismissed immediately.
void NotifyDownloadsContextWillBeDestroyed(content::BrowserContext* context);

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_DOWNLOADS_UI_MAC_H_
