#include "traceshield/browser/clean_pdf_view_mac.h"

#import <PDFKit/PDFKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <cmath>

namespace {

NSString* SanitizePdfFilename(NSString* raw) {
  NSString* name = [raw lastPathComponent];
  if (!name || name.length == 0 || [name isEqualToString:@"/"] ||
      [name isEqualToString:@"."] || [name isEqualToString:@".."]) {
    return @"document.pdf";
  }
  NSCharacterSet* illegal =
      [NSCharacterSet characterSetWithCharactersInString:@"/\\:\0"];
  name = [[name componentsSeparatedByCharactersInSet:illegal]
      componentsJoinedByString:@"_"];
  if (name.length == 0) {
    name = @"document.pdf";
  }
  if (![name.lowercaseString hasSuffix:@".pdf"]) {
    name = [name stringByAppendingString:@".pdf"];
  }
  return name;
}

NSButton* MakeHudIconButton(NSString* symbol,
                            NSString* fallback,
                            NSString* tooltip,
                            id target,
                            SEL action) {
  NSButton* btn = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 28, 26)];
  btn.bordered = NO;
  btn.bezelStyle = NSBezelStyleTexturedRounded;
  btn.wantsLayer = YES;
  btn.layer.cornerRadius = 6.0;
  btn.toolTip = tooltip;
  btn.target = target;
  btn.action = action;
  NSImage* img = [NSImage imageWithSystemSymbolName:symbol
                           accessibilityDescription:tooltip];
  if (img) {
    NSImageSymbolConfiguration* cfg =
        [NSImageSymbolConfiguration configurationWithPointSize:13
                                                        weight:NSFontWeightMedium];
    btn.image = [img imageWithSymbolConfiguration:cfg];
    btn.imagePosition = NSImageOnly;
  } else {
    btn.title = fallback;
    btn.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  }
  return btn;
}

}  // namespace

@interface CleanPdfPrintKeeper : NSObject
- (instancetype)initWithDocument:(PDFDocument*)doc;
- (void)printOperationDidRun:(NSPrintOperation*)op
                     success:(BOOL)success
                 contextInfo:(void*)contextInfo;
@end

@implementation CleanPdfPrintKeeper {
  PDFDocument* __strong _document;
  CleanPdfPrintKeeper* __strong _selfRetain;
}

- (instancetype)initWithDocument:(PDFDocument*)doc {
  if ((self = [super init])) {
    _document = doc;
    _selfRetain = self;
  }
  return self;
}

- (void)printOperationDidRun:(NSPrintOperation*)op
                     success:(BOOL)success
                 contextInfo:(void*)contextInfo {
  _document = nil;
  _selfRetain = nil;
}

@end

@implementation CleanPdfContainerView {
  NSData* __strong _pdfData;
  NSString* __strong _filename;
  PDFDocument* __strong _document;
  PDFView* __strong _pdfView;
  NSVisualEffectView* __strong _hudView;
  NSTextField* __strong _pageLabel;
  NSButton* __strong _zoomOutBtn;
  NSButton* __strong _zoomResetBtn;
  NSButton* __strong _zoomInBtn;
  NSButton* __strong _printBtn;
  NSButton* __strong _saveBtn;
  NSButton* __strong _previewBtn;

  NSString* __strong _lastFindQuery;
  NSArray<PDFSelection*>* __strong _findMatches;
  NSInteger _findIndex;
  BOOL _didInitialScrollToTop;
}

- (instancetype)initWithFrame:(NSRect)frame
                         data:(NSData*)data
                     filename:(NSString*)filename {
  if ((self = [super initWithFrame:frame])) {
    _pdfData = [data copy];
    _filename = SanitizePdfFilename(filename);
    _document = _pdfData ? [[PDFDocument alloc] initWithData:_pdfData] : nil;
    _findIndex = -1;

    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _pdfView = [[PDFView alloc] initWithFrame:self.bounds];
    _pdfView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _pdfView.autoScales = YES;
    _pdfView.displayMode = kPDFDisplaySinglePageContinuous;
    _pdfView.displaysPageBreaks = YES;
    _pdfView.displaysAsBook = NO;
    _pdfView.backgroundColor = [NSColor windowBackgroundColor];
    if (_document) {
      _pdfView.document = _document;
    }
    [self addSubview:_pdfView];

    [self buildHud];
    [self updatePageLabel];

    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(onPageOrScaleChanged:)
               name:PDFViewPageChangedNotification
             object:_pdfView];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(onPageOrScaleChanged:)
               name:PDFViewScaleChangedNotification
             object:_pdfView];
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (BOOL)isValid {
  return _document != nil;
}

- (NSString*)filename {
  return _filename;
}

- (void)buildHud {
  constexpr CGFloat kHudWidth = 376.0;
  constexpr CGFloat kHudHeight = 38.0;

  _hudView = [[NSVisualEffectView alloc]
      initWithFrame:NSMakeRect(0, 0, kHudWidth, kHudHeight)];
  _hudView.material = NSVisualEffectMaterialHUDWindow;
  _hudView.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  _hudView.state = NSVisualEffectStateActive;
  _hudView.wantsLayer = YES;
  _hudView.layer.cornerRadius = 11.0;
  _hudView.layer.masksToBounds = YES;
  _hudView.layer.borderWidth = 0.5;
  _hudView.layer.borderColor =
      [[NSColor separatorColor] colorWithAlphaComponent:0.5].CGColor;

  _pageLabel = [NSTextField labelWithString:@"Page 1 / 1"];
  _pageLabel.font =
      [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
  _pageLabel.textColor = [NSColor labelColor];
  _pageLabel.alignment = NSTextAlignmentCenter;
  _pageLabel.frame = NSMakeRect(12, 10, 96, 18);
  [_hudView addSubview:_pageLabel];

  auto add_sep = [&](CGFloat x) {
    NSBox* sep = [[NSBox alloc] initWithFrame:NSMakeRect(x, 8, 1, 22)];
    sep.boxType = NSBoxSeparator;
    [_hudView addSubview:sep];
  };

  add_sep(112);

  _zoomOutBtn = MakeHudIconButton(@"minus.magnifyingglass", @"-", @"Zoom Out",
                                  self, @selector(onZoomOut:));
  _zoomOutBtn.frame = NSMakeRect(120, 6, 28, 26);
  [_hudView addSubview:_zoomOutBtn];

  _zoomResetBtn = [[NSButton alloc] initWithFrame:NSMakeRect(150, 6, 48, 26)];
  _zoomResetBtn.bordered = NO;
  _zoomResetBtn.title = @"Fit";
  _zoomResetBtn.toolTip = @"Fit Width (⌘0)";
  _zoomResetBtn.font =
      [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
  _zoomResetBtn.target = self;
  _zoomResetBtn.action = @selector(onZoomReset:);
  [_hudView addSubview:_zoomResetBtn];

  _zoomInBtn = MakeHudIconButton(@"plus.magnifyingglass", @"+", @"Zoom In",
                                 self, @selector(onZoomIn:));
  _zoomInBtn.frame = NSMakeRect(200, 6, 28, 26);
  [_hudView addSubview:_zoomInBtn];

  add_sep(234);

  _printBtn = MakeHudIconButton(@"printer", @"Print", @"Print PDF (⌘P)", self,
                                @selector(onPrint:));
  _printBtn.frame = NSMakeRect(242, 6, 28, 26);
  [_hudView addSubview:_printBtn];

  _saveBtn = MakeHudIconButton(@"arrow.down.circle", @"Save", @"Save PDF… (⌘S)",
                               self, @selector(onSave:));
  _saveBtn.frame = NSMakeRect(274, 6, 28, 26);
  [_hudView addSubview:_saveBtn];

  _previewBtn = [[NSButton alloc] initWithFrame:NSMakeRect(306, 6, 62, 26)];
  _previewBtn.bezelStyle = NSBezelStyleTexturedRounded;
  _previewBtn.title = @"Preview";
  _previewBtn.toolTip = @"Open in macOS Preview";
  _previewBtn.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  _previewBtn.target = self;
  _previewBtn.action = @selector(onOpenInPreview:);
  [_hudView addSubview:_previewBtn];

  [self addSubview:_hudView];
}

- (void)scrollToTopOfFirstPage {
  if (!_document || _document.pageCount == 0 || !_pdfView) {
    return;
  }
  [_pdfView layoutDocumentView];
  PDFPage* firstPage = [_document pageAtIndex:0];
  if (firstPage) {
    NSRect pageBounds = [firstPage boundsForBox:_pdfView.displayBox];
    PDFDestination* topDest = [[PDFDestination alloc]
        initWithPage:firstPage
             atPoint:NSMakePoint(0, NSMaxY(pageBounds))];
    [_pdfView goToDestination:topDest];
  }
  NSView* docView = _pdfView.documentView;
  NSScrollView* scrollView = docView ? docView.enclosingScrollView : nil;
  if (scrollView) {
    NSClipView* clipView = scrollView.contentView;
    CGFloat topY = 0.0;
    if (!docView.isFlipped) {
      topY = std::max<CGFloat>(
          0.0, NSHeight(docView.frame) - NSHeight(clipView.bounds));
    }
    [clipView scrollToPoint:NSMakePoint(0.0, topY)];
    [scrollView reflectScrolledClipView:clipView];
  }
  [self updatePageLabel];
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window && !_didInitialScrollToTop) {
    _didInitialScrollToTop = YES;
    // Run on the next runloop turn after PDFView finishes its initial
    // autoScales/layoutDocumentView pass at the final window frame size.
    __weak CleanPdfContainerView* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      CleanPdfContainerView* strongSelf = weakSelf;
      if (strongSelf && strongSelf.window) {
        [strongSelf scrollToTopOfFirstPage];
      }
    });
  }
}

- (void)layout {
  [super layout];
  _pdfView.frame = self.bounds;
  if (_hudView) {
    NSSize hudSize = _hudView.frame.size;
    CGFloat x = std::max<CGFloat>(12.0, (NSWidth(self.bounds) - hudSize.width) / 2.0);
    _hudView.frame = NSMakeRect(std::round(x), 16.0, hudSize.width, hudSize.height);
  }
}

- (void)onPageOrScaleChanged:(NSNotification*)note {
  [self updatePageLabel];
}

- (void)updatePageLabel {
  NSUInteger total = _document ? _document.pageCount : 0;
  NSUInteger current = 0;
  if (_document && _pdfView.currentPage) {
    NSUInteger idx = [_document indexForPage:_pdfView.currentPage];
    if (idx != NSNotFound) {
      current = idx + 1;
    }
  }
  if (total == 0) {
    _pageLabel.stringValue = @"PDF";
  } else {
    _pageLabel.stringValue =
        [NSString stringWithFormat:@"%lu / %lu",
                                   static_cast<unsigned long>(std::max<NSUInteger>(1, current)),
                                   static_cast<unsigned long>(total)];
  }
  if (_pdfView.autoScales) {
    _zoomResetBtn.title = @"Fit";
  } else {
    int pct = static_cast<int>(std::round(_pdfView.scaleFactor * 100.0));
    _zoomResetBtn.title = [NSString stringWithFormat:@"%d%%", pct];
  }
}

- (void)zoomIn {
  _pdfView.autoScales = NO;
  [_pdfView zoomIn:nil];
  [self updatePageLabel];
}

- (void)zoomOut {
  _pdfView.autoScales = NO;
  [_pdfView zoomOut:nil];
  [self updatePageLabel];
}

- (void)resetZoom {
  _pdfView.autoScales = YES;
  [self updatePageLabel];
}

+ (void)savePdfData:(NSData*)data
    suggestedFilename:(NSString*)filename
            forWindow:(NSWindow*)window {
  if (!data || data.length == 0 || !window) {
    return;
  }
  NSSavePanel* panel = [NSSavePanel savePanel];
  panel.nameFieldStringValue = SanitizePdfFilename(filename);
  if (@available(macOS 11.0, *)) {
    panel.allowedContentTypes = @[ UTTypePDF ];
  }
  NSData* copy = [data copy];
  [panel beginSheetModalForWindow:window
                completionHandler:^(NSModalResponse result) {
                  if (result == NSModalResponseOK && panel.URL) {
                    [copy writeToURL:panel.URL atomically:YES];
                  }
                }];
}

+ (void)printPdfData:(NSData*)data
            jobTitle:(NSString*)jobTitle
           forWindow:(NSWindow*)window {
  if (!data || data.length == 0 || !window) {
    return;
  }
  PDFDocument* doc = [[PDFDocument alloc] initWithData:data];
  if (!doc) {
    return;
  }
  NSPrintInfo* printInfo = [NSPrintInfo.sharedPrintInfo copy];
  printInfo.horizontallyCentered = YES;
  printInfo.verticallyCentered = YES;
  NSPrintOperation* op = [doc printOperationForPrintInfo:printInfo
                                             scalingMode:kPDFPrintPageScaleToFit
                                              autoRotate:YES];
  if (!op) {
    return;
  }
  if (jobTitle && jobTitle.length > 0) {
    op.jobTitle = jobTitle;
  }
  CleanPdfPrintKeeper* keeper =
      [[CleanPdfPrintKeeper alloc] initWithDocument:doc];
  [op runOperationModalForWindow:window
                        delegate:keeper
                  didRunSelector:@selector(printOperationDidRun:
                                                        success:
                                                    contextInfo:)
                     contextInfo:nil];
}

- (void)savePDF {
  [CleanPdfContainerView savePdfData:_pdfData
                   suggestedFilename:_filename
                           forWindow:self.window];
}

- (void)printPDF {
  if (!_document || !self.window) {
    return;
  }
  NSPrintInfo* printInfo = [NSPrintInfo.sharedPrintInfo copy];
  printInfo.horizontallyCentered = YES;
  printInfo.verticallyCentered = YES;
  NSPrintOperation* op = [_document printOperationForPrintInfo:printInfo
                                                   scalingMode:kPDFPrintPageScaleToFit
                                                    autoRotate:YES];
  if (op) {
    if (_filename && _filename.length > 0) {
      op.jobTitle = _filename;
    }
    [op runOperationModalForWindow:self.window
                          delegate:nil
                    didRunSelector:nil
                       contextInfo:nil];
  }
}

- (void)openInPreview {
  if (!_pdfData) {
    return;
  }
  NSString* dir = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
  NSError* err = nil;
  if (![NSFileManager.defaultManager createDirectoryAtPath:dir
                               withIntermediateDirectories:YES
                                                attributes:nil
                                                     error:&err]) {
    return;
  }
  NSString* path = [dir stringByAppendingPathComponent:_filename ?: @"document.pdf"];
  if (![_pdfData writeToFile:path atomically:YES]) {
    return;
  }
  NSURL* fileURL = [NSURL fileURLWithPath:path];
  NSURL* previewURL = [NSWorkspace.sharedWorkspace
      URLForApplicationWithBundleIdentifier:@"com.apple.Preview"];
  if (previewURL) {
    NSWorkspaceOpenConfiguration* cfg =
        [NSWorkspaceOpenConfiguration configuration];
    [NSWorkspace.sharedWorkspace openURLs:@[ fileURL ]
                     withApplicationAtURL:previewURL
                            configuration:cfg
                        completionHandler:nil];
  } else {
    [NSWorkspace.sharedWorkspace openURL:fileURL];
  }
}

- (void)findText:(NSString*)query
             forward:(BOOL)forward
          newSession:(BOOL)newSession
    outActiveOrdinal:(int*)outActive
       outMatchCount:(int*)outCount {
  if (outActive) {
    *outActive = 0;
  }
  if (outCount) {
    *outCount = 0;
  }
  if (!_document || !query || query.length == 0) {
    [self clearFind];
    return;
  }

  BOOL queryChanged =
      !_lastFindQuery || ![_lastFindQuery isEqualToString:query];
  if (newSession || queryChanged || !_findMatches) {
    _lastFindQuery = [query copy];
    _findMatches = [_document findString:query
                             withOptions:NSCaseInsensitiveSearch];
    _findIndex = -1;
    for (PDFSelection* sel in _findMatches) {
      sel.color = [[NSColor systemYellowColor] colorWithAlphaComponent:0.55];
    }
    _pdfView.highlightedSelections = _findMatches;
  }

  NSInteger count = static_cast<NSInteger>(_findMatches.count);
  if (outCount) {
    *outCount = static_cast<int>(count);
  }
  if (count == 0) {
    [_pdfView clearSelection];
    return;
  }

  if (_findIndex < 0 || _findIndex >= count) {
    _findIndex = forward ? 0 : (count - 1);
  } else {
    _findIndex = forward ? ((_findIndex + 1) % count)
                         : ((_findIndex - 1 + count) % count);
  }

  PDFSelection* active = _findMatches[static_cast<NSUInteger>(_findIndex)];
  [_pdfView setCurrentSelection:active animate:YES];
  [_pdfView goToSelection:active];
  if (outActive) {
    *outActive = static_cast<int>(_findIndex + 1);
  }
}

- (void)clearFind {
  _lastFindQuery = nil;
  _findMatches = nil;
  _findIndex = -1;
  _pdfView.highlightedSelections = nil;
  [_pdfView clearSelection];
}

- (void)onZoomOut:(id)sender {
  [self zoomOut];
}

- (void)onZoomReset:(id)sender {
  [self resetZoom];
}

- (void)onZoomIn:(id)sender {
  [self zoomIn];
}

- (void)onPrint:(id)sender {
  [self printPDF];
}

- (void)onSave:(id)sender {
  [self savePDF];
}

- (void)onOpenInPreview:(id)sender {
  [self openInPreview];
}

@end
