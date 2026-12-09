#ifndef CLEAN_ENGINE_BROWSER_CLEAN_APPLICATION_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_APPLICATION_MAC_H_

#ifdef __OBJC__
#import <Cocoa/Cocoa.h>

#include "base/mac/scoped_sending_event.h"
#include "base/message_loop/message_pump_apple.h"

@interface CleanCrApplication
    : NSApplication <CrAppProtocol, CrAppControlProtocol>
- (BOOL)isHandlingSendEvent;
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent;
- (IBAction)newDocument:(id)sender;
- (IBAction)newIncognitoWindow:(id)sender;
- (IBAction)clearBrowsingData:(id)sender;
- (IBAction)newTab:(id)sender;
- (IBAction)closeCurrentTab:(id)sender;
- (IBAction)selectNextTab:(id)sender;
- (IBAction)selectPreviousTab:(id)sender;
- (IBAction)focusAddressBar:(id)sender;
- (IBAction)reloadPage:(id)sender;
- (IBAction)hardReloadPage:(id)sender;
- (IBAction)stopLoading:(id)sender;
- (IBAction)navigateBack:(id)sender;
- (IBAction)navigateForward:(id)sender;
- (IBAction)zoomIn:(id)sender;
- (IBAction)zoomOut:(id)sender;
- (IBAction)resetZoom:(id)sender;
- (IBAction)showAboutPanel:(id)sender;
- (IBAction)checkForUpdates:(id)sender;
- (IBAction)toggleBookmark:(id)sender;
- (IBAction)toggleBookmarksBar:(id)sender;
- (IBAction)openBookmarkFromMenu:(id)sender;
- (IBAction)togglePinActiveTab:(id)sender;
@end
#endif  // __OBJC__

namespace clean_engine {
void RegisterCleanCrApp();
}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_APPLICATION_MAC_H_
