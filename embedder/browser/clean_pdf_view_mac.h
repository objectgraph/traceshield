#ifndef CLEAN_ENGINE_BROWSER_CLEAN_PDF_VIEW_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_PDF_VIEW_MAC_H_

#import <Cocoa/Cocoa.h>

// Native macOS PDFKit container view hosted inside a TraceShield tab when
// displaying an inline PDF document. Keeps PDF bytes strictly in memory
// (zero automatic disk writes, preserving Incognito isolation) while providing
// a floating macOS HUD toolbar (page counter, zoom, Print, Save, Open in
// Preview) and full Cmd+F text search support.
@interface CleanPdfContainerView : NSView

- (instancetype)initWithFrame:(NSRect)frame
                         data:(NSData*)data
                     filename:(NSString*)filename;

@property(nonatomic, readonly) BOOL isValid;
@property(nonatomic, readonly) NSString* filename;

- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)savePDF;
- (void)printPDF;
- (void)openInPreview;

- (void)findText:(NSString*)query
             forward:(BOOL)forward
          newSession:(BOOL)newSession
    outActiveOrdinal:(int*)outActive
       outMatchCount:(int*)outCount;
- (void)clearFind;

+ (void)savePdfData:(NSData*)data
    suggestedFilename:(NSString*)filename
            forWindow:(NSWindow*)window;
+ (void)printPdfData:(NSData*)data
            jobTitle:(NSString*)jobTitle
           forWindow:(NSWindow*)window;

@end

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_PDF_VIEW_MAC_H_
