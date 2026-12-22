#ifndef CLEAN_ENGINE_BROWSER_CLEAN_WINDOW_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_WINDOW_H_

#include <stdint.h>

#include <memory>
#include <string>
#include <vector>

#include "base/containers/span.h"
#include "base/functional/callback_forward.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "base/process/kill.h"
#include "content/public/browser/web_contents_delegate.h"
#include "third_party/blink/public/mojom/favicon/favicon_url.mojom-forward.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"

namespace content {
class BrowserContext;
class NavigationEntry;
class Page;
class RenderFrameHost;
class SiteInstance;
class WebContents;
}  // namespace content

namespace clean_engine {

enum NavControl {
  kNavBack = 1,
  kNavForward = 2,
  kNavReload = 3,
  kNavStop = 4,
};

struct BlockedEntry {
  std::string resource_type;
  std::string url;
};

struct TabInfo {
  std::u16string title;
  std::string url_spec;
  bool is_active = false;
  bool is_pinned = false;
  uint64_t blocked_count = 0;
  SkBitmap favicon;
};

class CleanWindow : public content::WebContentsDelegate {
 public:
  ~CleanWindow() override;

  static void InitializePlatform();
  static void RequestShutdown();
  static void Shutdown();
  static void ShutdownPlatform();
  static void SetMainMessageLoopQuitClosure(base::OnceClosure quit_closure);
  static bool ShouldHideToolbar();

  static CleanWindow* CreateNewWindow(
      content::BrowserContext* browser_context,
      const GURL& url,
      const scoped_refptr<content::SiteInstance>& site_instance,
      const gfx::Size& initial_size);

  static CleanWindow* FromWebContents(content::WebContents* web_contents);
  static CleanWindow* KeyBrowserWindow();
  static CleanWindow* ActiveWindow();
  static CleanWindow* MostRecentWindowForProfile(bool incognito);
  static void RecordFocusedWindow(CleanWindow* window);
  static base::span<const raw_ptr<CleanWindow>> windows();

  // Tab management:
  content::WebContents* AddTab(const GURL& url,
                               const scoped_refptr<content::SiteInstance>& site_instance,
                               bool select);
  content::WebContents* AddNewBlankTab();
  void SelectTab(size_t index);
  void SelectNextTab();
  void SelectPreviousTab();
  void CloseTab(size_t index);
  void CloseActiveTab();
  void SetTabPinned(size_t index, bool pinned, bool persist = true);
  void TogglePinTab(size_t index);
  void TogglePinActiveTab();
  bool IsActiveTabPinned() const;
  void DuplicateTab(size_t index);
  CleanWindow* MoveTabToNewWindow(size_t index);
  CleanWindow* MoveActiveTabToNewWindow();
  bool MoveTabToWindow(size_t index, CleanWindow* target);
  void ReorderTab(size_t from_index, size_t to_index);
  size_t tab_count() const { return tabs_.size(); }
  size_t active_tab_index() const { return active_tab_index_; }
  bool is_incognito() const;
  content::BrowserContext* browser_context() const { return browser_context_; }
  std::vector<TabInfo> GetTabInfos() const;

  void LoadURL(const GURL& url);
  void FocusAddressBar();
  void GoBackOrForward(int offset);
  void Reload();
  void ReloadBypassingCache();
  void Stop();
  void ZoomIn();
  void ZoomOut();
  void ResetZoom();
  void Close();
  base::WeakPtr<CleanWindow> GetWeakPtr() { return weak_factory_.GetWeakPtr(); }

  // In-page & in-PDF find (Cmd+F / Cmd+G / Cmd+Shift+G / Esc):
  void ShowFindBar();
  void HideFindBar();
  void FindInPage(const std::u16string& query, bool forward, bool new_session);
  void FindNext();
  void FindPrevious();
  bool IsFindBarVisible() const;

  // Native macOS PDFKit integration:
  void OnPdfDocumentLoaded(content::WebContents* target_contents,
                           const GURL& url,
                           const std::string& filename,
                           std::string pdf_bytes);
  bool IsActiveTabPdf() const;
  void SaveActivePdf();
  void PrintActivePdf();

  // HTML5 / tab fullscreen support:
  bool IsTabFullscreen() const { return fullscreen_web_contents_ != nullptr; }
  void ExitTabFullscreen();
  void OnWindowExitedFullscreen();

  // Local bookmarks:
  void ToggleBookmarkForActiveTab();
  bool IsActiveTabBookmarked() const;
  void ToggleBookmarksBar();
  void OpenBookmark(size_t index, bool new_tab);
  void RemoveBookmark(size_t index);
  void OnBookmarksChanged();
  void OnDownloadsChanged();
  void OnSettingsChanged();

  void ActionPerformed(int control);
  void URLEntered(const std::string& input);

  // Shield / Adblock UI state & actions:
  void OnRequestBlocked(content::WebContents* target_contents,
                        const GURL& url,
                        const std::string& resource_type);
  uint64_t page_blocked_count() const;
  const std::vector<BlockedEntry>& blocked_entries() const;
  std::string CurrentHost() const;
  bool IsShieldActiveForCurrentSite() const;
  bool IsSitePaused() const;
  bool IsGlobalShieldEnabled() const;
  uint64_t TotalBlockedCount() const;
  uint64_t LoadedRuleCount() const;
  void SetSiteShieldEnabled(bool enabled);
  void SetGlobalShieldEnabled(bool enabled);
  bool IsSiteMicrophoneAllowed() const;
  bool IsSiteCameraAllowed() const;
  void SetSiteMicrophoneAllowed(bool allowed);
  void SetSiteCameraAllowed(bool allowed);
  void OnSitePermissionsChanged();
  void ClearCurrentSiteData();
  void ClearAllBrowsingData();
  static void ClearSiteDataForContext(content::BrowserContext* browser_context,
                                      const std::string& host_or_site,
                                      base::OnceClosure on_done);
  static void ClearAllDataForContext(content::BrowserContext* browser_context,
                                     base::OnceClosure on_done);

  content::WebContents* web_contents() const;

  // content::WebContentsDelegate:
  content::WebContents* OpenURLFromTab(
      content::WebContents* source,
      const content::OpenURLParams& params,
      base::OnceCallback<void(content::NavigationHandle&)>
          navigation_handle_callback) override;
  content::WebContents* AddNewContents(
      content::WebContents* source,
      std::unique_ptr<content::WebContents> new_contents,
      const GURL& target_url,
      WindowOpenDisposition disposition,
      const blink::mojom::WindowFeatures& window_features,
      bool user_gesture,
      bool* was_blocked) override;
  void LoadingStateChanged(content::WebContents* source,
                           bool should_show_loading_ui) override;
  void CloseContents(content::WebContents* source) override;
  void NavigationStateChanged(content::WebContents* source,
                              content::InvalidateTypes changed_flags) override;
  bool HandleContextMenu(content::RenderFrameHost& render_frame_host,
                         const content::ContextMenuParams& params) override;
  content::KeyboardEventProcessingResult PreHandleKeyboardEvent(
      content::WebContents* source,
      const input::NativeWebKeyboardEvent& event) override;
  bool HandleKeyboardEvent(
      content::WebContents* source,
      const input::NativeWebKeyboardEvent& event) override;
  void ActivateContents(content::WebContents* contents) override;
  bool ShouldAllowRunningInsecureContent(content::WebContents* web_contents,
                                         bool allowed_per_prefs,
                                         const url::Origin& origin,
                                         const GURL& resource_url) override;
  bool CheckMediaAccessPermission(content::RenderFrameHost* render_frame_host,
                                  const url::Origin& security_origin,
                                  blink::mojom::MediaStreamType type) override;
  void RequestMediaAccessPermission(
      content::WebContents* web_contents,
      const content::MediaStreamRequest& request,
      content::MediaResponseCallback callback) override;
  bool CanEnterFullscreenModeForTab(
      content::RenderFrameHost* requesting_frame) override;
  void EnterFullscreenModeForTab(
      content::RenderFrameHost* requesting_frame,
      const blink::mojom::FullscreenOptions& options) override;
  void ExitFullscreenModeForTab(content::WebContents* web_contents) override;
  bool IsFullscreenForTabOrPending(
      const content::WebContents* web_contents) override;

 private:
  class TabObserver;
  struct TabEntry;

  explicit CleanWindow(content::BrowserContext* browser_context);

  static CleanWindow* CreateFromWebContents(
      std::unique_ptr<content::WebContents> web_contents,
      const gfx::Size& initial_size);

  content::WebContents* AddTabFromWebContents(
      std::unique_ptr<content::WebContents> web_contents,
      bool select);
  std::unique_ptr<TabEntry> DetachTabEntry(size_t index);
  void AttachTabEntry(std::unique_ptr<TabEntry> entry, bool select);
  TabEntry* FindTab(content::WebContents* web_contents) const;
  std::optional<size_t> FindTabIndex(content::WebContents* web_contents) const;
  TabEntry* ActiveTab() const;

  void OnTabTitleChanged(content::WebContents* web_contents,
                         content::NavigationEntry* entry);
  void OnTabPrimaryPageChanged(content::WebContents* web_contents,
                               content::Page& page);
  void OnTabDOMContentLoaded(content::WebContents* web_contents,
                             content::RenderFrameHost* render_frame_host);
  void OnTabFindReply(content::WebContents* web_contents,
                      int request_id,
                      int number_of_matches,
                      int active_match_ordinal,
                      bool final_update);
  void OnTabFaviconURLUpdated(
      content::WebContents* web_contents,
      const std::vector<blink::mojom::FaviconURLPtr>& candidates);
  void OnTabRenderProcessGone(content::WebContents* web_contents,
                              base::TerminationStatus status);
  void RequestFaviconDownload(content::WebContents* web_contents,
                              const GURL& icon_url);
  void OnTabFaviconDownloaded(base::WeakPtr<content::WebContents> web_contents,
                              int id,
                              int http_status_code,
                              const GURL& image_url,
                              const std::vector<SkBitmap>& bitmaps,
                              const std::vector<gfx::Size>& sizes);
  void PersistPinnedTabs() const;

  void UpdateNavigationControls();
  void SyncActiveTabUI();
  void SyncActiveFindBarUI();
  bool TryLoadLocalPdf(content::WebContents* wc, const GURL& url);
  void ExportWebContentsToPdf(content::WebContents* wc, bool for_print);
  void ResetTabBlockedStats(TabEntry* tab);

  // Platform macOS hooks (implemented in clean_window_mac.mm):
  static void PlatformInit();
  static void PlatformShutdown();
  static CleanWindow* PlatformKeyBrowserWindow();
  static CleanWindow* PlatformActiveWindow();
  void PlatformCreateWindow(const gfx::Size& initial_size);
  gfx::Size PlatformContentSize() const;
  void PlatformAttachTabView(content::WebContents* web_contents, bool visible);
  void PlatformDetachTabView(content::WebContents* web_contents);
  void PlatformSetTabViewVisible(content::WebContents* web_contents,
                                 bool visible);
  void PlatformUpdateTabStrip();
  void PlatformFocusURLBar();
  bool PlatformIsURLBarFocused() const;
  void PlatformFocusWebContents(content::WebContents* web_contents);
  void PlatformSetURL(const GURL& url);
  void PlatformSetTitle(const std::u16string& title);
  void PlatformEnableControl(NavControl control, bool enabled);
  void PlatformUpdateShieldUI();
  void PlatformUpdateBookmarksUI();
  void PlatformUpdateDownloadsUI();
  void PlatformUpdateSettingsUI();
  void PlatformUpdateFindBar(bool visible,
                             const std::u16string& query,
                             int active_ordinal,
                             int match_count,
                             bool has_query);
  void PlatformFocusFindBar();
  bool PlatformSetTabPdf(content::WebContents* web_contents,
                         const std::string& filename,
                         const std::string& pdf_bytes);
  void PlatformClearTabPdf(content::WebContents* web_contents);
  void PlatformFindInPdf(content::WebContents* web_contents,
                         const std::u16string& query,
                         bool forward,
                         bool new_session,
                         int* out_active,
                         int* out_count);
  void PlatformClearFindInPdf(content::WebContents* web_contents);
  void PlatformZoomPdf(content::WebContents* web_contents, int delta);
  void PlatformSavePdf(content::WebContents* web_contents);
  void PlatformPrintPdf(content::WebContents* web_contents);
  void PlatformSavePdfBytes(const std::string& filename,
                            const std::string& pdf_bytes);
  void PlatformPrintPdfBytes(const std::string& filename,
                             const std::string& pdf_bytes);
  void PlatformSetTabFullscreen(bool fullscreen);
  void PlatformActivate(content::WebContents* contents);
  void PlatformPositionNearWindow(CleanWindow* reference_window);
  bool PlatformPreHandleKeyboardEvent(
      const input::NativeWebKeyboardEvent& event);
  bool PlatformHandleKeyboardEvent(const input::NativeWebKeyboardEvent& event);
  bool PlatformHandleContextMenu(content::RenderFrameHost& render_frame_host,
                                 const content::ContextMenuParams& params);
  bool PlatformCloseWindow();
  void PlatformCleanUp();

  raw_ptr<content::BrowserContext> browser_context_;
  std::vector<std::unique_ptr<TabEntry>> tabs_;
  size_t active_tab_index_ = 0;
  raw_ptr<content::WebContents, DanglingUntriaged> fullscreen_web_contents_ =
      nullptr;
  base::WeakPtrFactory<CleanWindow> weak_factory_{this};
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_WINDOW_H_
