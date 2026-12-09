#include "traceshield/browser/clean_bookmarks.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_window.h"

#import <Cocoa/Cocoa.h>

#include <algorithm>
#include <map>
#include <memory>
#include <string>

#import "base/apple/foundation_util.h"
#include "base/check_op.h"
#include "base/memory/raw_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "components/input/native_web_keyboard_event.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "skia/ext/skia_utils_mac.h"
#include "third_party/blink/public/common/context_menu_data/edit_flags.h"
#include "ui/display/screen.h"
#include "ui/gfx/native_ui_types.h"

@interface CleanShieldPopoverController : NSViewController
- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner;
- (void)refresh;
@end

@implementation CleanShieldPopoverController {
  raw_ptr<clean_engine::CleanWindow> _owner;
  NSTextField* __strong _hostLabel;
  NSSwitch* __strong _siteSwitch;
  NSSwitch* __strong _globalSwitch;
  NSSwitch* __strong _micSwitch;
  NSSwitch* __strong _camSwitch;
  NSTextField* __strong _statsLabel;
  NSTextView* __strong _logView;
  NSButton* __strong _clearSiteBtn;
}

- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    _owner = owner;
  }
  return self;
}

- (void)loadView {
  constexpr CGFloat kWidth = 340;
  constexpr CGFloat kHeight = 420;
  NSView* root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kWidth, kHeight)];

  NSTextField* title = [NSTextField labelWithString:@"TraceShield"];
  title.font = [NSFont boldSystemFontOfSize:14];
  title.frame = NSMakeRect(16, kHeight - 34, kWidth - 32, 20);
  [root addSubview:title];

  _hostLabel = [NSTextField labelWithString:@""];
  _hostLabel.font = [NSFont systemFontOfSize:11];
  _hostLabel.textColor = [NSColor secondaryLabelColor];
  _hostLabel.frame = NSMakeRect(16, kHeight - 52, kWidth - 32, 16);
  [root addSubview:_hostLabel];

  NSBox* sep1 = [[NSBox alloc] initWithFrame:NSMakeRect(16, kHeight - 62, kWidth - 32, 1)];
  sep1.boxType = NSBoxSeparator;
  [root addSubview:sep1];

  NSTextField* siteLbl = [NSTextField labelWithString:@"Protect this site"];
  siteLbl.font = [NSFont systemFontOfSize:12];
  siteLbl.frame = NSMakeRect(16, kHeight - 92, 200, 20);
  [root addSubview:siteLbl];

  _siteSwitch = [[NSSwitch alloc] initWithFrame:NSMakeRect(kWidth - 58, kHeight - 95, 42, 24)];
  _siteSwitch.target = self;
  _siteSwitch.action = @selector(siteSwitchChanged:);
  [root addSubview:_siteSwitch];

  NSTextField* globalLbl = [NSTextField labelWithString:@"Global Ad & Tracker Blocker"];
  globalLbl.font = [NSFont systemFontOfSize:12];
  globalLbl.frame = NSMakeRect(16, kHeight - 124, 210, 20);
  [root addSubview:globalLbl];

  _globalSwitch = [[NSSwitch alloc] initWithFrame:NSMakeRect(kWidth - 58, kHeight - 127, 42, 24)];
  _globalSwitch.target = self;
  _globalSwitch.action = @selector(globalSwitchChanged:);
  [root addSubview:_globalSwitch];

  NSBox* sepMedia = [[NSBox alloc] initWithFrame:NSMakeRect(16, kHeight - 138, kWidth - 32, 1)];
  sepMedia.boxType = NSBoxSeparator;
  [root addSubview:sepMedia];

  NSTextField* micLbl = [NSTextField labelWithString:@"Microphone (this site)"];
  micLbl.font = [NSFont systemFontOfSize:12];
  micLbl.frame = NSMakeRect(16, kHeight - 166, 210, 20);
  [root addSubview:micLbl];

  _micSwitch = [[NSSwitch alloc] initWithFrame:NSMakeRect(kWidth - 58, kHeight - 169, 42, 24)];
  _micSwitch.target = self;
  _micSwitch.action = @selector(micSwitchChanged:);
  [root addSubview:_micSwitch];

  NSTextField* camLbl = [NSTextField labelWithString:@"Camera (this site)"];
  camLbl.font = [NSFont systemFontOfSize:12];
  camLbl.frame = NSMakeRect(16, kHeight - 196, 210, 20);
  [root addSubview:camLbl];

  _camSwitch = [[NSSwitch alloc] initWithFrame:NSMakeRect(kWidth - 58, kHeight - 199, 42, 24)];
  _camSwitch.target = self;
  _camSwitch.action = @selector(camSwitchChanged:);
  [root addSubview:_camSwitch];

  NSBox* sep2 = [[NSBox alloc] initWithFrame:NSMakeRect(16, kHeight - 210, kWidth - 32, 1)];
  sep2.boxType = NSBoxSeparator;
  [root addSubview:sep2];

  _statsLabel = [NSTextField labelWithString:@""];
  _statsLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
  _statsLabel.textColor = [NSColor secondaryLabelColor];
  _statsLabel.frame = NSMakeRect(16, kHeight - 232, kWidth - 32, 16);
  [root addSubview:_statsLabel];

  NSTextField* logHeader = [NSTextField labelWithString:@"Blocked on this tab:"];
  logHeader.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
  logHeader.frame = NSMakeRect(16, kHeight - 254, kWidth - 32, 16);
  [root addSubview:logHeader];

  NSScrollView* scroll =
      [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 52, kWidth - 32, kHeight - 312)];
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSBezelBorder;

  _logView = [[NSTextView alloc] initWithFrame:scroll.bounds];
  _logView.editable = NO;
  _logView.selectable = YES;
  _logView.font = [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightRegular];
  _logView.textContainerInset = NSMakeSize(4, 4);
  scroll.documentView = _logView;
  [root addSubview:scroll];

  _clearSiteBtn = [[NSButton alloc] initWithFrame:NSMakeRect(16, 14, 148, 26)];
  _clearSiteBtn.bezelStyle = NSBezelStyleRounded;
  _clearSiteBtn.title = @"Clear Site Data";
  _clearSiteBtn.font = [NSFont systemFontOfSize:11];
  _clearSiteBtn.target = self;
  _clearSiteBtn.action = @selector(clearSiteDataClicked:);
  [root addSubview:_clearSiteBtn];

  NSButton* clearAllBtn =
      [[NSButton alloc] initWithFrame:NSMakeRect(kWidth - 16 - 148, 14, 148, 26)];
  clearAllBtn.bezelStyle = NSBezelStyleRounded;
  clearAllBtn.title = @"Clear All Data…";
  clearAllBtn.font = [NSFont systemFontOfSize:11];
  clearAllBtn.target = self;
  clearAllBtn.action = @selector(clearAllDataClicked:);
  [root addSubview:clearAllBtn];

  self.view = root;
  [self refresh];
}

- (void)refresh {
  if (!_owner || !_hostLabel) {
    return;
  }

  std::string host = _owner->CurrentHost();
  _hostLabel.stringValue =
      host.empty() ? @"No active site" : base::SysUTF8ToNSString(host);

  bool global_on = _owner->IsGlobalShieldEnabled();
  bool site_on = !_owner->IsSitePaused();
  _globalSwitch.state = global_on ? NSControlStateValueOn : NSControlStateValueOff;
  _siteSwitch.enabled = global_on && !host.empty();
  _siteSwitch.state = (global_on && site_on) ? NSControlStateValueOn : NSControlStateValueOff;
  _micSwitch.enabled = !host.empty();
  _micSwitch.state =
      (!host.empty() && _owner->IsSiteMicrophoneAllowed()) ? NSControlStateValueOn
                                                           : NSControlStateValueOff;
  _camSwitch.enabled = !host.empty();
  _camSwitch.state =
      (!host.empty() && _owner->IsSiteCameraAllowed()) ? NSControlStateValueOn
                                                       : NSControlStateValueOff;
  _clearSiteBtn.enabled = !host.empty();

  uint64_t rules = _owner->LoadedRuleCount();
  NSString* stats = [NSString
      stringWithFormat:@"%llu on tab  ·  %llu total  ·  %lluk rules",
                       _owner->page_blocked_count(),
                       _owner->TotalBlockedCount(), rules / 1000];
  _statsLabel.stringValue = stats;

  const auto& entries = _owner->blocked_entries();
  if (entries.empty()) {
    _logView.string = global_on && site_on
                          ? @"No ads or trackers blocked on this tab yet."
                          : @"Shield paused for this site.";
  } else {
    NSMutableString* buf = [NSMutableString string];
    for (auto it = entries.rbegin(); it != entries.rend(); ++it) {
      [buf appendFormat:@"[%s] %s\n", it->resource_type.c_str(), it->url.c_str()];
    }
    _logView.string = buf;
  }
}

- (void)siteSwitchChanged:(id)sender {
  if (_owner) {
    _owner->SetSiteShieldEnabled(_siteSwitch.state == NSControlStateValueOn);
  }
}

- (void)globalSwitchChanged:(id)sender {
  if (_owner) {
    _owner->SetGlobalShieldEnabled(_globalSwitch.state == NSControlStateValueOn);
  }
}

- (void)micSwitchChanged:(id)sender {
  if (_owner) {
    _owner->SetSiteMicrophoneAllowed(_micSwitch.state == NSControlStateValueOn);
  }
}

- (void)camSwitchChanged:(id)sender {
  if (_owner) {
    _owner->SetSiteCameraAllowed(_camSwitch.state == NSControlStateValueOn);
  }
}

- (void)clearSiteDataClicked:(id)sender {
  if (_owner) {
    _owner->ClearCurrentSiteData();
    [self refresh];
  }
}

- (void)clearAllDataClicked:(id)sender {
  [NSApp sendAction:@selector(clearBrowsingData:) to:nil from:sender];
}

@end

@interface CleanWindowDelegate : NSObject <NSWindowDelegate, NSTextFieldDelegate>
@property(readonly) NSWindow* window;
@property(strong) NSPopover* shieldPopover;
@property(strong) CleanShieldPopoverController* shieldController;
- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner
                      nsWindow:(NSWindow*)window;
- (clean_engine::CleanWindow*)owner;
- (void)toggleShieldPopover:(id)sender;
- (void)toggleBookmarkClicked:(id)sender;
- (void)bookmarkItemClicked:(id)sender;
- (void)openBookmarkInNewTabClicked:(id)sender;
- (void)copyBookmarkLinkClicked:(id)sender;
- (void)removeBookmarkClicked:(id)sender;
- (void)selectTabClicked:(id)sender;
- (void)closeTabClicked:(id)sender;
- (void)togglePinTabClicked:(id)sender;
- (void)duplicateTabClicked:(id)sender;
- (void)addTabClicked:(id)sender;
@end

namespace clean_engine {
void RebuildMacTabStrip(CleanWindow* win);
void RebuildMacBookmarksBar(CleanWindow* win);
void LayoutMacChrome(CleanWindow* win);
}  // namespace clean_engine

@implementation CleanWindowDelegate {
  raw_ptr<clean_engine::CleanWindow> _owner;
  NSWindow* __strong _window;
}

@synthesize window = _window;
@synthesize shieldPopover = _shieldPopover;
@synthesize shieldController = _shieldController;

- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner
                      nsWindow:(NSWindow*)window {
  if ((self = [super init])) {
    _owner = owner;
    _window = window;
    window.delegate = self;
  }
  return self;
}

- (clean_engine::CleanWindow*)owner {
  return _owner.get();
}

- (BOOL)windowShouldClose:(id)sender {
  CHECK_EQ(base::apple::ObjCCastStrict<NSWindow>(sender), _window);
  if (_shieldPopover.shown) {
    [_shieldPopover close];
  }
  _shieldPopover = nil;
  _shieldController = nil;
  _window.delegate = nil;
  _window = nil;
  _owner.ClearAndDelete();
  return YES;
}

- (void)windowDidResize:(NSNotification*)notification {
  if (_owner) {
    clean_engine::LayoutMacChrome(_owner.get());
    clean_engine::RebuildMacTabStrip(_owner.get());
    clean_engine::RebuildMacBookmarksBar(_owner.get());
  }
}

- (void)windowDidEnterFullScreen:(NSNotification*)notification {
  if (_owner) {
    clean_engine::LayoutMacChrome(_owner.get());
    clean_engine::RebuildMacTabStrip(_owner.get());
    clean_engine::RebuildMacBookmarksBar(_owner.get());
  }
}

- (void)windowDidExitFullScreen:(NSNotification*)notification {
  if (_owner) {
    if (_owner->IsTabFullscreen()) {
      _owner->OnWindowExitedFullscreen();
    } else {
      clean_engine::LayoutMacChrome(_owner.get());
      clean_engine::RebuildMacTabStrip(_owner.get());
      clean_engine::RebuildMacBookmarksBar(_owner.get());
    }
  }
}

- (void)performAction:(id)sender {
  _owner->ActionPerformed(static_cast<int>([sender tag]));
}

- (BOOL)control:(NSControl*)control
               textView:(NSTextView*)textView
    doCommandBySelector:(SEL)commandSelector {
  if (commandSelector == @selector(insertNewline:)) {
    std::string value = base::SysNSStringToUTF8(textView.string);
    if (_owner) {
      _owner->URLEntered(value);
    }
    return YES;
  }
  if (commandSelector == @selector(cancelOperation:)) {
    if (_owner && _owner->web_contents()) {
      const GURL& current = _owner->web_contents()->GetVisibleURL();
      std::string spec =
          (!current.is_valid() || current.spec() == "about:blank")
              ? ""
              : current.spec();
      textView.string = base::SysUTF8ToNSString(spec);
      [_window makeFirstResponder:
                   _owner->web_contents()->GetNativeView().GetNativeNSView()];
      _owner->web_contents()->Focus();
    }
    return YES;
  }
  return NO;
}

- (void)takeURLStringValueFrom:(id)sender {
  // Handled explicitly on Return/Enter via control:textView:doCommandBySelector:
  // so focus changes (switching tabs, clicking buttons) never trigger stray navigations.
}

- (void)selectTabClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->SelectTab(static_cast<size_t>(idx));
  }
}

- (void)closeTabClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->CloseTab(static_cast<size_t>(idx));
  }
}

- (void)togglePinTabClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->TogglePinTab(static_cast<size_t>(idx));
  }
}

- (void)duplicateTabClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->DuplicateTab(static_cast<size_t>(idx));
  }
}

- (void)addTabClicked:(id)sender {
  if (_owner) {
    _owner->AddNewBlankTab();
  }
}

- (void)toggleBookmarkClicked:(id)sender {
  if (_owner) {
    _owner->ToggleBookmarkForActiveTab();
  }
}

- (void)bookmarkItemClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx < 0 || !_owner) {
    return;
  }
  NSEvent* current_event = NSApp.currentEvent;
  bool new_tab =
      current_event &&
      ((current_event.modifierFlags & NSEventModifierFlagCommand) != 0);
  _owner->OpenBookmark(static_cast<size_t>(idx), new_tab);
}

- (void)openBookmarkInNewTabClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->OpenBookmark(static_cast<size_t>(idx), /*new_tab=*/true);
  }
}

- (void)copyBookmarkLinkClicked:(id)sender {
  NSInteger idx = [sender tag];
  const auto& items = clean_engine::CleanBookmarksStore::Get()->items();
  if (idx >= 0 && static_cast<size_t>(idx) < items.size()) {
    NSPasteboard* pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb setString:base::SysUTF8ToNSString(items[static_cast<size_t>(idx)].url.spec())
          forType:NSPasteboardTypeString];
  }
}

- (void)removeBookmarkClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->RemoveBookmark(static_cast<size_t>(idx));
  }
}

- (void)toggleShieldPopover:(id)sender {
  if (!_shieldPopover) {
    _shieldController = [[CleanShieldPopoverController alloc] initWithWindow:_owner];
    _shieldPopover = [[NSPopover alloc] init];
    _shieldPopover.contentViewController = _shieldController;
    _shieldPopover.behavior = NSPopoverBehaviorTransient;
  }
  if (_shieldPopover.shown) {
    [_shieldPopover close];
  } else {
    [_shieldController refresh];
    NSView* anchor = base::apple::ObjCCastStrict<NSView>(sender);
    [_shieldPopover showRelativeToRect:anchor.bounds
                                ofView:anchor
                         preferredEdge:NSRectEdgeMinY];
  }
}

@end

@interface CleanPageContextMenuHandler : NSObject
- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner
                   webContents:(content::WebContents*)wc
                         rfhId:(content::GlobalRenderFrameHostId)rfh_id
                       linkURL:(const GURL&)link_url
                        srcURL:(const GURL&)src_url
                       pageURL:(const GURL&)page_url
                             x:(int)x
                             y:(int)y;
@end

@implementation CleanPageContextMenuHandler {
  raw_ptr<clean_engine::CleanWindow> _owner;
  base::WeakPtr<content::WebContents> _wc;
  content::GlobalRenderFrameHostId _rfhId;
  GURL _linkURL;
  GURL _srcURL;
  GURL _pageURL;
  int _x;
  int _y;
}

- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner
                   webContents:(content::WebContents*)wc
                         rfhId:(content::GlobalRenderFrameHostId)rfh_id
                       linkURL:(const GURL&)link_url
                        srcURL:(const GURL&)src_url
                       pageURL:(const GURL&)page_url
                             x:(int)x
                             y:(int)y {
  if ((self = [super init])) {
    _owner = owner;
    _wc = wc ? wc->GetWeakPtr() : nullptr;
    _rfhId = rfh_id;
    _linkURL = link_url;
    _srcURL = src_url;
    _pageURL = page_url;
    _x = x;
    _y = y;
  }
  return self;
}

- (void)copyStringToPasteboard:(const std::string&)str {
  NSPasteboard* pb = NSPasteboard.generalPasteboard;
  [pb clearContents];
  [pb setString:base::SysUTF8ToNSString(str) forType:NSPasteboardTypeString];
}

- (void)openLinkNewTab:(id)sender {
  if (_owner && _linkURL.is_valid()) {
    _owner->AddTab(_linkURL, nullptr, /*select=*/true);
  }
}

- (void)openLinkIncognito:(id)sender {
  if (_linkURL.is_valid()) {
    if (auto* client = clean_engine::CleanContentBrowserClient::Get()) {
      clean_engine::CleanWindow::CreateNewWindow(
          client->off_the_record_browser_context(), _linkURL, nullptr,
          gfx::Size());
    }
  }
}

- (void)copyLinkAddress:(id)sender {
  if (_linkURL.is_valid()) {
    [self copyStringToPasteboard:_linkURL.spec()];
  }
}

- (void)openImageNewTab:(id)sender {
  if (_owner && _srcURL.is_valid()) {
    _owner->AddTab(_srcURL, nullptr, /*select=*/true);
  }
}

- (void)copyImage:(id)sender {
  if (content::RenderFrameHost* rfh =
          content::RenderFrameHost::FromID(_rfhId)) {
    rfh->CopyImageAt(_x, _y);
  }
}

- (void)copyImageAddress:(id)sender {
  if (_srcURL.is_valid()) {
    [self copyStringToPasteboard:_srcURL.spec()];
  }
}

- (void)doUndo:(id)sender {
  if (_wc) {
    _wc->Undo();
  }
}

- (void)doRedo:(id)sender {
  if (_wc) {
    _wc->Redo();
  }
}

- (void)doCut:(id)sender {
  if (_wc) {
    _wc->Cut();
  }
}

- (void)doCopy:(id)sender {
  if (_wc) {
    _wc->Copy();
  }
}

- (void)doPaste:(id)sender {
  if (_wc) {
    _wc->Paste();
  }
}

- (void)doPasteAndMatchStyle:(id)sender {
  if (_wc) {
    _wc->PasteAndMatchStyle();
  }
}

- (void)doSelectAll:(id)sender {
  if (_wc) {
    _wc->SelectAll();
  }
}

- (void)doBack:(id)sender {
  if (_owner) {
    _owner->GoBackOrForward(-1);
  }
}

- (void)doForward:(id)sender {
  if (_owner) {
    _owner->GoBackOrForward(1);
  }
}

- (void)doReload:(id)sender {
  if (_owner) {
    _owner->Reload();
  }
}

- (void)doToggleBookmark:(id)sender {
  if (_owner) {
    _owner->ToggleBookmarkForActiveTab();
  }
}

- (void)copyPageURL:(id)sender {
  if (_pageURL.is_valid()) {
    [self copyStringToPasteboard:_pageURL.spec()];
  }
}

@end

namespace clean_engine {

namespace {

constexpr CGFloat kTabBarHeight = 30;
constexpr CGFloat kToolbarHeight = 36;
constexpr CGFloat kBookmarksBarHeight = 28;
constexpr CGFloat kChromeHeight = kTabBarHeight + kToolbarHeight;
constexpr CGFloat kPadding = 6;
constexpr CGFloat kNavButtonWidth = 32;
constexpr CGFloat kBookmarkButtonWidth = 28;
constexpr CGFloat kShieldButtonWidth = 104;
constexpr CGFloat kControlHeight = 24;
constexpr CGFloat kMinWindowWidth = 520;
constexpr CGFloat kMinWindowHeight = 340;

struct MacWindowState {
  CleanWindowDelegate* __strong delegate = nil;
  NSView* __weak tab_bar_view = nil;
  NSView* __weak toolbar_view = nil;
  NSView* __weak bookmarks_bar_view = nil;
  NSView* __weak content_container = nil;
  NSTextField* __weak url_field = nil;
  NSButton* __weak back_button = nil;
  NSButton* __weak forward_button = nil;
  NSButton* __weak reload_button = nil;
  NSButton* __weak stop_button = nil;
  NSButton* __weak bookmark_button = nil;
  NSButton* __weak shield_button = nil;
  bool tab_fullscreen = false;
  bool was_window_fullscreen = false;
};

display::ScopedNativeScreen* g_screen = nullptr;
std::map<CleanWindow*, MacWindowState>* g_window_map = nullptr;

NSButton* MakeNavButton(NSRect frame,
                        NSString* title,
                        NSString* symbol_name,
                        NSView* parent,
                        NavControl control,
                        id target,
                        NSString* key,
                        NSUInteger modifier) {
  NSButton* button = [[NSButton alloc] initWithFrame:frame];
  button.bezelStyle = NSBezelStyleTexturedRounded;
  button.autoresizingMask = (NSViewMaxXMargin | NSViewMinYMargin);
  button.target = target;
  button.action = @selector(performAction:);
  button.tag = control;
  button.keyEquivalent = key;
  button.keyEquivalentModifierMask = modifier;
  NSImage* img = [NSImage imageWithSystemSymbolName:symbol_name
                           accessibilityDescription:title];
  if (img) {
    button.image = img;
    button.imagePosition = NSImageOnly;
  } else {
    button.title = title;
  }
  [parent addSubview:button];
  return button;
}

NSImage* FaviconImageForTab(const TabInfo& info, CGFloat size) {
  if (!info.favicon.drawsNothing()) {
    NSImage* img = skia::SkBitmapToNSImage(info.favicon);
    if (img) {
      img.size = NSMakeSize(size, size);
      return img;
    }
  }
  NSImage* fallback = [NSImage imageWithSystemSymbolName:@"globe"
                                accessibilityDescription:@"Page"];
  if (fallback) {
    fallback.size = NSMakeSize(size - 1.0, size - 1.0);
  }
  return fallback;
}

NSMenu* MakeTabContextMenu(size_t idx, bool is_pinned, id target) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];

  NSMenuItem* pin_item = [[NSMenuItem alloc]
      initWithTitle:is_pinned ? @"Unpin Tab" : @"Pin Tab"
             action:@selector(togglePinTabClicked:)
      keyEquivalent:@""];
  pin_item.target = target;
  pin_item.tag = static_cast<NSInteger>(idx);
  [menu addItem:pin_item];

  NSMenuItem* dup_item = [[NSMenuItem alloc]
      initWithTitle:@"Duplicate Tab"
             action:@selector(duplicateTabClicked:)
      keyEquivalent:@""];
  dup_item.target = target;
  dup_item.tag = static_cast<NSInteger>(idx);
  [menu addItem:dup_item];

  [menu addItem:[NSMenuItem separatorItem]];

  NSMenuItem* close_item = [[NSMenuItem alloc]
      initWithTitle:@"Close Tab"
             action:@selector(closeTabClicked:)
      keyEquivalent:@""];
  close_item.target = target;
  close_item.tag = static_cast<NSInteger>(idx);
  [menu addItem:close_item];

  return menu;
}

}  // namespace

void RebuildMacTabStrip(CleanWindow* win) {
  if (CleanWindow::ShouldHideToolbar() || !g_window_map ||
      !g_window_map->contains(win)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[win];
  NSView* tab_bar = state.tab_bar_view;
  if (!tab_bar) {
    return;
  }

  for (NSView* sub in [tab_bar.subviews copy]) {
    [sub removeFromSuperview];
  }

  const auto tabs = win->GetTabInfos();
  const CGFloat bar_w = NSWidth(tab_bar.bounds);
  const CGFloat add_btn_w = 26;
  const CGFloat gap = 4;
  constexpr CGFloat kPinnedTabWidth = 34;
  constexpr CGFloat kSeparatorWidth = 9;

  size_t pinned_count = 0;
  for (const TabInfo& t : tabs) {
    if (t.is_pinned) {
      ++pinned_count;
    }
  }
  const size_t regular_count = tabs.size() - pinned_count;

  CGFloat pinned_total_w =
      pinned_count > 0
          ? static_cast<CGFloat>(pinned_count) * (kPinnedTabWidth + gap)
          : 0;
  if (pinned_count > 0 && regular_count > 0) {
    pinned_total_w += kSeparatorWidth;
  }

  const CGFloat avail_regular_w = std::max<CGFloat>(
      60, bar_w - kPadding * 2 - add_btn_w - gap - pinned_total_w);
  const size_t reg_denom = std::max<size_t>(1, regular_count);
  const CGFloat regular_tab_w = std::clamp<CGFloat>(
      (avail_regular_w - gap * static_cast<CGFloat>(reg_denom - 1)) /
          static_cast<CGFloat>(reg_denom),
      78, 210);

  CGFloat x = kPadding;
  const CGFloat pill_h = 22;
  const CGFloat pill_y = (kTabBarHeight - pill_h) / 2.0;
  bool drew_separator = false;

  for (size_t i = 0; i < tabs.size(); ++i) {
    const TabInfo& info = tabs[i];

    if (!info.is_pinned && pinned_count > 0 && !drew_separator) {
      NSBox* vsep = [[NSBox alloc]
          initWithFrame:NSMakeRect(x + 2, pill_y + 3, 1, pill_h - 6)];
      vsep.boxType = NSBoxSeparator;
      [tab_bar addSubview:vsep];
      x += kSeparatorWidth;
      drew_separator = true;
    }

    const CGFloat this_w = info.is_pinned ? kPinnedTabWidth : regular_tab_w;
    if (x + std::min<CGFloat>(this_w, 48) > bar_w - add_btn_w - kPadding) {
      break;
    }

    NSView* pill =
        [[NSView alloc] initWithFrame:NSMakeRect(x, pill_y, this_w, pill_h)];
    pill.wantsLayer = YES;
    pill.layer.cornerRadius = 6;
    if (info.is_active) {
      pill.layer.backgroundColor =
          [NSColor.controlAccentColor colorWithAlphaComponent:0.18].CGColor;
      pill.layer.borderWidth = 1.0;
      pill.layer.borderColor =
          [NSColor.controlAccentColor colorWithAlphaComponent:0.45].CGColor;
    } else {
      pill.layer.backgroundColor =
          [NSColor.labelColor colorWithAlphaComponent:0.06].CGColor;
    }

    NSString* title_ns = base::SysUTF16ToNSString(info.title);
    NSString* tooltip_ns =
        info.url_spec.empty()
            ? title_ns
            : [NSString stringWithFormat:@"%@\n%@", title_ns,
                                         base::SysUTF8ToNSString(info.url_spec)];
    NSMenu* ctx_menu =
        MakeTabContextMenu(i, info.is_pinned, state.delegate);
    pill.menu = ctx_menu;

    if (info.is_pinned) {
      NSButton* pin_btn =
          [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, this_w, pill_h)];
      pin_btn.bordered = NO;
      pin_btn.image = FaviconImageForTab(info, 15.0);
      pin_btn.imagePosition = NSImageOnly;
      pin_btn.imageScaling = NSImageScaleProportionallyDown;
      if (info.favicon.drawsNothing()) {
        pin_btn.contentTintColor = [NSColor secondaryLabelColor];
      }
      pin_btn.toolTip = tooltip_ns;
      pin_btn.tag = static_cast<NSInteger>(i);
      pin_btn.target = state.delegate;
      pin_btn.action = @selector(selectTabClicked:);
      pin_btn.menu = ctx_menu;
      [pill addSubview:pin_btn];
    } else {
      const CGFloat close_w = 18;
      NSButton* select_btn = [[NSButton alloc]
          initWithFrame:NSMakeRect(5, 0, this_w - close_w - 7, pill_h)];
      select_btn.bordered = NO;
      select_btn.alignment = NSTextAlignmentLeft;
      select_btn.lineBreakMode = NSLineBreakByTruncatingTail;
      select_btn.font =
          info.is_active
              ? [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold]
              : [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
      select_btn.image = FaviconImageForTab(info, 14.0);
      select_btn.imagePosition = NSImageLeading;
      select_btn.imageScaling = NSImageScaleProportionallyDown;
      select_btn.title = [NSString stringWithFormat:@" %@", title_ns];
      select_btn.toolTip = tooltip_ns;
      select_btn.tag = static_cast<NSInteger>(i);
      select_btn.target = state.delegate;
      select_btn.action = @selector(selectTabClicked:);
      select_btn.menu = ctx_menu;
      [pill addSubview:select_btn];

      NSButton* close_btn = [[NSButton alloc]
          initWithFrame:NSMakeRect(this_w - close_w - 2, 2, close_w,
                                   pill_h - 4)];
      close_btn.bordered = NO;
      close_btn.image = [NSImage imageWithSystemSymbolName:@"xmark"
                                  accessibilityDescription:@"Close Tab"];
      close_btn.imageScaling = NSImageScaleProportionallyDown;
      close_btn.contentTintColor = [NSColor secondaryLabelColor];
      close_btn.tag = static_cast<NSInteger>(i);
      close_btn.target = state.delegate;
      close_btn.action = @selector(closeTabClicked:);
      [pill addSubview:close_btn];
    }

    [tab_bar addSubview:pill];
    x += this_w + gap;
  }

  NSButton* add_btn =
      [[NSButton alloc] initWithFrame:NSMakeRect(x, pill_y, add_btn_w, pill_h)];
  add_btn.bezelStyle = NSBezelStyleTexturedRounded;
  NSImage* plus_img = [NSImage imageWithSystemSymbolName:@"plus"
                                accessibilityDescription:@"New Tab"];
  if (plus_img) {
    add_btn.image = plus_img;
    add_btn.imagePosition = NSImageOnly;
  } else {
    add_btn.title = @"+";
  }
  add_btn.target = state.delegate;
  add_btn.action = @selector(addTabClicked:);
  [tab_bar addSubview:add_btn];

  // Subtle divider line at bottom of tab strip.
  NSBox* divider = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, bar_w, 1)];
  divider.boxType = NSBoxSeparator;
  divider.autoresizingMask = NSViewWidthSizable;
  [tab_bar addSubview:divider];
}

void LayoutMacChrome(CleanWindow* win) {
  if (!g_window_map || !g_window_map->contains(win)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[win];
  NSWindow* window = state.delegate.window;
  if (!window || !window.contentView) {
    return;
  }
  NSRect bounds = window.contentView.bounds;
  CGFloat w = NSWidth(bounds);
  CGFloat h = NSHeight(bounds);

  bool hide_chrome = CleanWindow::ShouldHideToolbar() || state.tab_fullscreen;
  bool show_bookmarks =
      !hide_chrome && CleanBookmarksStore::Get()->IsBarVisible();

  CGFloat top_used = 0;
  if (!hide_chrome) {
    if (state.tab_bar_view) {
      state.tab_bar_view.hidden = NO;
      state.tab_bar_view.frame =
          NSMakeRect(0, h - kTabBarHeight, w, kTabBarHeight);
    }
    if (state.toolbar_view) {
      state.toolbar_view.hidden = NO;
      state.toolbar_view.frame =
          NSMakeRect(0, h - kTabBarHeight - kToolbarHeight, w, kToolbarHeight);
    }
    top_used = kChromeHeight;
    if (state.bookmarks_bar_view) {
      if (show_bookmarks) {
        state.bookmarks_bar_view.hidden = NO;
        state.bookmarks_bar_view.frame = NSMakeRect(
            0, h - kChromeHeight - kBookmarksBarHeight, w, kBookmarksBarHeight);
        top_used += kBookmarksBarHeight;
      } else {
        state.bookmarks_bar_view.hidden = YES;
      }
    }
  } else {
    if (state.tab_bar_view) {
      state.tab_bar_view.hidden = YES;
    }
    if (state.toolbar_view) {
      state.toolbar_view.hidden = YES;
    }
    if (state.bookmarks_bar_view) {
      state.bookmarks_bar_view.hidden = YES;
    }
  }

  CGFloat content_h = std::max<CGFloat>(0, h - top_used);
  if (state.content_container) {
    state.content_container.frame = NSMakeRect(0, 0, w, content_h);
    if (content::WebContents* wc = win->web_contents()) {
      NSView* web_view = wc->GetNativeView().GetNativeNSView();
      if (web_view && web_view.superview == state.content_container) {
        web_view.frame = state.content_container.bounds;
        wc->Resize(gfx::Rect(0, 0, static_cast<int>(w),
                             static_cast<int>(content_h)));
      }
    }
  }
}

void RebuildMacBookmarksBar(CleanWindow* win) {
  if (CleanWindow::ShouldHideToolbar() || !g_window_map ||
      !g_window_map->contains(win)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[win];
  NSView* bar = state.bookmarks_bar_view;
  if (!bar) {
    return;
  }

  for (NSView* sub in [bar.subviews copy]) {
    [sub removeFromSuperview];
  }

  const auto& items = CleanBookmarksStore::Get()->items();
  const CGFloat bar_w = NSWidth(bar.bounds);
  const CGFloat pill_h = 20;
  const CGFloat pill_y = (kBookmarksBarHeight - pill_h) / 2.0;

  if (items.empty()) {
    NSTextField* hint = [NSTextField
        labelWithString:@"Press ⌘D or click ★ to bookmark a page"];
    hint.font = [NSFont systemFontOfSize:11];
    hint.textColor = [NSColor secondaryLabelColor];
    hint.frame = NSMakeRect(kPadding + 4, (kBookmarksBarHeight - 16) / 2.0,
                            std::max<CGFloat>(100, bar_w - kPadding * 2), 16);
    [bar addSubview:hint];
  } else {
    CGFloat x = kPadding;
    for (size_t i = 0; i < items.size(); ++i) {
      NSString* title = base::SysUTF16ToNSString(items[i].title);
      NSString* url_str = base::SysUTF8ToNSString(items[i].url.spec());

      NSDictionary* attrs = @{NSFontAttributeName : [NSFont systemFontOfSize:11]};
      CGFloat text_w = ceil([title sizeWithAttributes:attrs].width);
      CGFloat btn_w = std::clamp<CGFloat>(text_w + 30.0, 56.0, 164.0);
      if (x + btn_w > bar_w - kPadding) {
        break;
      }

      NSButton* btn = [[NSButton alloc]
          initWithFrame:NSMakeRect(x, pill_y, btn_w, pill_h)];
      btn.bezelStyle = NSBezelStyleRecessed;
      btn.showsBorderOnlyWhileMouseInside = YES;
      btn.font = [NSFont systemFontOfSize:11];
      btn.lineBreakMode = NSLineBreakByTruncatingTail;
      btn.alignment = NSTextAlignmentLeft;
      btn.image = [NSImage imageWithSystemSymbolName:@"bookmark.fill"
                            accessibilityDescription:@"Bookmark"];
      btn.imagePosition = NSImageLeading;
      btn.imageScaling = NSImageScaleProportionallyDown;
      btn.title = [NSString stringWithFormat:@" %@", title];
      btn.toolTip = [NSString stringWithFormat:@"%@\n%@", title, url_str];
      btn.tag = static_cast<NSInteger>(i);
      btn.target = state.delegate;
      btn.action = @selector(bookmarkItemClicked:);

      NSMenu* ctx = [[NSMenu alloc] initWithTitle:@""];
      NSMenuItem* open_new = [[NSMenuItem alloc]
          initWithTitle:@"Open in New Tab"
                 action:@selector(openBookmarkInNewTabClicked:)
          keyEquivalent:@""];
      open_new.target = state.delegate;
      open_new.tag = static_cast<NSInteger>(i);
      [ctx addItem:open_new];

      NSMenuItem* copy_link = [[NSMenuItem alloc]
          initWithTitle:@"Copy Link"
                 action:@selector(copyBookmarkLinkClicked:)
          keyEquivalent:@""];
      copy_link.target = state.delegate;
      copy_link.tag = static_cast<NSInteger>(i);
      [ctx addItem:copy_link];

      [ctx addItem:[NSMenuItem separatorItem]];

      NSMenuItem* remove_item = [[NSMenuItem alloc]
          initWithTitle:@"Remove Bookmark"
                 action:@selector(removeBookmarkClicked:)
          keyEquivalent:@""];
      remove_item.target = state.delegate;
      remove_item.tag = static_cast<NSInteger>(i);
      [ctx addItem:remove_item];

      btn.menu = ctx;
      [bar addSubview:btn];
      x += btn_w + 4.0;
    }
  }

  NSBox* divider = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, bar_w, 1)];
  divider.boxType = NSBoxSeparator;
  divider.autoresizingMask = NSViewWidthSizable;
  [bar addSubview:divider];
}

// static
void CleanWindow::PlatformInit() {
  if (!g_screen) {
    g_screen = new display::ScopedNativeScreen();
  }
  if (!g_window_map) {
    g_window_map = new std::map<CleanWindow*, MacWindowState>();
  }
}

// static
void CleanWindow::PlatformShutdown() {
  delete g_window_map;
  g_window_map = nullptr;
  delete g_screen;
  g_screen = nullptr;
}

// static
CleanWindow* CleanWindow::PlatformActiveWindow() {
  NSWindow* key = NSApp.keyWindow;
  if (!key) {
    key = NSApp.mainWindow;
  }
  if (key && [key.delegate isKindOfClass:[CleanWindowDelegate class]]) {
    return static_cast<CleanWindowDelegate*>(key.delegate).owner;
  }
  return nullptr;
}

void CleanWindow::PlatformCreateWindow(const gfx::Size& initial_size) {
  int width = initial_size.width();
  int height = initial_size.height();
  if (!ShouldHideToolbar()) {
    height += kChromeHeight;
  }

  NSRect bounds = NSMakeRect(0, 0, width, height);
  NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                     NSWindowStyleMaskMiniaturizable |
                     NSWindowStyleMaskResizable;
  NSWindow* window = [[NSWindow alloc] initWithContentRect:bounds
                                                 styleMask:style
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
  window.title = is_incognito() ? @"TraceShield (Incognito)" : @"TraceShield";
  window.releasedWhenClosed = NO;
  window.collectionBehavior |= NSWindowCollectionBehaviorFullScreenPrimary;

  NSView* content = window.contentView;
  window.contentMinSize = [content
      convertSize:NSMakeSize(kMinWindowWidth, kMinWindowHeight)
           toView:nil];

  CleanWindowDelegate* delegate =
      [[CleanWindowDelegate alloc] initWithWindow:this nsWindow:window];

  MacWindowState& state = (*g_window_map)[this];
  state.delegate = delegate;

  NSRect container_frame = bounds;
  if (!ShouldHideToolbar()) {
    bool show_bookmarks = CleanBookmarksStore::Get()->IsBarVisible();
    CGFloat top_chrome =
        kChromeHeight + (show_bookmarks ? kBookmarksBarHeight : 0);
    container_frame.size.height -= top_chrome;

    // Top tab strip
    NSView* tab_bar = [[NSView alloc]
        initWithFrame:NSMakeRect(0, NSMaxY(bounds) - kTabBarHeight, width,
                                 kTabBarHeight)];
    tab_bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [content addSubview:tab_bar];
    state.tab_bar_view = tab_bar;

    // Navigation + URL + Bookmark Star + Shield toolbar below tab strip
    NSView* toolbar = [[NSView alloc]
        initWithFrame:NSMakeRect(0, NSMaxY(bounds) - kChromeHeight, width,
                                 kToolbarHeight)];
    toolbar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [content addSubview:toolbar];
    state.toolbar_view = toolbar;

    CGFloat ctrl_y = (kToolbarHeight - kControlHeight) / 2.0;
    CGFloat x = kPadding;

    state.back_button = MakeNavButton(
        NSMakeRect(x, ctrl_y, kNavButtonWidth, kControlHeight), @"Back",
        @"chevron.left", toolbar, kNavBack, delegate, @"", 0);
    x += kNavButtonWidth + 4;

    state.forward_button = MakeNavButton(
        NSMakeRect(x, ctrl_y, kNavButtonWidth, kControlHeight), @"Forward",
        @"chevron.right", toolbar, kNavForward, delegate, @"", 0);
    x += kNavButtonWidth + 4;

    state.reload_button = MakeNavButton(
        NSMakeRect(x, ctrl_y, kNavButtonWidth, kControlHeight), @"Reload",
        @"arrow.clockwise", toolbar, kNavReload, delegate, @"", 0);
    x += kNavButtonWidth + 4;

    state.stop_button = MakeNavButton(
        NSMakeRect(x, ctrl_y, kNavButtonWidth, kControlHeight), @"Stop",
        @"xmark", toolbar, kNavStop, delegate, @"", 0);
    x += kNavButtonWidth + 8;

    CGFloat right_x = NSWidth(bounds) - kPadding;

    CGFloat shield_x = right_x - kShieldButtonWidth;
    right_x = shield_x - 6;

    if (is_incognito()) {
      constexpr CGFloat kPrivateBadgeWidth = 78;
      CGFloat badge_x = right_x - kPrivateBadgeWidth;
      NSButton* private_badge = [[NSButton alloc]
          initWithFrame:NSMakeRect(badge_x, ctrl_y, kPrivateBadgeWidth,
                                   kControlHeight)];
      private_badge.bezelStyle = NSBezelStyleTexturedRounded;
      private_badge.autoresizingMask = (NSViewMinXMargin | NSViewMinYMargin);
      private_badge.font =
          [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
      private_badge.image =
          [NSImage imageWithSystemSymbolName:@"eye.slash.fill"
                    accessibilityDescription:@"Incognito"];
      private_badge.imagePosition = NSImageLeading;
      private_badge.title = @" Private";
      private_badge.contentTintColor = [NSColor systemPurpleColor];
      private_badge.enabled = NO;
      [toolbar addSubview:private_badge];
      right_x = badge_x - 6;
    }

    // Bookmark Star button right beside URL field
    CGFloat star_x = right_x - kBookmarkButtonWidth;
    NSButton* star_btn = [[NSButton alloc]
        initWithFrame:NSMakeRect(star_x, ctrl_y, kBookmarkButtonWidth,
                                 kControlHeight)];
    star_btn.bezelStyle = NSBezelStyleTexturedRounded;
    star_btn.autoresizingMask = (NSViewMinXMargin | NSViewMinYMargin);
    star_btn.image = [NSImage imageWithSystemSymbolName:@"star"
                               accessibilityDescription:@"Bookmark This Tab"];
    star_btn.imagePosition = NSImageOnly;
    star_btn.toolTip = @"Bookmark this tab (⌘D)";
    star_btn.target = delegate;
    star_btn.action = @selector(toggleBookmarkClicked:);
    [toolbar addSubview:star_btn];
    state.bookmark_button = star_btn;
    right_x = star_x - 6;

    CGFloat url_w = right_x - x;

    NSTextField* url_field = [[NSTextField alloc]
        initWithFrame:NSMakeRect(x, ctrl_y, url_w, kControlHeight)];
    url_field.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    url_field.bezelStyle = NSTextFieldRoundedBezel;
    url_field.font = [NSFont systemFontOfSize:12];
    url_field.delegate = delegate;
    url_field.cell.sendsActionOnEndEditing = NO;
    url_field.placeholderString = @"https://... (direct URL only)";
    url_field.cell.wraps = NO;
    url_field.cell.scrollable = YES;
    [toolbar addSubview:url_field];
    state.url_field = url_field;

    NSButton* shield_btn = [[NSButton alloc]
        initWithFrame:NSMakeRect(shield_x, ctrl_y, kShieldButtonWidth,
                                 kControlHeight)];
    shield_btn.bezelStyle = NSBezelStyleTexturedRounded;
    shield_btn.autoresizingMask = (NSViewMinXMargin | NSViewMinYMargin);
    shield_btn.font =
        [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    shield_btn.imagePosition = NSImageLeading;
    shield_btn.target = delegate;
    shield_btn.action = @selector(toggleShieldPopover:);
    [toolbar addSubview:shield_btn];
    state.shield_button = shield_btn;

    // Bookmarks bar below navigation toolbar
    NSView* bookmarks_bar = [[NSView alloc]
        initWithFrame:NSMakeRect(0, NSMaxY(bounds) - kChromeHeight - kBookmarksBarHeight,
                                 width, kBookmarksBarHeight)];
    bookmarks_bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    bookmarks_bar.hidden = !show_bookmarks;
    [content addSubview:bookmarks_bar];
    state.bookmarks_bar_view = bookmarks_bar;
  }

  NSView* container = [[NSView alloc] initWithFrame:container_frame];
  container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [content addSubview:container];
  state.content_container = container;

  if (!ShouldHideToolbar()) {
    RebuildMacBookmarksBar(this);
  }

  [window center];
  [window makeKeyAndOrderFront:nil];
}

gfx::Size CleanWindow::PlatformContentSize() const {
  if (!g_window_map || !g_window_map->contains(const_cast<CleanWindow*>(this))) {
    return gfx::Size();
  }
  NSView* container = (*g_window_map)[const_cast<CleanWindow*>(this)].content_container;
  if (!container) {
    return gfx::Size();
  }
  NSRect b = container.bounds;
  return gfx::Size(static_cast<int>(NSWidth(b)), static_cast<int>(NSHeight(b)));
}

void CleanWindow::PlatformAttachTabView(content::WebContents* wc, bool visible) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  if (visible) {
    PlatformSetTabViewVisible(wc, true);
  }
}

void CleanWindow::PlatformDetachTabView(content::WebContents* wc) {
  if (!wc) {
    return;
  }
  NSView* web_view = wc->GetNativeView().GetNativeNSView();
  [web_view removeFromSuperview];
}

void CleanWindow::PlatformSetTabViewVisible(content::WebContents* wc,
                                            bool visible) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  NSView* container = state.content_container;
  NSView* web_view = wc->GetNativeView().GetNativeNSView();
  if (visible) {
    if (web_view.superview != container) {
      web_view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      web_view.hidden = NO;
      [container addSubview:web_view];
    }
    NSRect bounds = container.bounds;
    web_view.frame = bounds;
    web_view.hidden = NO;
    web_view.needsDisplay = YES;
    wc->Resize(gfx::Rect(0, 0, static_cast<int>(NSWidth(bounds)),
                         static_cast<int>(NSHeight(bounds))));
  } else {
    if (web_view.superview != nil) {
      [web_view removeFromSuperview];
    }
  }
}

void CleanWindow::PlatformUpdateTabStrip() {
  RebuildMacTabStrip(this);
}

void CleanWindow::PlatformFocusURLBar() {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  [state.delegate.window makeFirstResponder:state.url_field];
  [state.url_field selectText:nil];
}

void CleanWindow::PlatformFocusWebContents(content::WebContents* wc) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  NSView* web_view = wc->GetNativeView().GetNativeNSView();
  if (web_view.window) {
    [state.delegate.window makeFirstResponder:web_view];
  }
  wc->Focus();
}

void CleanWindow::PlatformSetURL(const GURL& url) {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  std::string spec =
      (!url.is_valid() || url.spec() == "about:blank") ? "" : url.spec();
  NSString* ns_url = base::SysUTF8ToNSString(spec);
  // Don't clobber text while the user is actively typing in the URL bar,
  // unless we're explicitly clearing for a blank tab.
  NSText* editor = [state.url_field currentEditor];
  if (editor) {
    if (spec.empty()) {
      editor.string = @"";
      state.url_field.stringValue = @"";
    }
    return;
  }
  state.url_field.stringValue = ns_url;
}

void CleanWindow::PlatformSetTitle(const std::u16string& title) {
  if (!g_window_map || !g_window_map->contains(this)) {
    return;
  }
  NSString* base_title = title.empty() ? @"TraceShield"
                                       : base::SysUTF16ToNSString(title);
  NSString* ns_title =
      is_incognito()
          ? [NSString stringWithFormat:@"[Incognito] %@", base_title]
          : base_title;
  (*g_window_map)[this].delegate.window.title = ns_title;
}

void CleanWindow::PlatformEnableControl(NavControl control, bool enabled) {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  NSButton* btn = nil;
  switch (control) {
    case kNavBack:
      btn = state.back_button;
      break;
    case kNavForward:
      btn = state.forward_button;
      break;
    case kNavReload:
      btn = state.reload_button;
      break;
    case kNavStop:
      btn = state.stop_button;
      break;
  }
  if (btn) {
    btn.enabled = enabled;
  }
}

void CleanWindow::PlatformUpdateShieldUI() {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  NSButton* btn = state.shield_button;
  if (btn) {
    bool active = IsShieldActiveForCurrentSite();
    NSString* symbol = active ? @"shield.lefthalf.filled" : @"shield.slash";
    btn.image = [NSImage imageWithSystemSymbolName:symbol
                          accessibilityDescription:@"Shield"];
    uint64_t count = page_blocked_count();
    if (!active) {
      btn.title = @" Off";
      btn.contentTintColor = [NSColor secondaryLabelColor];
    } else if (count > 0) {
      btn.title = [NSString stringWithFormat:@" %llu", count];
      btn.contentTintColor = [NSColor systemGreenColor];
    } else {
      btn.title = @" On";
      btn.contentTintColor = [NSColor systemGreenColor];
    }
  }
  if (state.delegate.shieldPopover.shown) {
    [state.delegate.shieldController refresh];
  }
}

void CleanWindow::PlatformUpdateBookmarksUI() {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  if (NSButton* star = state.bookmark_button) {
    bool bookmarked = IsActiveTabBookmarked();
    star.image = [NSImage
        imageWithSystemSymbolName:bookmarked ? @"star.fill" : @"star"
         accessibilityDescription:bookmarked ? @"Remove Bookmark"
                                             : @"Bookmark This Tab"];
    star.contentTintColor = bookmarked ? [NSColor systemYellowColor] : nil;
    star.toolTip = bookmarked ? @"Remove bookmark (⌘D)"
                              : @"Bookmark this tab (⌘D)";
  }
  LayoutMacChrome(this);
  RebuildMacBookmarksBar(this);
}

void CleanWindow::PlatformSetTabFullscreen(bool fullscreen) {
  if (!g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  NSWindow* window = state.delegate.window;
  if (!window) {
    return;
  }

  bool already_window_fs =
      (window.styleMask & NSWindowStyleMaskFullScreen) != 0;

  if (fullscreen) {
    if (!state.tab_fullscreen) {
      state.was_window_fullscreen = already_window_fs;
    }
    state.tab_fullscreen = true;
    LayoutMacChrome(this);
    if (!already_window_fs) {
      [window toggleFullScreen:nil];
    }
  } else {
    state.tab_fullscreen = false;
    LayoutMacChrome(this);
    if (already_window_fs && !state.was_window_fullscreen) {
      [window toggleFullScreen:nil];
    }
    state.was_window_fullscreen = false;
  }
}

void CleanWindow::PlatformActivate(content::WebContents* contents) {
  contents->Focus();
  if (g_window_map && g_window_map->contains(this)) {
    [(*g_window_map)[this].delegate.window makeKeyAndOrderFront:nil];
  }
  [NSApp activateIgnoringOtherApps:YES];
}

bool CleanWindow::PlatformPreHandleKeyboardEvent(
    const input::NativeWebKeyboardEvent& event) {
  if (event.GetType() != blink::WebInputEvent::Type::kRawKeyDown ||
      !g_window_map || !g_window_map->contains(this)) {
    return false;
  }
  NSEvent* ns_event = event.os_event.Get();
  if (!ns_event || ns_event.type != NSEventTypeKeyDown) {
    return false;
  }

  constexpr NSEventModifierFlags kShortcutModMask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift |
      NSEventModifierFlagOption | NSEventModifierFlagControl;
  NSEventModifierFlags mods = ns_event.modifierFlags & kShortcutModMask;
  NSString* chars = [ns_event.charactersIgnoringModifiers lowercaseString];

  // Exit HTML5/video fullscreen on Escape.
  if (mods == 0 && ns_event.keyCode == 53 && IsTabFullscreen()) {
    ExitTabFullscreen();
    return true;
  }

  // Intercept core browser shortcuts BEFORE web page JS can swallow them.
  if (mods == NSEventModifierFlagCommand) {
    if (!ShouldHideToolbar() && [chars isEqualToString:@"l"]) {
      PlatformFocusURLBar();
      return true;
    }
    if (!ShouldHideToolbar() && [chars isEqualToString:@"d"]) {
      ToggleBookmarkForActiveTab();
      return true;
    }
    if ([chars isEqualToString:@"t"]) {
      AddNewBlankTab();
      return true;
    }
    if ([chars isEqualToString:@"w"]) {
      CloseActiveTab();
      return true;
    }
    if ([chars isEqualToString:@"r"]) {
      Reload();
      return true;
    }
    if ([chars isEqualToString:@"."]) {
      Stop();
      return true;
    }
    if ([chars isEqualToString:@"["]) {
      GoBackOrForward(-1);
      return true;
    }
    if ([chars isEqualToString:@"]"]) {
      GoBackOrForward(1);
      return true;
    }
    if ([chars isEqualToString:@"="] || [chars isEqualToString:@"+"]) {
      ZoomIn();
      return true;
    }
    if ([chars isEqualToString:@"-"]) {
      ZoomOut();
      return true;
    }
    if ([chars isEqualToString:@"0"]) {
      ResetZoom();
      return true;
    }
    if ([chars isEqualToString:@"n"]) {
      [NSApp sendAction:@selector(newDocument:) to:nil from:nil];
      return true;
    }
    if (chars.length == 1) {
      unichar ch = [chars characterAtIndex:0];
      if (ch >= '1' && ch <= '9') {
        size_t idx = (ch == '9') ? (tabs_.size() - 1)
                                 : static_cast<size_t>(ch - '1');
        if (idx < tabs_.size()) {
          SelectTab(idx);
        }
        return true;
      }
    }
  }

  if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
    if ([chars isEqualToString:@"n"]) {
      [NSApp sendAction:@selector(newIncognitoWindow:) to:nil from:nil];
      return true;
    }
    if ([chars isEqualToString:@"r"]) {
      ReloadBypassingCache();
      return true;
    }
    if ([chars isEqualToString:@"w"]) {
      Close();
      return true;
    }
    if (!ShouldHideToolbar() && [chars isEqualToString:@"b"]) {
      ToggleBookmarksBar();
      return true;
    }
    if ([chars isEqualToString:@"="] || [chars isEqualToString:@"+"]) {
      ZoomIn();
      return true;
    }
    if (ns_event.keyCode == 51) {  // Cmd+Shift+Delete
      [NSApp sendAction:@selector(clearBrowsingData:) to:nil from:nil];
      return true;
    }
    if ([chars isEqualToString:@"}"] || [chars isEqualToString:@"]"]) {
      SelectNextTab();
      return true;
    }
    if ([chars isEqualToString:@"{"] || [chars isEqualToString:@"["]) {
      SelectPreviousTab();
      return true;
    }
  }

  if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagOption)) {
    if (ns_event.keyCode == 124) {  // Cmd+Option+Right
      SelectNextTab();
      return true;
    }
    if (ns_event.keyCode == 123) {  // Cmd+Option+Left
      SelectPreviousTab();
      return true;
    }
  }

  if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagControl) &&
      [chars isEqualToString:@"f"]) {
    [(*g_window_map)[this].delegate.window toggleFullScreen:nil];
    return true;
  }

  if ((mods == NSEventModifierFlagControl ||
       mods == (NSEventModifierFlagControl | NSEventModifierFlagShift)) &&
      ns_event.keyCode == 48) {  // Ctrl+Tab / Ctrl+Shift+Tab
    if (mods & NSEventModifierFlagShift) {
      SelectPreviousTab();
    } else {
      SelectNextTab();
    }
    return true;
  }

  return false;
}

bool CleanWindow::PlatformHandleKeyboardEvent(
    const input::NativeWebKeyboardEvent& event) {
  if (event.skip_if_unhandled || !g_window_map ||
      !g_window_map->contains(this)) {
    return false;
  }
  NSEvent* ns_event = event.os_event.Get();
  if (ns_event && ns_event.type == NSEventTypeKeyDown) {
    if (event.GetType() == blink::WebInputEvent::Type::kRawKeyDown) {
      constexpr NSEventModifierFlags kShortcutModMask =
          NSEventModifierFlagCommand | NSEventModifierFlagShift |
          NSEventModifierFlagOption | NSEventModifierFlagControl;
      NSEventModifierFlags mods = ns_event.modifierFlags & kShortcutModMask;
      // Handle Cmd+Left / Cmd+Right only after the renderer did not consume
      // them for text caret navigation inside inputs.
      if (mods == NSEventModifierFlagCommand) {
        if (ns_event.keyCode == 123) {
          GoBackOrForward(-1);
          return true;
        }
        if (ns_event.keyCode == 124) {
          GoBackOrForward(1);
          return true;
        }
      }
    }
    return [NSApp.mainMenu performKeyEquivalent:ns_event] == YES;
  }
  return false;
}

bool CleanWindow::PlatformHandleContextMenu(
    content::RenderFrameHost& render_frame_host,
    const content::ContextMenuParams& params) {
  content::WebContents* wc =
      content::WebContents::FromRenderFrameHost(&render_frame_host);
  if (!wc) {
    return false;
  }
  NSView* web_view = wc->GetNativeView().GetNativeNSView();
  if (!web_view || !web_view.window) {
    return false;
  }

  const GURL page_url = wc->GetVisibleURL();
  CleanPageContextMenuHandler* handler = [[CleanPageContextMenuHandler alloc]
      initWithWindow:this
         webContents:wc
               rfhId:render_frame_host.GetGlobalId()
             linkURL:params.link_url
              srcURL:params.src_url
             pageURL:page_url
                   x:params.x
                   y:params.y];

  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  menu.autoenablesItems = NO;

  auto add_item = [&](NSString* title, SEL action, bool enabled) {
    NSMenuItem* item =
        [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = handler;
    item.enabled = enabled ? YES : NO;
    [menu addItem:item];
  };

  auto add_separator_if_needed = [&]() {
    if (menu.numberOfItems > 0 && ![menu.itemArray.lastObject isSeparatorItem]) {
      [menu addItem:[NSMenuItem separatorItem]];
    }
  };

  // 1. Link actions
  if (params.link_url.is_valid() && params.link_url.SchemeIsHTTPOrHTTPS()) {
    add_item(@"Open Link in New Tab", @selector(openLinkNewTab:), true);
    add_item(@"Open Link in Incognito Window", @selector(openLinkIncognito:),
             true);
    add_item(@"Copy Link Address", @selector(copyLinkAddress:), true);
    add_separator_if_needed();
  }

  // 2. Image actions
  if (params.has_image_contents && params.src_url.is_valid()) {
    if (params.src_url.SchemeIsHTTPOrHTTPS()) {
      add_item(@"Open Image in New Tab", @selector(openImageNewTab:), true);
    }
    add_item(@"Copy Image", @selector(copyImage:), true);
    add_item(@"Copy Image Address", @selector(copyImageAddress:), true);
    add_separator_if_needed();
  }

  // 3. Editable input or selected text actions
  const bool has_selection = !params.selection_text.empty();
  if (params.is_editable) {
    add_item(@"Undo", @selector(doUndo:),
             (params.edit_flags & blink::kCanUndo) != 0);
    add_item(@"Redo", @selector(doRedo:),
             (params.edit_flags & blink::kCanRedo) != 0);
    add_separator_if_needed();
    add_item(@"Cut", @selector(doCut:),
             (params.edit_flags & blink::kCanCut) != 0);
    add_item(@"Copy", @selector(doCopy:),
             (params.edit_flags & blink::kCanCopy) != 0);
    add_item(@"Paste", @selector(doPaste:),
             (params.edit_flags & blink::kCanPaste) != 0);
    add_item(@"Paste and Match Style", @selector(doPasteAndMatchStyle:),
             (params.edit_flags & blink::kCanPaste) != 0);
    add_item(@"Select All", @selector(doSelectAll:),
             (params.edit_flags & blink::kCanSelectAll) != 0);
    add_separator_if_needed();
  } else if (has_selection) {
    add_item(@"Copy", @selector(doCopy:), true);
    add_item(@"Select All", @selector(doSelectAll:), true);
    add_separator_if_needed();
  }

  // 4. Page navigation & bookmark actions (no Inspect / DevTools)
  add_item(@"Back", @selector(doBack:), wc->GetController().CanGoBack());
  add_item(@"Forward", @selector(doForward:),
           wc->GetController().CanGoForward());
  add_item(@"Reload", @selector(doReload:), true);
  if (page_url.is_valid() && page_url.SchemeIsHTTPOrHTTPS()) {
    add_separator_if_needed();
    add_item(IsActiveTabBookmarked() ? @"Remove Bookmark"
                                     : @"Bookmark This Tab",
             @selector(doToggleBookmark:), true);
    add_item(@"Copy Page URL", @selector(copyPageURL:), true);
  }

  NSPoint loc =
      web_view.isFlipped
          ? NSMakePoint(params.x, params.y)
          : NSMakePoint(params.x, NSHeight(web_view.bounds) - params.y);
  [menu popUpMenuPositioningItem:nil atLocation:loc inView:web_view];
  return true;
}

bool CleanWindow::PlatformCloseWindow() {
  if (!g_window_map || !g_window_map->contains(this)) {
    return false;
  }
  [(*g_window_map)[this].delegate.window performClose:nil];
  return true;
}

void CleanWindow::PlatformCleanUp() {
  if (g_window_map) {
    g_window_map->erase(this);
  }
}

}  // namespace clean_engine
