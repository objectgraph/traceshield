#include "traceshield/browser/clean_bookmarks.h"
#include "traceshield/browser/clean_bookmarks_manager_mac.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_download_manager_delegate.h"
#include "traceshield/browser/clean_downloads_ui_mac.h"
#include "traceshield/browser/clean_pdf_view_mac.h"
#include "traceshield/browser/clean_settings.h"
#include "traceshield/browser/clean_settings_mac.h"
#include "traceshield/browser/clean_storage_inspector_mac.h"
#include "traceshield/browser/clean_window.h"

#import <Cocoa/Cocoa.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#import "base/apple/foundation_util.h"
#include "base/check_op.h"
#include "base/memory/raw_ptr.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "components/download/public/common/download_url_parameters.h"
#include "components/input/native_web_keyboard_event.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/download_manager.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "content/public/common/referrer.h"
#include "net/base/filename_util.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/mojom/referrer_policy.mojom-shared.h"
#include "skia/ext/skia_utils_mac.h"
#include "third_party/blink/public/common/context_menu_data/edit_flags.h"
#include "ui/display/screen.h"
#include "ui/gfx/native_ui_types.h"

@interface CleanShieldPopoverController : NSViewController
- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner;
- (void)refresh;
@end

@implementation CleanShieldPopoverController {
  base::WeakPtr<clean_engine::CleanWindow> _owner;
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
    _owner = owner ? owner->GetWeakPtr() : nullptr;
  }
  return self;
}

- (void)loadView {
  constexpr CGFloat kWidth = 340;
  constexpr CGFloat kHeight = 456;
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
      [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 86, kWidth - 32, kHeight - 346)];
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSBezelBorder;

  _logView = [[NSTextView alloc] initWithFrame:scroll.bounds];
  _logView.editable = NO;
  _logView.selectable = YES;
  _logView.font = [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightRegular];
  _logView.textContainerInset = NSMakeSize(4, 4);
  scroll.documentView = _logView;
  [root addSubview:scroll];

  NSButton* inspectBtn =
      [[NSButton alloc] initWithFrame:NSMakeRect(16, 48, kWidth - 32, 26)];
  inspectBtn.bezelStyle = NSBezelStyleRounded;
  inspectBtn.title = @"Inspect Cookies & Storage…";
  inspectBtn.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  inspectBtn.target = self;
  inspectBtn.action = @selector(inspectStorageClicked:);
  [root addSubview:inspectBtn];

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

- (void)inspectStorageClicked:(id)sender {
  if (_owner) {
    clean_engine::ShowStorageInspectorWindow(_owner->browser_context(),
                                             _owner->CurrentHost());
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
@property(strong) NSPopover* downloadsPopover;
@property(strong) NSViewController* downloadsController;
@property(weak) NSTextField* findField;
- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner
                      nsWindow:(NSWindow*)window;
- (clean_engine::CleanWindow*)owner;
- (void)detachAndCloseWindow;
- (void)hideAutocomplete;
- (void)findPrevClicked:(id)sender;
- (void)findNextClicked:(id)sender;
- (void)findCloseClicked:(id)sender;
- (void)autocompleteRowClicked:(id)sender;
- (void)toggleShieldPopover:(id)sender;
- (void)toggleDownloadsPopover:(id)sender;
- (void)toggleBookmarkClicked:(id)sender;
- (void)bookmarkItemClicked:(id)sender;
- (void)bookmarkFolderClicked:(id)sender;
- (void)bookmarksOverflowClicked:(id)sender;
- (void)openAllInFolderClicked:(id)sender;
- (void)openBookmarkInNewTabClicked:(id)sender;
- (void)openBookmarkInIncognitoClicked:(id)sender;
- (void)copyBookmarkLinkClicked:(id)sender;
- (void)editBookmarkClicked:(id)sender;
- (void)moveBookmarkToFolderClicked:(id)sender;
- (void)removeBookmarkClicked:(id)sender;
- (void)addCurrentPageToFolderClicked:(id)sender;
- (void)renameBookmarkFolderClicked:(id)sender;
- (void)deleteBookmarkFolderClicked:(id)sender;
- (void)addBookmarkFromBarClicked:(id)sender;
- (void)newBookmarkFolderFromBarClicked:(id)sender;
- (void)manageBookmarksFromBarClicked:(id)sender;
- (void)hideBookmarksBarClicked:(id)sender;
- (void)selectTabClicked:(id)sender;
- (void)closeTabClicked:(id)sender;
- (void)togglePinTabClicked:(id)sender;
- (void)duplicateTabClicked:(id)sender;
- (void)moveTabToNewWindowClicked:(id)sender;
- (void)moveTabToOtherWindowClicked:(id)sender;
- (void)addTabClicked:(id)sender;
@end

namespace clean_engine {
void RebuildMacTabStrip(CleanWindow* win);
void RebuildMacBookmarksBar(CleanWindow* win);
void LayoutMacChrome(CleanWindow* win);
CleanWindow* FindDropTargetWindow(CleanWindow* source, NSPoint screen_pt);
void PositionMacWindowAtDropPoint(CleanWindow* win, NSPoint screen_pt);
std::optional<size_t> TabIndexAtBarX(CleanWindow* win,
                                     CGFloat bar_x,
                                     bool pinned_only);
}  // namespace clean_engine

@interface CleanTabDragButton : NSButton
- (instancetype)initWithFrame:(NSRect)frame
                     delegate:(CleanWindowDelegate*)delegate
                     tabIndex:(size_t)tabIndex
                     isPinned:(BOOL)isPinned
                     tabTitle:(NSString*)tabTitle
                      favicon:(NSImage*)favicon;
@end

@implementation CleanTabDragButton {
  __weak CleanWindowDelegate* _windowDelegate;
  size_t _tabIndex;
  BOOL _isPinned;
  NSString* __strong _tabTitle;
  NSImage* __strong _favicon;
}

- (instancetype)initWithFrame:(NSRect)frame
                     delegate:(CleanWindowDelegate*)delegate
                     tabIndex:(size_t)tabIndex
                     isPinned:(BOOL)isPinned
                     tabTitle:(NSString*)tabTitle
                      favicon:(NSImage*)favicon {
  if ((self = [super initWithFrame:frame])) {
    _windowDelegate = delegate;
    _tabIndex = tabIndex;
    _isPinned = isPinned;
    _tabTitle = [tabTitle copy];
    _favicon = favicon;
  }
  return self;
}

- (void)mouseDown:(NSEvent*)downEvent {
  CleanWindowDelegate* delegate = _windowDelegate;
  if (!delegate || !delegate.owner) {
    [super mouseDown:downEvent];
    return;
  }

  NSWindow* sourceWindow = delegate.window;
  const NSPoint startScreen = [NSEvent mouseLocation];
  size_t currentIdx = _tabIndex;
  BOOL isPinned = _isPinned;
  NSString* tabTitle = _tabTitle ?: @"Tab";
  NSImage* favicon = _favicon;

  BOOL dragged = NO;
  BOOL tornOff = NO;
  NSPanel* dragPreview = nil;
  NSTextField* badgeLabel = nil;

  auto ensurePreview = [&](NSPoint screenPt) {
    if (dragPreview) {
      return;
    }
    constexpr CGFloat kW = 248;
    constexpr CGFloat kH = 34;
    NSRect frame = NSMakeRect(screenPt.x - kW / 2.0, screenPt.y - kH / 2.0, kW, kH);
    dragPreview = [[NSPanel alloc]
        initWithContentRect:frame
                  styleMask:NSWindowStyleMaskBorderless
                    backing:NSBackingStoreBuffered
                      defer:NO];
    dragPreview.level = NSFloatingWindowLevel;
    dragPreview.opaque = NO;
    dragPreview.backgroundColor = NSColor.clearColor;
    dragPreview.hasShadow = YES;
    dragPreview.ignoresMouseEvents = YES;

    NSVisualEffectView* vfx =
        [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, kW, kH)];
    vfx.material = NSVisualEffectMaterialPopover;
    vfx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    vfx.state = NSVisualEffectStateActive;
    vfx.wantsLayer = YES;
    vfx.layer.cornerRadius = 8;
    vfx.layer.borderWidth = 1;
    vfx.layer.borderColor =
        [NSColor.controlAccentColor colorWithAlphaComponent:0.6].CGColor;

    NSImageView* iv =
        [[NSImageView alloc] initWithFrame:NSMakeRect(8, (kH - 16) / 2.0, 16, 16)];
    iv.image = favicon;
    iv.imageScaling = NSImageScaleProportionallyDown;
    [vfx addSubview:iv];

    NSTextField* lbl = [NSTextField labelWithString:tabTitle];
    lbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    lbl.frame = NSMakeRect(28, (kH - 16) / 2.0, 134, 16);
    [vfx addSubview:lbl];

    badgeLabel = [NSTextField labelWithString:@"New Window"];
    badgeLabel.font = [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold];
    badgeLabel.alignment = NSTextAlignmentRight;
    badgeLabel.textColor = [NSColor controlAccentColor];
    badgeLabel.frame = NSMakeRect(kW - 84, (kH - 14) / 2.0, 76, 14);
    [vfx addSubview:badgeLabel];

    dragPreview.contentView = vfx;
    [dragPreview orderFront:nil];
  };

  while (true) {
    NSEvent* ev = [NSApp
        nextEventMatchingMask:(NSEventMaskLeftMouseDragged |
                               NSEventMaskLeftMouseUp | NSEventMaskKeyDown)
                    untilDate:[NSDate distantFuture]
                       inMode:NSEventTrackingRunLoopMode
                      dequeue:YES];
    if (!ev) {
      break;
    }
    if (ev.type == NSEventTypeKeyDown) {
      if (ev.keyCode == 53) {  // Escape cancels tear-off drag
        dragged = YES;
        tornOff = NO;
        break;
      }
      continue;
    }

    const NSPoint curScreen = [NSEvent mouseLocation];
    const CGFloat dx = curScreen.x - startScreen.x;
    const CGFloat dy = curScreen.y - startScreen.y;

    if (ev.type == NSEventTypeLeftMouseDragged) {
      if (!dragged && hypot(dx, dy) >= 6.0) {
        dragged = YES;
        if (clean_engine::CleanWindow* owner = delegate.owner) {
          owner->SelectTab(currentIdx);
        }
      }
      if (!dragged) {
        continue;
      }

      clean_engine::CleanWindow* owner = delegate.owner;
      if (!owner) {
        break;
      }

      // Vertical drag beyond 34pt from start tears the tab off the strip.
      const BOOL wantsTearOff = (fabs(dy) > 34.0);
      clean_engine::CleanWindow* hoverTarget =
          clean_engine::FindDropTargetWindow(owner, curScreen);

      if (wantsTearOff || hoverTarget != nullptr) {
        tornOff = YES;
        ensurePreview(curScreen);
        NSRect pf = dragPreview.frame;
        pf.origin.x = curScreen.x - pf.size.width / 2.0;
        pf.origin.y = curScreen.y - pf.size.height / 2.0;
        [dragPreview setFrame:pf display:NO];
        if (hoverTarget) {
          badgeLabel.stringValue = @"Move Here";
        } else if (owner->tab_count() > 1) {
          badgeLabel.stringValue = @"New Window";
        } else {
          badgeLabel.stringValue = @"";
        }
      } else {
        tornOff = NO;
        if (dragPreview) {
          [dragPreview orderOut:nil];
          dragPreview = nil;
          badgeLabel = nil;
        }
        // Horizontal drag inside the tab bar reorders tabs live.
        NSPoint winPt = [sourceWindow convertPointFromScreen:curScreen];
        if (auto targetIdx = clean_engine::TabIndexAtBarX(
                owner, winPt.x, isPinned == YES)) {
          if (*targetIdx != currentIdx) {
            owner->ReorderTab(currentIdx, *targetIdx);
            currentIdx = *targetIdx;
          }
        }
      }
    } else if (ev.type == NSEventTypeLeftMouseUp) {
      if (dragPreview) {
        [dragPreview orderOut:nil];
        dragPreview = nil;
        badgeLabel = nil;
      }
      clean_engine::CleanWindow* owner = delegate.owner;
      if (!owner) {
        break;
      }
      if (!dragged) {
        owner->SelectTab(currentIdx);
      } else if (tornOff) {
        clean_engine::CleanWindow* target =
            clean_engine::FindDropTargetWindow(owner, curScreen);
        if (target) {
          owner->MoveTabToWindow(currentIdx, target);
        } else if (owner->tab_count() > 1) {
          if (clean_engine::CleanWindow* newWin =
                  owner->MoveTabToNewWindow(currentIdx)) {
            clean_engine::PositionMacWindowAtDropPoint(newWin, curScreen);
          }
        }
      }
      break;
    }
  }

  if (dragPreview) {
    [dragPreview orderOut:nil];
  }
}

@end

@implementation CleanWindowDelegate {
  raw_ptr<clean_engine::CleanWindow> _owner;
  NSWindow* __strong _window;
  NSPanel* __strong _autocompletePanel;
  std::vector<clean_engine::BookmarkMatch> _autocompleteMatches;
  int _autocompleteSelected;
  BOOL _suppressInlineOnce;
  BOOL _applyingAutocomplete;
  GURL _inlineCompletedURL;
  GURL _selectedMatchURL;
}

@synthesize window = _window;
@synthesize shieldPopover = _shieldPopover;
@synthesize shieldController = _shieldController;
@synthesize downloadsPopover = _downloadsPopover;
@synthesize downloadsController = _downloadsController;
@synthesize findField = _findField;

- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner
                      nsWindow:(NSWindow*)window {
  if ((self = [super init])) {
    _owner = owner;
    _window = window;
    _autocompleteSelected = -1;
    window.delegate = self;
  }
  return self;
}

- (clean_engine::CleanWindow*)owner {
  return _owner.get();
}

- (void)hideAutocomplete {
  _autocompleteMatches.clear();
  _autocompleteSelected = -1;
  _inlineCompletedURL = GURL();
  _selectedMatchURL = GURL();
  if (_autocompletePanel) {
    if (_window) {
      [_window removeChildWindow:_autocompletePanel];
    }
    [_autocompletePanel orderOut:nil];
    _autocompletePanel = nil;
  }
}

- (void)showAutocompleteForField:(NSTextField*)urlField {
  if (!_window || !urlField || _autocompleteMatches.empty()) {
    [self hideAutocomplete];
    return;
  }

  constexpr CGFloat kRowH = 38.0;
  constexpr CGFloat kPadV = 6.0;
  NSRect fieldInWin = [urlField convertRect:urlField.bounds toView:nil];
  NSRect fieldScreen = [_window convertRectToScreen:fieldInWin];
  const CGFloat panelW = std::max<CGFloat>(280.0, fieldScreen.size.width);
  const CGFloat panelH =
      static_cast<CGFloat>(_autocompleteMatches.size()) * kRowH + kPadV * 2.0;
  const NSRect panelFrame = NSMakeRect(
      fieldScreen.origin.x, fieldScreen.origin.y - panelH - 4.0, panelW, panelH);

  if (!_autocompletePanel) {
    _autocompletePanel = [[NSPanel alloc]
        initWithContentRect:panelFrame
                  styleMask:(NSWindowStyleMaskBorderless |
                             NSWindowStyleMaskNonactivatingPanel)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    _autocompletePanel.opaque = NO;
    _autocompletePanel.backgroundColor = NSColor.clearColor;
    _autocompletePanel.hasShadow = YES;
    _autocompletePanel.hidesOnDeactivate = YES;
    [_window addChildWindow:_autocompletePanel ordered:NSWindowAbove];
  } else {
    [_autocompletePanel setFrame:panelFrame display:NO];
  }

  NSVisualEffectView* vfx =
      [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, panelW, panelH)];
  vfx.material = NSVisualEffectMaterialPopover;
  vfx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  vfx.state = NSVisualEffectStateActive;
  vfx.wantsLayer = YES;
  vfx.layer.cornerRadius = 8.0;
  vfx.layer.borderWidth = 1.0;
  vfx.layer.borderColor =
      [NSColor.separatorColor colorWithAlphaComponent:0.5].CGColor;

  for (size_t i = 0; i < _autocompleteMatches.size(); ++i) {
    const auto& match = _autocompleteMatches[i];
    const CGFloat rowY =
        panelH - kPadV - static_cast<CGFloat>(i + 1) * kRowH;
    NSView* row =
        [[NSView alloc] initWithFrame:NSMakeRect(4, rowY, panelW - 8, kRowH)];
    row.wantsLayer = YES;
    row.layer.cornerRadius = 6.0;
    if (static_cast<int>(i) == _autocompleteSelected) {
      row.layer.backgroundColor =
          [NSColor.controlAccentColor colorWithAlphaComponent:0.22].CGColor;
    }

    NSImageView* icon = [[NSImageView alloc]
        initWithFrame:NSMakeRect(10, (kRowH - 14) / 2.0, 14, 14)];
    NSImage* star = [NSImage imageWithSystemSymbolName:@"bookmark.fill"
                              accessibilityDescription:@"Bookmark"];
    icon.image = star;
    icon.contentTintColor = [NSColor controlAccentColor];
    icon.imageScaling = NSImageScaleProportionallyDown;
    [row addSubview:icon];

    NSTextField* titleLbl = [NSTextField
        labelWithString:base::SysUTF16ToNSString(match.item.title)];
    titleLbl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    titleLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    titleLbl.frame = NSMakeRect(30, 19, panelW - 46, 15);
    [row addSubview:titleLbl];

    NSTextField* urlLbl = [NSTextField
        labelWithString:base::SysUTF8ToNSString(match.item.url.spec())];
    urlLbl.font = [NSFont systemFontOfSize:10.5];
    urlLbl.textColor = [NSColor secondaryLabelColor];
    urlLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    urlLbl.frame = NSMakeRect(30, 4, panelW - 46, 14);
    [row addSubview:urlLbl];

    NSButton* hit = [[NSButton alloc]
        initWithFrame:NSMakeRect(0, 0, panelW - 8, kRowH)];
    hit.bordered = NO;
    hit.transparent = YES;
    hit.tag = static_cast<NSInteger>(i);
    hit.target = self;
    hit.action = @selector(autocompleteRowClicked:);
    [row addSubview:hit];

    [vfx addSubview:row];
  }

  _autocompletePanel.contentView = vfx;
  [_autocompletePanel orderFront:nil];
}

- (void)autocompleteRowClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx < 0 || static_cast<size_t>(idx) >= _autocompleteMatches.size() ||
      !_owner) {
    [self hideAutocomplete];
    return;
  }
  GURL target = _autocompleteMatches[static_cast<size_t>(idx)].item.url;
  [self hideAutocomplete];
  _owner->LoadURL(target);
}

- (void)windowDidResignKey:(NSNotification*)notification {
  [self hideAutocomplete];
}

- (void)detachAndCloseWindow {
  [self hideAutocomplete];
  if (_shieldPopover.shown) {
    [_shieldPopover close];
  }
  _shieldPopover = nil;
  _shieldController = nil;
  if (_downloadsPopover.shown) {
    [_downloadsPopover close];
  }
  _downloadsPopover = nil;
  _downloadsController = nil;
  _owner = nullptr;
  NSWindow* win = _window;
  _window = nil;
  if (win) {
    for (NSWindow* sheet in [win.sheets copy]) {
      [win endSheet:sheet returnCode:NSModalResponseAbort];
    }
    win.delegate = nil;
    [win close];
  }
}

- (BOOL)windowShouldClose:(id)sender {
  CHECK_EQ(base::apple::ObjCCastStrict<NSWindow>(sender), _window);
  [self hideAutocomplete];
  if (_shieldPopover.shown) {
    [_shieldPopover close];
  }
  _shieldPopover = nil;
  _shieldController = nil;
  if (_downloadsPopover.shown) {
    [_downloadsPopover close];
  }
  _downloadsPopover = nil;
  _downloadsController = nil;
  _window.delegate = nil;
  _window = nil;
  _owner.ClearAndDelete();
  return YES;
}

- (void)windowDidResize:(NSNotification*)notification {
  [self hideAutocomplete];
  if (_owner) {
    clean_engine::LayoutMacChrome(_owner.get());
    clean_engine::RebuildMacTabStrip(_owner.get());
    clean_engine::RebuildMacBookmarksBar(_owner.get());
  }
}

- (void)windowDidBecomeMain:(NSNotification*)notification {
  if (_owner) {
    clean_engine::CleanWindow::RecordFocusedWindow(_owner.get());
  }
}

- (void)windowDidBecomeKey:(NSNotification*)notification {
  if (_owner) {
    clean_engine::CleanWindow::RecordFocusedWindow(_owner.get());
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
  if (_owner) {
    _owner->ActionPerformed(static_cast<int>([sender tag]));
  }
}

- (void)controlTextDidChange:(NSNotification*)notification {
  NSTextField* field = base::apple::ObjCCast<NSTextField>(notification.object);
  if (!field) {
    return;
  }
  if (field == _findField) {
    if (_owner) {
      NSText* editor = [field currentEditor];
      NSString* text = editor ? editor.string : field.stringValue;
      _owner->FindInPage(base::SysNSStringToUTF16(text ?: @""),
                         /*forward=*/true, /*new_session=*/true);
    }
    return;
  }
  if (_applyingAutocomplete) {
    return;
  }
  NSTextField* urlField = field;
  NSText* editor = [urlField currentEditor];
  if (!editor) {
    [self hideAutocomplete];
    return;
  }

  const BOOL suppressInline = _suppressInlineOnce;
  _suppressInlineOnce = NO;
  _inlineCompletedURL = GURL();
  _selectedMatchURL = GURL();

  std::string typed = base::SysNSStringToUTF8(editor.string);
  _autocompleteMatches =
      clean_engine::CleanBookmarksStore::Get()->Search(typed, 6);
  if (_autocompleteMatches.empty()) {
    [self hideAutocomplete];
    return;
  }

  _autocompleteSelected = 0;

  // Apply inline prefix completion only when typing forward with caret at end.
  const NSRange sel = editor.selectedRange;
  const BOOL caretAtEnd =
      (sel.length == 0 && sel.location == editor.string.length);
  const auto& top = _autocompleteMatches[0];
  if (!suppressInline && caretAtEnd && !top.inline_text.empty() &&
      top.inline_text.size() > typed.size()) {
    NSString* fullNS = base::SysUTF8ToNSString(top.inline_text);
    NSUInteger typedLen = editor.string.length;
    if (fullNS.length > typedLen) {
      NSString* suffix = [fullNS substringFromIndex:typedLen];
      NSString* combined = [editor.string stringByAppendingString:suffix];
      _applyingAutocomplete = YES;
      editor.string = combined;
      [editor setSelectedRange:NSMakeRange(typedLen,
                                           combined.length - typedLen)];
      _applyingAutocomplete = NO;
      _inlineCompletedURL = top.item.url;
    }
  }

  [self showAutocompleteForField:urlField];
}

- (void)controlTextDidEndEditing:(NSNotification*)notification {
  [self hideAutocomplete];
}

- (BOOL)control:(NSControl*)control
               textView:(NSTextView*)textView
    doCommandBySelector:(SEL)commandSelector {
  if (control == _findField) {
    if (commandSelector == @selector(insertNewline:)) {
      if (_owner) {
        NSEventModifierFlags mods = NSApp.currentEvent.modifierFlags;
        if (mods & NSEventModifierFlagShift) {
          _owner->FindPrevious();
        } else {
          _owner->FindNext();
        }
      }
      return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
      if (_owner) {
        _owner->HideFindBar();
      }
      return YES;
    }
    return NO;
  }

  if (commandSelector == @selector(deleteBackward:) ||
      commandSelector == @selector(deleteForward:) ||
      commandSelector == @selector(deleteWordBackward:) ||
      commandSelector == @selector(deleteWordForward:)) {
    _suppressInlineOnce = YES;
    _inlineCompletedURL = GURL();
    _selectedMatchURL = GURL();
    return NO;
  }

  if (commandSelector == @selector(moveDown:) && !_autocompleteMatches.empty()) {
    int count = static_cast<int>(_autocompleteMatches.size());
    _autocompleteSelected = (_autocompleteSelected + 1) % count;
    const GURL& url =
        _autocompleteMatches[static_cast<size_t>(_autocompleteSelected)]
            .item.url;
    _selectedMatchURL = url;
    _inlineCompletedURL = GURL();
    _applyingAutocomplete = YES;
    textView.string = base::SysUTF8ToNSString(url.spec());
    [textView setSelectedRange:NSMakeRange(textView.string.length, 0)];
    _applyingAutocomplete = NO;
    if (NSTextField* f = base::apple::ObjCCast<NSTextField>(control)) {
      [self showAutocompleteForField:f];
    }
    return YES;
  }

  if (commandSelector == @selector(moveUp:) && !_autocompleteMatches.empty()) {
    int count = static_cast<int>(_autocompleteMatches.size());
    _autocompleteSelected =
        (_autocompleteSelected <= 0) ? (count - 1) : (_autocompleteSelected - 1);
    const GURL& url =
        _autocompleteMatches[static_cast<size_t>(_autocompleteSelected)]
            .item.url;
    _selectedMatchURL = url;
    _inlineCompletedURL = GURL();
    _applyingAutocomplete = YES;
    textView.string = base::SysUTF8ToNSString(url.spec());
    [textView setSelectedRange:NSMakeRange(textView.string.length, 0)];
    _applyingAutocomplete = NO;
    if (NSTextField* f = base::apple::ObjCCast<NSTextField>(control)) {
      [self showAutocompleteForField:f];
    }
    return YES;
  }

  if (commandSelector == @selector(insertTab:) && !_autocompleteMatches.empty()) {
    size_t idx =
        (_autocompleteSelected >= 0 &&
         static_cast<size_t>(_autocompleteSelected) < _autocompleteMatches.size())
            ? static_cast<size_t>(_autocompleteSelected)
            : 0;
    const GURL& url = _autocompleteMatches[idx].item.url;
    _selectedMatchURL = url;
    _inlineCompletedURL = GURL();
    _applyingAutocomplete = YES;
    textView.string = base::SysUTF8ToNSString(url.spec());
    [textView setSelectedRange:NSMakeRange(textView.string.length, 0)];
    _applyingAutocomplete = NO;
    [self hideAutocomplete];
    return YES;
  }

  if (commandSelector == @selector(insertNewline:)) {
    GURL chosen = _selectedMatchURL.is_valid() ? _selectedMatchURL
                                               : _inlineCompletedURL;
    std::string value = base::SysNSStringToUTF8(textView.string);
    [self hideAutocomplete];
    if (_owner) {
      if (chosen.is_valid()) {
        _owner->LoadURL(chosen);
      } else {
        _owner->URLEntered(value);
      }
    }
    return YES;
  }

  if (commandSelector == @selector(cancelOperation:)) {
    if (_autocompletePanel) {
      if (_inlineCompletedURL.is_valid()) {
        NSRange sel = textView.selectedRange;
        if (sel.length > 0 && NSMaxRange(sel) == textView.string.length) {
          _applyingAutocomplete = YES;
          textView.string = [textView.string substringToIndex:sel.location];
          [textView setSelectedRange:NSMakeRange(textView.string.length, 0)];
          _applyingAutocomplete = NO;
        }
      }
      [self hideAutocomplete];
      return YES;
    }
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

- (void)moveTabToNewWindowClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->MoveTabToNewWindow(static_cast<size_t>(idx));
  }
}

- (void)moveTabToOtherWindowClicked:(id)sender {
  if (!_owner) {
    return;
  }
  NSMenuItem* item = base::apple::ObjCCast<NSMenuItem>(sender);
  if (!item || !item.representedObject) {
    return;
  }
  NSInteger idx = item.tag;
  CleanWindowDelegate* targetDelegate =
      base::apple::ObjCCast<CleanWindowDelegate>(item.representedObject);
  if (idx >= 0 && targetDelegate && targetDelegate.owner) {
    _owner->MoveTabToWindow(static_cast<size_t>(idx), targetDelegate.owner);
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

- (void)bookmarkFolderClicked:(id)sender {
  NSButton* btn = [sender isKindOfClass:[NSButton class]] ? sender : nil;
  if (!btn || !_owner) {
    return;
  }
  auto* store = clean_engine::CleanBookmarksStore::Get();
  const auto& folders = store->folders();
  const NSInteger fidx = btn.tag;
  if (fidx < 0 || static_cast<size_t>(fidx) >= folders.size()) {
    return;
  }
  const std::string& folder = folders[static_cast<size_t>(fidx)];
  const auto& items = store->items();

  NSMenu* menu = [[NSMenu alloc] initWithTitle:base::SysUTF8ToNSString(folder)];
  size_t count = 0;
  for (size_t i = 0; i < items.size(); ++i) {
    if (items[i].folder != folder) {
      continue;
    }
    ++count;
    NSString* title = base::SysUTF16ToNSString(items[i].title);
    NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:title
                                                action:@selector(bookmarkItemClicked:)
                                         keyEquivalent:@""];
    mi.target = self;
    mi.tag = static_cast<NSInteger>(i);
    mi.toolTip = base::SysUTF8ToNSString(items[i].url.spec());
    [menu addItem:mi];
  }
  if (count == 0) {
    NSMenuItem* empty = [[NSMenuItem alloc] initWithTitle:@"(Empty Folder)"
                                                   action:nil
                                            keyEquivalent:@""];
    empty.enabled = NO;
    [menu addItem:empty];
  } else if (count >= 2) {
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem* openAll = [[NSMenuItem alloc]
        initWithTitle:[NSString stringWithFormat:@"Open All (%zu) in New Tabs",
                                                 count]
               action:@selector(openAllInFolderClicked:)
        keyEquivalent:@""];
    openAll.target = self;
    openAll.representedObject = base::SysUTF8ToNSString(folder);
    [menu addItem:openAll];
  }

  [menu addItem:[NSMenuItem separatorItem]];
  NSMenuItem* addHere = [[NSMenuItem alloc]
      initWithTitle:@"Add Current Page Here"
             action:@selector(addCurrentPageToFolderClicked:)
      keyEquivalent:@""];
  addHere.target = self;
  addHere.representedObject = base::SysUTF8ToNSString(folder);
  [menu addItem:addHere];

  NSPoint loc = btn.isFlipped
                    ? NSMakePoint(0, NSHeight(btn.bounds) + 3.0)
                    : NSMakePoint(0, -3.0);
  [menu popUpMenuPositioningItem:nil atLocation:loc inView:btn];
}

- (void)bookmarksOverflowClicked:(id)sender {
  NSButton* btn = [sender isKindOfClass:[NSButton class]] ? sender : nil;
  if (!btn || !_owner) {
    return;
  }
  NSMenu* menu = btn.menu;
  if (!menu) {
    return;
  }
  NSPoint loc = btn.isFlipped
                    ? NSMakePoint(0, NSHeight(btn.bounds) + 3.0)
                    : NSMakePoint(0, -3.0);
  [menu popUpMenuPositioningItem:nil atLocation:loc inView:btn];
}

- (void)openAllInFolderClicked:(id)sender {
  if (!_owner) {
    return;
  }
  NSString* folderNS = [sender representedObject];
  const std::string folder = base::SysNSStringToUTF8(folderNS ?: @"");
  if (folder.empty()) {
    return;
  }
  const auto& items = clean_engine::CleanBookmarksStore::Get()->items();
  std::vector<size_t> indices;
  for (size_t i = 0; i < items.size(); ++i) {
    if (items[i].folder == folder) {
      indices.push_back(i);
    }
  }
  if (indices.empty()) {
    return;
  }
  if (indices.size() >= 15) {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = [NSString
        stringWithFormat:@"Open %zu tabs from \"%@\"?", indices.size(),
                         folderNS];
    alert.informativeText =
        @"Opening many tabs at once can use significant memory.";
    [alert addButtonWithTitle:@"Open Tabs"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) {
      return;
    }
  }
  for (size_t idx : indices) {
    _owner->OpenBookmark(idx, /*new_tab=*/true);
  }
}

- (void)openBookmarkInNewTabClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->OpenBookmark(static_cast<size_t>(idx), /*new_tab=*/true);
  }
}

- (void)openBookmarkInIncognitoClicked:(id)sender {
  NSInteger idx = [sender tag];
  const auto& items = clean_engine::CleanBookmarksStore::Get()->items();
  auto* client = clean_engine::CleanContentBrowserClient::Get();
  if (idx >= 0 && static_cast<size_t>(idx) < items.size() && client &&
      client->off_the_record_browser_context()) {
    clean_engine::CleanWindow::CreateNewWindow(
        client->off_the_record_browser_context(),
        items[static_cast<size_t>(idx)].url, nullptr, gfx::Size());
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

- (void)populateBookmarkFolderPopup:(NSPopUpButton*)popup
                     selectedFolder:(const std::string&)selectedFolder {
  [popup removeAllItems];
  NSMenu* menu = popup.menu;
  NSMenuItem* barItem = [[NSMenuItem alloc] initWithTitle:@"Bookmarks Bar"
                                                   action:nil
                                            keyEquivalent:@""];
  barItem.representedObject = @"";
  [menu addItem:barItem];
  const auto& folders = clean_engine::CleanBookmarksStore::Get()->folders();
  NSInteger selectIdx = 0;
  for (size_t i = 0; i < folders.size(); ++i) {
    NSString* nsF = base::SysUTF8ToNSString(folders[i]);
    if (!nsF || nsF.length == 0) {
      continue;
    }
    NSMenuItem* fi = [[NSMenuItem alloc] initWithTitle:nsF
                                                action:nil
                                         keyEquivalent:@""];
    fi.representedObject = nsF;
    [menu addItem:fi];
    if (folders[i] == selectedFolder) {
      selectIdx = menu.numberOfItems - 1;
    }
  }
  [popup selectItemAtIndex:selectIdx];
}

- (GURL)normalizeBookmarkBarURL:(NSString*)rawNS {
  std::string raw = base::SysNSStringToUTF8(rawNS ?: @"");
  std::string trimmed;
  base::TrimWhitespaceASCII(raw, base::TRIM_ALL, &trimmed);
  if (trimmed.empty()) {
    return GURL();
  }
  GURL url(trimmed);
  if (!url.has_scheme()) {
    if (base::StartsWith(trimmed, "localhost") ||
        base::StartsWith(trimmed, "127.0.0.1") ||
        base::StartsWith(trimmed, "[::1]")) {
      url = GURL("http://" + trimmed);
    } else {
      url = GURL("https://" + trimmed);
    }
  }
  return url;
}

- (void)editBookmarkClicked:(id)sender {
  if (!_owner || !_window) {
    return;
  }
  NSInteger idx = [sender tag];
  auto* store = clean_engine::CleanBookmarksStore::Get();
  const auto& items = store->items();
  if (idx < 0 || static_cast<size_t>(idx) >= items.size()) {
    return;
  }
  const auto& item = items[static_cast<size_t>(idx)];
  const GURL originalURL = item.url;

  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Edit Bookmark";
  alert.informativeText = @"Update the bookmark title, URL, or folder.";
  [alert addButtonWithTitle:@"Save"];
  [alert addButtonWithTitle:@"Cancel"];

  NSView* acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 380, 98)];
  NSTextField* tLabel = [NSTextField labelWithString:@"Title:"];
  tLabel.frame = NSMakeRect(0, 74, 48, 18);
  [acc addSubview:tLabel];

  NSTextField* tField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(52, 70, 328, 24)];
  tField.stringValue = base::SysUTF16ToNSString(item.title);
  [acc addSubview:tField];

  NSTextField* uLabel = [NSTextField labelWithString:@"URL:"];
  uLabel.frame = NSMakeRect(0, 42, 48, 18);
  [acc addSubview:uLabel];

  NSTextField* uField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(52, 38, 328, 24)];
  uField.font =
      [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  uField.stringValue = base::SysUTF8ToNSString(item.url.spec());
  [acc addSubview:uField];

  NSTextField* fLabel = [NSTextField labelWithString:@"Folder:"];
  fLabel.frame = NSMakeRect(0, 10, 48, 18);
  [acc addSubview:fLabel];

  NSPopUpButton* fPopup =
      [[NSPopUpButton alloc] initWithFrame:NSMakeRect(50, 4, 330, 26)
                                 pullsDown:NO];
  [self populateBookmarkFolderPopup:fPopup selectedFolder:item.folder];
  [acc addSubview:fPopup];

  alert.accessoryView = acc;
  [alert layout];
  alert.window.initialFirstResponder = tField;

  __weak CleanWindowDelegate* weakSelf = self;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  CleanWindowDelegate* strongSelf = weakSelf;
                  if (resp != NSAlertFirstButtonReturn || !strongSelf) {
                    return;
                  }
                  GURL newURL =
                      [strongSelf normalizeBookmarkBarURL:uField.stringValue];
                  if (!newURL.is_valid() ||
                      !(newURL.SchemeIs("https") || newURL.SchemeIs("http") ||
                        newURL.SchemeIs("file"))) {
                    NSBeep();
                    return;
                  }
                  auto* s = clean_engine::CleanBookmarksStore::Get();
                  const auto& curItems = s->items();
                  size_t currentIdx = curItems.size();
                  for (size_t i = 0; i < curItems.size(); ++i) {
                    if (curItems[i].url == originalURL) {
                      currentIdx = i;
                      break;
                    }
                  }
                  if (currentIdx >= curItems.size()) {
                    return;
                  }
                  std::u16string newTitle =
                      base::SysNSStringToUTF16(tField.stringValue ?: @"");
                  NSString* rep = fPopup.selectedItem.representedObject;
                  std::string newFolder = base::SysNSStringToUTF8(rep ?: @"");
                  if (!s->UpdateBookmarkAt(currentIdx, newTitle, newURL,
                                           newFolder)) {
                    NSBeep();
                  }
                }];
}

- (void)moveBookmarkToFolderClicked:(id)sender {
  NSInteger idx = [sender tag];
  NSString* folderNS = [sender representedObject];
  if (idx < 0) {
    return;
  }
  clean_engine::CleanBookmarksStore::Get()->SetBookmarkFolder(
      static_cast<size_t>(idx), base::SysNSStringToUTF8(folderNS ?: @""));
}

- (void)removeBookmarkClicked:(id)sender {
  NSInteger idx = [sender tag];
  if (idx >= 0 && _owner) {
    _owner->RemoveBookmark(static_cast<size_t>(idx));
  }
}

- (void)addCurrentPageToFolderClicked:(id)sender {
  if (!_owner || !_owner->web_contents()) {
    return;
  }
  NSString* folderNS = [sender representedObject];
  const std::string folder = base::SysNSStringToUTF8(folderNS ?: @"");
  const GURL url = _owner->web_contents()->GetVisibleURL();
  if (!url.is_valid() ||
      !(url.SchemeIs("https") || url.SchemeIs("http") || url.SchemeIs("file"))) {
    NSBeep();
    return;
  }
  clean_engine::CleanBookmarksStore::Get()->AddBookmark(
      _owner->web_contents()->GetTitle(), url, folder);
}

- (void)renameBookmarkFolderClicked:(id)sender {
  if (!_window) {
    return;
  }
  NSString* oldNS = [sender representedObject];
  const std::string oldName = base::SysNSStringToUTF8(oldNS ?: @"");
  if (oldName.empty()) {
    return;
  }
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Rename Folder";
  alert.informativeText = @"Enter a new name for this bookmark folder.";
  [alert addButtonWithTitle:@"Rename"];
  [alert addButtonWithTitle:@"Cancel"];

  NSTextField* nameField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
  nameField.stringValue = oldNS;
  alert.accessoryView = nameField;
  [alert layout];
  alert.window.initialFirstResponder = nameField;

  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  if (resp != NSAlertFirstButtonReturn) {
                    return;
                  }
                  std::string newName =
                      base::SysNSStringToUTF8(nameField.stringValue ?: @"");
                  if (!clean_engine::CleanBookmarksStore::Get()->RenameFolder(
                          oldName, newName)) {
                    NSBeep();
                  }
                }];
}

- (void)deleteBookmarkFolderClicked:(id)sender {
  if (!_window) {
    return;
  }
  NSString* folderNS = [sender representedObject];
  const std::string folder = base::SysNSStringToUTF8(folderNS ?: @"");
  if (folder.empty()) {
    return;
  }
  size_t count = 0;
  for (const auto& it : clean_engine::CleanBookmarksStore::Get()->items()) {
    if (it.folder == folder) {
      ++count;
    }
  }
  if (count == 0) {
    clean_engine::CleanBookmarksStore::Get()->DeleteFolder(folder, false);
    return;
  }
  NSAlert* alert = [[NSAlert alloc] init];
  alert.alertStyle = NSAlertStyleWarning;
  alert.messageText =
      [NSString stringWithFormat:@"Delete folder \"%@\"?", folderNS];
  alert.informativeText = [NSString
      stringWithFormat:@"This folder contains %zu bookmark%s. Move them to "
                       @"the Bookmarks Bar or delete them too?",
                       count, count == 1 ? "" : "s"];
  [alert addButtonWithTitle:@"Move to Bookmarks Bar"];
  [alert addButtonWithTitle:@"Delete Bookmarks Too"];
  [alert addButtonWithTitle:@"Cancel"];
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  if (resp == NSAlertFirstButtonReturn) {
                    clean_engine::CleanBookmarksStore::Get()->DeleteFolder(
                        folder, /*delete_bookmarks=*/false);
                  } else if (resp == NSAlertSecondButtonReturn) {
                    clean_engine::CleanBookmarksStore::Get()->DeleteFolder(
                        folder, /*delete_bookmarks=*/true);
                  }
                }];
}

- (void)addBookmarkFromBarClicked:(id)sender {
  if (!_owner || !_window) {
    return;
  }
  NSString* defaultTitle = @"";
  NSString* defaultURL = @"";
  if (content::WebContents* wc = _owner->web_contents()) {
    const GURL u = wc->GetVisibleURL();
    if (u.is_valid() &&
        (u.SchemeIs("https") || u.SchemeIs("http") || u.SchemeIs("file"))) {
      defaultTitle = base::SysUTF16ToNSString(wc->GetTitle());
      defaultURL = base::SysUTF8ToNSString(u.spec());
    }
  }

  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Add Bookmark";
  alert.informativeText = @"Enter a title, URL, and folder.";
  [alert addButtonWithTitle:@"Add"];
  [alert addButtonWithTitle:@"Cancel"];

  NSView* acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 380, 98)];
  NSTextField* tLabel = [NSTextField labelWithString:@"Title:"];
  tLabel.frame = NSMakeRect(0, 74, 48, 18);
  [acc addSubview:tLabel];

  NSTextField* tField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(52, 70, 328, 24)];
  tField.stringValue = defaultTitle;
  tField.placeholderString = @"Site title";
  [acc addSubview:tField];

  NSTextField* uLabel = [NSTextField labelWithString:@"URL:"];
  uLabel.frame = NSMakeRect(0, 42, 48, 18);
  [acc addSubview:uLabel];

  NSTextField* uField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(52, 38, 328, 24)];
  uField.font =
      [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  uField.stringValue = defaultURL;
  uField.placeholderString = @"https://example.com";
  [acc addSubview:uField];

  NSTextField* fLabel = [NSTextField labelWithString:@"Folder:"];
  fLabel.frame = NSMakeRect(0, 10, 48, 18);
  [acc addSubview:fLabel];

  NSPopUpButton* fPopup =
      [[NSPopUpButton alloc] initWithFrame:NSMakeRect(50, 4, 330, 26)
                                 pullsDown:NO];
  [self populateBookmarkFolderPopup:fPopup selectedFolder:""];
  [acc addSubview:fPopup];

  alert.accessoryView = acc;
  [alert layout];
  alert.window.initialFirstResponder = tField;

  __weak CleanWindowDelegate* weakSelf = self;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  CleanWindowDelegate* strongSelf = weakSelf;
                  if (resp != NSAlertFirstButtonReturn || !strongSelf) {
                    return;
                  }
                  GURL url =
                      [strongSelf normalizeBookmarkBarURL:uField.stringValue];
                  if (!url.is_valid() ||
                      !(url.SchemeIs("https") || url.SchemeIs("http") ||
                        url.SchemeIs("file"))) {
                    NSBeep();
                    return;
                  }
                  std::u16string title =
                      base::SysNSStringToUTF16(tField.stringValue ?: @"");
                  NSString* rep = fPopup.selectedItem.representedObject;
                  std::string folder = base::SysNSStringToUTF8(rep ?: @"");
                  clean_engine::CleanBookmarksStore::Get()->AddBookmark(
                      title, url, folder);
                }];
}

- (void)newBookmarkFolderFromBarClicked:(id)sender {
  if (!_window) {
    return;
  }
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"New Bookmark Folder";
  alert.informativeText = @"Enter a name for the new folder.";
  [alert addButtonWithTitle:@"Create"];
  [alert addButtonWithTitle:@"Cancel"];

  NSTextField* nameField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
  nameField.placeholderString = @"e.g. Work, Finance, News";
  alert.accessoryView = nameField;
  [alert layout];
  alert.window.initialFirstResponder = nameField;

  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  if (resp != NSAlertFirstButtonReturn) {
                    return;
                  }
                  std::string name =
                      base::SysNSStringToUTF8(nameField.stringValue ?: @"");
                  if (!clean_engine::CleanBookmarksStore::Get()->CreateFolder(
                          name)) {
                    NSBeep();
                  }
                }];
}

- (void)manageBookmarksFromBarClicked:(id)sender {
  clean_engine::ShowBookmarksManagerWindow(_owner.get());
}

- (void)hideBookmarksBarClicked:(id)sender {
  if (_owner) {
    _owner->ToggleBookmarksBar();
  }
}

- (void)findPrevClicked:(id)sender {
  if (_owner) {
    _owner->FindPrevious();
  }
}

- (void)findNextClicked:(id)sender {
  if (_owner) {
    _owner->FindNext();
  }
}

- (void)findCloseClicked:(id)sender {
  if (_owner) {
    _owner->HideFindBar();
  }
}

- (void)toggleShieldPopover:(id)sender {
  if (!_owner) {
    return;
  }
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

- (void)toggleDownloadsPopover:(id)sender {
  if (!_owner || !_owner->browser_context()) {
    return;
  }
  if (!_downloadsPopover) {
    _downloadsController = clean_engine::CreateDownloadsPopoverController(
        _owner->browser_context());
    _downloadsPopover = [[NSPopover alloc] init];
    _downloadsPopover.contentViewController = _downloadsController;
    _downloadsPopover.behavior = NSPopoverBehaviorTransient;
  }
  if (_downloadsPopover.shown) {
    [_downloadsPopover close];
  } else {
    clean_engine::RefreshDownloadsPopoverController(_downloadsController);
    NSView* anchor = base::apple::ObjCCastStrict<NSView>(sender);
    [_downloadsPopover showRelativeToRect:anchor.bounds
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
                   referrerURL:(const GURL&)referrer_url
                referrerPolicy:(network::mojom::ReferrerPolicy)referrer_policy
                             x:(int)x
                             y:(int)y;
@end

@implementation CleanPageContextMenuHandler {
  base::WeakPtr<clean_engine::CleanWindow> _owner;
  base::WeakPtr<content::WebContents> _wc;
  content::GlobalRenderFrameHostId _rfhId;
  GURL _linkURL;
  GURL _srcURL;
  GURL _pageURL;
  GURL _referrerURL;
  network::mojom::ReferrerPolicy _referrerPolicy;
  int _x;
  int _y;
}

- (instancetype)initWithWindow:(clean_engine::CleanWindow*)owner
                   webContents:(content::WebContents*)wc
                         rfhId:(content::GlobalRenderFrameHostId)rfh_id
                       linkURL:(const GURL&)link_url
                        srcURL:(const GURL&)src_url
                       pageURL:(const GURL&)page_url
                   referrerURL:(const GURL&)referrer_url
                referrerPolicy:(network::mojom::ReferrerPolicy)referrer_policy
                             x:(int)x
                             y:(int)y {
  if ((self = [super init])) {
    _owner = owner ? owner->GetWeakPtr() : nullptr;
    _wc = wc ? wc->GetWeakPtr() : nullptr;
    _rfhId = rfh_id;
    _linkURL = link_url;
    _srcURL = src_url;
    _pageURL = page_url;
    _referrerURL = referrer_url;
    _referrerPolicy = referrer_policy;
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

- (void)saveURLWithPanel:(const GURL&)targetURL {
  if (!targetURL.is_valid() || !targetURL.SchemeIsHTTPOrHTTPS() || !_owner ||
      !_wc) {
    return;
  }
  content::BrowserContext* ctx = _owner->browser_context();
  if (!ctx || ctx->ShutdownStarted()) {
    return;
  }
  base::FilePath suggestedName = net::GenerateFileName(
      targetURL, std::string(), std::string(), std::string(), std::string(),
      "download")
                                     .BaseName();
  base::FilePath downloadsDir =
      clean_engine::CleanDownloadManagerDelegate::GetDefaultDownloadsDirectory(
          ctx);
  base::FilePath suggestedPath = downloadsDir.Append(suggestedName);

  // Sanitize referrer respecting the page's referrer policy and capping
  // cross-origin leakage at strict-origin-when-cross-origin.
  network::mojom::ReferrerPolicy effectivePolicy = _referrerPolicy;
  if (effectivePolicy == network::mojom::ReferrerPolicy::kDefault ||
      effectivePolicy == network::mojom::ReferrerPolicy::kAlways ||
      effectivePolicy ==
          network::mojom::ReferrerPolicy::kNoReferrerWhenDowngrade) {
    effectivePolicy =
        network::mojom::ReferrerPolicy::kStrictOriginWhenCrossOrigin;
  }
  content::Referrer sanitizedRef = content::Referrer::SanitizeForRequest(
      targetURL, content::Referrer(_referrerURL, effectivePolicy));

  base::WeakPtr<content::BrowserContext> weakCtx = ctx->GetWeakPtr();
  content::GlobalRenderFrameHostId rfhId = _rfhId;
  GURL urlCopy = targetURL;
  clean_engine::PromptForDownloadSavePath(
      ctx, _wc.get(), suggestedPath,
      base::BindOnce(
          [](base::WeakPtr<content::BrowserContext> wctx,
             content::GlobalRenderFrameHostId rfh_id,
             GURL url,
             content::Referrer ref,
             const base::FilePath& chosenPath) {
            if (chosenPath.empty() || !wctx || wctx->ShutdownStarted()) {
              return;
            }
            content::DownloadManager* dm = wctx->GetDownloadManager();
            if (!dm) {
              return;
            }
            constexpr net::NetworkTrafficAnnotationTag kTag =
                net::DefineNetworkTrafficAnnotation("traceshield_save_as", R"(
                  semantics {
                    sender: "TraceShield Context Menu"
                    description: "User-initiated Save Link As / Save Image As download."
                    trigger: "User selects Save Link As or Save Image As from context menu."
                    data: "None."
                    destination: WEBSITE
                  }
                  policy {
                    cookies_allowed: YES
                    cookies_store: "user"
                    setting: "User-initiated download."
                    policy_exception_justification: "Direct user action."
                  })");
            std::unique_ptr<download::DownloadUrlParameters> params;
            if (content::RenderFrameHost* rfh =
                    content::RenderFrameHost::FromID(rfh_id)) {
              params = rfh->CreateDownloadUrlParameters(url, kTag);
            } else {
              params = std::make_unique<download::DownloadUrlParameters>(url,
                                                                         kTag);
            }
            params->set_file_path(chosenPath);
            if (ref.url.is_valid()) {
              params->set_referrer(ref.url);
              params->set_referrer_policy(
                  content::Referrer::ReferrerPolicyForUrlRequest(ref.policy));
            } else {
              params->set_referrer_policy(net::ReferrerPolicy::NO_REFERRER);
            }
            dm->DownloadUrl(std::move(params));
          },
          weakCtx, rfhId, urlCopy, sanitizedRef));
}

- (void)saveLinkAs:(id)sender {
  [self saveURLWithPanel:_linkURL];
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

- (void)saveImageAs:(id)sender {
  [self saveURLWithPanel:_srcURL];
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
constexpr CGFloat kDownloadsButtonWidth = 28;
constexpr CGFloat kShieldButtonWidth = 104;
constexpr CGFloat kControlHeight = 24;
constexpr CGFloat kMinWindowWidth = 520;
constexpr CGFloat kMinWindowHeight = 340;
constexpr CGFloat kFindBarWidth = 352;
constexpr CGFloat kFindBarHeight = 38;

struct MacWindowState {
  CleanWindowDelegate* __strong delegate = nil;
  NSView* __weak tab_bar_view = nil;
  NSView* __weak toolbar_view = nil;
  NSView* __weak bookmarks_bar_view = nil;
  NSView* __weak content_container = nil;
  NSVisualEffectView* __weak find_bar_view = nil;
  NSTextField* __weak find_field = nil;
  NSTextField* __weak find_count_label = nil;
  NSButton* __weak find_prev_button = nil;
  NSButton* __weak find_next_button = nil;
  NSTextField* __weak url_field = nil;
  NSButton* __weak back_button = nil;
  NSButton* __weak forward_button = nil;
  NSButton* __weak reload_button = nil;
  NSButton* __weak stop_button = nil;
  NSButton* __weak bookmark_button = nil;
  NSButton* __weak downloads_button = nil;
  NSButton* __weak shield_button = nil;
  std::map<content::WebContents*, CleanPdfContainerView* __strong> pdf_views;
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

NSMenu* MakeTabContextMenu(CleanWindow* win,
                           size_t idx,
                           bool is_pinned,
                           id target) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  menu.autoenablesItems = NO;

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

  NSMenuItem* move_new_item = [[NSMenuItem alloc]
      initWithTitle:@"Move Tab to New Window"
             action:@selector(moveTabToNewWindowClicked:)
      keyEquivalent:@""];
  move_new_item.target = target;
  move_new_item.tag = static_cast<NSInteger>(idx);
  move_new_item.enabled = (win && win->tab_count() > 1);
  [menu addItem:move_new_item];

  // If other windows of the same profile (normal/Incognito) are open, offer
  // moving this tab directly into them.
  if (win && g_window_map) {
    std::vector<CleanWindow*> others;
    for (CleanWindow* candidate : CleanWindow::windows()) {
      if (candidate != win && candidate->is_incognito() == win->is_incognito() &&
          g_window_map->contains(candidate)) {
        others.push_back(candidate);
      }
    }
    if (others.size() == 1) {
      CleanWindow* other = others[0];
      NSMenuItem* move_other = [[NSMenuItem alloc]
          initWithTitle:@"Move Tab to Other Window"
                 action:@selector(moveTabToOtherWindowClicked:)
          keyEquivalent:@""];
      move_other.target = target;
      move_other.tag = static_cast<NSInteger>(idx);
      move_other.representedObject = (*g_window_map)[other].delegate;
      [menu addItem:move_other];
    } else if (others.size() > 1) {
      NSMenuItem* sub_parent = [[NSMenuItem alloc]
          initWithTitle:@"Move Tab to Window"
                 action:nil
          keyEquivalent:@""];
      NSMenu* sub = [[NSMenu alloc] initWithTitle:@""];
      for (size_t w = 0; w < others.size(); ++w) {
        CleanWindow* other = others[w];
        NSString* title = (*g_window_map)[other].delegate.window.title;
        if (!title || title.length == 0) {
          title = [NSString stringWithFormat:@"Window %zu", w + 1];
        }
        NSMenuItem* entry = [[NSMenuItem alloc]
            initWithTitle:title
                   action:@selector(moveTabToOtherWindowClicked:)
            keyEquivalent:@""];
        entry.target = target;
        entry.tag = static_cast<NSInteger>(idx);
        entry.representedObject = (*g_window_map)[other].delegate;
        [sub addItem:entry];
      }
      sub_parent.submenu = sub;
      [menu addItem:sub_parent];
    }
  }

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

CleanWindow* FindDropTargetWindow(CleanWindow* source, NSPoint screen_pt) {
  if (!source || !g_window_map) {
    return nullptr;
  }
  for (NSWindow* ns_win in [NSApp orderedWindows]) {
    if (!ns_win.visible || ns_win.miniaturized) {
      continue;
    }
    if (![ns_win.delegate isKindOfClass:[CleanWindowDelegate class]]) {
      continue;
    }
    CleanWindow* candidate =
        static_cast<CleanWindowDelegate*>(ns_win.delegate).owner;
    if (!candidate || candidate == source ||
        candidate->is_incognito() != source->is_incognito()) {
      continue;
    }
    if (!g_window_map->contains(candidate)) {
      continue;
    }
    // Check if cursor is over the top chrome / tab strip region of `ns_win`.
    NSRect win_frame = ns_win.frame;
    if (!NSPointInRect(screen_pt, win_frame)) {
      continue;
    }
    if (screen_pt.y >= NSMaxY(win_frame) - (kChromeHeight + 36)) {
      return candidate;
    }
  }
  return nullptr;
}

void PositionMacWindowAtDropPoint(CleanWindow* win, NSPoint screen_pt) {
  if (!win || !g_window_map || !g_window_map->contains(win)) {
    return;
  }
  NSWindow* ns_win = (*g_window_map)[win].delegate.window;
  if (!ns_win) {
    return;
  }
  NSRect frame = ns_win.frame;
  CGFloat x = screen_pt.x - 140.0;
  CGFloat y = screen_pt.y - frame.size.height + 24.0;

  NSScreen* target_screen = ns_win.screen ?: NSScreen.mainScreen;
  for (NSScreen* s in [NSScreen screens]) {
    if (NSPointInRect(screen_pt, s.frame)) {
      target_screen = s;
      break;
    }
  }
  if (target_screen) {
    NSRect vis = target_screen.visibleFrame;
    x = std::clamp<CGFloat>(x, NSMinX(vis),
                            std::max<CGFloat>(NSMinX(vis),
                                              NSMaxX(vis) - frame.size.width));
    y = std::clamp<CGFloat>(y, NSMinY(vis),
                            std::max<CGFloat>(NSMinY(vis),
                                              NSMaxY(vis) - frame.size.height));
  }
  [ns_win setFrameOrigin:NSMakePoint(x, y)];
}

std::optional<size_t> TabIndexAtBarX(CleanWindow* win,
                                     CGFloat bar_x,
                                     bool pinned_only) {
  if (!win || !g_window_map || !g_window_map->contains(win)) {
    return std::nullopt;
  }
  NSView* tab_bar = (*g_window_map)[win].tab_bar_view;
  if (!tab_bar) {
    return std::nullopt;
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
  bool drew_separator = false;
  std::optional<size_t> best;
  CGFloat best_dist = 1e9;
  for (size_t i = 0; i < tabs.size(); ++i) {
    if (!tabs[i].is_pinned && pinned_count > 0 && !drew_separator) {
      x += kSeparatorWidth;
      drew_separator = true;
    }
    const CGFloat this_w = tabs[i].is_pinned ? kPinnedTabWidth : regular_tab_w;
    if (tabs[i].is_pinned == pinned_only) {
      const CGFloat mid = x + this_w / 2.0;
      const CGFloat dist = fabs(bar_x - mid);
      if (dist < best_dist) {
        best_dist = dist;
        best = i;
      }
    }
    x += this_w + gap;
  }
  return best;
}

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
        MakeTabContextMenu(win, i, info.is_pinned, state.delegate);
    pill.menu = ctx_menu;

    if (info.is_pinned) {
      NSImage* fav = FaviconImageForTab(info, 15.0);
      CleanTabDragButton* pin_btn = [[CleanTabDragButton alloc]
          initWithFrame:NSMakeRect(0, 0, this_w, pill_h)
               delegate:state.delegate
               tabIndex:i
               isPinned:YES
               tabTitle:title_ns
                favicon:fav];
      pin_btn.bordered = NO;
      pin_btn.image = fav;
      pin_btn.imagePosition = NSImageOnly;
      pin_btn.imageScaling = NSImageScaleProportionallyDown;
      if (info.favicon.drawsNothing()) {
        pin_btn.contentTintColor = [NSColor secondaryLabelColor];
      }
      pin_btn.toolTip = tooltip_ns;
      pin_btn.tag = static_cast<NSInteger>(i);
      pin_btn.menu = ctx_menu;
      [pill addSubview:pin_btn];
    } else {
      const CGFloat close_w = 18;
      NSImage* fav = FaviconImageForTab(info, 14.0);
      CleanTabDragButton* select_btn = [[CleanTabDragButton alloc]
          initWithFrame:NSMakeRect(5, 0, this_w - close_w - 7, pill_h)
               delegate:state.delegate
               tabIndex:i
               isPinned:NO
               tabTitle:title_ns
                favicon:fav];
      select_btn.bordered = NO;
      select_btn.alignment = NSTextAlignmentLeft;
      select_btn.lineBreakMode = NSLineBreakByTruncatingTail;
      select_btn.font =
          info.is_active
              ? [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold]
              : [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
      select_btn.image = fav;
      select_btn.imagePosition = NSImageLeading;
      select_btn.imageScaling = NSImageScaleProportionallyDown;
      select_btn.title = [NSString stringWithFormat:@" %@", title_ns];
      select_btn.toolTip = tooltip_ns;
      select_btn.tag = static_cast<NSInteger>(i);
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
      auto pdf_it = state.pdf_views.find(wc);
      if (pdf_it != state.pdf_views.end() && pdf_it->second &&
          pdf_it->second.superview == state.content_container) {
        pdf_it->second.frame = state.content_container.bounds;
      }
      NSView* web_view = wc->GetNativeView().GetNativeNSView();
      if (web_view && web_view.superview == state.content_container) {
        web_view.frame = state.content_container.bounds;
        wc->Resize(gfx::Rect(0, 0, static_cast<int>(w),
                             static_cast<int>(content_h)));
      }
    }
  }

  if (state.find_bar_view) {
    CGFloat fx = std::max<CGFloat>(10.0, w - kFindBarWidth - 14.0);
    CGFloat fy = std::max<CGFloat>(10.0, content_h - kFindBarHeight - 10.0);
    state.find_bar_view.frame =
        NSMakeRect(fx, fy, kFindBarWidth, kFindBarHeight);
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

  auto* store = CleanBookmarksStore::Get();
  const auto& folders = store->folders();
  const auto& items = store->items();
  const CGFloat bar_w = NSWidth(bar.bounds);
  const CGFloat pill_h = 20;
  const CGFloat pill_y = (kBookmarksBarHeight - pill_h) / 2.0;

  // Right-click menu on empty space in the Bookmarks Bar.
  NSMenu* barCtx = [[NSMenu alloc] initWithTitle:@""];
  NSMenuItem* addBm = [[NSMenuItem alloc]
      initWithTitle:@"Add Bookmark…"
             action:@selector(addBookmarkFromBarClicked:)
      keyEquivalent:@""];
  addBm.target = state.delegate;
  [barCtx addItem:addBm];

  NSMenuItem* newFolder = [[NSMenuItem alloc]
      initWithTitle:@"New Folder…"
             action:@selector(newBookmarkFolderFromBarClicked:)
      keyEquivalent:@""];
  newFolder.target = state.delegate;
  [barCtx addItem:newFolder];

  [barCtx addItem:[NSMenuItem separatorItem]];

  NSMenuItem* manageBm = [[NSMenuItem alloc]
      initWithTitle:@"Manage Bookmarks…"
             action:@selector(manageBookmarksFromBarClicked:)
      keyEquivalent:@""];
  manageBm.target = state.delegate;
  [barCtx addItem:manageBm];

  NSMenuItem* hideBar = [[NSMenuItem alloc]
      initWithTitle:@"Hide Bookmarks Bar"
             action:@selector(hideBookmarksBarClicked:)
      keyEquivalent:@""];
  hideBar.target = state.delegate;
  [barCtx addItem:hideBar];
  bar.menu = barCtx;

  if (items.empty() && folders.empty()) {
    NSTextField* hint = [NSTextField
        labelWithString:@"Press ⌘D or click ★ to bookmark a page"];
    hint.font = [NSFont systemFontOfSize:11];
    hint.textColor = [NSColor secondaryLabelColor];
    hint.frame = NSMakeRect(kPadding + 4, (kBookmarksBarHeight - 16) / 2.0,
                            std::max<CGFloat>(100, bar_w - kPadding * 2), 16);
    [bar addSubview:hint];
  } else {
    CGFloat x = kPadding;
    NSDictionary* regular_attrs =
        @{NSFontAttributeName : [NSFont systemFontOfSize:11]};
    NSDictionary* folder_attrs = @{
      NSFontAttributeName :
          [NSFont systemFontOfSize:11 weight:NSFontWeightMedium]
    };
    constexpr CGFloat kOverflowW = 26.0;
    const CGFloat max_x_for_items = bar_w - kPadding - kOverflowW - 4.0;
    bool overflowed = false;
    NSMenu* overflow_menu = [[NSMenu alloc] initWithTitle:@""];

    auto append_folder_to_overflow = [&](size_t f) {
      NSString* fname = base::SysUTF8ToNSString(folders[f]);
      NSMenuItem* fItem =
          [[NSMenuItem alloc] initWithTitle:fname
                                     action:nil
                              keyEquivalent:@""];
      fItem.image = [NSImage imageWithSystemSymbolName:@"folder.fill"
                              accessibilityDescription:@"Folder"];
      NSMenu* sub = [[NSMenu alloc] initWithTitle:fname];
      size_t cnt = 0;
      for (size_t i = 0; i < items.size(); ++i) {
        if (items[i].folder != folders[f]) {
          continue;
        }
        ++cnt;
        NSMenuItem* mi = [[NSMenuItem alloc]
            initWithTitle:base::SysUTF16ToNSString(items[i].title)
                   action:@selector(bookmarkItemClicked:)
            keyEquivalent:@""];
        mi.target = state.delegate;
        mi.tag = static_cast<NSInteger>(i);
        mi.toolTip = base::SysUTF8ToNSString(items[i].url.spec());
        [sub addItem:mi];
      }
      if (cnt == 0) {
        NSMenuItem* empty = [[NSMenuItem alloc] initWithTitle:@"(Empty Folder)"
                                                       action:nil
                                                keyEquivalent:@""];
        empty.enabled = NO;
        [sub addItem:empty];
      }
      fItem.submenu = sub;
      [overflow_menu addItem:fItem];
    };

    // 1. Folder pills first (click pops open folder menu)
    for (size_t f = 0; f < folders.size(); ++f) {
      NSString* fname = base::SysUTF8ToNSString(folders[f]);
      NSString* padded = [NSString stringWithFormat:@" %@", fname];
      CGFloat text_w = ceil([padded sizeWithAttributes:folder_attrs].width);
      CGFloat btn_w = std::clamp<CGFloat>(text_w + 30.0, 56.0, 168.0);
      if (overflowed || x + btn_w > max_x_for_items) {
        overflowed = true;
        append_folder_to_overflow(f);
        continue;
      }

      NSButton* btn = [[NSButton alloc]
          initWithFrame:NSMakeRect(x, pill_y, btn_w, pill_h)];
      btn.bezelStyle = NSBezelStyleRecessed;
      btn.showsBorderOnlyWhileMouseInside = YES;
      btn.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
      btn.lineBreakMode = NSLineBreakByTruncatingTail;
      btn.alignment = NSTextAlignmentLeft;
      btn.image = [NSImage imageWithSystemSymbolName:@"folder.fill"
                            accessibilityDescription:@"Folder"];
      btn.imagePosition = NSImageLeading;
      btn.imageScaling = NSImageScaleProportionallyDown;
      btn.title = padded;
      btn.toolTip = [NSString stringWithFormat:@"Folder: %@", fname];
      btn.tag = static_cast<NSInteger>(f);
      btn.target = state.delegate;
      btn.action = @selector(bookmarkFolderClicked:);

      // Right-click menu for folder pills on the Bookmarks Bar.
      NSMenu* fctx = [[NSMenu alloc] initWithTitle:@""];
      size_t fcount = 0;
      for (const auto& it : items) {
        if (it.folder == folders[f]) {
          ++fcount;
        }
      }
      if (fcount > 0) {
        NSMenuItem* openAll = [[NSMenuItem alloc]
            initWithTitle:[NSString stringWithFormat:@"Open All (%zu) in New Tabs",
                                                     fcount]
                   action:@selector(openAllInFolderClicked:)
            keyEquivalent:@""];
        openAll.target = state.delegate;
        openAll.representedObject = fname;
        [fctx addItem:openAll];
        [fctx addItem:[NSMenuItem separatorItem]];
      }
      NSMenuItem* addPageHere = [[NSMenuItem alloc]
          initWithTitle:@"Add Current Page Here"
                 action:@selector(addCurrentPageToFolderClicked:)
          keyEquivalent:@""];
      addPageHere.target = state.delegate;
      addPageHere.representedObject = fname;
      [fctx addItem:addPageHere];

      NSMenuItem* renameF = [[NSMenuItem alloc]
          initWithTitle:@"Rename Folder…"
                 action:@selector(renameBookmarkFolderClicked:)
          keyEquivalent:@""];
      renameF.target = state.delegate;
      renameF.representedObject = fname;
      [fctx addItem:renameF];

      NSMenuItem* deleteF = [[NSMenuItem alloc]
          initWithTitle:@"Delete Folder…"
                 action:@selector(deleteBookmarkFolderClicked:)
          keyEquivalent:@""];
      deleteF.target = state.delegate;
      deleteF.representedObject = fname;
      [fctx addItem:deleteF];

      [fctx addItem:[NSMenuItem separatorItem]];
      NSMenuItem* manageF = [[NSMenuItem alloc]
          initWithTitle:@"Manage Bookmarks…"
                 action:@selector(manageBookmarksFromBarClicked:)
          keyEquivalent:@""];
      manageF.target = state.delegate;
      [fctx addItem:manageF];
      btn.menu = fctx;

      [bar addSubview:btn];
      x += btn_w + 4.0;
    }

    // 2. Top-level bookmarks (folder == "")
    for (size_t i = 0; i < items.size(); ++i) {
      if (!items[i].folder.empty()) {
        continue;
      }
      NSString* title = base::SysUTF16ToNSString(items[i].title);
      NSString* url_str = base::SysUTF8ToNSString(items[i].url.spec());
      NSString* padded = [NSString stringWithFormat:@" %@", title];
      CGFloat text_w = ceil([padded sizeWithAttributes:regular_attrs].width);
      CGFloat btn_w = std::clamp<CGFloat>(text_w + 26.0, 56.0, 164.0);
      if (overflowed || x + btn_w > max_x_for_items) {
        overflowed = true;
        NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:title
                                                    action:@selector(bookmarkItemClicked:)
                                             keyEquivalent:@""];
        mi.target = state.delegate;
        mi.tag = static_cast<NSInteger>(i);
        mi.toolTip = url_str;
        [overflow_menu addItem:mi];
        continue;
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
      btn.title = padded;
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

      NSMenuItem* open_incog = [[NSMenuItem alloc]
          initWithTitle:@"Open in Incognito Window"
                 action:@selector(openBookmarkInIncognitoClicked:)
          keyEquivalent:@""];
      open_incog.target = state.delegate;
      open_incog.tag = static_cast<NSInteger>(i);
      [ctx addItem:open_incog];

      NSMenuItem* copy_link = [[NSMenuItem alloc]
          initWithTitle:@"Copy Link"
                 action:@selector(copyBookmarkLinkClicked:)
          keyEquivalent:@""];
      copy_link.target = state.delegate;
      copy_link.tag = static_cast<NSInteger>(i);
      [ctx addItem:copy_link];

      [ctx addItem:[NSMenuItem separatorItem]];

      NSMenuItem* edit_item = [[NSMenuItem alloc]
          initWithTitle:@"Edit Bookmark…"
                 action:@selector(editBookmarkClicked:)
          keyEquivalent:@""];
      edit_item.target = state.delegate;
      edit_item.tag = static_cast<NSInteger>(i);
      [ctx addItem:edit_item];

      if (!folders.empty()) {
        NSMenuItem* move_root = [[NSMenuItem alloc]
            initWithTitle:@"Move to Folder"
                   action:nil
            keyEquivalent:@""];
        NSMenu* move_sub = [[NSMenu alloc] initWithTitle:@"Move to Folder"];
        for (const auto& f : folders) {
          NSString* fn = base::SysUTF8ToNSString(f);
          NSMenuItem* fi = [[NSMenuItem alloc]
              initWithTitle:fn
                     action:@selector(moveBookmarkToFolderClicked:)
              keyEquivalent:@""];
          fi.target = state.delegate;
          fi.tag = static_cast<NSInteger>(i);
          fi.representedObject = fn;
          [move_sub addItem:fi];
        }
        move_root.submenu = move_sub;
        [ctx addItem:move_root];
      }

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

    if (overflowed && overflow_menu.numberOfItems > 0) {
      NSButton* more = [[NSButton alloc]
          initWithFrame:NSMakeRect(bar_w - kPadding - kOverflowW, pill_y,
                                   kOverflowW, pill_h)];
      more.bezelStyle = NSBezelStyleRecessed;
      more.showsBorderOnlyWhileMouseInside = YES;
      more.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
      more.title = @"»";
      more.toolTip = @"More Bookmarks";
      more.menu = overflow_menu;
      more.target = state.delegate;
      more.action = @selector(bookmarksOverflowClicked:);
      [bar addSubview:more];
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
CleanWindow* CleanWindow::PlatformKeyBrowserWindow() {
  NSWindow* key = NSApp.keyWindow;
  if (key && [key.delegate isKindOfClass:[CleanWindowDelegate class]]) {
    return static_cast<CleanWindowDelegate*>(key.delegate).owner;
  }
  return nullptr;
}

CleanWindow* CleanWindow::PlatformActiveWindow() {
  NSWindow* key = NSApp.keyWindow;
  if (key && [key.delegate isKindOfClass:[CleanWindowDelegate class]]) {
    return static_cast<CleanWindowDelegate*>(key.delegate).owner;
  }
  NSWindow* main = NSApp.mainWindow;
  if (main && [main.delegate isKindOfClass:[CleanWindowDelegate class]]) {
    return static_cast<CleanWindowDelegate*>(main.delegate).owner;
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

    // Downloads button right beside Shield / Private badge
    CGFloat dl_x = right_x - kDownloadsButtonWidth;
    NSButton* dl_btn = CreateDownloadsToolbarButton(
        delegate, @selector(toggleDownloadsPopover:));
    dl_btn.frame =
        NSMakeRect(dl_x, ctrl_y, kDownloadsButtonWidth, kControlHeight);
    dl_btn.autoresizingMask = (NSViewMinXMargin | NSViewMinYMargin);
    [toolbar addSubview:dl_btn];
    state.downloads_button = dl_btn;
    right_x = dl_x - 6;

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
    url_field.placeholderString = base::SysUTF8ToNSString(
        CleanSettings::Get()->AddressBarPlaceholder());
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

  // Floating top-right macOS Find Bar (works for both web pages and PDFs).
  CGFloat find_x = std::max<CGFloat>(10.0, width - kFindBarWidth - 14.0);
  CGFloat find_y = std::max<CGFloat>(
      10.0, NSHeight(container_frame) - kFindBarHeight - 10.0);
  NSVisualEffectView* find_bar = [[NSVisualEffectView alloc]
      initWithFrame:NSMakeRect(find_x, find_y, kFindBarWidth, kFindBarHeight)];
  find_bar.material = NSVisualEffectMaterialPopover;
  find_bar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  find_bar.state = NSVisualEffectStateActive;
  find_bar.wantsLayer = YES;
  find_bar.layer.cornerRadius = 10.0;
  find_bar.layer.masksToBounds = YES;
  find_bar.layer.borderWidth = 0.75;
  find_bar.layer.borderColor =
      [[NSColor separatorColor] colorWithAlphaComponent:0.65].CGColor;
  find_bar.hidden = YES;

  NSTextField* find_field =
      [[NSTextField alloc] initWithFrame:NSMakeRect(10, 7, 178, 24)];
  find_field.placeholderString = @"Find in page…";
  find_field.font = [NSFont systemFontOfSize:12];
  find_field.bezelStyle = NSTextFieldRoundedBezel;
  find_field.focusRingType = NSFocusRingTypeExterior;
  find_field.delegate = delegate;
  delegate.findField = find_field;
  [find_bar addSubview:find_field];

  NSTextField* find_count = [NSTextField labelWithString:@""];
  find_count.font =
      [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
  find_count.textColor = [NSColor secondaryLabelColor];
  find_count.alignment = NSTextAlignmentRight;
  find_count.frame = NSMakeRect(190, 11, 66, 16);
  [find_bar addSubview:find_count];

  auto make_find_btn = [&](NSRect frame, NSString* symbol, NSString* fallback,
                           NSString* tip, SEL action) {
    NSButton* b = [[NSButton alloc] initWithFrame:frame];
    b.bordered = NO;
    b.bezelStyle = NSBezelStyleTexturedRounded;
    b.toolTip = tip;
    b.target = delegate;
    b.action = action;
    NSImage* img = [NSImage imageWithSystemSymbolName:symbol
                             accessibilityDescription:tip];
    if (img) {
      NSImageSymbolConfiguration* cfg =
          [NSImageSymbolConfiguration configurationWithPointSize:12
                                                          weight:NSFontWeightMedium];
      b.image = [img imageWithSymbolConfiguration:cfg];
      b.imagePosition = NSImageOnly;
    } else {
      b.title = fallback;
    }
    [find_bar addSubview:b];
    return b;
  };

  NSButton* prev_btn =
      make_find_btn(NSMakeRect(260, 7, 26, 24), @"chevron.up", @"▲",
                    @"Previous Match (⇧⌘G)", @selector(findPrevClicked:));
  NSButton* next_btn =
      make_find_btn(NSMakeRect(288, 7, 26, 24), @"chevron.down", @"▼",
                    @"Next Match (⌘G)", @selector(findNextClicked:));
  make_find_btn(NSMakeRect(318, 7, 24, 24), @"xmark", @"×",
                @"Close Find Bar (Esc)", @selector(findCloseClicked:));

  [content addSubview:find_bar];
  state.find_bar_view = find_bar;
  state.find_field = find_field;
  state.find_count_label = find_count;
  state.find_prev_button = prev_btn;
  state.find_next_button = next_btn;

  if (!ShouldHideToolbar()) {
    RebuildMacBookmarksBar(this);
    PlatformUpdateDownloadsUI();
  }

  [window center];
  [window makeKeyAndOrderFront:nil];
  if (!ShouldHideToolbar()) {
    [NSApp activateIgnoringOtherApps:YES];
  }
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
  if (g_window_map && g_window_map->contains(this)) {
    MacWindowState& state = (*g_window_map)[this];
    auto it = state.pdf_views.find(wc);
    if (it != state.pdf_views.end()) {
      if (it->second) {
        [it->second removeFromSuperview];
      }
      state.pdf_views.erase(it);
    }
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
  auto pdf_it = state.pdf_views.find(wc);
  CleanPdfContainerView* pdf_view =
      (pdf_it != state.pdf_views.end()) ? pdf_it->second : nil;

  if (visible) {
    NSRect bounds = container.bounds;
    if (pdf_view) {
      if (web_view.superview != nil) {
        [web_view removeFromSuperview];
      }
      if (pdf_view.superview != container) {
        [container addSubview:pdf_view];
      }
      pdf_view.frame = bounds;
      pdf_view.hidden = NO;
      pdf_view.needsDisplay = YES;
    } else {
      if (web_view.superview != container) {
        web_view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        web_view.hidden = NO;
        [container addSubview:web_view];
      }
      web_view.frame = bounds;
      web_view.hidden = NO;
      web_view.needsDisplay = YES;
      wc->Resize(gfx::Rect(0, 0, static_cast<int>(NSWidth(bounds)),
                           static_cast<int>(NSHeight(bounds))));
    }
  } else {
    if (pdf_view && pdf_view.superview != nil) {
      [pdf_view removeFromSuperview];
    }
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

bool CleanWindow::PlatformIsURLBarFocused() const {
  if (ShouldHideToolbar() || !g_window_map ||
      !g_window_map->contains(const_cast<CleanWindow*>(this))) {
    return false;
  }
  MacWindowState& state = (*g_window_map)[const_cast<CleanWindow*>(this)];
  return state.url_field && [state.url_field currentEditor] != nil;
}

void CleanWindow::PlatformFocusWebContents(content::WebContents* wc) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  NSWindow* window = state.delegate.window;
  auto pdf_it = state.pdf_views.find(wc);
  if (pdf_it != state.pdf_views.end() && pdf_it->second &&
      pdf_it->second.window == window) {
    [window makeFirstResponder:pdf_it->second];
    return;
  }
  if (content::RenderWidgetHostView* rwhv = wc->GetRenderWidgetHostView()) {
    NSView* rwhv_view = rwhv->GetNativeView().GetNativeNSView();
    if (rwhv_view && rwhv_view.window == window) {
      [window makeFirstResponder:rwhv_view];
    }
  } else {
    NSView* web_view = wc->GetNativeView().GetNativeNSView();
    if (web_view && web_view.window == window) {
      [window makeFirstResponder:web_view];
    }
  }
  wc->Focus();
}

void CleanWindow::PlatformSetURL(const GURL& url) {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  [state.delegate hideAutocomplete];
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

void CleanWindow::PlatformUpdateDownloadsUI() {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  if (NSButton* dl_btn = state.downloads_button) {
    UpdateDownloadsToolbarButton(dl_btn, browser_context_);
  }
}

void CleanWindow::PlatformUpdateSettingsUI() {
  if (ShouldHideToolbar() || !g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  if (NSTextField* url_field = state.url_field) {
    url_field.placeholderString = base::SysUTF8ToNSString(
        CleanSettings::Get()->AddressBarPlaceholder());
  }
}

void CleanWindow::PlatformUpdateFindBar(bool visible,
                                        const std::u16string& query,
                                        int active_ordinal,
                                        int match_count,
                                        bool has_query) {
  if (!g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  if (!state.find_bar_view) {
    return;
  }
  state.find_bar_view.hidden = visible ? NO : YES;
  if (!visible) {
    return;
  }
  LayoutMacChrome(this);

  NSString* ns_query = base::SysUTF16ToNSString(query);
  NSText* editor = [state.find_field currentEditor];
  if (!editor || ![editor.string isEqualToString:ns_query]) {
    state.find_field.stringValue = ns_query ?: @"";
  }

  if (!has_query) {
    state.find_count_label.stringValue = @"";
    state.find_count_label.textColor = [NSColor secondaryLabelColor];
  } else if (match_count == 0) {
    state.find_count_label.stringValue = @"0 of 0";
    state.find_count_label.textColor = [NSColor systemRedColor];
  } else {
    state.find_count_label.stringValue =
        [NSString stringWithFormat:@"%d of %d", active_ordinal, match_count];
    state.find_count_label.textColor = [NSColor secondaryLabelColor];
  }

  BOOL nav_enabled = has_query && match_count > 0;
  state.find_prev_button.enabled = nav_enabled;
  state.find_next_button.enabled = nav_enabled;
}

void CleanWindow::PlatformFocusFindBar() {
  if (!g_window_map || !g_window_map->contains(this)) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  if (!state.find_bar_view || !state.find_field) {
    return;
  }
  state.find_bar_view.hidden = NO;
  [state.delegate.window makeFirstResponder:state.find_field];
  [state.find_field selectText:nil];
}

bool CleanWindow::PlatformSetTabPdf(content::WebContents* wc,
                                    const std::string& filename,
                                    const std::string& pdf_bytes) {
  if (!g_window_map || !g_window_map->contains(this) || !wc ||
      pdf_bytes.empty()) {
    return false;
  }
  MacWindowState& state = (*g_window_map)[this];
  NSData* data = [NSData dataWithBytes:pdf_bytes.data()
                                length:pdf_bytes.size()];
  NSString* name = base::SysUTF8ToNSString(filename);
  NSRect frame = state.content_container ? state.content_container.bounds
                                         : NSMakeRect(0, 0, 800, 600);
  CleanPdfContainerView* view =
      [[CleanPdfContainerView alloc] initWithFrame:frame
                                              data:data
                                          filename:name];
  if (!view.isValid) {
    return false;
  }
  auto prev = state.pdf_views.find(wc);
  if (prev != state.pdf_views.end() && prev->second) {
    [prev->second removeFromSuperview];
  }
  state.pdf_views[wc] = view;
  return true;
}

void CleanWindow::PlatformClearTabPdf(content::WebContents* wc) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  auto it = state.pdf_views.find(wc);
  if (it != state.pdf_views.end()) {
    if (it->second) {
      [it->second removeFromSuperview];
    }
    state.pdf_views.erase(it);
  }
}

void CleanWindow::PlatformFindInPdf(content::WebContents* wc,
                                    const std::u16string& query,
                                    bool forward,
                                    bool new_session,
                                    int* out_active,
                                    int* out_count) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  auto it = state.pdf_views.find(wc);
  if (it == state.pdf_views.end() || !it->second) {
    return;
  }
  [it->second findText:base::SysUTF16ToNSString(query)
               forward:forward ? YES : NO
            newSession:new_session ? YES : NO
      outActiveOrdinal:out_active
         outMatchCount:out_count];
}

void CleanWindow::PlatformClearFindInPdf(content::WebContents* wc) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  auto it = state.pdf_views.find(wc);
  if (it != state.pdf_views.end() && it->second) {
    [it->second clearFind];
  }
}

void CleanWindow::PlatformZoomPdf(content::WebContents* wc, int delta) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  auto it = state.pdf_views.find(wc);
  if (it == state.pdf_views.end() || !it->second) {
    return;
  }
  if (delta > 0) {
    [it->second zoomIn];
  } else if (delta < 0) {
    [it->second zoomOut];
  } else {
    [it->second resetZoom];
  }
}

void CleanWindow::PlatformSavePdf(content::WebContents* wc) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  auto it = state.pdf_views.find(wc);
  if (it != state.pdf_views.end() && it->second) {
    [it->second savePDF];
  }
}

void CleanWindow::PlatformPrintPdf(content::WebContents* wc) {
  if (!g_window_map || !g_window_map->contains(this) || !wc) {
    return;
  }
  MacWindowState& state = (*g_window_map)[this];
  auto it = state.pdf_views.find(wc);
  if (it != state.pdf_views.end() && it->second) {
    [it->second printPDF];
  }
}

void CleanWindow::PlatformSavePdfBytes(const std::string& filename,
                                       const std::string& pdf_bytes) {
  if (!g_window_map || !g_window_map->contains(this) || pdf_bytes.empty()) {
    return;
  }
  NSWindow* window = (*g_window_map)[this].delegate.window;
  if (!window) {
    return;
  }
  NSData* data = [NSData dataWithBytes:pdf_bytes.data()
                                length:pdf_bytes.size()];
  [CleanPdfContainerView savePdfData:data
                   suggestedFilename:base::SysUTF8ToNSString(filename)
                           forWindow:window];
}

void CleanWindow::PlatformPrintPdfBytes(const std::string& filename,
                                        const std::string& pdf_bytes) {
  if (!g_window_map || !g_window_map->contains(this) || pdf_bytes.empty()) {
    return;
  }
  NSWindow* window = (*g_window_map)[this].delegate.window;
  if (!window) {
    return;
  }
  NSData* data = [NSData dataWithBytes:pdf_bytes.data()
                                length:pdf_bytes.size()];
  [CleanPdfContainerView printPdfData:data
                             jobTitle:base::SysUTF8ToNSString(filename)
                            forWindow:window];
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
  if (contents) {
    contents->Focus();
  }
  if (g_window_map && g_window_map->contains(this)) {
    [(*g_window_map)[this].delegate.window makeKeyAndOrderFront:nil];
  }
  [NSApp activateIgnoringOtherApps:YES];
}

void CleanWindow::PlatformPositionNearWindow(CleanWindow* reference_window) {
  if (!reference_window || !g_window_map || !g_window_map->contains(this) ||
      !g_window_map->contains(reference_window)) {
    return;
  }
  NSWindow* self_win = (*g_window_map)[this].delegate.window;
  NSWindow* ref_win = (*g_window_map)[reference_window].delegate.window;
  if (!self_win || !ref_win) {
    return;
  }
  NSPoint origin = ref_win.frame.origin;
  origin.x += 28.0;
  origin.y -= 28.0;
  if (NSScreen* screen = ref_win.screen ?: NSScreen.mainScreen) {
    NSRect vis = screen.visibleFrame;
    NSRect f = self_win.frame;
    origin.x = std::clamp<CGFloat>(
        origin.x, NSMinX(vis),
        std::max<CGFloat>(NSMinX(vis), NSMaxX(vis) - f.size.width));
    origin.y = std::clamp<CGFloat>(
        origin.y, NSMinY(vis),
        std::max<CGFloat>(NSMinY(vis), NSMaxY(vis) - f.size.height));
  }
  [self_win setFrameOrigin:origin];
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

  // Exit HTML5/video fullscreen or dismiss Find Bar on Escape.
  if (mods == 0 && ns_event.keyCode == 53) {
    if (IsTabFullscreen()) {
      ExitTabFullscreen();
      return true;
    }
    if (IsFindBarVisible()) {
      HideFindBar();
      return true;
    }
  }

  // Intercept core browser shortcuts BEFORE web page JS can swallow them.
  if (mods == NSEventModifierFlagCommand) {
    if ([chars isEqualToString:@","]) {
      ShowSettingsWindow();
      return true;
    }
    if ([chars isEqualToString:@"f"]) {
      ShowFindBar();
      return true;
    }
    if ([chars isEqualToString:@"g"]) {
      FindNext();
      return true;
    }
    if ([chars isEqualToString:@"s"] && IsActiveTabPdf()) {
      SaveActivePdf();
      return true;
    }
    if ([chars isEqualToString:@"p"]) {
      PrintActivePdf();
      return true;
    }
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
    if ([chars isEqualToString:@"-"] || [chars isEqualToString:@"_"]) {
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
    if ([chars isEqualToString:@"g"]) {
      FindPrevious();
      return true;
    }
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
    if ([chars isEqualToString:@"-"] || [chars isEqualToString:@"_"]) {
      ZoomOut();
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
    if ([chars isEqualToString:@"b"]) {
      ShowBookmarksManagerWindow(this);
      return true;
    }
    if ([chars isEqualToString:@"i"]) {
      ShowStorageInspectorWindow(browser_context_, CurrentHost());
      return true;
    }
    if ([chars isEqualToString:@"l"]) {
      ShowDownloadsWindow(browser_context_);
      return true;
    }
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
  const GURL ref_url =
      params.frame_url.is_valid() ? params.frame_url : params.page_url;
  CleanPageContextMenuHandler* handler = [[CleanPageContextMenuHandler alloc]
      initWithWindow:this
         webContents:wc
               rfhId:render_frame_host.GetGlobalId()
             linkURL:params.link_url
              srcURL:params.src_url
             pageURL:page_url
         referrerURL:ref_url
      referrerPolicy:params.referrer_policy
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
    add_item(@"Save Link As…", @selector(saveLinkAs:), true);
    add_separator_if_needed();
  }

  // 2. Image actions
  if (params.has_image_contents && params.src_url.is_valid()) {
    if (params.src_url.SchemeIsHTTPOrHTTPS()) {
      add_item(@"Open Image in New Tab", @selector(openImageNewTab:), true);
    }
    add_item(@"Copy Image", @selector(copyImage:), true);
    add_item(@"Copy Image Address", @selector(copyImageAddress:), true);
    if (params.src_url.SchemeIsHTTPOrHTTPS()) {
      add_item(@"Save Image As…", @selector(saveImageAs:), true);
    }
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
  if (g_window_map) {
    auto it = g_window_map->find(this);
    if (it != g_window_map->end() && it->second.delegate) {
      [it->second.delegate detachAndCloseWindow];
    }
  }
  // Always return false so CleanWindow::Close() deletes `this` synchronously
  // even if a modal sheet was attached (never spinning on performClose:).
  return false;
}

void CleanWindow::PlatformCleanUp() {
  if (g_window_map) {
    auto it = g_window_map->find(this);
    if (it != g_window_map->end()) {
      for (auto& [wc, pdf_view] : it->second.pdf_views) {
        if (pdf_view) {
          [pdf_view removeFromSuperview];
        }
      }
      it->second.pdf_views.clear();
      if (it->second.delegate) {
        [it->second.delegate detachAndCloseWindow];
      }
      g_window_map->erase(it);
    }
  }
}

}  // namespace clean_engine
