#include "traceshield/browser/clean_bookmarks_manager_mac.h"

#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "content/public/browser/web_contents.h"
#include "traceshield/browser/clean_bookmarks.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_window.h"
#include "url/gurl.h"

namespace {

NSString* const kBookmarkRowPasteboardType = @"com.traceshield.bookmark-row";

// Sidebar row kinds:
//   row 0: All Bookmarks
//   row 1: Bookmarks Bar (folder == "")
//   row 2+: folders[row - 2]
constexpr NSInteger kSidebarAllRow = 0;
constexpr NSInteger kSidebarBarRow = 1;
constexpr NSInteger kSidebarFirstFolderRow = 2;

GURL NormalizeBookmarkURLInput(const std::string& raw) {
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

}  // namespace

@interface CleanBookmarksTableView : NSTableView
@end

@implementation CleanBookmarksTableView

- (void)keyDown:(NSEvent*)event {
  constexpr NSEventModifierFlags kDisallowedMods =
      NSEventModifierFlagCommand | NSEventModifierFlagControl |
      NSEventModifierFlagOption;
  if ((event.modifierFlags & kDisallowedMods) != 0) {
    [super keyDown:event];
    return;
  }
  NSString* chars = event.charactersIgnoringModifiers;
  if (chars.length == 1) {
    unichar ch = [chars characterAtIndex:0];
    if (ch == NSDeleteCharacter || ch == NSBackspaceCharacter ||
        ch == NSDeleteFunctionKey) {
      if ([self.delegate respondsToSelector:@selector(deleteSelectedBookmarks:)]) {
        [self.delegate performSelector:@selector(deleteSelectedBookmarks:)
                            withObject:self];
        return;
      }
    }
    if (ch == '\r' || ch == '\n') {
      if ([self.delegate respondsToSelector:@selector(openSelectedBookmark:)]) {
        [self.delegate performSelector:@selector(openSelectedBookmark:)
                            withObject:self];
        return;
      }
    }
  }
  [super keyDown:event];
}

@end

@interface CleanBookmarksManagerController
    : NSObject <NSWindowDelegate,
                NSTableViewDataSource,
                NSTableViewDelegate,
                NSSearchFieldDelegate,
                NSTextFieldDelegate,
                NSMenuDelegate>
- (void)showWindowForSource:(clean_engine::CleanWindow*)sourceWindow;
- (void)refreshData;
@end

@implementation CleanBookmarksManagerController {
  NSWindow* __strong _window;
  base::WeakPtr<clean_engine::CleanWindow> _sourceWindow;
  BOOL _hasSourceContext;
  BOOL _sourceWasIncognito;

  // Left folder sidebar
  NSTextField* __strong _sidebarHeader;
  NSScrollView* __strong _folderScroll;
  NSTableView* __strong _folderTable;
  NSButton* __strong _newFolderBtn;
  NSButton* __strong _renameFolderBtn;
  NSButton* __strong _deleteFolderBtn;
  NSBox* __strong _vSep;

  // Right bookmarks pane
  NSSearchField* __strong _searchField;
  NSTextField* __strong _countLabel;
  NSButton* __strong _barToggleBox;
  NSButton* __strong _addBtn;
  NSButton* __strong _importBtn;
  NSButton* __strong _exportBtn;

  NSScrollView* __strong _tableScroll;
  CleanBookmarksTableView* __strong _tableView;
  NSMenu* __strong _tableContextMenu;

  NSBox* __strong _editorSep;
  NSTextField* __strong _titleCaption;
  NSTextField* __strong _titleField;
  NSTextField* __strong _urlCaption;
  NSTextField* __strong _urlField;
  NSTextField* __strong _folderCaption;
  NSPopUpButton* __strong _folderPopup;
  NSButton* __strong _saveBtn;
  NSButton* __strong _openBtn;
  NSButton* __strong _moveUpBtn;
  NSButton* __strong _moveDownBtn;
  NSButton* __strong _deleteBtn;

  std::vector<size_t> _filteredIndices;
  GURL _selectedBookmarkURL;
  std::vector<GURL> _selectedBookmarkURLs;
  NSInteger _selectedSidebarRow;  // 0 = All, 1 = Bar, >= 2 = folder index + 2
  BOOL _isFiltering;
  BOOL _reloading;
}

- (void)ensureWindow {
  if (_window) {
    return;
  }

  constexpr CGFloat kWidth = 960.0;
  constexpr CGFloat kHeight = 580.0;
  _window = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, kWidth, kHeight)
                styleMask:(NSWindowStyleMaskTitled |
                           NSWindowStyleMaskClosable |
                           NSWindowStyleMaskMiniaturizable |
                           NSWindowStyleMaskResizable)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  _window.title = @"Bookmarks Manager";
  _window.minSize = NSMakeSize(760, 440);
  _window.releasedWhenClosed = NO;
  _window.delegate = self;

  NSView* root = _window.contentView;
  _selectedSidebarRow = kSidebarAllRow;

  // Left Sidebar: Folders
  _sidebarHeader = [NSTextField labelWithString:@"FOLDERS"];
  _sidebarHeader.font =
      [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold];
  _sidebarHeader.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_sidebarHeader];

  _folderScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _folderScroll.hasVerticalScroller = YES;
  _folderScroll.borderType = NSBezelBorder;

  _folderTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
  _folderTable.dataSource = self;
  _folderTable.delegate = self;
  _folderTable.headerView = nil;
  _folderTable.rowHeight = 26.0;
  _folderTable.allowsEmptySelection = NO;
  _folderTable.columnAutoresizingStyle =
      NSTableViewFirstColumnOnlyAutoresizingStyle;
  [_folderTable registerForDraggedTypes:@[ kBookmarkRowPasteboardType ]];

  NSTableColumn* fCol = [[NSTableColumn alloc] initWithIdentifier:@"folderRow"];
  fCol.width = 180;
  [_folderTable addTableColumn:fCol];

  _folderScroll.documentView = _folderTable;
  [root addSubview:_folderScroll];

  _newFolderBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _newFolderBtn.bezelStyle = NSBezelStyleRounded;
  _newFolderBtn.title = @"+ Folder";
  _newFolderBtn.font = [NSFont systemFontOfSize:11];
  _newFolderBtn.target = self;
  _newFolderBtn.action = @selector(newFolderClicked:);
  [root addSubview:_newFolderBtn];

  _renameFolderBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _renameFolderBtn.bezelStyle = NSBezelStyleRounded;
  _renameFolderBtn.title = @"Rename";
  _renameFolderBtn.font = [NSFont systemFontOfSize:11];
  _renameFolderBtn.enabled = NO;
  _renameFolderBtn.target = self;
  _renameFolderBtn.action = @selector(renameFolderClicked:);
  [root addSubview:_renameFolderBtn];

  _deleteFolderBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _deleteFolderBtn.bezelStyle = NSBezelStyleRounded;
  _deleteFolderBtn.image = [NSImage imageWithSystemSymbolName:@"trash"
                                     accessibilityDescription:@"Delete Folder"];
  _deleteFolderBtn.toolTip = @"Delete selected folder";
  _deleteFolderBtn.enabled = NO;
  _deleteFolderBtn.target = self;
  _deleteFolderBtn.action = @selector(deleteFolderClicked:);
  [root addSubview:_deleteFolderBtn];

  _vSep = [[NSBox alloc] initWithFrame:NSZeroRect];
  _vSep.boxType = NSBoxSeparator;
  [root addSubview:_vSep];

  // Right Pane: Search + Actions
  _searchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
  _searchField.placeholderString = @"Filter bookmarks by title or URL…";
  _searchField.delegate = self;
  _searchField.target = self;
  _searchField.action = @selector(searchChanged:);
  [root addSubview:_searchField];

  _addBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _addBtn.bezelStyle = NSBezelStyleRounded;
  _addBtn.title = @"+ Add…";
  _addBtn.target = self;
  _addBtn.action = @selector(addBookmarkClicked:);
  [root addSubview:_addBtn];

  _importBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _importBtn.bezelStyle = NSBezelStyleRounded;
  _importBtn.title = @"Import…";
  _importBtn.toolTip =
      @"Import bookmarks & folders from HTML file (Safari/Chrome/Firefox)";
  _importBtn.target = self;
  _importBtn.action = @selector(importBookmarksClicked:);
  [root addSubview:_importBtn];

  _exportBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _exportBtn.bezelStyle = NSBezelStyleRounded;
  _exportBtn.title = @"Export…";
  _exportBtn.toolTip = @"Export bookmarks & folders as standard HTML file";
  _exportBtn.target = self;
  _exportBtn.action = @selector(exportBookmarksClicked:);
  [root addSubview:_exportBtn];

  _countLabel = [NSTextField labelWithString:@""];
  _countLabel.font = [NSFont systemFontOfSize:11];
  _countLabel.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_countLabel];

  _barToggleBox =
      [NSButton checkboxWithTitle:@"Show Bookmarks Bar"
                           target:self
                           action:@selector(barToggleChanged:)];
  _barToggleBox.font = [NSFont systemFontOfSize:11];
  [root addSubview:_barToggleBox];

  _tableScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _tableScroll.hasVerticalScroller = YES;
  _tableScroll.hasHorizontalScroller = NO;
  _tableScroll.borderType = NSBezelBorder;

  _tableView = [[CleanBookmarksTableView alloc] initWithFrame:NSZeroRect];
  _tableView.dataSource = self;
  _tableView.delegate = self;
  _tableView.allowsMultipleSelection = YES;
  _tableView.usesAlternatingRowBackgroundColors = YES;
  _tableView.rowHeight = 26.0;
  _tableView.columnAutoresizingStyle =
      NSTableViewUniformColumnAutoresizingStyle;
  _tableView.doubleAction = @selector(openSelectedBookmark:);
  _tableView.target = self;
  [_tableView registerForDraggedTypes:@[ kBookmarkRowPasteboardType ]];
  [_tableView setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];

  NSTableColumn* titleCol =
      [[NSTableColumn alloc] initWithIdentifier:@"title"];
  titleCol.title = @"Title";
  titleCol.width = 230;
  titleCol.minWidth = 120;
  titleCol.resizingMask = NSTableColumnUserResizingMask;
  [_tableView addTableColumn:titleCol];

  NSTableColumn* folderCol =
      [[NSTableColumn alloc] initWithIdentifier:@"folder"];
  folderCol.title = @"Folder";
  folderCol.width = 120;
  folderCol.minWidth = 80;
  folderCol.resizingMask = NSTableColumnUserResizingMask;
  [_tableView addTableColumn:folderCol];

  NSTableColumn* urlCol = [[NSTableColumn alloc] initWithIdentifier:@"url"];
  urlCol.title = @"URL";
  urlCol.width = 360;
  urlCol.minWidth = 160;
  urlCol.resizingMask =
      NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask;
  [_tableView addTableColumn:urlCol];

  _tableContextMenu = [[NSMenu alloc] initWithTitle:@""];
  _tableContextMenu.delegate = self;
  _tableView.menu = _tableContextMenu;

  _tableScroll.documentView = _tableView;
  [root addSubview:_tableScroll];

  // Bottom inline editor
  _editorSep = [[NSBox alloc] initWithFrame:NSZeroRect];
  _editorSep.boxType = NSBoxSeparator;
  [root addSubview:_editorSep];

  _titleCaption = [NSTextField labelWithString:@"Title:"];
  _titleCaption.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  _titleCaption.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_titleCaption];

  _titleField = [[NSTextField alloc] initWithFrame:NSZeroRect];
  _titleField.placeholderString = @"Select a bookmark to edit…";
  _titleField.font = [NSFont systemFontOfSize:12];
  _titleField.delegate = self;
  _titleField.target = self;
  _titleField.action = @selector(saveEditClicked:);
  [root addSubview:_titleField];

  _urlCaption = [NSTextField labelWithString:@"URL:"];
  _urlCaption.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  _urlCaption.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_urlCaption];

  _urlField = [[NSTextField alloc] initWithFrame:NSZeroRect];
  _urlField.placeholderString = @"https://example.com";
  _urlField.font =
      [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  _urlField.delegate = self;
  _urlField.target = self;
  _urlField.action = @selector(saveEditClicked:);
  [root addSubview:_urlField];

  _folderCaption = [NSTextField labelWithString:@"Folder:"];
  _folderCaption.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  _folderCaption.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_folderCaption];

  _folderPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
  _folderPopup.font = [NSFont systemFontOfSize:11.5];
  [root addSubview:_folderPopup];

  _saveBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _saveBtn.bezelStyle = NSBezelStyleRounded;
  _saveBtn.title = @"Save";
  _saveBtn.target = self;
  _saveBtn.action = @selector(saveEditClicked:);
  [root addSubview:_saveBtn];

  _openBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _openBtn.bezelStyle = NSBezelStyleRounded;
  _openBtn.title = @"Open";
  _openBtn.target = self;
  _openBtn.action = @selector(openSelectedBookmark:);
  [root addSubview:_openBtn];

  _moveUpBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _moveUpBtn.bezelStyle = NSBezelStyleRounded;
  _moveUpBtn.image = [NSImage imageWithSystemSymbolName:@"chevron.up"
                               accessibilityDescription:@"Move Up"];
  _moveUpBtn.toolTip = @"Move bookmark up";
  _moveUpBtn.target = self;
  _moveUpBtn.action = @selector(moveUpClicked:);
  [root addSubview:_moveUpBtn];

  _moveDownBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _moveDownBtn.bezelStyle = NSBezelStyleRounded;
  _moveDownBtn.image = [NSImage imageWithSystemSymbolName:@"chevron.down"
                                 accessibilityDescription:@"Move Down"];
  _moveDownBtn.toolTip = @"Move bookmark down";
  _moveDownBtn.target = self;
  _moveDownBtn.action = @selector(moveDownClicked:);
  [root addSubview:_moveDownBtn];

  _deleteBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _deleteBtn.bezelStyle = NSBezelStyleRounded;
  _deleteBtn.title = @"Delete";
  _deleteBtn.target = self;
  _deleteBtn.action = @selector(deleteSelectedBookmarks:);
  [root addSubview:_deleteBtn];

  [self layoutControls];
  [_window center];
}

- (void)layoutControls {
  if (!_window) {
    return;
  }
  NSRect b = _window.contentView.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 14.0;
  const CGFloat sideW = 196.0;
  const CGFloat rightX = pad + sideW + 14.0;
  const CGFloat rightW = std::max<CGFloat>(420.0, w - pad - rightX);

  // Left sidebar
  _sidebarHeader.frame = NSMakeRect(pad + 2.0, h - 34.0, sideW - 4.0, 14.0);
  _newFolderBtn.frame = NSMakeRect(pad, pad, 74.0, 24.0);
  _renameFolderBtn.frame = NSMakeRect(pad + 78.0, pad, 76.0, 24.0);
  _deleteFolderBtn.frame = NSMakeRect(pad + sideW - 34.0, pad, 34.0, 24.0);
  _folderScroll.frame =
      NSMakeRect(pad, pad + 32.0, sideW, std::max<CGFloat>(140.0, h - 42.0 - (pad + 32.0)));
  _vSep.frame = NSMakeRect(pad + sideW + 7.0, pad, 1.0, h - pad * 2.0);

  // Right top bar: Search + Add / Import / Export
  const CGFloat topY = h - 38.0;
  const CGFloat btnH = 26.0;
  const CGFloat exportW = 74.0;
  const CGFloat importW = 74.0;
  const CGFloat addW = 70.0;
  const CGFloat gap = 6.0;
  const CGFloat rightBtnsTotal = addW + importW + exportW + gap * 2.0;

  _searchField.frame = NSMakeRect(
      rightX, topY, std::max<CGFloat>(140.0, rightW - rightBtnsTotal - 10.0), 24.0);
  CGFloat bx = w - pad - exportW;
  _exportBtn.frame = NSMakeRect(bx, topY - 1.0, exportW, btnH);
  bx -= (importW + gap);
  _importBtn.frame = NSMakeRect(bx, topY - 1.0, importW, btnH);
  bx -= (addW + gap);
  _addBtn.frame = NSMakeRect(bx, topY - 1.0, addW, btnH);

  // Sub-header
  const CGFloat subY = topY - 24.0;
  _countLabel.frame = NSMakeRect(rightX, subY, rightW - 166.0, 16.0);
  _barToggleBox.frame = NSMakeRect(w - pad - 154.0, subY - 1.0, 154.0, 18.0);

  // Bottom editor panel
  const CGFloat editorH = 100.0;
  _editorSep.frame = NSMakeRect(rightX, editorH + 4.0, rightW, 1.0);

  // Editor Row 1: Title + URL + Save
  const CGFloat row1Y = 58.0;
  const CGFloat saveW = 64.0;
  const CGFloat availInputs = rightW - saveW - 10.0;
  const CGFloat titleFieldW = std::round(availInputs * 0.34);
  const CGFloat urlLabelX = rightX + 38.0 + titleFieldW + 10.0;
  const CGFloat urlFieldX = urlLabelX + 34.0;
  const CGFloat urlFieldW =
      std::max<CGFloat>(110.0, w - pad - saveW - 10.0 - urlFieldX);

  _titleCaption.frame = NSMakeRect(rightX, row1Y + 4.0, 36.0, 16.0);
  _titleField.frame = NSMakeRect(rightX + 38.0, row1Y, titleFieldW, 24.0);
  _urlCaption.frame = NSMakeRect(urlLabelX, row1Y + 4.0, 32.0, 16.0);
  _urlField.frame = NSMakeRect(urlFieldX, row1Y, urlFieldW, 24.0);
  _saveBtn.frame = NSMakeRect(w - pad - saveW, row1Y - 1.0, saveW, btnH);

  // Editor Row 2: Folder dropdown + Open + Up/Down + Delete
  const CGFloat row2Y = 16.0;
  _folderCaption.frame = NSMakeRect(rightX, row2Y + 5.0, 44.0, 16.0);
  _folderPopup.frame = NSMakeRect(rightX + 46.0, row2Y + 1.0, 164.0, 24.0);
  _openBtn.frame = NSMakeRect(rightX + 220.0, row2Y, 66.0, btnH);
  _moveUpBtn.frame = NSMakeRect(rightX + 292.0, row2Y, 32.0, btnH);
  _moveDownBtn.frame = NSMakeRect(rightX + 328.0, row2Y, 32.0, btnH);
  _deleteBtn.frame = NSMakeRect(w - pad - 72.0, row2Y, 72.0, btnH);

  // Main table
  const CGFloat tableY = editorH + 12.0;
  const CGFloat tableH = std::max<CGFloat>(120.0, subY - 8.0 - tableY);
  _tableScroll.frame = NSMakeRect(rightX, tableY, rightW, tableH);
}

- (void)windowDidResize:(NSNotification*)notification {
  [self layoutControls];
}

- (void)showWindowForSource:(clean_engine::CleanWindow*)sourceWindow {
  if (!sourceWindow) {
    sourceWindow = clean_engine::CleanWindow::ActiveWindow();
  }
  [self ensureWindow];
  if (sourceWindow) {
    _sourceWindow = sourceWindow->GetWeakPtr();
    _hasSourceContext = YES;
    _sourceWasIncognito = sourceWindow->is_incognito() ? YES : NO;
  } else if (!_window.isVisible) {
    _sourceWindow.reset();
    _hasSourceContext = NO;
    _sourceWasIncognito = NO;
  }
  [_window makeKeyAndOrderFront:nil];
  [self refreshData];
  [NSApp activateIgnoringOtherApps:YES];
}

- (std::string)selectedSidebarFolderName {
  const auto& folders = clean_engine::CleanBookmarksStore::Get()->folders();
  if (_selectedSidebarRow >= kSidebarFirstFolderRow) {
    size_t fidx = static_cast<size_t>(_selectedSidebarRow - kSidebarFirstFolderRow);
    if (fidx < folders.size()) {
      return folders[fidx];
    }
  }
  return {};
}

- (void)populateFolderPopup:(NSPopUpButton*)popup
             selectedFolder:(const std::string&)folder {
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
    if (!folder.empty() && folders[i] == folder) {
      selectIdx = static_cast<NSInteger>(menu.numberOfItems - 1);
    }
  }
  [popup selectItemAtIndex:selectIdx];
}

- (void)rebuildFolderPopupWithSelected:(const std::string&)folder {
  [self populateFolderPopup:_folderPopup selectedFolder:folder];
}

- (void)rebuildFilteredIndices {
  auto* store = clean_engine::CleanBookmarksStore::Get();
  const auto& items = store->items();
  std::string query = base::SysNSStringToUTF8(_searchField.stringValue ?: @"");
  std::string trimmed;
  base::TrimWhitespaceASCII(query, base::TRIM_ALL, &trimmed);
  const std::string q = base::ToLowerASCII(trimmed);

  _isFiltering = !q.empty();
  const std::string activeFolder = [self selectedSidebarFolderName];

  _filteredIndices.clear();
  _filteredIndices.reserve(items.size());
  for (size_t i = 0; i < items.size(); ++i) {
    if (_selectedSidebarRow == kSidebarBarRow && !items[i].folder.empty()) {
      continue;
    }
    if (_selectedSidebarRow >= kSidebarFirstFolderRow &&
        items[i].folder != activeFolder) {
      continue;
    }
    if (!q.empty()) {
      std::string title_l = base::ToLowerASCII(base::UTF16ToUTF8(items[i].title));
      std::string url_l = base::ToLowerASCII(items[i].url.spec());
      std::string folder_l = base::ToLowerASCII(items[i].folder);
      if (title_l.find(q) == std::string::npos &&
          url_l.find(q) == std::string::npos &&
          folder_l.find(q) == std::string::npos) {
        continue;
      }
    }
    _filteredIndices.push_back(i);
  }
}

- (void)refreshData {
  if (!_window || !_window.isVisible) {
    return;
  }
  _reloading = YES;
  auto* store = clean_engine::CleanBookmarksStore::Get();
  const auto& folders = store->folders();
  const NSInteger maxSidebarRow =
      kSidebarFirstFolderRow + static_cast<NSInteger>(folders.size()) - 1;
  if (_selectedSidebarRow > maxSidebarRow) {
    _selectedSidebarRow = kSidebarAllRow;
  }

  GURL targetSelectionURL = _selectedBookmarkURL;
  std::vector<GURL> targetSelectionURLs = _selectedBookmarkURLs;

  [_folderTable reloadData];
  [_folderTable selectRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(_selectedSidebarRow)]
            byExtendingSelection:NO];

  const BOOL isCustomFolder = (_selectedSidebarRow >= kSidebarFirstFolderRow);
  _renameFolderBtn.enabled = isCustomFolder;
  _deleteFolderBtn.enabled = isCustomFolder;

  [self rebuildFilteredIndices];

  const size_t total = store->items().size();
  NSString* scopeLabel = @"All Bookmarks";
  if (_selectedSidebarRow == kSidebarBarRow) {
    scopeLabel = @"Bookmarks Bar";
  } else if (isCustomFolder) {
    scopeLabel = base::SysUTF8ToNSString([self selectedSidebarFolderName]);
  }
  _countLabel.stringValue = [NSString
      stringWithFormat:@"%@: %zu bookmark%s  ·  Drag onto a folder to organize",
                       scopeLabel, _filteredIndices.size(),
                       _filteredIndices.size() == 1 ? "" : "s"];

  _barToggleBox.state =
      store->IsBarVisible() ? NSControlStateValueOn : NSControlStateValueOff;
  _exportBtn.enabled = (total > 0 || !folders.empty());

  [_tableView reloadData];

  NSMutableIndexSet* restoredRows = [NSMutableIndexSet indexSet];
  const auto& items = store->items();
  if (!targetSelectionURLs.empty()) {
    for (size_t r = 0; r < _filteredIndices.size(); ++r) {
      size_t idx = _filteredIndices[r];
      if (idx < items.size() &&
          std::find(targetSelectionURLs.begin(), targetSelectionURLs.end(),
                    items[idx].url) != targetSelectionURLs.end()) {
        [restoredRows addIndex:r];
      }
    }
  } else if (targetSelectionURL.is_valid()) {
    for (size_t r = 0; r < _filteredIndices.size(); ++r) {
      size_t idx = _filteredIndices[r];
      if (idx < items.size() && items[idx].url == targetSelectionURL) {
        [restoredRows addIndex:r];
        break;
      }
    }
  }
  if (restoredRows.count > 0) {
    [_tableView selectRowIndexes:restoredRows byExtendingSelection:NO];
    [_tableView scrollRowToVisible:static_cast<NSInteger>(restoredRows.firstIndex)];
  }
  _selectedBookmarkURLs.clear();
  _reloading = NO;
  [self syncEditorToSelection];
}

- (void)syncEditorToSelection {
  auto* store = clean_engine::CleanBookmarksStore::Get();
  const auto& items = store->items();
  NSIndexSet* sel = _tableView.selectedRowIndexes;
  const BOOL single = (sel.count == 1);
  const BOOL any = (sel.count > 0);

  if (single) {
    NSUInteger row = sel.firstIndex;
    if (row < _filteredIndices.size()) {
      size_t idx = _filteredIndices[row];
      if (idx < items.size()) {
        _selectedBookmarkURL = items[idx].url;
        _titleField.stringValue = base::SysUTF16ToNSString(items[idx].title);
        _urlField.stringValue = base::SysUTF8ToNSString(items[idx].url.spec());
        [self rebuildFolderPopupWithSelected:items[idx].folder];
        _titleField.enabled = YES;
        _urlField.enabled = YES;
        _folderPopup.enabled = YES;
        _saveBtn.enabled = YES;
        _openBtn.enabled = YES;
        _moveUpBtn.enabled = (row > 0 && !_isFiltering);
        _moveDownBtn.enabled = (row + 1 < _filteredIndices.size() && !_isFiltering);
        _deleteBtn.enabled = YES;
        return;
      }
    }
  }

  _selectedBookmarkURL = GURL();
  _titleField.stringValue = @"";
  _urlField.stringValue = @"";
  [self rebuildFolderPopupWithSelected:""];
  _titleField.enabled = NO;
  _urlField.enabled = NO;
  _folderPopup.enabled = NO;
  _saveBtn.enabled = NO;
  _openBtn.enabled = NO;
  _moveUpBtn.enabled = NO;
  _moveDownBtn.enabled = NO;
  _deleteBtn.enabled = any;
}

// NSMenuDelegate for dynamic right-click "Move to Folder" submenu
- (void)menuNeedsUpdate:(NSMenu*)menu {
  if (menu != _tableContextMenu) {
    return;
  }
  [menu removeAllItems];
  menu.autoenablesItems = NO;
  const NSInteger targetRow = [self targetRowForAction];
  const BOOL hasTarget = (targetRow >= 0);
  const BOOL canUp =
      (!_isFiltering && hasTarget && targetRow > 0);
  const BOOL canDown =
      (!_isFiltering && hasTarget &&
       static_cast<size_t>(targetRow + 1) < _filteredIndices.size());

  auto add = [&](NSString* title, SEL sel, BOOL enabled) {
    NSMenuItem* it = [[NSMenuItem alloc] initWithTitle:title
                                                action:sel
                                         keyEquivalent:@""];
    it.target = self;
    it.enabled = enabled;
    [menu addItem:it];
  };
  add(@"Open in Active Tab", @selector(openSelectedBookmark:), hasTarget);
  add(@"Open in New Tab", @selector(openSelectedInNewTab:), hasTarget);
  add(@"Open in Incognito Window", @selector(openSelectedInIncognito:),
      hasTarget);
  [menu addItem:[NSMenuItem separatorItem]];

  NSMenuItem* moveRoot = [[NSMenuItem alloc] initWithTitle:@"Move to Folder"
                                                    action:nil
                                             keyEquivalent:@""];
  moveRoot.enabled = hasTarget;
  if (hasTarget) {
    NSMenu* sub = [[NSMenu alloc] initWithTitle:@"Move to Folder"];
    NSMenuItem* barItem = [[NSMenuItem alloc]
        initWithTitle:@"Bookmarks Bar"
               action:@selector(moveSelectedToFolderMenu:)
        keyEquivalent:@""];
    barItem.target = self;
    barItem.representedObject = @"";
    [sub addItem:barItem];
    const auto& folders = clean_engine::CleanBookmarksStore::Get()->folders();
    if (!folders.empty()) {
      [sub addItem:[NSMenuItem separatorItem]];
      for (const auto& f : folders) {
        NSString* nsF = base::SysUTF8ToNSString(f);
        NSMenuItem* fi = [[NSMenuItem alloc]
            initWithTitle:nsF
                   action:@selector(moveSelectedToFolderMenu:)
            keyEquivalent:@""];
        fi.target = self;
        fi.representedObject = nsF;
        [sub addItem:fi];
      }
    }
    moveRoot.submenu = sub;
  }
  [menu addItem:moveRoot];

  add(@"Copy URL", @selector(copySelectedURL:), hasTarget);
  [menu addItem:[NSMenuItem separatorItem]];
  add(@"Move Up", @selector(moveUpClicked:), canUp);
  add(@"Move Down", @selector(moveDownClicked:), canDown);
  [menu addItem:[NSMenuItem separatorItem]];
  add(@"Delete", @selector(deleteSelectedBookmarks:), hasTarget);
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
  if (tableView == _folderTable) {
    return kSidebarFirstFolderRow +
           static_cast<NSInteger>(
               clean_engine::CleanBookmarksStore::Get()->folders().size());
  }
  return static_cast<NSInteger>(_filteredIndices.size());
}

- (NSView*)tableView:(NSTableView*)tableView
    viewForTableColumn:(NSTableColumn*)tableColumn
                   row:(NSInteger)row {
  if (tableView == _folderTable) {
    NSTableCellView* cell =
        [tableView makeViewWithIdentifier:@"folderCell" owner:self];
    if (!cell) {
      cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 180, 26)];
      cell.identifier = @"folderCell";
      NSImageView* iv = [[NSImageView alloc] initWithFrame:NSZeroRect];
      iv.translatesAutoresizingMaskIntoConstraints = NO;
      [cell addSubview:iv];
      cell.imageView = iv;

      NSTextField* tf = [NSTextField labelWithString:@""];
      tf.lineBreakMode = NSLineBreakByTruncatingTail;
      tf.font = [NSFont systemFontOfSize:12];
      tf.translatesAutoresizingMaskIntoConstraints = NO;
      [cell addSubview:tf];
      cell.textField = tf;

      [NSLayoutConstraint activateConstraints:@[
        [iv.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:6],
        [iv.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        [iv.widthAnchor constraintEqualToConstant:15],
        [iv.heightAnchor constraintEqualToConstant:15],
        [tf.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:6],
        [tf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-6],
        [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
      ]];
    }
    auto* store = clean_engine::CleanBookmarksStore::Get();
    const auto& items = store->items();
    const auto& folders = store->folders();

    if (row == kSidebarAllRow) {
      cell.imageView.image =
          [NSImage imageWithSystemSymbolName:@"books.vertical"
                    accessibilityDescription:@"All"];
      cell.textField.stringValue =
          [NSString stringWithFormat:@"All Bookmarks (%zu)", items.size()];
      cell.textField.font =
          [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    } else if (row == kSidebarBarRow) {
      size_t barCount = 0;
      for (const auto& it : items) {
        if (it.folder.empty()) {
          ++barCount;
        }
      }
      cell.imageView.image =
          [NSImage imageWithSystemSymbolName:@"star.fill"
                    accessibilityDescription:@"Bookmarks Bar"];
      cell.textField.stringValue =
          [NSString stringWithFormat:@"Bookmarks Bar (%zu)", barCount];
      cell.textField.font = [NSFont systemFontOfSize:12];
    } else {
      size_t fidx = static_cast<size_t>(row - kSidebarFirstFolderRow);
      if (fidx < folders.size()) {
        const std::string& fname = folders[fidx];
        size_t cnt = 0;
        for (const auto& it : items) {
          if (it.folder == fname) {
            ++cnt;
          }
        }
        cell.imageView.image =
            [NSImage imageWithSystemSymbolName:@"folder.fill"
                      accessibilityDescription:@"Folder"];
        cell.textField.stringValue = [NSString
            stringWithFormat:@"%@ (%zu)", base::SysUTF8ToNSString(fname), cnt];
        cell.textField.font = [NSFont systemFontOfSize:12];
      }
    }
    return cell;
  }

  // Bookmarks list table
  if (row < 0 || static_cast<size_t>(row) >= _filteredIndices.size()) {
    return nil;
  }
  const auto& items = clean_engine::CleanBookmarksStore::Get()->items();
  size_t idx = _filteredIndices[static_cast<size_t>(row)];
  if (idx >= items.size()) {
    return nil;
  }
  const auto& item = items[idx];
  NSString* ident = tableColumn.identifier;
  NSTableCellView* cell = [tableView makeViewWithIdentifier:ident owner:self];
  if (!cell) {
    cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 200, 24)];
    cell.identifier = ident;
    NSTextField* tf = [NSTextField labelWithString:@""];
    tf.lineBreakMode = NSLineBreakByTruncatingTail;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:tf];
    cell.textField = tf;
    [NSLayoutConstraint activateConstraints:@[
      [tf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
      [tf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
      [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
  }
  if ([ident isEqualToString:@"title"]) {
    cell.textField.stringValue = base::SysUTF16ToNSString(item.title);
    cell.textField.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    cell.textField.textColor = [NSColor labelColor];
  } else if ([ident isEqualToString:@"folder"]) {
    cell.textField.stringValue =
        item.folder.empty() ? @"Bookmarks Bar"
                            : base::SysUTF8ToNSString(item.folder);
    cell.textField.font = [NSFont systemFontOfSize:11];
    cell.textField.textColor = [NSColor secondaryLabelColor];
  } else {
    cell.textField.stringValue = base::SysUTF8ToNSString(item.url.spec());
    cell.textField.font =
        [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    cell.textField.textColor = [NSColor secondaryLabelColor];
  }
  return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification {
  if (_reloading) {
    return;
  }
  if (notification.object == _folderTable) {
    NSInteger row = _folderTable.selectedRow;
    if (row >= 0) {
      _selectedSidebarRow = row;
      [self refreshData];
    }
  } else if (notification.object == _tableView) {
    [self syncEditorToSelection];
  }
}

// Drag bookmark rows (reorder in right table, or drop onto folder in sidebar!)
- (id<NSPasteboardWriting>)tableView:(NSTableView*)tableView
              pasteboardWriterForRow:(NSInteger)row {
  if (tableView != _tableView || row < 0 ||
      static_cast<size_t>(row) >= _filteredIndices.size()) {
    return nil;
  }
  size_t storeIdx = _filteredIndices[static_cast<size_t>(row)];
  NSPasteboardItem* item = [[NSPasteboardItem alloc] init];
  [item setString:[NSString stringWithFormat:@"%zu", storeIdx]
          forType:kBookmarkRowPasteboardType];
  return item;
}

- (NSDragOperation)tableView:(NSTableView*)tableView
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)dropOperation {
  if (tableView == _folderTable) {
    const NSInteger totalRows =
        kSidebarFirstFolderRow +
        static_cast<NSInteger>(
            clean_engine::CleanBookmarksStore::Get()->folders().size());
    NSInteger targetRow = row;
    if (dropOperation == NSTableViewDropAbove) {
      if (targetRow >= totalRows) {
        targetRow = totalRows - 1;
      }
      if (targetRow < kSidebarBarRow || targetRow >= totalRows) {
        return NSDragOperationNone;
      }
      [tableView setDropRow:targetRow dropOperation:NSTableViewDropOn];
      return NSDragOperationMove;
    }
    if (targetRow >= kSidebarBarRow && targetRow < totalRows) {
      return NSDragOperationMove;
    }
    return NSDragOperationNone;
  }
  if (_isFiltering) {
    return NSDragOperationNone;
  }
  if (dropOperation == NSTableViewDropOn) {
    const NSInteger clamped = std::clamp<NSInteger>(
        row, 0, static_cast<NSInteger>(_filteredIndices.size()));
    [tableView setDropRow:clamped dropOperation:NSTableViewDropAbove];
  }
  return NSDragOperationMove;
}

- (BOOL)tableView:(NSTableView*)tableView
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)targetRow
    dropOperation:(NSTableViewDropOperation)dropOperation {
  auto* store = clean_engine::CleanBookmarksStore::Get();
  __block std::vector<size_t> draggedStoreIndices;
  auto collect_item = ^(NSPasteboardItem* pbItem) {
    NSString* raw = [pbItem stringForType:kBookmarkRowPasteboardType];
    if (!raw) {
      return;
    }
    NSInteger val = [raw integerValue];
    if (val >= 0 && static_cast<size_t>(val) < store->items().size()) {
      size_t idx = static_cast<size_t>(val);
      if (std::find(draggedStoreIndices.begin(), draggedStoreIndices.end(),
                    idx) == draggedStoreIndices.end()) {
        draggedStoreIndices.push_back(idx);
      }
    }
  };
  [info enumerateDraggingItemsWithOptions:0
                                  forView:tableView
                                  classes:@[ [NSPasteboardItem class] ]
                            searchOptions:@{}
                               usingBlock:^(NSDraggingItem* draggingItem,
                                            NSInteger /*idx*/, BOOL* /*stop*/) {
                                 if ([draggingItem.item
                                         isKindOfClass:[NSPasteboardItem class]]) {
                                   collect_item(
                                       (NSPasteboardItem*)draggingItem.item);
                                 }
                               }];
  if (draggedStoreIndices.empty()) {
    for (NSPasteboardItem* pbItem in info.draggingPasteboard.pasteboardItems) {
      collect_item(pbItem);
    }
  }
  if (draggedStoreIndices.empty()) {
    return NO;
  }

  if (tableView == _folderTable) {
    if (targetRow < kSidebarBarRow) {
      return NO;
    }
    std::string destFolder;
    if (targetRow >= kSidebarFirstFolderRow) {
      size_t fidx = static_cast<size_t>(targetRow - kSidebarFirstFolderRow);
      if (fidx >= store->folders().size()) {
        return NO;
      }
      destFolder = store->folders()[fidx];
    }
    return store->SetBookmarksFolder(std::move(draggedStoreIndices),
                                     destFolder)
               ? YES
               : NO;
  }

  if (_isFiltering || _filteredIndices.empty()) {
    return NO;
  }
  // Short-circuit drops that leave the visible order unchanged (e.g. in a
  // folder view, dropping A immediately before C when B sits between them
  // globally must not silently reorder All Bookmarks).
  const size_t clamped_target = std::min<size_t>(
      static_cast<size_t>(std::max<NSInteger>(0, targetRow)),
      _filteredIndices.size());
  std::vector<size_t> proposed_visible;
  proposed_visible.reserve(_filteredIndices.size());
  std::vector<size_t> moved_visible;
  moved_visible.reserve(draggedStoreIndices.size());
  size_t visible_before = 0;
  for (size_t r = 0; r < _filteredIndices.size(); ++r) {
    const size_t store_idx = _filteredIndices[r];
    if (std::find(draggedStoreIndices.begin(), draggedStoreIndices.end(),
                  store_idx) != draggedStoreIndices.end()) {
      moved_visible.push_back(store_idx);
      if (r < clamped_target) {
        ++visible_before;
      }
    } else {
      proposed_visible.push_back(store_idx);
    }
  }
  const size_t visible_dest = clamped_target - visible_before;
  proposed_visible.insert(
      proposed_visible.begin() + static_cast<ptrdiff_t>(visible_dest),
      moved_visible.begin(), moved_visible.end());
  if (proposed_visible == _filteredIndices) {
    return NO;
  }

  // Compute the pre-removal insertion slot in items_ so both single-row and
  // multi-row drags land at the exact visual gap (preserving relative order).
  const size_t insert_slot =
      (targetRow >= static_cast<NSInteger>(_filteredIndices.size()))
          ? (_filteredIndices.back() + 1)
          : _filteredIndices[static_cast<size_t>(std::max<NSInteger>(0, targetRow))];

  std::vector<GURL> draggedURLs;
  draggedURLs.reserve(draggedStoreIndices.size());
  for (size_t idx : draggedStoreIndices) {
    if (idx < store->items().size()) {
      draggedURLs.push_back(store->items()[idx].url);
    }
  }
  _selectedBookmarkURLs = draggedURLs;
  if (draggedURLs.size() == 1) {
    _selectedBookmarkURL = draggedURLs[0];
  } else {
    _selectedBookmarkURL = GURL();
  }
  if (!store->MoveBookmarks(std::move(draggedStoreIndices), insert_slot)) {
    _selectedBookmarkURLs.clear();
    return NO;
  }
  return YES;
}

- (void)searchChanged:(id)sender {
  [self refreshData];
}

- (void)controlTextDidChange:(NSNotification*)obj {
  if (obj.object == _searchField) {
    [self refreshData];
  }
}

- (void)barToggleChanged:(id)sender {
  clean_engine::CleanBookmarksStore::Get()->SetBarVisible(
      _barToggleBox.state == NSControlStateValueOn);
}

// Folder CRUD actions
- (void)newFolderClicked:(id)sender {
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"New Bookmark Folder";
  alert.informativeText = @"Enter a name for the folder.";
  [alert addButtonWithTitle:@"Create"];
  [alert addButtonWithTitle:@"Cancel"];

  NSTextField* nameField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
  nameField.placeholderString = @"e.g. Work, Reading, Finance";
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

- (void)renameFolderClicked:(id)sender {
  std::string oldName = [self selectedSidebarFolderName];
  if (oldName.empty()) {
    return;
  }
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Rename Folder";
  alert.informativeText = @"Enter a new name for this folder.";
  [alert addButtonWithTitle:@"Rename"];
  [alert addButtonWithTitle:@"Cancel"];

  NSTextField* nameField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
  nameField.stringValue = base::SysUTF8ToNSString(oldName);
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

- (void)deleteFolderClicked:(id)sender {
  std::string folder = [self selectedSidebarFolderName];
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
  alert.messageText = [NSString
      stringWithFormat:@"Delete folder \"%@\"?", base::SysUTF8ToNSString(folder)];
  alert.informativeText = [NSString
      stringWithFormat:@"This folder contains %zu bookmark%s. Would you like to "
                       @"move them to the Bookmarks Bar or delete them too?",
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

// Bookmark actions
- (NSInteger)targetRowForAction {
  NSInteger clicked = _tableView.clickedRow;
  if (clicked >= 0 && static_cast<size_t>(clicked) < _filteredIndices.size()) {
    return clicked;
  }
  NSInteger sel = _tableView.selectedRow;
  if (sel >= 0 && static_cast<size_t>(sel) < _filteredIndices.size()) {
    return sel;
  }
  return -1;
}

- (std::vector<size_t>)selectedStoreIndicesForAction {
  std::vector<size_t> out;
  NSInteger clicked = _tableView.clickedRow;
  NSIndexSet* sel = _tableView.selectedRowIndexes;
  if (clicked >= 0 && ![sel containsIndex:static_cast<NSUInteger>(clicked)] &&
      static_cast<size_t>(clicked) < _filteredIndices.size()) {
    out.push_back(_filteredIndices[static_cast<size_t>(clicked)]);
  } else {
    for (NSUInteger row = sel.firstIndex; row != NSNotFound;
         row = [sel indexGreaterThanIndex:row]) {
      if (row < _filteredIndices.size()) {
        out.push_back(_filteredIndices[row]);
      }
    }
  }
  return out;
}

- (void)moveSelectedToFolderMenu:(id)sender {
  NSString* folderNS = [sender representedObject];
  std::string folder = base::SysNSStringToUTF8(folderNS ?: @"");
  auto indices = [self selectedStoreIndicesForAction];
  clean_engine::CleanBookmarksStore::Get()->SetBookmarksFolder(
      std::move(indices), folder);
}

- (void)openURL:(const GURL&)url
     inProfile:(BOOL)incognito
        newTab:(BOOL)newTab {
  if (!url.is_valid()) {
    return;
  }
  if (clean_engine::CleanWindow* existing =
          clean_engine::CleanWindow::MostRecentWindowForProfile(
              incognito ? true : false)) {
    _sourceWindow = existing->GetWeakPtr();
    _hasSourceContext = YES;
    _sourceWasIncognito = incognito;
    if (newTab) {
      existing->AddTab(url, nullptr, /*select=*/true);
    } else {
      existing->LoadURL(url);
    }
    return;
  }
  auto* client = clean_engine::CleanContentBrowserClient::Get();
  if (!client) {
    return;
  }
  content::BrowserContext* ctx =
      incognito ? static_cast<content::BrowserContext*>(
                      client->off_the_record_browser_context())
                : static_cast<content::BrowserContext*>(
                      client->browser_context());
  if (!ctx) {
    return;
  }
  if (clean_engine::CleanWindow* created =
          clean_engine::CleanWindow::CreateNewWindow(ctx, url, nullptr,
                                                     gfx::Size())) {
    _sourceWindow = created->GetWeakPtr();
    _hasSourceContext = YES;
    _sourceWasIncognito = incognito;
  }
}

- (void)openBookmarkIndex:(size_t)idx newTab:(BOOL)newTab {
  const auto& items = clean_engine::CleanBookmarksStore::Get()->items();
  if (idx >= items.size()) {
    return;
  }
  const GURL targetURL = items[idx].url;

  // 1. If the invoking browser window is still open, always route to it so
  //    private/normal context is strictly preserved regardless of creation order.
  if (clean_engine::CleanWindow* src = _sourceWindow.get()) {
    src->OpenBookmark(idx, newTab ? true : false);
    return;
  }

  // 2. If the invoking window was closed while the manager stayed open, reuse
  //    another window of the same profile; never silently cross profiles.
  if (_hasSourceContext) {
    if (clean_engine::CleanWindow* sameProfile =
            clean_engine::CleanWindow::MostRecentWindowForProfile(
                _sourceWasIncognito ? true : false)) {
      _sourceWindow = sameProfile->GetWeakPtr();
      sameProfile->OpenBookmark(idx, newTab ? true : false);
      return;
    }

    const BOOL otherProfileOpen =
        clean_engine::CleanWindow::MostRecentWindowForProfile(
            _sourceWasIncognito ? false : true) != nullptr;
    if (_sourceWasIncognito || otherProfileOpen) {
      NSAlert* alert = [[NSAlert alloc] init];
      alert.alertStyle = NSAlertStyleInformational;
      if (_sourceWasIncognito) {
        alert.messageText = @"Original Incognito Window Closed";
        alert.informativeText =
            @"No Incognito window is currently open. Choose where to open this "
            @"bookmark.";
        [alert addButtonWithTitle:@"Open in New Incognito Window"];
        [alert addButtonWithTitle:@"Open in Normal Window"];
      } else {
        alert.messageText = @"Original Browser Window Closed";
        alert.informativeText =
            @"No normal browser window is currently open. Choose where to open "
            @"this bookmark.";
        [alert addButtonWithTitle:@"Open in New Normal Window"];
        [alert addButtonWithTitle:@"Open in Incognito Window"];
      }
      [alert addButtonWithTitle:@"Cancel"];
      const BOOL preferredIncognito = _sourceWasIncognito;
      __weak CleanBookmarksManagerController* weakSelf = self;
      [alert beginSheetModalForWindow:_window
                    completionHandler:^(NSModalResponse resp) {
                      CleanBookmarksManagerController* strongSelf = weakSelf;
                      if (!strongSelf) {
                        return;
                      }
                      if (resp == NSAlertFirstButtonReturn) {
                        [strongSelf openURL:targetURL
                                  inProfile:preferredIncognito
                                     newTab:newTab];
                      } else if (resp == NSAlertSecondButtonReturn) {
                        [strongSelf openURL:targetURL
                                  inProfile:!preferredIncognito
                                     newTab:newTab];
                      }
                    }];
      return;
    }

    [self openURL:targetURL inProfile:_sourceWasIncognito newTab:newTab];
    return;
  }

  // 3. Manager opened with no browser windows open at all.
  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    _sourceWindow = win->GetWeakPtr();
    _hasSourceContext = YES;
    _sourceWasIncognito = win->is_incognito() ? YES : NO;
    win->OpenBookmark(idx, newTab ? true : false);
    return;
  }
  [self openURL:targetURL inProfile:NO newTab:newTab];
}

- (void)openSelectedBookmark:(id)sender {
  if (sender == _tableView && _tableView.clickedRow < 0) {
    return;
  }
  NSInteger row = [self targetRowForAction];
  if (row < 0) {
    return;
  }
  [self openBookmarkIndex:_filteredIndices[static_cast<size_t>(row)] newTab:NO];
}

- (void)openSelectedInNewTab:(id)sender {
  NSInteger row = [self targetRowForAction];
  if (row < 0) {
    return;
  }
  [self openBookmarkIndex:_filteredIndices[static_cast<size_t>(row)] newTab:YES];
}

- (void)openSelectedInIncognito:(id)sender {
  NSInteger row = [self targetRowForAction];
  if (row < 0) {
    return;
  }
  const auto& items = clean_engine::CleanBookmarksStore::Get()->items();
  size_t idx = _filteredIndices[static_cast<size_t>(row)];
  if (idx >= items.size()) {
    return;
  }
  auto* client = clean_engine::CleanContentBrowserClient::Get();
  if (client && client->off_the_record_browser_context()) {
    clean_engine::CleanWindow::CreateNewWindow(
        client->off_the_record_browser_context(), items[idx].url, nullptr,
        gfx::Size());
  }
}

- (void)copySelectedURL:(id)sender {
  NSInteger row = [self targetRowForAction];
  if (row < 0) {
    return;
  }
  const auto& items = clean_engine::CleanBookmarksStore::Get()->items();
  size_t idx = _filteredIndices[static_cast<size_t>(row)];
  if (idx >= items.size()) {
    return;
  }
  NSPasteboard* pb = [NSPasteboard generalPasteboard];
  [pb clearContents];
  [pb setString:base::SysUTF8ToNSString(items[idx].url.spec())
        forType:NSPasteboardTypeString];
}

- (void)saveEditClicked:(id)sender {
  NSIndexSet* sel = _tableView.selectedRowIndexes;
  if (sel.count != 1) {
    return;
  }
  NSUInteger row = sel.firstIndex;
  if (row >= _filteredIndices.size()) {
    return;
  }
  size_t idx = _filteredIndices[row];
  GURL url = NormalizeBookmarkURLInput(
      base::SysNSStringToUTF8(_urlField.stringValue ?: @""));
  if (!url.is_valid() ||
      !(url.SchemeIs("https") || url.SchemeIs("http") || url.SchemeIs("file"))) {
    NSBeep();
    return;
  }
  std::u16string title =
      base::SysNSStringToUTF16(_titleField.stringValue ?: @"");
  NSString* rep = _folderPopup.selectedItem.representedObject;
  std::string folder = base::SysNSStringToUTF8(rep ?: @"");
  GURL prevSelectedURL = _selectedBookmarkURL;
  _selectedBookmarkURL = url;
  if (!clean_engine::CleanBookmarksStore::Get()->UpdateBookmarkAt(idx, title,
                                                                  url, folder)) {
    _selectedBookmarkURL = prevSelectedURL;
    NSBeep();
  }
}

- (void)moveUpClicked:(id)sender {
  if (_isFiltering) {
    return;
  }
  NSInteger row = [self targetRowForAction];
  if (row <= 0 || static_cast<size_t>(row) >= _filteredIndices.size()) {
    return;
  }
  auto* store = clean_engine::CleanBookmarksStore::Get();
  size_t fromIdx = _filteredIndices[static_cast<size_t>(row)];
  size_t toIdx = _filteredIndices[static_cast<size_t>(row - 1)];
  if (fromIdx < store->items().size()) {
    _selectedBookmarkURL = store->items()[fromIdx].url;
  }
  store->MoveBookmark(fromIdx, toIdx);
}

- (void)moveDownClicked:(id)sender {
  if (_isFiltering) {
    return;
  }
  NSInteger row = [self targetRowForAction];
  if (row < 0 || static_cast<size_t>(row + 1) >= _filteredIndices.size()) {
    return;
  }
  auto* store = clean_engine::CleanBookmarksStore::Get();
  size_t fromIdx = _filteredIndices[static_cast<size_t>(row)];
  size_t toIdx = _filteredIndices[static_cast<size_t>(row + 1)];
  if (fromIdx < store->items().size()) {
    _selectedBookmarkURL = store->items()[fromIdx].url;
  }
  store->MoveBookmark(fromIdx, toIdx);
}

- (void)deleteSelectedBookmarks:(id)sender {
  auto to_remove = [self selectedStoreIndicesForAction];
  if (!to_remove.empty()) {
    clean_engine::CleanBookmarksStore::Get()->RemoveBookmarksAt(
        std::move(to_remove));
  }
}

- (void)addBookmarkClicked:(id)sender {
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Add Bookmark";
  alert.informativeText = @"Enter a title, URL, and folder.";
  [alert addButtonWithTitle:@"Add"];
  [alert addButtonWithTitle:@"Cancel"];

  NSView* acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, 98)];
  NSTextField* tLabel = [NSTextField labelWithString:@"Title:"];
  tLabel.frame = NSMakeRect(0, 74, 48, 18);
  [acc addSubview:tLabel];

  NSTextField* tField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(52, 70, 308, 24)];
  tField.placeholderString = @"Site title";
  [acc addSubview:tField];

  NSTextField* uLabel = [NSTextField labelWithString:@"URL:"];
  uLabel.frame = NSMakeRect(0, 42, 48, 18);
  [acc addSubview:uLabel];

  NSTextField* uField =
      [[NSTextField alloc] initWithFrame:NSMakeRect(52, 38, 308, 24)];
  uField.placeholderString = @"https://example.com";
  [acc addSubview:uField];

  NSTextField* fLabel = [NSTextField labelWithString:@"Folder:"];
  fLabel.frame = NSMakeRect(0, 10, 48, 18);
  [acc addSubview:fLabel];

  NSPopUpButton* fPopup =
      [[NSPopUpButton alloc] initWithFrame:NSMakeRect(50, 6, 310, 24)
                                 pullsDown:NO];
  [self populateFolderPopup:fPopup
             selectedFolder:[self selectedSidebarFolderName]];
  [acc addSubview:fPopup];

  if (clean_engine::CleanWindow* win = clean_engine::CleanWindow::ActiveWindow()) {
    if (content::WebContents* wc = win->web_contents()) {
      GURL url = wc->GetVisibleURL();
      if (url.is_valid() && (url.SchemeIs("https") || url.SchemeIs("http"))) {
        tField.stringValue = base::SysUTF16ToNSString(wc->GetTitle());
        uField.stringValue = base::SysUTF8ToNSString(url.spec());
      }
    }
  }

  alert.accessoryView = acc;
  [alert layout];
  alert.window.initialFirstResponder = tField;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse resp) {
                  if (resp != NSAlertFirstButtonReturn) {
                    return;
                  }
                  GURL url = NormalizeBookmarkURLInput(
                      base::SysNSStringToUTF8(uField.stringValue ?: @""));
                  if (!url.is_valid() ||
                      !(url.SchemeIs("https") || url.SchemeIs("http") ||
                        url.SchemeIs("file"))) {
                    NSBeep();
                    return;
                  }
                  std::u16string title =
                      base::SysNSStringToUTF16(tField.stringValue ?: @"");
                  NSString* rep = fPopup.selectedItem.representedObject;
                  std::string chosenFolder = base::SysNSStringToUTF8(rep ?: @"");
                  clean_engine::CleanBookmarksStore::Get()->AddBookmark(
                      title, url, chosenFolder);
                }];
}

- (void)importBookmarksClicked:(id)sender {
  NSOpenPanel* panel = [NSOpenPanel openPanel];
  panel.canChooseFiles = YES;
  panel.canChooseDirectories = NO;
  panel.allowsMultipleSelection = NO;
  panel.message =
      @"Choose a bookmarks HTML file exported from Safari, Chrome, or Firefox.";
  if (@available(macOS 11.0, *)) {
    panel.allowedContentTypes = @[ UTTypeHTML ];
  }
  NSWindow* win = _window;
  [panel beginSheetModalForWindow:win
                completionHandler:^(NSModalResponse result) {
                  if (result != NSModalResponseOK || !panel.URL) {
                    return;
                  }
                  base::FilePath path(
                      base::SysNSStringToUTF8(panel.URL.path ?: @""));
                  int added =
                      clean_engine::CleanBookmarksStore::Get()->ImportFromHtmlFile(
                          path);
                  [panel orderOut:nil];
                  dispatch_async(dispatch_get_main_queue(), ^{
                    NSAlert* info = [[NSAlert alloc] init];
                    if (added < 0) {
                      info.messageText = @"Import Failed";
                      info.informativeText =
                          @"Could not read the selected file (max 16 MB).";
                    } else {
                      info.messageText = @"Bookmarks Imported";
                      info.informativeText = [NSString
                          stringWithFormat:
                              @"Added %d new bookmark%s (duplicates skipped).",
                              added, added == 1 ? "" : "s"];
                    }
                    [info beginSheetModalForWindow:win completionHandler:nil];
                  });
                }];
}

- (void)exportBookmarksClicked:(id)sender {
  NSSavePanel* panel = [NSSavePanel savePanel];
  panel.nameFieldStringValue = @"TraceShield-Bookmarks.html";
  if (@available(macOS 11.0, *)) {
    panel.allowedContentTypes = @[ UTTypeHTML ];
  }
  NSWindow* win = _window;
  [panel beginSheetModalForWindow:win
                completionHandler:^(NSModalResponse result) {
                  if (result != NSModalResponseOK || !panel.URL) {
                    return;
                  }
                  base::FilePath path(
                      base::SysNSStringToUTF8(panel.URL.path ?: @""));
                  if (!clean_engine::CleanBookmarksStore::Get()
                           ->ExportToHtmlFile(path)) {
                    [panel orderOut:nil];
                    dispatch_async(dispatch_get_main_queue(), ^{
                      NSAlert* err = [[NSAlert alloc] init];
                      err.alertStyle = NSAlertStyleWarning;
                      err.messageText = @"Export Failed";
                      err.informativeText =
                          @"Could not write bookmarks to the selected location.";
                      [err beginSheetModalForWindow:win completionHandler:nil];
                    });
                  }
                }];
}

@end

namespace clean_engine {

namespace {

CleanBookmarksManagerController* g_bookmarks_manager = nil;

CleanBookmarksManagerController* GetOrCreateBookmarksManager() {
  if (!g_bookmarks_manager) {
    g_bookmarks_manager = [[CleanBookmarksManagerController alloc] init];
  }
  return g_bookmarks_manager;
}

}  // namespace

void ShowBookmarksManagerWindow(CleanWindow* source_window) {
  [GetOrCreateBookmarksManager() showWindowForSource:source_window];
}

void RefreshBookmarksManagerWindow() {
  if (g_bookmarks_manager) {
    [g_bookmarks_manager refreshData];
  }
}

}  // namespace clean_engine
