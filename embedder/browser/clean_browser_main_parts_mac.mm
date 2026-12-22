#include "traceshield/browser/clean_bookmarks.h"
#include "traceshield/browser/clean_browser_main_parts.h"
#include "traceshield/browser/clean_updater_mac.h"

#import <Cocoa/Cocoa.h>
#include <dispatch/dispatch.h>
#include <signal.h>

#include "base/strings/sys_string_conversions.h"

@interface CleanBookmarksMenuDelegate : NSObject <NSMenuDelegate>
@end

@implementation CleanBookmarksMenuDelegate

- (void)menuNeedsUpdate:(NSMenu*)menu {
  [menu removeAllItems];

  NSMenuItem* bookmark_tab =
      [[NSMenuItem alloc] initWithTitle:@"Bookmark This Tab"
                                 action:@selector(toggleBookmark:)
                          keyEquivalent:@"d"];
  [menu addItem:bookmark_tab];

  bool bar_visible = clean_engine::CleanBookmarksStore::Get()->IsBarVisible();
  NSMenuItem* toggle_bar = [[NSMenuItem alloc]
      initWithTitle:bar_visible ? @"Hide Bookmarks Bar" : @"Show Bookmarks Bar"
             action:@selector(toggleBookmarksBar:)
      keyEquivalent:@"B"];
  toggle_bar.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:toggle_bar];

  NSMenuItem* manage_bm = [[NSMenuItem alloc]
      initWithTitle:@"Manage Bookmarks…"
             action:@selector(showBookmarksManager:)
      keyEquivalent:@"b"];
  manage_bm.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagOption;
  [menu addItem:manage_bm];

  auto* store = clean_engine::CleanBookmarksStore::Get();
  const auto& folders = store->folders();
  const auto& items = store->items();
  if (!folders.empty() || !items.empty()) {
    [menu addItem:[NSMenuItem separatorItem]];
    // Folders as submenus first
    for (const auto& folder : folders) {
      NSString* fname = base::SysUTF8ToNSString(folder);
      NSMenuItem* fItem =
          [[NSMenuItem alloc] initWithTitle:fname
                                     action:nil
                              keyEquivalent:@""];
      fItem.image = [NSImage imageWithSystemSymbolName:@"folder.fill"
                              accessibilityDescription:@"Folder"];
      NSMenu* sub = [[NSMenu alloc] initWithTitle:fname];
      bool any = false;
      for (size_t i = 0; i < items.size(); ++i) {
        if (items[i].folder != folder) {
          continue;
        }
        any = true;
        NSString* title = base::SysUTF16ToNSString(items[i].title);
        NSMenuItem* entry =
            [[NSMenuItem alloc] initWithTitle:title
                                       action:@selector(openBookmarkFromMenu:)
                                keyEquivalent:@""];
        entry.tag = static_cast<NSInteger>(i);
        entry.toolTip = base::SysUTF8ToNSString(items[i].url.spec());
        [sub addItem:entry];
      }
      if (!any) {
        NSMenuItem* empty = [[NSMenuItem alloc] initWithTitle:@"(Empty)"
                                                       action:nil
                                                keyEquivalent:@""];
        empty.enabled = NO;
        [sub addItem:empty];
      }
      fItem.submenu = sub;
      [menu addItem:fItem];
    }
    // Top-level Bookmarks Bar items
    for (size_t i = 0; i < items.size(); ++i) {
      if (!items[i].folder.empty()) {
        continue;
      }
      NSString* title = base::SysUTF16ToNSString(items[i].title);
      NSMenuItem* entry =
          [[NSMenuItem alloc] initWithTitle:title
                                     action:@selector(openBookmarkFromMenu:)
                              keyEquivalent:@""];
      entry.tag = static_cast<NSInteger>(i);
      entry.toolTip = base::SysUTF8ToNSString(items[i].url.spec());
      [menu addItem:entry];
    }
  }
}

@end

namespace clean_engine {

namespace {

NSMenuItem* CreateMenuItem(NSString* title,
                           SEL action,
                           NSString* key_equivalent) {
  return [[NSMenuItem alloc] initWithTitle:title
                                    action:action
                             keyEquivalent:key_equivalent];
}

NSMenu* BuildAppMenu() {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  [menu addItem:CreateMenuItem(@"About TraceShield", @selector(showAboutPanel:),
                               @"")];
  [menu addItem:CreateMenuItem(@"Check for Updates…",
                               @selector(checkForUpdates:), @"")];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Settings…", @selector(showSettings:), @",")];
  [menu addItem:[NSMenuItem separatorItem]];
  NSMenuItem* storage_item = CreateMenuItem(
      @"Cookies & Storage…", @selector(showStorageInspector:), @"i");
  storage_item.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagOption;
  [menu addItem:storage_item];
  NSMenuItem* clear_item = CreateMenuItem(
      @"Clear Browsing Data…", @selector(clearBrowsingData:), @"\b");
  clear_item.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:clear_item];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Hide TraceShield", @selector(hide:), @"h")];
  NSMenuItem* hide_others =
      CreateMenuItem(@"Hide Others", @selector(hideOtherApplications:), @"h");
  hide_others.keyEquivalentModifierMask =
      NSEventModifierFlagOption | NSEventModifierFlagCommand;
  [menu addItem:hide_others];
  [menu addItem:CreateMenuItem(@"Show All", @selector(unhideAllApplications:),
                               @"")];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Quit TraceShield", @selector(terminate:),
                               @"q")];
  return menu;
}

NSMenu* BuildFileMenu() {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"File"];
  [menu addItem:CreateMenuItem(@"New Tab", @selector(newTab:), @"t")];
  [menu addItem:CreateMenuItem(@"New Window", @selector(newDocument:), @"n")];
  NSMenuItem* incognito_item = CreateMenuItem(
      @"New Incognito Window", @selector(newIncognitoWindow:), @"N");
  incognito_item.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:incognito_item];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Open Location…", @selector(focusAddressBar:),
                               @"l")];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Save as PDF…", @selector(saveDocument:), @"s")];
  [menu addItem:CreateMenuItem(@"Print…", @selector(printDocument:), @"p")];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Close Tab", @selector(closeCurrentTab:),
                               @"w")];
  NSMenuItem* close_win =
      CreateMenuItem(@"Close Window", @selector(performClose:), @"W");
  close_win.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:close_win];
  return menu;
}

NSMenu* BuildEditMenu() {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Edit"];
  [menu addItem:CreateMenuItem(@"Undo", @selector(undo:), @"z")];
  [menu addItem:CreateMenuItem(@"Redo", @selector(redo:), @"Z")];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Cut", @selector(cut:), @"x")];
  [menu addItem:CreateMenuItem(@"Copy", @selector(copy:), @"c")];
  [menu addItem:CreateMenuItem(@"Paste", @selector(paste:), @"v")];
  [menu addItem:CreateMenuItem(@"Select All", @selector(selectAll:), @"a")];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Find…", @selector(findInPage:), @"f")];
  [menu addItem:CreateMenuItem(@"Find Next", @selector(findNext:), @"g")];
  NSMenuItem* find_prev =
      CreateMenuItem(@"Find Previous", @selector(findPrevious:), @"G");
  find_prev.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:find_prev];
  return menu;
}

NSMenu* BuildViewMenu() {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"View"];
  [menu addItem:CreateMenuItem(@"Stop", @selector(stopLoading:), @".")];
  [menu addItem:CreateMenuItem(@"Reload This Page", @selector(reloadPage:),
                               @"r")];
  NSMenuItem* hard_reload = CreateMenuItem(
      @"Force Reload This Page", @selector(hardReloadPage:), @"R");
  hard_reload.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:hard_reload];
  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Actual Size", @selector(resetZoom:), @"0")];
  [menu addItem:CreateMenuItem(@"Zoom In", @selector(zoomIn:), @"+")];
  [menu addItem:CreateMenuItem(@"Zoom Out", @selector(zoomOut:), @"-")];
  [menu addItem:[NSMenuItem separatorItem]];
  NSMenuItem* fullscreen_item = CreateMenuItem(
      @"Enter Full Screen", @selector(toggleFullScreen:), @"f");
  fullscreen_item.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagControl;
  [menu addItem:fullscreen_item];
  return menu;
}

NSMenu* BuildBookmarksMenu() {
  static CleanBookmarksMenuDelegate* delegate = nil;
  if (!delegate) {
    delegate = [[CleanBookmarksMenuDelegate alloc] init];
  }
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Bookmarks"];
  menu.delegate = delegate;
  [delegate menuNeedsUpdate:menu];
  return menu;
}

NSMenu* BuildHistoryMenu() {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"History"];
  [menu addItem:CreateMenuItem(@"Back", @selector(navigateBack:), @"[")];
  [menu addItem:CreateMenuItem(@"Forward", @selector(navigateForward:), @"]")];
  return menu;
}

NSMenu* BuildWindowMenu() {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Window"];
  NSMenuItem* next_tab =
      CreateMenuItem(@"Next Tab", @selector(selectNextTab:), @"}");
  next_tab.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:next_tab];

  NSMenuItem* prev_tab =
      CreateMenuItem(@"Previous Tab", @selector(selectPreviousTab:), @"{");
  prev_tab.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift;
  [menu addItem:prev_tab];

  [menu addItem:CreateMenuItem(@"Pin / Unpin Tab",
                               @selector(togglePinActiveTab:), @"")];
  [menu addItem:CreateMenuItem(@"Move Tab to New Window",
                               @selector(moveActiveTabToNewWindow:), @"")];

  [menu addItem:[NSMenuItem separatorItem]];
  NSMenuItem* downloads_item =
      CreateMenuItem(@"Downloads", @selector(showDownloads:), @"l");
  downloads_item.keyEquivalentModifierMask =
      NSEventModifierFlagCommand | NSEventModifierFlagOption;
  [menu addItem:downloads_item];

  [menu addItem:[NSMenuItem separatorItem]];
  [menu addItem:CreateMenuItem(@"Minimize", @selector(performMiniaturize:),
                               @"m")];
  [menu addItem:CreateMenuItem(@"Zoom", @selector(performZoom:), @"")];
  [menu addItem:CreateMenuItem(@"Bring All To Front",
                               @selector(arrangeInFront:), @"")];
  return menu;
}

NSMenu* BuildMainMenu() {
  NSMenu* main_menu = [[NSMenu alloc] initWithTitle:@""];
  using Builder = NSMenu* (*)();
  // Intentionally omits Debug / Developer Tools menu.
  static const Builder kBuilders[] = {
      &BuildAppMenu,     &BuildFileMenu,    &BuildEditMenu,
      &BuildViewMenu,    &BuildHistoryMenu, &BuildBookmarksMenu,
      &BuildWindowMenu};
  for (auto* builder : kBuilders) {
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@""
                                                  action:nullptr
                                           keyEquivalent:@""];
    item.submenu = builder();
    [main_menu addItem:item];
  }
  return main_menu;
}

}  // namespace

void CleanBrowserMainParts::PreCreateMainMessageLoop() {
  [NSApplication.sharedApplication setMainMenu:BuildMainMenu()];
  CleanUpdater::InitializeIfAutoCheckEnabled();

  // Handle SIGTERM gracefully so Chromium flushes encrypted SQLite cookies and
  // HTTP cache metadata cleanly on system logout or automated shutdown.
  signal(SIGTERM, SIG_IGN);
  static dispatch_source_t sigterm_source = nullptr;
  if (!sigterm_source) {
    sigterm_source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,
                                            SIGTERM, 0,
                                            dispatch_get_main_queue());
    dispatch_source_set_event_handler(sigterm_source, ^{
      dispatch_source_cancel(sigterm_source);
      [NSApplication.sharedApplication terminate:nil];
    });
    dispatch_resume(sigterm_source);
  }
}

}  // namespace clean_engine
