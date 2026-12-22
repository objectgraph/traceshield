#include "traceshield/browser/clean_settings_mac.h"

#import <Cocoa/Cocoa.h>

#include <string>
#include <vector>

#include "base/apple/foundation_util.h"
#include "base/files/file_path.h"
#include "base/strings/sys_string_conversions.h"
#include "traceshield/adblock/clean_adblock_manager.h"
#include "traceshield/browser/clean_bookmarks.h"
#include "traceshield/browser/clean_bookmarks_manager_mac.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_download_manager_delegate.h"
#include "traceshield/browser/clean_downloads_ui_mac.h"
#include "traceshield/browser/clean_settings.h"
#include "traceshield/browser/clean_storage_encryption.h"
#include "traceshield/browser/clean_storage_inspector_mac.h"
#include "traceshield/browser/clean_updater_mac.h"
#include "traceshield/browser/clean_window.h"

namespace {

NSString* const kDefaultCustomSearchHint =
    @"Include %s where the search query should go (https:// or http://).";
NSString* const kDefaultHomepageHint =
    @"Blank new tabs make zero network requests when you press ⌘T.";

NSArray<NSDictionary*>* SettingsSections() {
  return @[
    @{@"title" : @"Search", @"symbol" : @"magnifyingglass"},
    @{@"title" : @"General", @"symbol" : @"gearshape"},
    @{@"title" : @"Privacy & Shield", @"symbol" : @"shield.lefthalf.filled"},
    @{@"title" : @"Downloads", @"symbol" : @"arrow.down.circle"},
    @{@"title" : @"Updates", @"symbol" : @"arrow.triangle.2.circlepath"},
  ];
}

NSTextField* MakeSectionTitle(NSString* text, NSRect frame) {
  NSTextField* lbl = [NSTextField labelWithString:text];
  lbl.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
  lbl.frame = frame;
  return lbl;
}

NSTextField* MakeFieldLabel(NSString* text, NSRect frame) {
  NSTextField* lbl = [NSTextField labelWithString:text];
  lbl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  lbl.frame = frame;
  return lbl;
}

NSTextField* MakeHintLabel(NSString* text, NSRect frame) {
  NSTextField* lbl = [NSTextField wrappingLabelWithString:text];
  lbl.font = [NSFont systemFontOfSize:11];
  lbl.textColor = [NSColor secondaryLabelColor];
  lbl.frame = frame;
  return lbl;
}

}  // namespace

@interface CleanSettingsWindowController
    : NSObject <NSWindowDelegate,
                NSTableViewDataSource,
                NSTableViewDelegate,
                NSTextFieldDelegate>
- (void)showWindow;
- (void)refreshStatePreservingEdits:(BOOL)preserveEdits;
@end

@implementation CleanSettingsWindowController {
  NSWindow* __strong _window;
  NSTableView* __strong _sidebarTable;
  NSView* __strong _detailContainer;
  NSInteger _selectedSection;

  // Search pane controls
  NSView* __strong _searchPane;
  NSPopUpButton* __strong _searchEnginePopup;
  NSTextField* __strong _customSearchField;
  NSButton* __strong _saveCustomSearchBtn;
  NSTextField* __strong _customSearchStatus;

  // General pane controls
  NSView* __strong _generalPane;
  NSTextField* __strong _homepageField;
  NSTextField* __strong _homepageStatus;
  NSButton* __strong _showBookmarksBarCheck;

  // Privacy pane controls
  NSView* __strong _privacyPane;
  NSSwitch* __strong _globalShieldSwitch;
  NSTextField* __strong _rulesCountLabel;
  NSTextField* __strong _encryptionLabel;

  // Downloads pane controls
  NSView* __strong _downloadsPane;
  NSTextField* __strong _downloadDirLabel;
  NSButton* __strong _resetDownloadDirBtn;
  NSButton* __strong _askWhereToSaveCheck;

  // Updates pane controls
  NSView* __strong _updatesPane;
  NSButton* __strong _autoUpdateCheck;
}

- (void)ensureWindow {
  if (_window) {
    return;
  }
  constexpr CGFloat kW = 660.0;
  constexpr CGFloat kH = 420.0;
  constexpr CGFloat kSidebarW = 176.0;

  _window = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, kW, kH)
                styleMask:(NSWindowStyleMaskTitled |
                           NSWindowStyleMaskClosable |
                           NSWindowStyleMaskMiniaturizable)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  _window.title = @"TraceShield Settings";
  _window.releasedWhenClosed = NO;
  _window.autorecalculatesKeyViewLoop = YES;
  _window.delegate = self;

  NSView* root = _window.contentView;

  // Left sidebar
  NSScrollView* sideScroll =
      [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW, kH)];
  sideScroll.hasVerticalScroller = NO;
  sideScroll.drawsBackground = YES;
  sideScroll.backgroundColor = [NSColor controlBackgroundColor];

  _sidebarTable =
      [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW, kH)];
  _sidebarTable.dataSource = self;
  _sidebarTable.delegate = self;
  _sidebarTable.headerView = nil;
  _sidebarTable.rowHeight = 34.0;
  _sidebarTable.allowsEmptySelection = NO;
  _sidebarTable.backgroundColor = [NSColor controlBackgroundColor];
  _sidebarTable.intercellSpacing = NSMakeSize(0, 2);

  NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"section"];
  col.width = kSidebarW;
  [_sidebarTable addTableColumn:col];
  sideScroll.documentView = _sidebarTable;
  [root addSubview:sideScroll];

  NSBox* vSep = [[NSBox alloc] initWithFrame:NSMakeRect(kSidebarW, 0, 1, kH)];
  vSep.boxType = NSBoxSeparator;
  [root addSubview:vSep];

  _detailContainer = [[NSView alloc]
      initWithFrame:NSMakeRect(kSidebarW + 1, 0, kW - kSidebarW - 1, kH)];
  [root addSubview:_detailContainer];

  [self buildSearchPane];
  [self buildGeneralPane];
  [self buildPrivacyPane];
  [self buildDownloadsPane];
  [self buildUpdatesPane];

  _selectedSection = 0;
  [_sidebarTable reloadData];
  [_sidebarTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
             byExtendingSelection:NO];
  [self showSelectedPane];
  [_window center];
}

- (void)buildSearchPane {
  const NSRect b = _detailContainer.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 24.0;
  const CGFloat contentW = w - pad * 2.0;

  _searchPane = [[NSView alloc] initWithFrame:b];

  [_searchPane addSubview:MakeSectionTitle(
                              @"Search", NSMakeRect(pad, h - 46, contentW, 24))];
  [_searchPane addSubview:MakeHintLabel(
                              @"Choose what happens when you type a search "
                              @"query into the address bar and press Return.",
                              NSMakeRect(pad, h - 82, contentW, 32))];

  [_searchPane addSubview:MakeFieldLabel(
                              @"Default Search Engine:",
                              NSMakeRect(pad, h - 122, 160, 18))];

  _searchEnginePopup =
      [[NSPopUpButton alloc] initWithFrame:NSMakeRect(pad + 162, h - 126, 230, 26)
                                 pullsDown:NO];
  NSMenu* menu = _searchEnginePopup.menu;
  for (const auto& eng : clean_engine::CleanSettings::BuiltinSearchEngines()) {
    NSMenuItem* mi =
        [[NSMenuItem alloc] initWithTitle:base::SysUTF8ToNSString(eng.name)
                                   action:nil
                            keyEquivalent:@""];
    mi.representedObject = base::SysUTF8ToNSString(eng.id);
    [menu addItem:mi];
  }
  _searchEnginePopup.target = self;
  _searchEnginePopup.action = @selector(searchEngineChanged:);
  [_searchPane addSubview:_searchEnginePopup];

  [_searchPane addSubview:MakeFieldLabel(
                              @"Custom Search URL:",
                              NSMakeRect(pad, h - 168, contentW, 18))];

  _customSearchField = [[NSTextField alloc]
      initWithFrame:NSMakeRect(pad, h - 196, contentW - 76, 24)];
  _customSearchField.placeholderString = @"https://example.com/search?q=%s";
  _customSearchField.font =
      [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  // Never fire Save/NSBeep merely on losing focus or switching panes; Return
  // is handled via NSTextFieldDelegate below.
  _customSearchField.cell.sendsActionOnEndEditing = NO;
  _customSearchField.delegate = self;
  [_searchPane addSubview:_customSearchField];

  _saveCustomSearchBtn = [[NSButton alloc]
      initWithFrame:NSMakeRect(pad + contentW - 68, h - 197, 68, 26)];
  _saveCustomSearchBtn.bezelStyle = NSBezelStyleRounded;
  _saveCustomSearchBtn.title = @"Save";
  _saveCustomSearchBtn.target = self;
  _saveCustomSearchBtn.action = @selector(saveCustomSearchClicked:);
  [_searchPane addSubview:_saveCustomSearchBtn];

  _customSearchStatus = MakeHintLabel(kDefaultCustomSearchHint,
                                      NSMakeRect(pad, h - 220, contentW, 18));
  [_searchPane addSubview:_customSearchStatus];

  NSBox* privacyBox =
      [[NSBox alloc] initWithFrame:NSMakeRect(pad, 36, contentW, 92)];
  privacyBox.boxType = NSBoxCustom;
  privacyBox.cornerRadius = 8.0;
  privacyBox.borderWidth = 1.0;
  privacyBox.borderColor = [NSColor separatorColor];
  privacyBox.fillColor =
      [[NSColor controlAccentColor] colorWithAlphaComponent:0.06];
  privacyBox.titlePosition = NSNoTitle;

  NSTextField* noteTitle =
      MakeFieldLabel(@"Zero Keystroke Leaks", NSMakeRect(14, 58, contentW - 28, 18));
  [privacyBox addSubview:noteTitle];
  NSTextField* noteBody = MakeHintLabel(
      @"TraceShield never sends live autocomplete or search suggestions while "
      @"you type. Only your local bookmarks appear in address bar suggestions; "
      @"a query is sent only when you press Return.",
      NSMakeRect(14, 10, contentW - 28, 46));
  [privacyBox addSubview:noteBody];
  [_searchPane addSubview:privacyBox];
}

- (void)buildGeneralPane {
  const NSRect b = _detailContainer.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 24.0;
  const CGFloat contentW = w - pad * 2.0;

  _generalPane = [[NSView alloc] initWithFrame:b];

  [_generalPane addSubview:MakeSectionTitle(
                               @"General", NSMakeRect(pad, h - 46, contentW, 24))];

  [_generalPane addSubview:MakeFieldLabel(
                               @"New Tab Homepage (optional):",
                               NSMakeRect(pad, h - 90, contentW, 18))];

  _homepageField = [[NSTextField alloc]
      initWithFrame:NSMakeRect(pad, h - 118, contentW - 144, 24)];
  _homepageField.placeholderString = @"Leave blank for an empty new tab";
  _homepageField.font =
      [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  _homepageField.cell.sendsActionOnEndEditing = NO;
  _homepageField.delegate = self;
  [_generalPane addSubview:_homepageField];

  NSButton* saveHome = [[NSButton alloc]
      initWithFrame:NSMakeRect(pad + contentW - 136, h - 119, 64, 26)];
  saveHome.bezelStyle = NSBezelStyleRounded;
  saveHome.title = @"Save";
  saveHome.target = self;
  saveHome.action = @selector(saveHomepageClicked:);
  [_generalPane addSubview:saveHome];

  NSButton* blankHome = [[NSButton alloc]
      initWithFrame:NSMakeRect(pad + contentW - 66, h - 119, 66, 26)];
  blankHome.bezelStyle = NSBezelStyleRounded;
  blankHome.title = @"Blank";
  blankHome.target = self;
  blankHome.action = @selector(clearHomepageClicked:);
  [_generalPane addSubview:blankHome];

  _homepageStatus = MakeHintLabel(kDefaultHomepageHint,
                                  NSMakeRect(pad, h - 142, contentW, 18));
  [_generalPane addSubview:_homepageStatus];

  NSBox* sep = [[NSBox alloc] initWithFrame:NSMakeRect(pad, h - 166, contentW, 1)];
  sep.boxType = NSBoxSeparator;
  [_generalPane addSubview:sep];

  _showBookmarksBarCheck =
      [NSButton checkboxWithTitle:@"Show Bookmarks Bar below address bar (⇧⌘B)"
                           target:self
                           action:@selector(showBookmarksBarChanged:)];
  _showBookmarksBarCheck.frame = NSMakeRect(pad, h - 204, contentW, 20);
  [_generalPane addSubview:_showBookmarksBarCheck];

  NSButton* manageBm =
      [[NSButton alloc] initWithFrame:NSMakeRect(pad, h - 246, 176, 28)];
  manageBm.bezelStyle = NSBezelStyleRounded;
  manageBm.title = @"Manage Bookmarks…";
  manageBm.target = self;
  manageBm.action = @selector(openBookmarksManagerClicked:);
  [_generalPane addSubview:manageBm];
}

- (void)buildPrivacyPane {
  const NSRect b = _detailContainer.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 24.0;
  const CGFloat contentW = w - pad * 2.0;

  _privacyPane = [[NSView alloc] initWithFrame:b];

  [_privacyPane addSubview:MakeSectionTitle(
                               @"Privacy & Shield",
                               NSMakeRect(pad, h - 46, contentW, 24))];

  [_privacyPane addSubview:MakeFieldLabel(
                               @"Global Ad & Tracker Blocker",
                               NSMakeRect(pad, h - 92, contentW - 60, 18))];
  _globalShieldSwitch =
      [[NSSwitch alloc] initWithFrame:NSMakeRect(pad + contentW - 44, h - 96, 44, 24)];
  _globalShieldSwitch.target = self;
  _globalShieldSwitch.action = @selector(globalShieldChanged:);
  [_privacyPane addSubview:_globalShieldSwitch];

  _rulesCountLabel = MakeHintLabel(@"", NSMakeRect(pad, h - 118, contentW, 18));
  [_privacyPane addSubview:_rulesCountLabel];

  NSBox* sep1 =
      [[NSBox alloc] initWithFrame:NSMakeRect(pad, h - 140, contentW, 1)];
  sep1.boxType = NSBoxSeparator;
  [_privacyPane addSubview:sep1];

  [_privacyPane addSubview:MakeFieldLabel(
                               @"At-Rest Storage Encryption",
                               NSMakeRect(pad, h - 172, contentW, 18))];
  _encryptionLabel = MakeHintLabel(@"", NSMakeRect(pad, h - 208, contentW, 32));
  [_privacyPane addSubview:_encryptionLabel];

  NSBox* sep2 =
      [[NSBox alloc] initWithFrame:NSMakeRect(pad, h - 226, contentW, 1)];
  sep2.boxType = NSBoxSeparator;
  [_privacyPane addSubview:sep2];

  NSButton* storageBtn =
      [[NSButton alloc] initWithFrame:NSMakeRect(pad, h - 268, 210, 28)];
  storageBtn.bezelStyle = NSBezelStyleRounded;
  storageBtn.title = @"Cookies & Site Storage… (⌥⌘I)";
  storageBtn.target = self;
  storageBtn.action = @selector(openStorageInspectorClicked:);
  [_privacyPane addSubview:storageBtn];

  NSButton* clearBtn =
      [[NSButton alloc] initWithFrame:NSMakeRect(pad + 220, h - 268, 194, 28)];
  clearBtn.bezelStyle = NSBezelStyleRounded;
  clearBtn.title = @"Clear Browsing Data…";
  clearBtn.target = self;
  clearBtn.action = @selector(clearBrowsingDataClicked:);
  [_privacyPane addSubview:clearBtn];
}

- (void)buildDownloadsPane {
  const NSRect b = _detailContainer.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 24.0;
  const CGFloat contentW = w - pad * 2.0;

  _downloadsPane = [[NSView alloc] initWithFrame:b];

  [_downloadsPane addSubview:MakeSectionTitle(
                                 @"Downloads",
                                 NSMakeRect(pad, h - 46, contentW, 24))];

  [_downloadsPane addSubview:MakeFieldLabel(
                                 @"Save Downloaded Files To:",
                                 NSMakeRect(pad, h - 90, contentW, 18))];

  _downloadDirLabel = [NSTextField labelWithString:@"~/Downloads"];
  _downloadDirLabel.font =
      [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
  _downloadDirLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _downloadDirLabel.frame = NSMakeRect(pad, h - 118, contentW - 156, 20);
  [_downloadsPane addSubview:_downloadDirLabel];

  NSButton* chooseBtn = [[NSButton alloc]
      initWithFrame:NSMakeRect(pad + contentW - 148, h - 122, 76, 26)];
  chooseBtn.bezelStyle = NSBezelStyleRounded;
  chooseBtn.title = @"Choose…";
  chooseBtn.target = self;
  chooseBtn.action = @selector(chooseDownloadDirClicked:);
  [_downloadsPane addSubview:chooseBtn];

  _resetDownloadDirBtn = [[NSButton alloc]
      initWithFrame:NSMakeRect(pad + contentW - 66, h - 122, 66, 26)];
  _resetDownloadDirBtn.bezelStyle = NSBezelStyleRounded;
  _resetDownloadDirBtn.title = @"Reset";
  _resetDownloadDirBtn.target = self;
  _resetDownloadDirBtn.action = @selector(resetDownloadDirClicked:);
  [_downloadsPane addSubview:_resetDownloadDirBtn];

  _askWhereToSaveCheck =
      [NSButton checkboxWithTitle:@"Ask where to save each file before downloading"
                           target:self
                           action:@selector(askWhereToSaveChanged:)];
  _askWhereToSaveCheck.frame = NSMakeRect(pad, h - 166, contentW, 20);
  [_downloadsPane addSubview:_askWhereToSaveCheck];

  [_downloadsPane
      addSubview:MakeHintLabel(
                     @"TraceShield never auto-opens downloaded files and "
                     @"applies macOS Quarantine to saved downloads. Incognito "
                     @"download history clears when the last private window closes.",
                     NSMakeRect(pad, h - 224, contentW, 46))];

  NSButton* showDlBtn =
      [[NSButton alloc] initWithFrame:NSMakeRect(pad, h - 268, 190, 28)];
  showDlBtn.bezelStyle = NSBezelStyleRounded;
  showDlBtn.title = @"Open Downloads (⌥⌘L)";
  showDlBtn.target = self;
  showDlBtn.action = @selector(openDownloadsClicked:);
  [_downloadsPane addSubview:showDlBtn];
}

- (void)buildUpdatesPane {
  const NSRect b = _detailContainer.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 24.0;
  const CGFloat contentW = w - pad * 2.0;

  _updatesPane = [[NSView alloc] initWithFrame:b];

  [_updatesPane addSubview:MakeSectionTitle(
                               @"Updates", NSMakeRect(pad, h - 46, contentW, 24))];

  NSString* verStr = [NSString
      stringWithFormat:@"TraceShield %s (Build %s) · Apple Silicon (arm64)",
                       CLEAN_ENGINE_VERSION, CLEAN_ENGINE_BUILD_NUMBER];
  [_updatesPane addSubview:MakeFieldLabel(verStr,
                                          NSMakeRect(pad, h - 88, contentW, 18))];

  _autoUpdateCheck =
      [NSButton checkboxWithTitle:@"Automatically check for updates in background"
                           target:self
                           action:@selector(autoUpdateChanged:)];
  _autoUpdateCheck.frame = NSMakeRect(pad, h - 130, contentW, 20);
  [_updatesPane addSubview:_autoUpdateCheck];

  [_updatesPane
      addSubview:MakeHintLabel(
                     @"Off by default to keep TraceShield strictly zero-egress "
                     @"at idle. Updates are signed with EdDSA + Apple Developer "
                     @"ID and delivered via Sparkle binary deltas.",
                     NSMakeRect(pad, h - 184, contentW, 46))];

  NSButton* checkBtn =
      [[NSButton alloc] initWithFrame:NSMakeRect(pad, h - 226, 176, 28)];
  checkBtn.bezelStyle = NSBezelStyleRounded;
  checkBtn.title = @"Check for Updates Now…";
  checkBtn.target = self;
  checkBtn.action = @selector(checkUpdatesNowClicked:);
  [_updatesPane addSubview:checkBtn];
}

- (BOOL)isEditingTextField:(NSTextField*)field {
  if (!_window || !field) {
    return NO;
  }
  NSResponder* fr = _window.firstResponder;
  return [fr isKindOfClass:[NSTextView class]] &&
         [(NSTextView*)fr delegate] == static_cast<id>(field);
}

- (void)showSelectedPane {
  for (NSView* sub in [_detailContainer.subviews copy]) {
    [sub removeFromSuperview];
  }
  NSView* pane = _searchPane;
  switch (_selectedSection) {
    case 0: pane = _searchPane; break;
    case 1: pane = _generalPane; break;
    case 2: pane = _privacyPane; break;
    case 3: pane = _downloadsPane; break;
    case 4: pane = _updatesPane; break;
    default: pane = _searchPane; break;
  }
  [_detailContainer addSubview:pane];
  [_window recalculateKeyViewLoop];
}

- (void)refreshStatePreservingEdits:(BOOL)preserveEdits {
  if (!_window) {
    return;
  }
  auto* settings = clean_engine::CleanSettings::Get();

  // Search
  const std::string engId = settings->GetSearchEngineId();
  NSString* engNS = base::SysUTF8ToNSString(engId);
  for (NSInteger i = 0; i < _searchEnginePopup.numberOfItems; ++i) {
    NSMenuItem* mi = [_searchEnginePopup itemAtIndex:i];
    if ([mi.representedObject isEqualToString:engNS]) {
      [_searchEnginePopup selectItemAtIndex:i];
      break;
    }
  }
  const BOOL isCustom = (engId == "custom");
  if (!preserveEdits || ![self isEditingTextField:_customSearchField]) {
    _customSearchField.stringValue =
        base::SysUTF8ToNSString(settings->GetCustomSearchURL()) ?: @"";
  }
  _customSearchField.enabled = isCustom;
  _saveCustomSearchBtn.enabled = isCustom;

  // General
  if (!preserveEdits || ![self isEditingTextField:_homepageField]) {
    _homepageField.stringValue =
        base::SysUTF8ToNSString(settings->GetHomepageURL()) ?: @"";
  }
  _showBookmarksBarCheck.state =
      clean_engine::CleanBookmarksStore::Get()->IsBarVisible()
          ? NSControlStateValueOn
          : NSControlStateValueOff;

  // Privacy & Shield
  auto* adblock = clean_engine::CleanAdblockManager::Get();
  _globalShieldSwitch.state =
      (adblock && adblock->IsGlobalEnabled()) ? NSControlStateValueOn
                                              : NSControlStateValueOff;
  const uint64_t rules = adblock ? adblock->rule_count() : 0;
  const uint64_t resources = adblock ? adblock->resource_count() : 0;
  _rulesCountLabel.stringValue = [NSString
      stringWithFormat:@"%llu bundled rules · %llu scriptlets active pre-wire",
                       rules, resources];

  switch (clean_engine::CleanStorageEncryption::CurrentStatus()) {
    case clean_engine::CleanStorageEncryption::Status::kEphemeralActive:
      _encryptionLabel.stringValue =
          @"AES-256-GCM active (Ephemeral Dev Key) — Cookies and HTTP cache "
          @"are encrypted at rest.";
      _encryptionLabel.textColor = [NSColor secondaryLabelColor];
      break;
    case clean_engine::CleanStorageEncryption::Status::kKeychainActive:
      _encryptionLabel.stringValue =
          @"AES-256-GCM active (macOS Keychain) — Cookies and HTTP disk cache "
          @"are encrypted at rest with zero plaintext leaks.";
      _encryptionLabel.textColor = [NSColor secondaryLabelColor];
      break;
    case clean_engine::CleanStorageEncryption::Status::kKeychainUnavailable:
      _encryptionLabel.stringValue =
          @"macOS Keychain encryption key unavailable — unlock your Login "
          @"Keychain and relaunch TraceShield to encrypt storage.";
      _encryptionLabel.textColor = [NSColor systemRedColor];
      break;
    case clean_engine::CleanStorageEncryption::Status::kPending:
      _encryptionLabel.stringValue =
          @"AES-256-GCM (macOS Keychain) — initializing storage key…";
      _encryptionLabel.textColor = [NSColor secondaryLabelColor];
      break;
  }

  // Downloads
  base::FilePath customDir = settings->GetDownloadDirectory();
  base::FilePath effectiveDir =
      clean_engine::CleanDownloadManagerDelegate::GetDefaultDownloadsDirectory(
          nullptr);
  NSString* rawDir =
      base::SysUTF8ToNSString(effectiveDir.value()) ?: @"~/Downloads";
  _downloadDirLabel.stringValue = [rawDir stringByAbbreviatingWithTildeInPath];
  _resetDownloadDirBtn.enabled = !customDir.empty();
  _askWhereToSaveCheck.state = settings->GetAskWhereToSave()
                                   ? NSControlStateValueOn
                                   : NSControlStateValueOff;

  // Updates
  _autoUpdateCheck.state = clean_engine::CleanUpdater::IsAutoCheckEnabled()
                               ? NSControlStateValueOn
                               : NSControlStateValueOff;
}

- (void)showWindow {
  [self ensureWindow];
  _customSearchStatus.stringValue = kDefaultCustomSearchHint;
  _customSearchStatus.textColor = [NSColor secondaryLabelColor];
  _homepageStatus.stringValue = kDefaultHomepageHint;
  _homepageStatus.textColor = [NSColor secondaryLabelColor];
  [self refreshStatePreservingEdits:NO];
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

// NSWindowDelegate
- (void)windowDidBecomeKey:(NSNotification*)notification {
  [self refreshStatePreservingEdits:YES];
}

// NSTextFieldDelegate — handle Return explicitly without firing on focus loss.
- (BOOL)control:(NSControl*)control
               textView:(NSTextView*)textView
    doCommandBySelector:(SEL)commandSelector {
  if (commandSelector == @selector(insertNewline:)) {
    if (control == _customSearchField) {
      [self saveCustomSearchClicked:control];
      return YES;
    }
    if (control == _homepageField) {
      [self saveHomepageClicked:control];
      return YES;
    }
  }
  return NO;
}

// Sidebar table
- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
  return static_cast<NSInteger>(SettingsSections().count);
}

- (NSView*)tableView:(NSTableView*)tableView
    viewForTableColumn:(NSTableColumn*)tableColumn
                   row:(NSInteger)row {
  NSArray<NSDictionary*>* secs = SettingsSections();
  if (row < 0 || static_cast<NSUInteger>(row) >= secs.count) {
    return [[NSView alloc] initWithFrame:NSZeroRect];
  }
  NSDictionary* info = secs[static_cast<NSUInteger>(row)];
  NSTableCellView* cell = [[NSTableCellView alloc]
      initWithFrame:NSMakeRect(0, 0, NSWidth(tableView.bounds), 34.0)];
  NSImageView* iv =
      [[NSImageView alloc] initWithFrame:NSMakeRect(12, 8, 18, 18)];
  iv.image = [NSImage imageWithSystemSymbolName:info[@"symbol"]
                       accessibilityDescription:info[@"title"]];
  [cell addSubview:iv];
  cell.imageView = iv;

  NSTextField* tf = [NSTextField labelWithString:info[@"title"]];
  tf.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
  tf.frame = NSMakeRect(36, 8, NSWidth(tableView.bounds) - 44, 18);
  [cell addSubview:tf];
  cell.textField = tf;
  return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification {
  NSInteger row = _sidebarTable.selectedRow;
  if (row >= 0) {
    _selectedSection = row;
    _customSearchStatus.stringValue = kDefaultCustomSearchHint;
    _customSearchStatus.textColor = [NSColor secondaryLabelColor];
    _homepageStatus.stringValue = kDefaultHomepageHint;
    _homepageStatus.textColor = [NSColor secondaryLabelColor];
    [self showSelectedPane];
    [self refreshStatePreservingEdits:NO];
  }
}

// Actions
- (void)searchEngineChanged:(id)sender {
  NSString* engId = _searchEnginePopup.selectedItem.representedObject;
  if (engId.length > 0) {
    _customSearchStatus.stringValue = kDefaultCustomSearchHint;
    _customSearchStatus.textColor = [NSColor secondaryLabelColor];
    clean_engine::CleanSettings::Get()->SetSearchEngineId(
        base::SysNSStringToUTF8(engId));
    [self refreshStatePreservingEdits:NO];
  }
}

- (void)saveCustomSearchClicked:(id)sender {
  std::string raw = base::SysNSStringToUTF8(_customSearchField.stringValue ?: @"");
  if (clean_engine::CleanSettings::Get()->SetCustomSearchURL(raw)) {
    const bool cleared =
        clean_engine::CleanSettings::Get()->GetCustomSearchURL().empty();
    _customSearchStatus.stringValue =
        cleared ? @"Custom search URL cleared."
                : @"Custom search engine saved.";
    _customSearchStatus.textColor =
        cleared ? [NSColor secondaryLabelColor] : [NSColor systemGreenColor];
    [self refreshStatePreservingEdits:NO];
  } else {
    _customSearchStatus.stringValue =
        @"Invalid URL template — must start with https:// or http:// and contain %s.";
    _customSearchStatus.textColor = [NSColor systemRedColor];
    NSBeep();
  }
}

- (void)saveHomepageClicked:(id)sender {
  std::string raw = base::SysNSStringToUTF8(_homepageField.stringValue ?: @"");
  if (clean_engine::CleanSettings::Get()->SetHomepageURL(raw)) {
    const bool blank =
        clean_engine::CleanSettings::Get()->GetHomepageURL().empty();
    _homepageStatus.stringValue =
        blank ? @"New tabs will open blank." : @"New tab homepage saved.";
    _homepageStatus.textColor =
        blank ? [NSColor secondaryLabelColor] : [NSColor systemGreenColor];
    [self refreshStatePreservingEdits:NO];
  } else {
    _homepageStatus.stringValue =
        @"Enter a valid http:// or https:// URL, or click Blank.";
    _homepageStatus.textColor = [NSColor systemRedColor];
    NSBeep();
  }
}

- (void)clearHomepageClicked:(id)sender {
  clean_engine::CleanSettings::Get()->SetHomepageURL("");
  _homepageStatus.stringValue = @"New tabs will open blank.";
  _homepageStatus.textColor = [NSColor secondaryLabelColor];
  [self refreshStatePreservingEdits:NO];
}

- (void)showBookmarksBarChanged:(id)sender {
  clean_engine::CleanBookmarksStore::Get()->SetBarVisible(
      _showBookmarksBarCheck.state == NSControlStateValueOn);
}

- (void)openBookmarksManagerClicked:(id)sender {
  clean_engine::ShowBookmarksManagerWindow(
      clean_engine::CleanWindow::ActiveWindow());
}

- (void)globalShieldChanged:(id)sender {
  const bool enabled = (_globalShieldSwitch.state == NSControlStateValueOn);
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    win->SetGlobalShieldEnabled(enabled);
  } else if (auto* adblock = clean_engine::CleanAdblockManager::Get()) {
    adblock->SetGlobalEnabled(enabled);
  }
}

- (void)openStorageInspectorClicked:(id)sender {
  content::BrowserContext* ctx = nullptr;
  std::string host;
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    ctx = win->browser_context();
    host = win->CurrentHost();
  }
  clean_engine::ShowStorageInspectorWindow(ctx, host);
}

- (void)clearBrowsingDataClicked:(id)sender {
  [NSApp sendAction:@selector(clearBrowsingData:) to:nil from:sender];
}

- (void)chooseDownloadDirClicked:(id)sender {
  if (!_window || _window.attachedSheet) {
    return;
  }
  NSOpenPanel* panel = [NSOpenPanel openPanel];
  panel.canChooseFiles = NO;
  panel.canChooseDirectories = YES;
  panel.canCreateDirectories = YES;
  panel.allowsMultipleSelection = NO;
  panel.prompt = @"Select Folder";

  base::FilePath cur =
      clean_engine::CleanDownloadManagerDelegate::GetDefaultDownloadsDirectory(
          nullptr);
  if (NSURL* dirURL = base::apple::FilePathToNSURL(cur)) {
    panel.directoryURL = dirURL;
  }

  __weak CleanSettingsWindowController* weakSelf = self;
  [panel beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  CleanSettingsWindowController* strongSelf = weakSelf;
                  if (resp != NSModalResponseOK || !panel.URL || !strongSelf) {
                    return;
                  }
                  base::FilePath dir(
                      base::SysNSStringToUTF8(panel.URL.path ?: @""));
                  if (!dir.empty()) {
                    clean_engine::CleanSettings::Get()->SetDownloadDirectory(
                        dir);
                    [strongSelf refreshStatePreservingEdits:YES];
                  }
                }];
}

- (void)resetDownloadDirClicked:(id)sender {
  clean_engine::CleanSettings::Get()->SetDownloadDirectory(base::FilePath());
  [self refreshStatePreservingEdits:YES];
}

- (void)askWhereToSaveChanged:(id)sender {
  clean_engine::CleanSettings::Get()->SetAskWhereToSave(
      _askWhereToSaveCheck.state == NSControlStateValueOn);
}

- (void)openDownloadsClicked:(id)sender {
  content::BrowserContext* ctx = nullptr;
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    ctx = win->browser_context();
  }
  clean_engine::ShowDownloadsWindow(ctx);
}

- (void)autoUpdateChanged:(id)sender {
  clean_engine::CleanUpdater::SetAutoCheckEnabled(
      _autoUpdateCheck.state == NSControlStateValueOn);
}

- (void)checkUpdatesNowClicked:(id)sender {
  clean_engine::CleanUpdater::CheckForUpdates();
}

@end

namespace clean_engine {

namespace {

CleanSettingsWindowController* g_settings_window = nil;

}  // namespace

void ShowSettingsWindow() {
  if (!g_settings_window) {
    g_settings_window = [[CleanSettingsWindowController alloc] init];
  }
  [g_settings_window showWindow];
}

void RefreshSettingsWindow() {
  if (g_settings_window) {
    [g_settings_window refreshStatePreservingEdits:YES];
  }
}

}  // namespace clean_engine
