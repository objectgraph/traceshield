#include "traceshield/browser/clean_application_mac.h"

#include "base/auto_reset.h"
#include "base/check.h"
#include "base/observer_list.h"
#include "traceshield/browser/clean_about_mac.h"
#include "traceshield/browser/clean_bookmarks_manager_mac.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_downloads_ui_mac.h"
#include "traceshield/browser/clean_settings.h"
#include "traceshield/browser/clean_settings_mac.h"
#include "traceshield/browser/clean_site_permissions.h"
#include "traceshield/browser/clean_storage_inspector_mac.h"
#include "traceshield/browser/clean_updater_mac.h"
#include "traceshield/browser/clean_window.h"
#include "content/public/browser/native_event_processor_mac.h"
#include "content/public/browser/native_event_processor_observer_mac.h"
#include "content/public/common/url_constants.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"

@interface CleanCrApplication () <NativeEventProcessor>
@end

@implementation CleanCrApplication {
  base::ObserverList<content::NativeEventProcessorObserver>::Unchecked
      _observers;
  BOOL _handlingSendEvent;
}

- (BOOL)isHandlingSendEvent {
  return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent*)event {
  base::AutoReset<BOOL> scoper(&_handlingSendEvent, YES);
  content::ScopedNotifyNativeEventProcessorObserver scopedObserverNotifier(
      &_observers, event);
  [super sendEvent:event];
}

- (void)terminate:(id)sender {
  // Unwind Chromium's RunLoop cleanly instead of AppKit's abrupt exit(0) so
  // BrowserMainLoop flushes encrypted SQLite cookies and HTTP cache metadata
  // cleanly to disk on ⌘Q, Sparkle restart, or SIGTERM.
  const BOOL had_modal = (NSApp.modalWindow != nil);
  if (had_modal) {
    [NSApp abortModal];
  }
  for (NSWindow* w in [NSApp.windows copy]) {
    if (!w.isSheet) {
      for (NSWindow* sheet in [w.sheets copy]) {
        [w endSheet:sheet returnCode:NSModalResponseAbort];
      }
      [w orderOut:nil];
    }
  }
  if (had_modal) {
    dispatch_async(dispatch_get_main_queue(), ^{
      clean_engine::CleanWindow::RequestShutdown();
    });
  } else {
    clean_engine::CleanWindow::RequestShutdown();
  }
}

- (IBAction)newDocument:(id)sender {
  auto* client = clean_engine::CleanContentBrowserClient::Get();
  if (client && client->browser_context()) {
    GURL start_url(url::kAboutBlankURL);
    std::string homepage = clean_engine::CleanSettings::Get()->GetHomepageURL();
    if (!homepage.empty()) {
      GURL home_url(homepage);
      if (home_url.is_valid() && home_url.SchemeIsHTTPOrHTTPS()) {
        start_url = std::move(home_url);
      }
    }
    clean_engine::CleanWindow::CreateNewWindow(
        client->browser_context(), start_url, nullptr, gfx::Size());
  }
}

- (IBAction)newIncognitoWindow:(id)sender {
  auto* client = clean_engine::CleanContentBrowserClient::Get();
  if (client && client->off_the_record_browser_context()) {
    clean_engine::CleanWindow::CreateNewWindow(
        client->off_the_record_browser_context(), GURL(url::kAboutBlankURL),
        nullptr, gfx::Size());
  }
}

- (IBAction)clearBrowsingData:(id)sender {
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Clear All Browsing Data?";
  alert.informativeText =
      @"This permanently deletes all local cookies, cached files, LocalStorage, "
      @"IndexedDB, and Service Workers stored by TraceShield on this Mac.";
  alert.alertStyle = NSAlertStyleWarning;
  NSButton* clear_btn = [alert addButtonWithTitle:@"Clear All Data"];
  if (@available(macOS 11.0, *)) {
    clear_btn.hasDestructiveAction = YES;
  }
  [alert addButtonWithTitle:@"Cancel"];

  if ([alert runModal] != NSAlertFirstButtonReturn) {
    return;
  }

  // Always clear persistent on-disk data AND any active Incognito session
  // (without lazily creating an OTR context when none exists).
  auto* client = clean_engine::CleanContentBrowserClient::Get();
  clean_engine::CleanWindow* active = clean_engine::CleanWindow::ActiveWindow();
  bool cleared_normal = false;
  bool cleared_otr = false;
  if (active) {
    active->ClearAllBrowsingData();
    if (active->is_incognito()) {
      cleared_otr = true;
    } else {
      cleared_normal = true;
    }
  }
  if (client) {
    if (!cleared_normal && client->browser_context()) {
      clean_engine::CleanSitePermissions::Get()->ClearAll(
          /*off_the_record=*/false);
      clean_engine::CleanWindow::ClearAllDataForContext(
          client->browser_context(), base::OnceClosure());
    }
    if (!cleared_otr && client->existing_off_the_record_browser_context()) {
      clean_engine::CleanSitePermissions::Get()->ClearAll(
          /*off_the_record=*/true);
      clean_engine::CleanWindow::ClearAllDataForContext(
          client->existing_off_the_record_browser_context(),
          base::OnceClosure());
    }
  }
  for (clean_engine::CleanWindow* w : clean_engine::CleanWindow::windows()) {
    if (w) {
      w->OnSitePermissionsChanged();
    }
  }
}

- (IBAction)newTab:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->AddNewBlankTab();
  } else {
    [self newDocument:sender];
  }
}

- (IBAction)closeCurrentTab:(id)sender {
  if (NSApp.modalWindow) {
    return;
  }
  NSWindow* keyWin = NSApp.keyWindow;
  if (keyWin && (keyWin.attachedSheet || keyWin.isSheet)) {
    return;
  }
  if (clean_engine::CleanWindow* win =
          clean_engine::CleanWindow::KeyBrowserWindow()) {
    win->CloseActiveTab();
    return;
  }
  if (keyWin) {
    [keyWin performClose:sender];
  }
}

- (IBAction)selectNextTab:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->SelectNextTab();
  }
}

- (IBAction)selectPreviousTab:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->SelectPreviousTab();
  }
}

- (IBAction)focusAddressBar:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->FocusAddressBar();
  }
}

- (IBAction)reloadPage:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->Reload();
  }
}

- (IBAction)hardReloadPage:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->ReloadBypassingCache();
  }
}

- (IBAction)stopLoading:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->Stop();
  }
}

- (IBAction)navigateBack:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->GoBackOrForward(-1);
  }
}

- (IBAction)navigateForward:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->GoBackOrForward(1);
  }
}

- (IBAction)zoomIn:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->ZoomIn();
  }
}

- (IBAction)zoomOut:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->ZoomOut();
  }
}

- (IBAction)resetZoom:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->ResetZoom();
  }
}

- (IBAction)showAboutPanel:(id)sender {
  clean_engine::ShowAboutTraceShieldPanel();
}

- (IBAction)checkForUpdates:(id)sender {
  clean_engine::CleanUpdater::CheckForUpdates();
}

- (IBAction)showSettings:(id)sender {
  clean_engine::ShowSettingsWindow();
}

- (IBAction)showStorageInspector:(id)sender {
  content::BrowserContext* ctx = nullptr;
  std::string host;
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    ctx = win->browser_context();
    host = win->CurrentHost();
  }
  clean_engine::ShowStorageInspectorWindow(ctx, host);
}

- (IBAction)showBookmarksManager:(id)sender {
  clean_engine::ShowBookmarksManagerWindow(
      clean_engine::CleanWindow::ActiveWindow());
}

- (IBAction)showDownloads:(id)sender {
  content::BrowserContext* ctx = nullptr;
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    ctx = win->browser_context();
  }
  clean_engine::ShowDownloadsWindow(ctx);
}

- (IBAction)toggleBookmark:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->ToggleBookmarkForActiveTab();
  }
}

- (IBAction)toggleBookmarksBar:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->ToggleBookmarksBar();
  }
}

- (IBAction)openBookmarkFromMenu:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0) {
    if (clean_engine::CleanWindow* win =
            clean_engine::CleanWindow::ActiveWindow()) {
      win->OpenBookmark(static_cast<size_t>(idx), /*new_tab=*/false);
    }
  }
}

- (IBAction)togglePinActiveTab:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->TogglePinActiveTab();
  }
}

- (IBAction)moveActiveTabToNewWindow:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->MoveActiveTabToNewWindow();
  }
}

- (IBAction)findInPage:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->ShowFindBar();
  }
}

- (IBAction)findNext:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->FindNext();
  }
}

- (IBAction)findPrevious:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->FindPrevious();
  }
}

- (IBAction)saveDocument:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->SaveActivePdf();
  }
}

- (IBAction)printDocument:(id)sender {
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->PrintActivePdf();
  }
}

- (void)addNativeEventProcessorObserver:
    (content::NativeEventProcessorObserver*)observer {
  _observers.AddObserver(observer);
}

- (void)removeNativeEventProcessorObserver:
    (content::NativeEventProcessorObserver*)observer {
  _observers.RemoveObserver(observer);
}

@end

namespace clean_engine {

void RegisterCleanCrApp() {
  [CleanCrApplication sharedApplication];
  CHECK([NSApp isKindOfClass:[CleanCrApplication class]]);
}

}  // namespace clean_engine
