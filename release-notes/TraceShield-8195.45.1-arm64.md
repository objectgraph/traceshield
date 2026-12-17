### What's New in TraceShield 160.0.8195.45

- **Chromium Stable `160.0.8195.45`:** Updated to the latest upstream Chromium 160 security release (0 patches, 0 Google hooks, 0 PDFium).
- **In-Page & In-PDF Find (`⌘F`):** Added a native macOS floating Find Bar (`⌘F`, `⌘G` / `Return` Next, `⇧⌘G` / `⇧Return` Previous, `Esc` dismiss, live match count) that searches across both web pages and inline PDFs.
- **Native macOS PDF Viewer (`PDFKit`):** Remote HTTP/HTTPS PDFs and local `.pdf` files open inline inside tabs using macOS `PDFKit`, held 100% in memory (Incognito-safe, zero automatic disk writes) with a floating HUD toolbar (page indicator, zoom `−`/`Fit`/`+`, **Print…** `⌘P`, **Save…** `⌘S`, and **Open in Preview**).
- **Web Page Print (`⌘P`) & Save as PDF (`⌘S`):** Print or export any web page as a selectable vector PDF via Chromium's Skia print pipeline and native macOS `NSPrintOperation` / `NSSavePanel` dialogs — with zero PDFium attack surface.
- **Adblock Engine & Filter Refresh:** Updated `adblock-rust` to `0.13.7` and refreshed all 12 bundled filter lists (`784,041` rules and `261` scriptlet/surrogate resources).
