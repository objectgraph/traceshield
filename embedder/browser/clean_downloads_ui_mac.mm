#include "traceshield/browser/clean_downloads_ui_mac.h"

#import <Cocoa/Cocoa.h>
#import <CoreServices/CoreServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <sys/stat.h>

#include <algorithm>
#include <cmath>
#include <deque>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/apple/foundation_util.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/thread_pool.h"
#include "components/download/public/common/download_interrupt_reasons.h"
#include "components/download/public/common/download_item.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/web_contents.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_download_manager_delegate.h"
#include "traceshield/browser/clean_window.h"

namespace {

NSString* FormatDownloadBytes(int64_t bytes) {
  if (bytes < 0) {
    bytes = 0;
  }
  const double b = static_cast<double>(bytes);
  if (bytes < 1024) {
    return [NSString stringWithFormat:@"%lld B", bytes];
  }
  if (bytes < 1024LL * 1024LL) {
    return [NSString stringWithFormat:@"%.1f KB", b / 1024.0];
  }
  if (bytes < 1024LL * 1024LL * 1024LL) {
    return [NSString stringWithFormat:@"%.1f MB", b / (1024.0 * 1024.0)];
  }
  return [NSString stringWithFormat:@"%.2f GB", b / (1024.0 * 1024.0 * 1024.0)];
}

NSImage* FileIconForFilename(const std::string& filename) {
  NSString* nsName = base::SysUTF8ToNSString(filename);
  NSString* ext = nsName ? [nsName pathExtension] : @"";
  if (@available(macOS 11.0, *)) {
    UTType* ut = (ext.length > 0) ? [UTType typeWithFilenameExtension:ext] : nil;
    return [NSWorkspace.sharedWorkspace
        iconForContentType:(ut ? ut : UTTypeData)];
  }
  return [NSImage imageWithSystemSymbolName:@"doc"
                   accessibilityDescription:@"File"];
}

NSString* StatusTextForDownload(const clean_engine::DownloadSnapshot& s) {
  switch (s.state) {
    case download::DownloadItem::IN_PROGRESS: {
      NSString* rec = FormatDownloadBytes(s.received_bytes);
      NSString* sizePart =
          (s.total_bytes > 0)
              ? [NSString stringWithFormat:@"%@ of %@", rec,
                                           FormatDownloadBytes(s.total_bytes)]
              : rec;
      if (s.is_paused) {
        return [NSString stringWithFormat:@"Paused · %@", sizePart];
      }
      if (s.speed_bytes_per_sec > 0) {
        return [NSString stringWithFormat:@"%@ · %@/s", sizePart,
                                          FormatDownloadBytes(s.speed_bytes_per_sec)];
      }
      return sizePart;
    }
    case download::DownloadItem::COMPLETE: {
      int64_t finalBytes =
          s.total_bytes > 0 ? s.total_bytes : s.received_bytes;
      if (s.is_dangerous) {
        return [NSString stringWithFormat:@"Completed · %@ · Executable / Script",
                                          FormatDownloadBytes(finalBytes)];
      }
      return [NSString
          stringWithFormat:@"Completed · %@", FormatDownloadBytes(finalBytes)];
    }
    case download::DownloadItem::CANCELLED:
      return @"Cancelled";
    case download::DownloadItem::INTERRUPTED: {
      std::string reason =
          download::DownloadInterruptReasonToString(s.interrupt_reason);
      return [NSString stringWithFormat:@"Failed (%@)",
                                        reason.empty()
                                            ? @"interrupted"
                                            : base::SysUTF8ToNSString(reason)];
    }
    case download::DownloadItem::MAX_DOWNLOAD_STATE:
      return @"";
  }
}

void SafeRevealInFinder(const base::FilePath& path) {
  if (path.empty()) {
    return;
  }
  NSURL* fileURL = base::apple::FilePathToNSURL(path);
  if (fileURL && base::PathExists(path)) {
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ fileURL ]];
    return;
  }
  NSURL* dirURL = base::apple::FilePathToNSURL(path.DirName());
  if (dirURL) {
    [NSWorkspace.sharedWorkspace openURL:dirURL];
  }
}

void SafeOpenDownloadedFile(const base::FilePath& path,
                            bool allow_confirm_prompt) {
  if (path.empty()) {
    NSBeep();
    return;
  }
  struct stat st;
  if (lstat(path.value().c_str(), &st) != 0) {
    NSBeep();
    return;
  }
  // Never execute symlinks directly.
  if (S_ISLNK(st.st_mode)) {
    SafeRevealInFinder(path);
    return;
  }
  NSURL* fileURL = base::apple::FilePathToNSURL(path);
  if (!fileURL) {
    NSBeep();
    return;
  }
  if (clean_engine::CleanDownloadManagerDelegate::IsDangerousDownloadPath(path)) {
    if (!allow_confirm_prompt) {
      SafeRevealInFinder(path);
      return;
    }
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    NSString* name = base::SysUTF8ToNSString(path.BaseName().value()) ?: @"file";
    alert.messageText =
        [NSString stringWithFormat:@"“%@” can run code on your Mac", name];
    alert.informativeText =
        @"This downloaded file is an application, installer, disk image, "
        @"script, or web document. Only open it if you trust the source.";
    [alert addButtonWithTitle:@"Show in Finder"];
    [alert addButtonWithTitle:@"Open Anyway"];
    [alert addButtonWithTitle:@"Cancel"];
    NSModalResponse resp = [alert runModal];
    if (resp == NSAlertFirstButtonReturn) {
      SafeRevealInFinder(path);
    } else if (resp == NSAlertSecondButtonReturn) {
      [NSWorkspace.sharedWorkspace openURL:fileURL];
    }
    return;
  }
  [NSWorkspace.sharedWorkspace openURL:fileURL];
}

// Per-profile queued NSSavePanel manager (zero nested runModal, zero
// cross-profile sheet leaks, cleanly aborted on Incognito teardown).
struct PendingSavePrompt {
  base::WeakPtr<content::BrowserContext> context;
  base::WeakPtr<content::WebContents> web_contents;
  base::FilePath suggested_path;
  base::OnceCallback<void(const base::FilePath&)> callback;
  bool is_incognito = false;
};

struct ActiveSavePrompt {
  base::WeakPtr<content::BrowserContext> context;
  __weak NSWindow* host_window = nil;
  NSSavePanel* __strong panel = nil;
  base::OnceCallback<void(const base::FilePath&)> callback;
};

struct SavePromptQueueState {
  std::deque<PendingSavePrompt> queue;
  std::unique_ptr<ActiveSavePrompt> active;
};

SavePromptQueueState& SavePrompts() {
  static base::NoDestructor<SavePromptQueueState> state;
  return *state;
}

NSWindow* HostNSWindowForContext(content::BrowserContext* context,
                                 content::WebContents* web_contents) {
  if (web_contents) {
    if (NSView* webView = web_contents->GetNativeView().GetNativeNSView()) {
      if (webView.window) {
        return webView.window;
      }
    }
  }
  const bool incognito = context && context->IsOffTheRecord();
  if (clean_engine::CleanWindow* win =
          clean_engine::CleanWindow::MostRecentWindowForProfile(incognito)) {
    if (content::WebContents* wc = win->web_contents()) {
      if (NSView* webView = wc->GetNativeView().GetNativeNSView()) {
        if (webView.window) {
          return webView.window;
        }
      }
    }
  }
  return nil;
}

void PumpNextSavePrompt();

void PumpNextSavePrompt() {
  auto& state = SavePrompts();
  if (state.active) {
    return;
  }
  while (!state.queue.empty()) {
    PendingSavePrompt next = std::move(state.queue.front());
    state.queue.pop_front();

    if (!next.context || next.context->ShutdownStarted()) {
      if (next.callback) {
        std::move(next.callback).Run(base::FilePath());
      }
      continue;
    }

    NSWindow* hostWindow =
        HostNSWindowForContext(next.context.get(), next.web_contents.get());
    if (!hostWindow) {
      if (next.callback) {
        std::move(next.callback).Run(base::FilePath());
      }
      continue;
    }

    // If another non-download sheet (e.g. alert/print) is attached right now,
    // wait briefly and retry instead of spinning a nested runModal loop.
    if (hostWindow.attachedSheet) {
      state.queue.push_front(std::move(next));
      dispatch_after(
          dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 * NSEC_PER_MSEC)),
          dispatch_get_main_queue(), ^{
            PumpNextSavePrompt();
          });
      return;
    }

    NSSavePanel* panel = [NSSavePanel savePanel];
    panel.canCreateDirectories = YES;
    NSString* baseName =
        base::SysUTF8ToNSString(next.suggested_path.BaseName().value());
    if (baseName.length > 0) {
      panel.nameFieldStringValue = baseName;
    }
    NSURL* dirURL = base::apple::FilePathToNSURL(next.suggested_path.DirName());
    if (dirURL) {
      panel.directoryURL = dirURL;
    }

    auto active = std::make_unique<ActiveSavePrompt>();
    active->context = next.context;
    active->host_window = hostWindow;
    active->panel = panel;
    active->callback = std::move(next.callback);
    ActiveSavePrompt* active_raw = active.get();
    state.active = std::move(active);

    [panel beginSheetModalForWindow:hostWindow
                  completionHandler:^(NSModalResponse resp) {
                    auto& q = SavePrompts();
                    base::OnceCallback<void(const base::FilePath&)> cb;
                    base::FilePath chosen;
                    if (q.active.get() == active_raw) {
                      cb = std::move(q.active->callback);
                      if (resp == NSModalResponseOK && panel.URL &&
                          q.active->context &&
                          !q.active->context->ShutdownStarted()) {
                        chosen = base::FilePath(
                            base::SysNSStringToUTF8(panel.URL.path ?: @""));
                      }
                      q.active.reset();
                    }
                    if (cb) {
                      std::move(cb).Run(chosen);
                    }
                    PumpNextSavePrompt();
                  }];
    return;
  }
}

void AbortSavePromptsForContext(content::BrowserContext* context) {
  auto& state = SavePrompts();
  std::deque<PendingSavePrompt> kept;
  std::vector<base::OnceCallback<void(const base::FilePath&)>> cancelled_cbs;
  while (!state.queue.empty()) {
    PendingSavePrompt p = std::move(state.queue.front());
    state.queue.pop_front();
    if (!p.context || p.context.get() == context) {
      if (p.callback) {
        cancelled_cbs.push_back(std::move(p.callback));
      }
    } else {
      kept.push_back(std::move(p));
    }
  }
  state.queue = std::move(kept);

  if (state.active &&
      (!state.active->context || state.active->context.get() == context)) {
    NSWindow* host = state.active->host_window;
    NSSavePanel* panel = state.active->panel;
    if (state.active->callback) {
      cancelled_cbs.push_back(std::move(state.active->callback));
    }
    state.active.reset();
    if (host && panel) {
      [host endSheet:panel returnCode:NSModalResponseCancel];
    }
  }

  for (auto& cb : cancelled_cbs) {
    std::move(cb).Run(base::FilePath());
  }
  PumpNextSavePrompt();
}

}  // namespace

@interface CleanDownloadsButton : NSButton
@property(nonatomic) double activeProgress;  // -2 = idle, -1 = indeterminate, 0..1
@property(nonatomic) BOOL hasUnseenCompletion;
@end

@implementation CleanDownloadsButton
@synthesize activeProgress = _activeProgress;
@synthesize hasUnseenCompletion = _hasUnseenCompletion;

- (instancetype)initWithFrame:(NSRect)frameRect {
  if ((self = [super initWithFrame:frameRect])) {
    _activeProgress = -2.0;
    _hasUnseenCompletion = NO;
  }
  return self;
}

- (void)drawRect:(NSRect)dirtyRect {
  [super drawRect:dirtyRect];
  if (_activeProgress < -1.5) {
    return;
  }
  NSRect b = self.bounds;
  const CGFloat radius = std::min(NSWidth(b), NSHeight(b)) * 0.5 - 3.0;
  if (radius <= 2.0) {
    return;
  }
  NSPoint center = NSMakePoint(NSMidX(b), NSMidY(b));

  NSBezierPath* track = [NSBezierPath bezierPath];
  [track appendBezierPathWithArcWithCenter:center
                                    radius:radius
                                startAngle:0
                                  endAngle:360];
  track.lineWidth = 2.0;
  [[NSColor.controlAccentColor colorWithAlphaComponent:0.22] setStroke];
  [track stroke];

  const double frac = (_activeProgress >= 0.0)
                          ? std::clamp(_activeProgress, 0.04, 1.0)
                          : 0.35;
  NSBezierPath* arc = [NSBezierPath bezierPath];
  if (frac >= 0.999) {
    [arc appendBezierPathWithArcWithCenter:center
                                    radius:radius
                                startAngle:0
                                  endAngle:360];
  } else if (self.isFlipped) {
    // Flipped coordinates (+Y down): -90 deg is 12 o'clock, increasing angles
    // sweep visually clockwise on screen.
    [arc appendBezierPathWithArcWithCenter:center
                                    radius:radius
                                startAngle:-90.0
                                  endAngle:-90.0 + 360.0 * frac
                                 clockwise:NO];
  } else {
    [arc appendBezierPathWithArcWithCenter:center
                                    radius:radius
                                startAngle:90.0
                                  endAngle:90.0 - 360.0 * frac
                                 clockwise:YES];
  }
  arc.lineWidth = 2.0;
  arc.lineCapStyle = NSLineCapStyleRound;
  [NSColor.controlAccentColor setStroke];
  [arc stroke];
}

@end

// Reusable row view updated in place so active download progress ticks never
// destroy Pause/Cancel/Open buttons mid-click.
@interface CleanDownloadRowView : NSTableCellView
@property(nonatomic) uint32_t downloadId;
- (void)configureWithSnapshot:(const clean_engine::DownloadSnapshot&)s
                       target:(id)target;
@end

@implementation CleanDownloadRowView {
  NSImageView* __strong _iconView;
  NSTextField* __strong _nameLabel;
  NSProgressIndicator* __strong _progressBar;
  NSTextField* __strong _statusLabel;
  NSButton* __strong _rightBtn;
  NSButton* __strong _leftBtn;
  NSBox* __strong _sep;
  std::string _lastFilename;
}

@synthesize downloadId = _downloadId;

- (instancetype)initWithFrame:(NSRect)frameRect {
  if ((self = [super initWithFrame:frameRect])) {
    _iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(12, 12, 32, 32)];
    _iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
    [self addSubview:_iconView];

    _nameLabel = [NSTextField labelWithString:@""];
    _nameLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _nameLabel.autoresizingMask = NSViewWidthSizable;
    [self addSubview:_nameLabel];

    _progressBar =
        [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(52, 23, 180, 6)];
    _progressBar.style = NSProgressIndicatorStyleBar;
    _progressBar.controlSize = NSControlSizeSmall;
    _progressBar.autoresizingMask = NSViewWidthSizable;
    [self addSubview:_progressBar];

    _statusLabel = [NSTextField labelWithString:@""];
    _statusLabel.font =
        [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightRegular];
    _statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _statusLabel.autoresizingMask = NSViewWidthSizable;
    [self addSubview:_statusLabel];

    auto make_action_btn = ^NSButton*() {
      NSButton* b = [[NSButton alloc] initWithFrame:NSMakeRect(0, 16, 24, 24)];
      b.bezelStyle = NSBezelStyleRecessed;
      b.bordered = NO;
      b.imagePosition = NSImageOnly;
      b.autoresizingMask = NSViewMinXMargin;
      [self addSubview:b];
      return b;
    };
    _rightBtn = make_action_btn();
    _leftBtn = make_action_btn();

    _sep = [[NSBox alloc] initWithFrame:NSMakeRect(12, 0, 200, 1)];
    _sep.boxType = NSBoxSeparator;
    _sep.autoresizingMask = NSViewWidthSizable;
    [self addSubview:_sep];
  }
  return self;
}

- (void)layout {
  [super layout];
  const CGFloat rowW = std::max<CGFloat>(240.0, NSWidth(self.bounds));
  const CGFloat btnSize = 24.0;
  const CGFloat btnY = 16.0;
  CGFloat rightX = rowW - 12.0;

  if (!_rightBtn.hidden) {
    rightX -= btnSize;
    _rightBtn.frame = NSMakeRect(rightX, btnY, btnSize, btnSize);
    rightX -= 4.0;
  }
  if (!_leftBtn.hidden) {
    rightX -= btnSize;
    _leftBtn.frame = NSMakeRect(rightX, btnY, btnSize, btnSize);
    rightX -= 4.0;
  }

  const CGFloat textX = 52.0;
  const CGFloat textW = std::max<CGFloat>(80.0, rightX - textX - 6.0);
  _nameLabel.frame = NSMakeRect(textX, 34.0, textW, 16.0);
  _progressBar.frame = NSMakeRect(textX, 23.0, textW, 6.0);
  _statusLabel.frame = _progressBar.hidden
                           ? NSMakeRect(textX, 14.0, textW, 15.0)
                           : NSMakeRect(textX, 6.0, textW, 14.0);
  _sep.frame = NSMakeRect(12.0, 0.0, rowW - 24.0, 1.0);
}

- (void)configureWithSnapshot:(const clean_engine::DownloadSnapshot&)s
                       target:(id)target {
  _downloadId = s.id;
  if (_lastFilename != s.filename) {
    _lastFilename = s.filename;
    _iconView.image = FileIconForFilename(s.filename);
    _nameLabel.stringValue = base::SysUTF8ToNSString(s.filename) ?: @"";
  }

  auto setup_btn = [&](NSButton* b, NSString* symbol, NSString* tip,
                       SEL action) {
    b.hidden = NO;
    b.image = [NSImage imageWithSystemSymbolName:symbol
                        accessibilityDescription:tip];
    b.toolTip = tip;
    b.tag = static_cast<NSInteger>(s.id);
    b.target = target;
    b.action = action;
  };

  if (s.state == download::DownloadItem::IN_PROGRESS) {
    setup_btn(_rightBtn, @"xmark.circle", @"Cancel Download",
              @selector(cancelRowClicked:));
    if (s.is_paused) {
      setup_btn(_leftBtn, @"play.circle", @"Resume Download",
                @selector(resumeRowClicked:));
    } else {
      setup_btn(_leftBtn, @"pause.circle", @"Pause Download",
                @selector(pauseRowClicked:));
    }
    _progressBar.hidden = NO;
    if (s.total_bytes > 0) {
      if (_progressBar.indeterminate) {
        [_progressBar stopAnimation:nil];
        _progressBar.indeterminate = NO;
        _progressBar.minValue = 0.0;
        _progressBar.maxValue = 100.0;
      }
      _progressBar.doubleValue =
          std::clamp(100.0 * static_cast<double>(s.received_bytes) /
                         static_cast<double>(s.total_bytes),
                     0.0, 100.0);
    } else if (!_progressBar.indeterminate) {
      _progressBar.indeterminate = YES;
      [_progressBar startAnimation:nil];
    }
    _statusLabel.textColor = [NSColor secondaryLabelColor];
  } else if (s.state == download::DownloadItem::COMPLETE) {
    if (s.is_dangerous) {
      setup_btn(_rightBtn, @"exclamationmark.triangle",
                @"Open Executable / Script (asks first)",
                @selector(openFileRowClicked:));
    } else {
      setup_btn(_rightBtn, @"arrow.up.forward.circle", @"Open File",
                @selector(openFileRowClicked:));
    }
    setup_btn(_leftBtn, @"magnifyingglass.circle", @"Show in Finder",
              @selector(showInFinderRowClicked:));
    if (_progressBar.indeterminate) {
      [_progressBar stopAnimation:nil];
    }
    _progressBar.hidden = YES;
    _statusLabel.textColor = [NSColor secondaryLabelColor];
  } else {
    setup_btn(_rightBtn, @"xmark.circle", @"Remove from List",
              @selector(removeRowClicked:));
    if (s.can_resume) {
      setup_btn(_leftBtn, @"arrow.clockwise.circle", @"Retry Download",
                @selector(resumeRowClicked:));
    } else {
      _leftBtn.hidden = YES;
    }
    if (_progressBar.indeterminate) {
      [_progressBar stopAnimation:nil];
    }
    _progressBar.hidden = YES;
    _statusLabel.textColor = (s.state == download::DownloadItem::INTERRUPTED)
                                 ? [NSColor systemRedColor]
                                 : [NSColor secondaryLabelColor];
  }

  _statusLabel.stringValue = StatusTextForDownload(s);
  [self setNeedsLayout:YES];
}

@end

@interface CleanDownloadsListViewController
    : NSViewController <NSTableViewDataSource, NSTableViewDelegate>
- (instancetype)initWithContext:(content::BrowserContext*)context
                      inPopover:(BOOL)inPopover;
- (void)setContext:(content::BrowserContext*)context;
- (void)refreshAndMarkSeen:(BOOL)markSeen;
- (void)contextWillBeDestroyed:(content::BrowserContext*)context;
@end

namespace {

NSHashTable<CleanDownloadsListViewController*>* LiveDownloadControllers() {
  static NSHashTable<CleanDownloadsListViewController*>* table = nil;
  if (!table) {
    table = [NSHashTable weakObjectsHashTable];
  }
  return table;
}

}  // namespace

@implementation CleanDownloadsListViewController {
  base::WeakPtr<content::BrowserContext> _context;
  BOOL _inPopover;
  BOOL _isRefreshing;
  std::vector<clean_engine::DownloadSnapshot> _items;

  NSTextField* __strong _headerLabel;
  NSButton* __strong _clearBtn;
  NSButton* __strong _folderBtn;
  NSBox* __strong _topSep;
  NSScrollView* __strong _scrollView;
  NSTableView* __strong _tableView;
  NSTextField* __strong _emptyLabel;
  NSTextField* __strong _footerLabel;
}

- (instancetype)initWithContext:(content::BrowserContext*)context
                      inPopover:(BOOL)inPopover {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    _inPopover = inPopover;
    if (context && !context->ShutdownStarted()) {
      _context = context->GetWeakPtr();
    }
    [LiveDownloadControllers() addObject:self];
  }
  return self;
}

- (content::BrowserContext*)activeContext {
  return (_context && !_context->ShutdownStarted()) ? _context.get() : nullptr;
}

- (clean_engine::CleanDownloadManagerDelegate*)activeDelegate {
  content::BrowserContext* ctx = [self activeContext];
  if (!ctx) {
    return nullptr;
  }
  auto* del = clean_engine::CleanDownloadManagerDelegate::FromBrowserContext(ctx);
  if (!del) {
    ctx->GetDownloadManagerDelegate();
    del = clean_engine::CleanDownloadManagerDelegate::FromBrowserContext(ctx);
  }
  if (del) {
    del->EnsureAttached();
  }
  return del;
}

- (void)loadView {
  const CGFloat w = _inPopover ? 380.0 : 540.0;
  const CGFloat h = _inPopover ? 420.0 : 480.0;
  NSView* root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
  root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  self.view = root;

  _headerLabel = [NSTextField labelWithString:@"Downloads"];
  _headerLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  [root addSubview:_headerLabel];

  _clearBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _clearBtn.bezelStyle = NSBezelStyleRounded;
  _clearBtn.title = @"Clear";
  _clearBtn.font = [NSFont systemFontOfSize:11];
  _clearBtn.target = self;
  _clearBtn.action = @selector(clearFinishedClicked:);
  [root addSubview:_clearBtn];

  _folderBtn = [[NSButton alloc] initWithFrame:NSZeroRect];
  _folderBtn.bezelStyle = NSBezelStyleRounded;
  _folderBtn.image = [NSImage imageWithSystemSymbolName:@"folder"
                               accessibilityDescription:@"Open Downloads Folder"];
  _folderBtn.imagePosition = NSImageOnly;
  _folderBtn.toolTip = @"Open Downloads Folder in Finder";
  _folderBtn.target = self;
  _folderBtn.action = @selector(openDownloadsFolderClicked:);
  [root addSubview:_folderBtn];

  _topSep = [[NSBox alloc] initWithFrame:NSZeroRect];
  _topSep.boxType = NSBoxSeparator;
  [root addSubview:_topSep];

  _scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _scrollView.hasVerticalScroller = YES;
  _scrollView.borderType = NSNoBorder;
  _scrollView.drawsBackground = NO;

  _tableView = [[NSTableView alloc] initWithFrame:NSZeroRect];
  _tableView.dataSource = self;
  _tableView.delegate = self;
  _tableView.headerView = nil;
  _tableView.rowHeight = 56.0;
  _tableView.backgroundColor = NSColor.clearColor;
  _tableView.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
  _tableView.doubleAction = @selector(tableDoubleClicked:);
  _tableView.target = self;
  _tableView.columnAutoresizingStyle =
      NSTableViewFirstColumnOnlyAutoresizingStyle;

  NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"dlRow"];
  col.width = w - 20.0;
  [_tableView addTableColumn:col];

  _scrollView.documentView = _tableView;
  [root addSubview:_scrollView];

  _emptyLabel = [NSTextField labelWithString:@"No downloads yet."];
  _emptyLabel.font = [NSFont systemFontOfSize:12];
  _emptyLabel.textColor = [NSColor secondaryLabelColor];
  _emptyLabel.alignment = NSTextAlignmentCenter;
  _emptyLabel.maximumNumberOfLines = 2;
  [root addSubview:_emptyLabel];

  _footerLabel = [NSTextField labelWithString:@""];
  _footerLabel.font = [NSFont systemFontOfSize:10.5];
  _footerLabel.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_footerLabel];

  [self layoutControls];
  [self refreshAndMarkSeen:YES];
}

- (void)viewDidLayout {
  [super viewDidLayout];
  [self layoutControls];
}

- (void)layoutControls {
  if (!self.isViewLoaded) {
    return;
  }
  NSRect b = self.view.bounds;
  const CGFloat w = NSWidth(b);
  const CGFloat h = NSHeight(b);
  const CGFloat pad = 12.0;

  const CGFloat topY = h - 34.0;
  _folderBtn.frame = NSMakeRect(w - pad - 30.0, topY - 2.0, 30.0, 24.0);
  _clearBtn.frame =
      NSMakeRect(NSMinX(_folderBtn.frame) - 6.0 - 54.0, topY - 2.0, 54.0, 24.0);
  _headerLabel.frame = NSMakeRect(
      pad, topY + 1.0, std::max<CGFloat>(100.0, NSMinX(_clearBtn.frame) - pad - 8.0),
      18.0);
  _topSep.frame = NSMakeRect(0, topY - 10.0, w, 1.0);

  const CGFloat footerH = 22.0;
  _footerLabel.frame = NSMakeRect(pad, 6.0, w - pad * 2.0, 15.0);

  const CGFloat scrollTop = topY - 12.0;
  const CGFloat scrollH = std::max<CGFloat>(60.0, scrollTop - footerH - 4.0);
  _scrollView.frame = NSMakeRect(0, footerH + 4.0, w, scrollH);
  if (_tableView.tableColumns.count > 0) {
    _tableView.tableColumns[0].width = std::max<CGFloat>(180.0, w - 4.0);
  }
  _emptyLabel.frame =
      NSMakeRect(pad, footerH + scrollH * 0.5 - 20.0, w - pad * 2.0, 40.0);
}

- (void)setContext:(content::BrowserContext*)context {
  if (context && !context->ShutdownStarted()) {
    _context = context->GetWeakPtr();
  } else {
    _context.reset();
  }
  [self refreshAndMarkSeen:YES];
}

- (void)contextWillBeDestroyed:(content::BrowserContext*)context {
  if (!context || _context.get() != context) {
    return;
  }
  _context.reset();
  _items.clear();
  if (self.isViewLoaded) {
    _headerLabel.stringValue = @"Downloads";
    _footerLabel.stringValue = @"";
    _clearBtn.enabled = NO;
    [_tableView reloadData];
    _emptyLabel.hidden = NO;
  }
}

- (void)refreshAndMarkSeen:(BOOL)markSeen {
  if (_isRefreshing) {
    return;
  }
  _isRefreshing = YES;

  content::BrowserContext* ctx = [self activeContext];
  auto* del = [self activeDelegate];
  const BOOL isVisible = self.isViewLoaded && self.view.window.isVisible;
  if (del && (markSeen || isVisible)) {
    del->MarkCompletionsSeen(/*notify_ui=*/false);
  }

  std::vector<clean_engine::DownloadSnapshot> nextItems =
      del ? del->GetSnapshots()
          : std::vector<clean_engine::DownloadSnapshot>{};

  bool sameOrder = (_items.size() == nextItems.size());
  if (sameOrder) {
    for (size_t i = 0; i < _items.size(); ++i) {
      if (_items[i].id != nextItems[i].id) {
        sameOrder = false;
        break;
      }
    }
  }
  _items = std::move(nextItems);

  if (self.isViewLoaded) {
    const bool incognito = ctx && ctx->IsOffTheRecord();
    _headerLabel.stringValue =
        incognito ? @"Downloads (Incognito)" : @"Downloads";
    base::FilePath dlDir =
        clean_engine::CleanDownloadManagerDelegate::GetDefaultDownloadsDirectory(
            ctx);
    NSString* rawDir = base::SysUTF8ToNSString(dlDir.value()) ?: @"~/Downloads";
    NSString* displayDir = [rawDir stringByAbbreviatingWithTildeInPath];
    _folderBtn.toolTip =
        [NSString stringWithFormat:@"Open %@ in Finder", displayDir];
    _emptyLabel.stringValue =
        [NSString stringWithFormat:@"No downloads yet.\nFiles save to %@.",
                                   displayDir];
    _footerLabel.stringValue =
        incognito
            ? [NSString stringWithFormat:@"Saves to %@ · Incognito list clears on close",
                                         displayDir]
            : [NSString stringWithFormat:@"Saves to %@ · Never auto-opens executables",
                                         displayDir];

    bool anyFinished = false;
    for (const auto& s : _items) {
      if (s.state != download::DownloadItem::IN_PROGRESS) {
        anyFinished = true;
        break;
      }
    }
    _clearBtn.enabled = anyFinished;
    _emptyLabel.hidden = !_items.empty();

    if (sameOrder && !_items.empty()) {
      for (size_t i = 0; i < _items.size(); ++i) {
        NSView* v = [_tableView viewAtColumn:0
                                         row:static_cast<NSInteger>(i)
                             makeIfNecessary:NO];
        if ([v isKindOfClass:[CleanDownloadRowView class]]) {
          [static_cast<CleanDownloadRowView*>(v) configureWithSnapshot:_items[i]
                                                                target:self];
        }
      }
    } else {
      [_tableView reloadData];
    }
  }
  _isRefreshing = NO;
}

// NSTableViewDataSource / Delegate
- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
  return static_cast<NSInteger>(_items.size());
}

- (NSView*)tableView:(NSTableView*)tableView
    viewForTableColumn:(NSTableColumn*)tableColumn
                   row:(NSInteger)row {
  if (row < 0 || static_cast<size_t>(row) >= _items.size()) {
    return [[NSView alloc] initWithFrame:NSZeroRect];
  }
  static NSString* const kRowId = @"CleanDownloadRow";
  CleanDownloadRowView* cell =
      [tableView makeViewWithIdentifier:kRowId owner:self];
  if (!cell) {
    const CGFloat rowW = std::max<CGFloat>(240.0, NSWidth(tableView.bounds));
    cell = [[CleanDownloadRowView alloc]
        initWithFrame:NSMakeRect(0, 0, rowW, 56.0)];
    cell.identifier = kRowId;
  }
  [cell configureWithSnapshot:_items[static_cast<size_t>(row)] target:self];
  return cell;
}

// Actions
- (const clean_engine::DownloadSnapshot*)snapshotForId:(uint32_t)dlId {
  for (const auto& s : _items) {
    if (s.id == dlId) {
      return &s;
    }
  }
  return nullptr;
}

- (void)pauseRowClicked:(id)sender {
  if (auto* del = [self activeDelegate]) {
    del->PauseDownload(static_cast<uint32_t>([sender tag]));
  }
}

- (void)resumeRowClicked:(id)sender {
  if (auto* del = [self activeDelegate]) {
    del->ResumeDownload(static_cast<uint32_t>([sender tag]));
  }
}

- (void)cancelRowClicked:(id)sender {
  if (auto* del = [self activeDelegate]) {
    del->CancelDownload(static_cast<uint32_t>([sender tag]));
  }
}

- (void)removeRowClicked:(id)sender {
  if (auto* del = [self activeDelegate]) {
    del->RemoveDownload(static_cast<uint32_t>([sender tag]));
  }
}

- (void)showInFinderRowClicked:(id)sender {
  const auto* s = [self snapshotForId:static_cast<uint32_t>([sender tag])];
  if (!s) {
    return;
  }
  SafeRevealInFinder(s->target_path);
}

- (void)openFileRowClicked:(id)sender {
  const auto* s = [self snapshotForId:static_cast<uint32_t>([sender tag])];
  if (!s) {
    NSBeep();
    return;
  }
  SafeOpenDownloadedFile(s->target_path, /*allow_confirm_prompt=*/true);
}

- (void)tableDoubleClicked:(id)sender {
  NSInteger row = _tableView.clickedRow;
  if (row < 0 || static_cast<size_t>(row) >= _items.size()) {
    return;
  }
  const auto& s = _items[static_cast<size_t>(row)];
  if (s.state == download::DownloadItem::COMPLETE) {
    // Double-clicking dangerous/executable files reveals in Finder instead of
    // executing immediately.
    SafeOpenDownloadedFile(s.target_path, /*allow_confirm_prompt=*/false);
  }
}

- (void)clearFinishedClicked:(id)sender {
  if (auto* del = [self activeDelegate]) {
    del->ClearFinishedDownloads();
  }
}

- (void)openDownloadsFolderClicked:(id)sender {
  base::FilePath dir =
      clean_engine::CleanDownloadManagerDelegate::GetDefaultDownloadsDirectory(
          [self activeContext]);
  if (dir.empty()) {
    return;
  }
  // Ensure directory creation never stalls the UI thread on slow volumes.
  base::ThreadPool::PostTaskAndReply(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(
          [](base::FilePath d) {
            if (!base::DirectoryExists(d)) {
              base::CreateDirectory(d);
            }
          },
          dir),
      base::BindOnce(
          [](base::FilePath d) {
            NSURL* url = base::apple::FilePathToNSURL(d);
            if (url) {
              [NSWorkspace.sharedWorkspace openURL:url];
            }
          },
          dir));
}

@end

@interface CleanDownloadsWindowController : NSObject <NSWindowDelegate>
- (void)showForContext:(content::BrowserContext*)context;
- (void)contextWillBeDestroyed:(content::BrowserContext*)context;
@end

@implementation CleanDownloadsWindowController {
  NSWindow* __strong _window;
  CleanDownloadsListViewController* __strong _listVC;
  base::WeakPtr<content::BrowserContext> _context;
}

- (void)showForContext:(content::BrowserContext*)context {
  if (!context) {
    if (auto* client = clean_engine::CleanContentBrowserClient::Get()) {
      context = client->browser_context();
    }
  }
  if (!context || context->ShutdownStarted()) {
    return;
  }
  if (!_window) {
    _window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 540, 480)
                  styleMask:(NSWindowStyleMaskTitled |
                             NSWindowStyleMaskClosable |
                             NSWindowStyleMaskMiniaturizable |
                             NSWindowStyleMaskResizable)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    _window.minSize = NSMakeSize(420, 320);
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    _listVC = [[CleanDownloadsListViewController alloc] initWithContext:context
                                                              inPopover:NO];
    _window.contentViewController = _listVC;
    [_window center];
  } else {
    [_listVC setContext:context];
  }
  _context = context->GetWeakPtr();
  _window.title =
      context->IsOffTheRecord() ? @"Downloads (Incognito)" : @"Downloads";
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)contextWillBeDestroyed:(content::BrowserContext*)context {
  if (!context || _context.get() != context) {
    return;
  }
  _context.reset();
  [_listVC contextWillBeDestroyed:context];
  if (_window) {
    _window.title = @"Downloads";
    [_window orderOut:nil];
  }
}

@end

namespace clean_engine {

namespace {

CleanDownloadsWindowController* g_downloads_window = nil;

}  // namespace

NSButton* CreateDownloadsToolbarButton(id target, SEL action) {
  CleanDownloadsButton* btn = [[CleanDownloadsButton alloc] initWithFrame:NSZeroRect];
  btn.bezelStyle = NSBezelStyleTexturedRounded;
  btn.image = [NSImage imageWithSystemSymbolName:@"arrow.down.circle"
                        accessibilityDescription:@"Downloads"];
  btn.imagePosition = NSImageOnly;
  btn.contentTintColor = [NSColor secondaryLabelColor];
  btn.toolTip = @"Downloads (⌥⌘L)";
  btn.target = target;
  btn.action = action;
  return btn;
}

void UpdateDownloadsToolbarButton(NSButton* button,
                                  content::BrowserContext* context) {
  if (![button isKindOfClass:[CleanDownloadsButton class]]) {
    return;
  }
  CleanDownloadsButton* btn = static_cast<CleanDownloadsButton*>(button);
  auto* del = CleanDownloadManagerDelegate::FromBrowserContext(context);
  DownloadsSummary sum = del ? del->GetSummary() : DownloadsSummary{};
  btn.activeProgress = sum.active_progress;
  btn.hasUnseenCompletion = sum.has_unseen_completion ? YES : NO;

  if (sum.active_count > 0) {
    btn.image = [NSImage imageWithSystemSymbolName:@"arrow.down"
                          accessibilityDescription:@"Downloads"];
    btn.contentTintColor = [NSColor controlAccentColor];
    if (sum.active_progress >= 0.0) {
      int pct = static_cast<int>(std::round(sum.active_progress * 100.0));
      btn.toolTip = [NSString
          stringWithFormat:@"Downloading %zu file%s (%d%%) — Click for Downloads",
                           sum.active_count, sum.active_count == 1 ? "" : "s",
                           pct];
    } else {
      btn.toolTip = [NSString
          stringWithFormat:@"Downloading %zu file%s — Click for Downloads",
                           sum.active_count, sum.active_count == 1 ? "" : "s"];
    }
  } else if (sum.has_unseen_completion) {
    btn.image = [NSImage imageWithSystemSymbolName:@"arrow.down.circle.fill"
                          accessibilityDescription:@"Downloads"];
    btn.contentTintColor = [NSColor controlAccentColor];
    btn.toolTip = @"Download complete — Click to view Downloads (⌥⌘L)";
  } else {
    btn.image = [NSImage imageWithSystemSymbolName:@"arrow.down.circle"
                          accessibilityDescription:@"Downloads"];
    btn.contentTintColor = [NSColor secondaryLabelColor];
    btn.toolTip = @"Downloads (⌥⌘L)";
  }
  [btn setNeedsDisplay:YES];
}

NSViewController* CreateDownloadsPopoverController(
    content::BrowserContext* context) {
  return [[CleanDownloadsListViewController alloc] initWithContext:context
                                                         inPopover:YES];
}

void RefreshDownloadsPopoverController(NSViewController* controller) {
  if ([controller isKindOfClass:[CleanDownloadsListViewController class]]) {
    [static_cast<CleanDownloadsListViewController*>(controller)
        refreshAndMarkSeen:YES];
  }
}

void ShowDownloadsWindow(content::BrowserContext* context) {
  if (!g_downloads_window) {
    g_downloads_window = [[CleanDownloadsWindowController alloc] init];
  }
  [g_downloads_window showForContext:context];
}

void PromptForDownloadSavePath(
    content::BrowserContext* context,
    content::WebContents* web_contents,
    const base::FilePath& suggested_path,
    base::OnceCallback<void(const base::FilePath&)> callback) {
  if (!context || context->ShutdownStarted()) {
    std::move(callback).Run(base::FilePath());
    return;
  }
  PendingSavePrompt item;
  item.context = context->GetWeakPtr();
  if (web_contents) {
    item.web_contents = web_contents->GetWeakPtr();
  }
  item.suggested_path = suggested_path;
  item.callback = std::move(callback);
  item.is_incognito = context->IsOffTheRecord();
  SavePrompts().queue.push_back(std::move(item));
  PumpNextSavePrompt();
}

void EnsureMacQuarantineApplied(const base::FilePath& path) {
  @autoreleasepool {
    NSURL* fileURL = base::apple::FilePathToNSURL(path);
    if (!fileURL) {
      return;
    }
    id existing = nil;
    [fileURL getResourceValue:&existing
                       forKey:NSURLQuarantinePropertiesKey
                        error:nil];
    if ([existing isKindOfClass:[NSDictionary class]] &&
        [(NSDictionary*)existing count] > 0) {
      return;
    }
    NSString* bundleId = NSBundle.mainBundle.bundleIdentifier;
    NSMutableDictionary* props = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        (__bridge NSString*)kLSQuarantineTypeWebDownload,
        (__bridge NSString*)kLSQuarantineTypeKey,
        @"TraceShield",
        (__bridge NSString*)kLSQuarantineAgentNameKey,
        [NSDate date],
        (__bridge NSString*)kLSQuarantineTimeStampKey,
        nil];
    if (bundleId.length > 0) {
      props[(__bridge NSString*)kLSQuarantineAgentBundleIdentifierKey] = bundleId;
    }
    NSError* error = nil;
    [fileURL setResourceValue:props
                       forKey:NSURLQuarantinePropertiesKey
                        error:&error];
  }
}

void NotifyDownloadsChanged(content::BrowserContext* context) {
  for (CleanDownloadsListViewController* vc in
       [LiveDownloadControllers().allObjects copy]) {
    if (!context || [vc activeContext] == context) {
      [vc refreshAndMarkSeen:NO];
    }
  }
}

void NotifyDownloadsContextWillBeDestroyed(content::BrowserContext* context) {
  if (!context) {
    return;
  }
  AbortSavePromptsForContext(context);
  for (CleanDownloadsListViewController* vc in
       [LiveDownloadControllers().allObjects copy]) {
    [vc contextWillBeDestroyed:context];
  }
  if (g_downloads_window) {
    [g_downloads_window contextWillBeDestroyed:context];
  }
}

}  // namespace clean_engine
