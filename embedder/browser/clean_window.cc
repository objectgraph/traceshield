#include "traceshield/browser/clean_window.h"

#include <algorithm>
#include <optional>
#include <utility>
#include <vector>

#include "base/check.h"
#include "base/command_line.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/callback.h"
#include "base/functional/callback_helpers.h"
#include "base/logging.h"
#include "base/memory/ref_counted_memory.h"
#include "base/no_destructor.h"
#include "base/run_loop.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "components/printing/browser/headless/headless_print_manager.h"
#include "components/printing/browser/print_manager_utils.h"
#include "components/printing/browser/print_to_pdf/pdf_print_result.h"
#include "components/printing/browser/print_to_pdf/pdf_print_utils.h"
#include "mojo/public/cpp/bindings/associated_remote.h"
#include "third_party/blink/public/common/associated_interfaces/associated_interface_provider.h"
#include "traceshield/adblock/clean_adblock_manager.h"
#include "traceshield/common/clean_adblock.mojom.h"
#include "traceshield/browser/clean_bookmarks.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/browser/clean_media_mac.h"
#include "traceshield/browser/clean_pinned_tabs.h"
#include "traceshield/browser/clean_settings.h"
#include "traceshield/browser/clean_settings_mac.h"
#include "traceshield/browser/clean_site_permissions.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browsing_data_filter_builder.h"
#include "content/public/browser/browsing_data_remover.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/keyboard_event_processing_result.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/page.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/renderer_preferences_util.h"
#include "content/public/browser/site_instance.h"
#include "content/public/browser/weak_document_ptr.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/common/stop_find_action.h"
#include "content/public/common/url_constants.h"
#include "net/base/filename_util.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/http/http_response_headers.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "third_party/blink/public/common/renderer_preferences/renderer_preferences.h"
#include "third_party/blink/public/common/user_agent/user_agent_metadata.h"
#include "third_party/blink/public/mojom/favicon/favicon_url.mojom.h"
#include "third_party/blink/public/mojom/frame/find_in_page.mojom.h"
#include "third_party/blink/public/mojom/peerconnection/webrtc_ip_handling_policy.mojom-shared.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"

namespace clean_engine {

namespace {

constexpr int kDefaultWindowWidth = 1200;
constexpr int kDefaultWindowHeight = 800;
constexpr size_t kMaxBlockedEntriesPerPage = 60;

base::OnceClosure* g_quit_closure = nullptr;
std::vector<raw_ptr<CleanWindow>>* g_windows = nullptr;
std::vector<raw_ptr<CleanWindow>>* g_focus_order = nullptr;
bool g_shutdown_requested = false;
bool g_shutdown_completed = false;

bool IsBlockedScheme(const GURL& url) {
  if (!url.is_valid()) {
    return false;
  }
  if (url.SchemeIs("view-source")) {
    return IsBlockedScheme(GURL(url.GetContent()));
  }
  return url.SchemeIs("devtools") || url.SchemeIs("chrome-devtools") ||
         url.SchemeIs("chrome") || url.SchemeIs("chrome-untrusted") ||
         url.SchemeIs("javascript");
}

void RunQuitClosure() {
  if (!g_quit_closure) {
    return;
  }
  base::OnceClosure closure = std::move(*g_quit_closure);
  delete g_quit_closure;
  g_quit_closure = nullptr;
  std::move(closure).Run();
}

constexpr uint64_t kAllClearableDataTypes =
    content::BrowsingDataRemover::DATA_TYPE_COOKIES |
    content::BrowsingDataRemover::DATA_TYPE_CACHE |
    content::BrowsingDataRemover::DATA_TYPE_DOM_STORAGE |
    content::BrowsingDataRemover::DATA_TYPE_MEDIA_LICENSES |
    content::BrowsingDataRemover::DATA_TYPE_PRIVACY_SANDBOX |
    content::BrowsingDataRemover::DATA_TYPE_DEVICE_BOUND_SESSIONS |
    content::BrowsingDataRemover::DATA_TYPE_PREFETCH_CACHE |
    content::BrowsingDataRemover::DATA_TYPE_PRERENDER_CACHE |
    content::BrowsingDataRemover::DATA_TYPE_DECLARATIVE_PERFORMANCE_OBSERVER;

constexpr uint64_t kAllOriginTypes =
    content::BrowsingDataRemover::ORIGIN_TYPE_UNPROTECTED_WEB |
    content::BrowsingDataRemover::ORIGIN_TYPE_PROTECTED_WEB;

class SelfDeletingRemovalObserver
    : public content::BrowsingDataRemover::Observer {
 public:
  SelfDeletingRemovalObserver(content::BrowsingDataRemover* remover,
                              base::OnceClosure callback)
      : remover_(remover), callback_(std::move(callback)) {
    remover_->AddObserver(this);
  }

  ~SelfDeletingRemovalObserver() override {
    if (remover_) {
      remover_->RemoveObserver(this);
    }
  }

  void OnBrowsingDataRemoverDone(uint64_t failed_data_types) override {
    base::OnceClosure cb = std::move(callback_);
    delete this;
    if (cb) {
      std::move(cb).Run();
    }
  }

 private:
  raw_ptr<content::BrowsingDataRemover> remover_;
  base::OnceClosure callback_;
};

}  // namespace

constexpr char kGoogleAuthCompatUA[] =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:146.0) "
    "Gecko/20100101 Firefox/146.0";

bool NeedsGoogleAuthUAQuirk(const GURL& url) {
  if (!url.is_valid()) {
    return false;
  }
  const std::string_view host = url.host();
  if (host == "accounts.google.com") {
    return true;
  }
  if ((host == "www.youtube.com" || host == "youtube.com") &&
      url.path().starts_with("/signin")) {
    return true;
  }
  return false;
}

class CleanWindow::TabObserver : public content::WebContentsObserver {
 public:
  TabObserver(CleanWindow* owner, content::WebContents* web_contents)
      : content::WebContentsObserver(web_contents), owner_(owner) {}

  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (!handle->IsInPrimaryMainFrame() || handle->IsSameDocument()) {
      return;
    }
    if (NeedsGoogleAuthUAQuirk(handle->GetURL())) {
      web_contents()->SetUserAgentOverride(
          blink::UserAgentOverride::UserAgentOnly(kGoogleAuthCompatUA),
          /*override_in_new_tabs=*/false);
      handle->SetIsOverridingUserAgent(true);
      using_google_ua_quirk_ = true;
    } else if (using_google_ua_quirk_) {
      web_contents()->SetUserAgentOverride(blink::UserAgentOverride(),
                                           /*override_in_new_tabs=*/false);
      handle->SetIsOverridingUserAgent(false);
      using_google_ua_quirk_ = false;
    }
  }

  void ReadyToCommitNavigation(content::NavigationHandle* handle) override {
    if (handle->IsSameDocument()) {
      return;
    }
    content::RenderFrameHost* rfh = handle->GetRenderFrameHost();
    if (!rfh) {
      return;
    }

    const GURL& nav_url = handle->GetURL();
    CleanAdblockManager::CosmeticResources res;
    std::string target_spec;
    if (!handle->IsErrorPage() && nav_url.is_valid() &&
        nav_url.SchemeIsHTTPOrHTTPS()) {
      target_spec = nav_url.spec();
      // Respect per-site Shield pause on the top-level document for both main
      // frames and subframes.
      GURL top_url = handle->IsInPrimaryMainFrame()
                         ? nav_url
                         : rfh->GetOutermostMainFrame()->GetLastCommittedURL();
      if (!top_url.is_valid()) {
        top_url = nav_url;
      }
      // A Cloudflare interstitial uses the requested site's URL. Its DOM
      // must not receive the site's CSS, scriptlets or procedural filters.
      // Send empty resources for this commit only, leaving network rules on.
      const auto* headers = handle->GetResponseHeaders();
      const bool is_challenge =
          (headers && headers->HasHeaderValue("cf-mitigated", "challenge")) ||
          (nav_url.SchemeIs("https") &&
           nav_url.host() == "challenges.cloudflare.com");
      if (!is_challenge && CleanAdblockManager::Get()->IsActiveForUrl(top_url)) {
        res = CleanAdblockManager::Get()->GetCosmeticResources(nav_url);
      }
    }

    mojo::AssociatedRemote<mojom::CleanAdblockRenderer> renderer;
    rfh->GetRemoteAssociatedInterfaces()->GetInterface(&renderer);
    renderer->SetPageResources(target_spec, res.hide_css, res.injected_script,
                               res.procedural_json);
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (!handle->IsInPrimaryMainFrame() || !handle->HasCommitted() ||
        handle->IsSameDocument()) {
      return;
    }
    if (handle->GetURL().host() == "accounts.google.com") {
      if (!using_google_ua_quirk_) {
        using_google_ua_quirk_ = true;
        web_contents()->SetUserAgentOverride(
            blink::UserAgentOverride::UserAgentOnly(kGoogleAuthCompatUA),
            /*override_in_new_tabs=*/false);
        web_contents()->GetController().Reload(content::ReloadType::NORMAL,
                                               false);
      }
    } else if (using_google_ua_quirk_) {
      web_contents()->SetUserAgentOverride(blink::UserAgentOverride(),
                                           /*override_in_new_tabs=*/false);
      using_google_ua_quirk_ = false;
    }
  }

  void TitleWasSet(content::NavigationEntry* entry) override {
    owner_->OnTabTitleChanged(web_contents(), entry);
  }

  void PrimaryPageChanged(content::Page& page) override {
    owner_->OnTabPrimaryPageChanged(web_contents(), page);
  }

  void DOMContentLoaded(content::RenderFrameHost* render_frame_host) override {
    owner_->OnTabDOMContentLoaded(web_contents(), render_frame_host);
  }

  void DidReceiveFindReply(int request_id,
                           int number_of_matches,
                           const gfx::Rect& selection_rect,
                           int active_match_ordinal,
                           bool final_update) override {
    owner_->OnTabFindReply(web_contents(), request_id, number_of_matches,
                           active_match_ordinal, final_update);
  }

  void DidUpdateFaviconURL(
      content::RenderFrameHost* render_frame_host,
      const std::vector<blink::mojom::FaviconURLPtr>& candidates,
      blink::mojom::FaviconUpdateReason reason) override {
    if (render_frame_host && render_frame_host->IsInPrimaryMainFrame()) {
      owner_->OnTabFaviconURLUpdated(web_contents(), candidates);
    }
  }

  void PrimaryMainFrameRenderProcessGone(
      base::TerminationStatus status) override {
    owner_->OnTabRenderProcessGone(web_contents(), status);
  }

 private:
  raw_ptr<CleanWindow> owner_;
  bool using_google_ua_quirk_ = false;
};

struct CleanWindow::TabEntry {
  std::unique_ptr<content::WebContents> web_contents;
  std::unique_ptr<TabObserver> observer;
  uint64_t blocked_count = 0;
  std::vector<BlockedEntry> blocked_entries;
  std::u16string title;
  bool is_pinned = false;
  std::string last_favicon_host;
  GURL favicon_url;
  SkBitmap favicon;

  // Per-tab find bar state:
  bool find_bar_visible = false;
  std::u16string find_query;
  int find_request_id = 0;
  int find_match_count = 0;
  int find_active_ordinal = 0;
  bool find_final_update = false;

  // Per-tab native macOS PDFKit state (kept strictly in memory for Incognito):
  GURL pdf_url;
  std::string pdf_filename;
  std::string pdf_bytes;
  bool has_pdf() const { return !pdf_bytes.empty(); }
};

CleanWindow::CleanWindow(content::BrowserContext* browser_context)
    : browser_context_(browser_context) {
  if (!g_windows) {
    g_windows = new std::vector<raw_ptr<CleanWindow>>();
  }
  g_windows->push_back(this);
  if (!g_focus_order) {
    g_focus_order = new std::vector<raw_ptr<CleanWindow>>();
  }
  g_focus_order->push_back(this);
}

CleanWindow::~CleanWindow() {
  const bool was_incognito = is_incognito();
  fullscreen_web_contents_ = nullptr;
  for (auto& tab : tabs_) {
    if (tab && tab->web_contents) {
      PlatformDetachTabView(tab->web_contents.get());
      tab->observer.reset();
      tab->web_contents->SetDelegate(nullptr);
    }
  }
  tabs_.clear();

  PlatformCleanUp();

  if (g_focus_order) {
    std::erase(*g_focus_order, this);
    if (g_focus_order->empty()) {
      delete g_focus_order;
      g_focus_order = nullptr;
    }
  }

  CHECK(g_windows);
  std::erase(*g_windows, this);
  if (g_windows->empty()) {
    delete g_windows;
    g_windows = nullptr;
  }

  if (was_incognito) {
    if (auto* client = CleanContentBrowserClient::Get()) {
      client->MaybeDestroyOffTheRecordContext();
    }
  }

  if (windows().empty()) {
    RunQuitClosure();
  }
}

bool CleanWindow::is_incognito() const {
  return browser_context_ && browser_context_->IsOffTheRecord();
}

// static
void CleanWindow::InitializePlatform() {
  PlatformInit();
}

// static
void CleanWindow::RequestShutdown() {
  if (g_shutdown_requested) {
    return;
  }
  g_shutdown_requested = true;

  // Snapshot open windows via WeakPtr so closing each window (which mutates
  // g_windows) can never infinite-loop or dereference an already-freed window.
  std::vector<base::WeakPtr<CleanWindow>> snapshot;
  for (CleanWindow* win : windows()) {
    if (win) {
      snapshot.push_back(win->GetWeakPtr());
    }
  }
  for (const base::WeakPtr<CleanWindow>& win : snapshot) {
    if (win) {
      win->Close();
    }
  }
  RunQuitClosure();
}

// static
void CleanWindow::Shutdown() {
  if (g_shutdown_completed) {
    return;
  }
  g_shutdown_completed = true;

  RequestShutdown();

  for (auto it = content::RenderProcessHost::AllHostsIterator(); !it.IsAtEnd();
       it.Advance()) {
    it.GetCurrentValue()->DisableRefCounts();
  }
  RunQuitClosure();
  base::RunLoop().RunUntilIdle();
}

// static
void CleanWindow::ShutdownPlatform() {
  PlatformShutdown();
}

// static
void CleanWindow::SetMainMessageLoopQuitClosure(
    base::OnceClosure quit_closure) {
  delete g_quit_closure;
  g_quit_closure =
      quit_closure ? new base::OnceClosure(std::move(quit_closure)) : nullptr;
}

// static
bool CleanWindow::ShouldHideToolbar() {
  return base::CommandLine::ForCurrentProcess()->HasSwitch("hide-toolbar");
}

// static
base::span<const raw_ptr<CleanWindow>> CleanWindow::windows() {
  if (!g_windows) {
    return {};
  }
  return *g_windows;
}

// static
CleanWindow* CleanWindow::FromWebContents(content::WebContents* web_contents) {
  if (!web_contents) {
    return nullptr;
  }
  for (CleanWindow* win : windows()) {
    if (win->FindTab(web_contents)) {
      return win;
    }
  }
  return nullptr;
}

// static
CleanWindow* CleanWindow::KeyBrowserWindow() {
  return PlatformKeyBrowserWindow();
}

// static
void CleanWindow::RecordFocusedWindow(CleanWindow* window) {
  if (!window || !g_windows) {
    return;
  }
  if (std::find(g_windows->begin(), g_windows->end(), window) ==
      g_windows->end()) {
    return;
  }
  if (!g_focus_order) {
    g_focus_order = new std::vector<raw_ptr<CleanWindow>>();
  }
  std::erase(*g_focus_order, window);
  g_focus_order->push_back(window);
}

// static
CleanWindow* CleanWindow::MostRecentWindowForProfile(bool incognito) {
  if (g_focus_order) {
    for (auto it = g_focus_order->rbegin(); it != g_focus_order->rend(); ++it) {
      if (*it && (*it)->is_incognito() == incognito) {
        return it->get();
      }
    }
  }
  auto wins = windows();
  for (auto it = wins.rbegin(); it != wins.rend(); ++it) {
    if (*it && (*it)->is_incognito() == incognito) {
      return it->get();
    }
  }
  return nullptr;
}

// static
CleanWindow* CleanWindow::ActiveWindow() {
  if (CleanWindow* win = PlatformActiveWindow()) {
    return win;
  }
  if (g_focus_order && !g_focus_order->empty()) {
    return g_focus_order->back().get();
  }
  auto wins = windows();
  return wins.empty() ? nullptr : wins.back().get();
}

// static
CleanWindow* CleanWindow::CreateFromWebContents(
    std::unique_ptr<content::WebContents> web_contents,
    const gfx::Size& initial_size) {
  gfx::Size size = initial_size.IsEmpty()
                       ? gfx::Size(kDefaultWindowWidth, kDefaultWindowHeight)
                       : initial_size;
  CleanWindow* win = new CleanWindow(web_contents->GetBrowserContext());
  win->PlatformCreateWindow(size);
  win->AddTabFromWebContents(std::move(web_contents), /*select=*/true);
  return win;
}

// static
CleanWindow* CleanWindow::CreateNewWindow(
    content::BrowserContext* browser_context,
    const GURL& url,
    const scoped_refptr<content::SiteInstance>& site_instance,
    const gfx::Size& initial_size) {
  content::WebContents::CreateParams create_params(browser_context,
                                                   site_instance);
  std::unique_ptr<content::WebContents> web_contents =
      content::WebContents::Create(create_params);
  CleanWindow* win =
      CreateFromWebContents(std::move(web_contents), initial_size);
  if (url.is_valid() && !IsBlockedScheme(url)) {
    win->LoadURL(url);
  }
  return win;
}

content::WebContents* CleanWindow::AddTabFromWebContents(
    std::unique_ptr<content::WebContents> web_contents,
    bool select) {
  web_contents->SetDelegate(this);
  headless::HeadlessPrintManager::CreateForWebContents(web_contents.get());
  printing::CreateCompositeClientIfNeeded(
      web_contents.get(), CleanContentBrowserClient::Get()->GetUserAgent());
  auto* renderer_prefs = web_contents->GetMutableRendererPrefs();
  content::UpdateFontRendererPreferencesFromSystemSettings(renderer_prefs);
  renderer_prefs->accept_languages =
      CleanContentBrowserClient::Get()->GetAcceptLangs(web_contents->GetBrowserContext());
  // Keep local/LAN/secondary interfaces hidden from WebRTC fingerprinting
  // while still letting voice & video calls (Teams, Zoom, Meet) use UDP.
  renderer_prefs->webrtc_ip_handling_policy =
      blink::mojom::WebRtcIpHandlingPolicy::kDefaultPublicInterfaceOnly;
  web_contents->SyncRendererPrefs();

  auto entry = std::make_unique<TabEntry>();
  content::WebContents* raw_wc = web_contents.get();
  entry->observer = std::make_unique<TabObserver>(this, raw_wc);
  entry->title = raw_wc->GetTitle();
  entry->web_contents = std::move(web_contents);

  const size_t new_index = tabs_.size();
  tabs_.push_back(std::move(entry));

  const bool should_show = select || tabs_.size() == 1;
  PlatformAttachTabView(raw_wc, should_show);

  if (should_show) {
    SelectTab(new_index);
  } else {
    raw_wc->WasHidden();
    PlatformUpdateTabStrip();
  }
  return raw_wc;
}

content::WebContents* CleanWindow::AddTab(
    const GURL& url,
    const scoped_refptr<content::SiteInstance>& site_instance,
    bool select) {
  content::WebContents::CreateParams create_params(browser_context_,
                                                   site_instance);
  std::unique_ptr<content::WebContents> wc =
      content::WebContents::Create(create_params);
  content::WebContents* raw_wc = AddTabFromWebContents(std::move(wc), select);
  if (url.is_valid() && !IsBlockedScheme(url)) {
    if (TryLoadLocalPdf(raw_wc, url)) {
      return raw_wc;
    }
    content::NavigationController::LoadURLParams params(url);
    params.transition_type = ui::PageTransitionFromInt(
        ui::PAGE_TRANSITION_TYPED | ui::PAGE_TRANSITION_FROM_ADDRESS_BAR);
    raw_wc->GetController().LoadURLWithParams(params);
    if (select) {
      PlatformFocusWebContents(raw_wc);
    }
  }
  return raw_wc;
}

content::WebContents* CleanWindow::AddNewBlankTab() {
  if (!is_incognito()) {
    const std::string homepage = CleanSettings::Get()->GetHomepageURL();
    if (!homepage.empty()) {
      GURL url(homepage);
      if (url.is_valid() && url.SchemeIsHTTPOrHTTPS()) {
        return AddTab(url, nullptr, /*select=*/true);
      }
    }
  }
  content::WebContents* wc = AddTab(GURL(), nullptr, /*select=*/true);
  PlatformSetURL(GURL());
  PlatformFocusURLBar();
  return wc;
}

void CleanWindow::SelectTab(size_t index) {
  if (index >= tabs_.size()) {
    return;
  }
  if (fullscreen_web_contents_ &&
      tabs_[index]->web_contents.get() != fullscreen_web_contents_.get()) {
    ExitTabFullscreen();
  }
  active_tab_index_ = index;
  for (size_t i = 0; i < tabs_.size(); ++i) {
    if (i == index) {
      continue;
    }
    content::WebContents* wc = tabs_[i]->web_contents.get();
    PlatformSetTabViewVisible(wc, false);
    wc->WasHidden();
  }
  content::WebContents* active_wc = tabs_[index]->web_contents.get();
  PlatformSetTabViewVisible(active_wc, true);
  active_wc->WasShown();
  SyncActiveTabUI();
  PlatformFocusWebContents(active_wc);
}

void CleanWindow::SelectNextTab() {
  if (tabs_.size() > 1) {
    SelectTab((active_tab_index_ + 1) % tabs_.size());
  }
}

void CleanWindow::SelectPreviousTab() {
  if (tabs_.size() > 1) {
    SelectTab((active_tab_index_ + tabs_.size() - 1) % tabs_.size());
  }
}

void CleanWindow::CloseTab(size_t index) {
  if (index >= tabs_.size()) {
    return;
  }
  if (tabs_.size() == 1) {
    Close();
    return;
  }

  const bool was_pinned = tabs_[index]->is_pinned;
  std::unique_ptr<TabEntry> closing = std::move(tabs_[index]);
  tabs_.erase(tabs_.begin() + static_cast<ptrdiff_t>(index));

  if (closing && closing->web_contents) {
    if (closing->web_contents.get() == fullscreen_web_contents_.get()) {
      fullscreen_web_contents_ = nullptr;
      PlatformSetTabFullscreen(false);
    }
    PlatformDetachTabView(closing->web_contents.get());
    closing->observer.reset();
    closing->web_contents->SetDelegate(nullptr);
    closing->web_contents.reset();
  }

  if (was_pinned) {
    PersistPinnedTabs();
  }

  if (active_tab_index_ >= tabs_.size()) {
    active_tab_index_ = tabs_.size() - 1;
  } else if (index < active_tab_index_) {
    --active_tab_index_;
  }
  SelectTab(active_tab_index_);
}

void CleanWindow::CloseActiveTab() {
  CloseTab(active_tab_index_);
}

void CleanWindow::SetTabPinned(size_t index, bool pinned, bool persist) {
  if (index >= tabs_.size() || tabs_[index]->is_pinned == pinned) {
    return;
  }

  TabEntry* active_ptr = ActiveTab();
  std::unique_ptr<TabEntry> entry = std::move(tabs_[index]);
  tabs_.erase(tabs_.begin() + static_cast<ptrdiff_t>(index));
  entry->is_pinned = pinned;

  // Keep all pinned tabs grouped at [0 .. pinned_count - 1].
  size_t insert_pos = 0;
  while (insert_pos < tabs_.size() && tabs_[insert_pos]->is_pinned) {
    ++insert_pos;
  }
  tabs_.insert(tabs_.begin() + static_cast<ptrdiff_t>(insert_pos),
               std::move(entry));

  for (size_t i = 0; i < tabs_.size(); ++i) {
    if (tabs_[i].get() == active_ptr) {
      active_tab_index_ = i;
      break;
    }
  }

  if (persist) {
    PersistPinnedTabs();
  }
  PlatformUpdateTabStrip();
}

void CleanWindow::TogglePinTab(size_t index) {
  if (index >= tabs_.size()) {
    return;
  }
  SetTabPinned(index, !tabs_[index]->is_pinned, /*persist=*/true);
}

void CleanWindow::TogglePinActiveTab() {
  TogglePinTab(active_tab_index_);
}

bool CleanWindow::IsActiveTabPinned() const {
  TabEntry* tab = ActiveTab();
  return tab && tab->is_pinned;
}

void CleanWindow::DuplicateTab(size_t index) {
  if (index >= tabs_.size() || !tabs_[index]->web_contents) {
    return;
  }
  const GURL& url = tabs_[index]->web_contents->GetVisibleURL();
  AddTab(url.is_valid() ? url : GURL(url::kAboutBlankURL), nullptr,
         /*select=*/true);
}

std::unique_ptr<CleanWindow::TabEntry> CleanWindow::DetachTabEntry(
    size_t index) {
  if (index >= tabs_.size()) {
    return nullptr;
  }
  const bool was_pinned = tabs_[index]->is_pinned;
  std::unique_ptr<TabEntry> entry = std::move(tabs_[index]);
  tabs_.erase(tabs_.begin() + static_cast<ptrdiff_t>(index));

  if (entry && entry->web_contents) {
    if (entry->web_contents.get() == fullscreen_web_contents_.get()) {
      fullscreen_web_contents_ = nullptr;
      PlatformSetTabFullscreen(false);
    }
    PlatformDetachTabView(entry->web_contents.get());
    entry->observer.reset();
    entry->web_contents->SetDelegate(nullptr);
  }

  if (was_pinned) {
    PersistPinnedTabs();
  }

  if (!tabs_.empty()) {
    if (active_tab_index_ >= tabs_.size()) {
      active_tab_index_ = tabs_.size() - 1;
    } else if (index < active_tab_index_) {
      --active_tab_index_;
    }
    SelectTab(active_tab_index_);
  }
  return entry;
}

void CleanWindow::AttachTabEntry(std::unique_ptr<TabEntry> entry, bool select) {
  if (!entry || !entry->web_contents) {
    return;
  }
  content::WebContents* raw_wc = entry->web_contents.get();
  raw_wc->SetDelegate(this);
  entry->observer = std::make_unique<TabObserver>(this, raw_wc);
  entry->is_pinned = false;

  const bool has_pdf = entry->has_pdf();
  const std::string pdf_filename = entry->pdf_filename;
  const std::string pdf_bytes = entry->pdf_bytes;

  const size_t new_index = tabs_.size();
  tabs_.push_back(std::move(entry));

  const bool should_show = select || tabs_.size() == 1;
  PlatformAttachTabView(raw_wc, should_show);
  if (has_pdf) {
    PlatformSetTabPdf(raw_wc, pdf_filename, pdf_bytes);
  }
  if (should_show) {
    SelectTab(new_index);
  } else {
    raw_wc->WasHidden();
    PlatformUpdateTabStrip();
  }
}

CleanWindow* CleanWindow::MoveTabToNewWindow(size_t index) {
  if (index >= tabs_.size() || tabs_.size() <= 1) {
    return nullptr;
  }
  gfx::Size size = PlatformContentSize();
  if (size.IsEmpty()) {
    size = gfx::Size(kDefaultWindowWidth, kDefaultWindowHeight);
  }

  CleanWindow* new_win = new CleanWindow(browser_context_);
  new_win->PlatformCreateWindow(size);
  new_win->PlatformPositionNearWindow(this);

  std::unique_ptr<TabEntry> entry = DetachTabEntry(index);
  if (!entry) {
    new_win->Close();
    return nullptr;
  }
  new_win->AttachTabEntry(std::move(entry), /*select=*/true);
  new_win->PlatformActivate(new_win->web_contents());
  for (CleanWindow* w : windows()) {
    w->PlatformUpdateTabStrip();
  }
  return new_win;
}

CleanWindow* CleanWindow::MoveActiveTabToNewWindow() {
  return MoveTabToNewWindow(active_tab_index_);
}

bool CleanWindow::MoveTabToWindow(size_t index, CleanWindow* target) {
  if (!target || target == this || target->browser_context_ != browser_context_ ||
      index >= tabs_.size()) {
    return false;
  }
  const bool was_last_tab = (tabs_.size() == 1);
  std::unique_ptr<TabEntry> entry = DetachTabEntry(index);
  if (!entry) {
    return false;
  }
  target->AttachTabEntry(std::move(entry), /*select=*/true);
  target->PlatformActivate(target->web_contents());
  if (was_last_tab) {
    Close();
  }
  for (CleanWindow* w : windows()) {
    w->PlatformUpdateTabStrip();
  }
  return true;
}

void CleanWindow::ReorderTab(size_t from_index, size_t to_index) {
  if (from_index >= tabs_.size() || to_index >= tabs_.size() ||
      from_index == to_index) {
    return;
  }
  // Keep pinned and unpinned tabs within their respective groups.
  if (tabs_[from_index]->is_pinned != tabs_[to_index]->is_pinned) {
    return;
  }
  const bool moved_pinned = tabs_[from_index]->is_pinned;
  TabEntry* active_ptr = ActiveTab();
  std::unique_ptr<TabEntry> entry = std::move(tabs_[from_index]);
  tabs_.erase(tabs_.begin() + static_cast<ptrdiff_t>(from_index));
  tabs_.insert(tabs_.begin() + static_cast<ptrdiff_t>(to_index),
               std::move(entry));
  for (size_t i = 0; i < tabs_.size(); ++i) {
    if (tabs_[i].get() == active_ptr) {
      active_tab_index_ = i;
      break;
    }
  }
  if (moved_pinned) {
    PersistPinnedTabs();
  }
  PlatformUpdateTabStrip();
}

void CleanWindow::PersistPinnedTabs() const {
  if (is_incognito()) {
    return;
  }
  std::vector<PinnedTabRecord> records;
  for (const auto& tab : tabs_) {
    if (!tab->is_pinned || !tab->web_contents) {
      continue;
    }
    const GURL& url = tab->web_contents->GetVisibleURL();
    if (url.is_valid() &&
        (url.SchemeIs("https") || url.SchemeIs("http") ||
         url.SchemeIs("file"))) {
      records.push_back(PinnedTabRecord{tab->title, url});
    }
  }
  CleanPinnedTabsStore::Get()->SaveItems(std::move(records));
}

std::vector<TabInfo> CleanWindow::GetTabInfos() const {
  std::vector<TabInfo> out;
  out.reserve(tabs_.size());
  for (size_t i = 0; i < tabs_.size(); ++i) {
    const TabEntry* tab = tabs_[i].get();
    std::u16string label = tab->title;
    std::string url_spec;
    if (tab->web_contents) {
      const GURL& url = tab->web_contents->GetVisibleURL();
      if (url.is_valid() && url.spec() != "about:blank") {
        url_spec = url.spec();
      }
      if (label.empty()) {
        if (url.is_valid() && !url.host().empty()) {
          label = base::UTF8ToUTF16(url.host());
        } else {
          label = u"New Tab";
        }
      }
    }
    if (label.empty()) {
      label = u"New Tab";
    }
    out.push_back({std::move(label), std::move(url_spec),
                   i == active_tab_index_, tab->is_pinned, tab->blocked_count,
                   tab->favicon});
  }
  return out;
}

CleanWindow::TabEntry* CleanWindow::ActiveTab() const {
  if (tabs_.empty() || active_tab_index_ >= tabs_.size()) {
    return nullptr;
  }
  return tabs_[active_tab_index_].get();
}

CleanWindow::TabEntry* CleanWindow::FindTab(
    content::WebContents* target) const {
  for (const auto& tab : tabs_) {
    if (tab->web_contents.get() == target) {
      return tab.get();
    }
  }
  return nullptr;
}

std::optional<size_t> CleanWindow::FindTabIndex(
    content::WebContents* target) const {
  for (size_t i = 0; i < tabs_.size(); ++i) {
    if (tabs_[i]->web_contents.get() == target) {
      return i;
    }
  }
  return std::nullopt;
}

content::WebContents* CleanWindow::web_contents() const {
  TabEntry* tab = ActiveTab();
  return tab ? tab->web_contents.get() : nullptr;
}

void CleanWindow::SyncActiveTabUI() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  PlatformSetURL(tab->web_contents->GetVisibleURL());
  PlatformSetTitle(tab->title);
  UpdateNavigationControls();
  PlatformUpdateShieldUI();
  PlatformUpdateBookmarksUI();
  SyncActiveFindBarUI();
  PlatformUpdateTabStrip();
}

void CleanWindow::SyncActiveFindBarUI() {
  TabEntry* tab = ActiveTab();
  if (!tab) {
    PlatformUpdateFindBar(false, std::u16string(), 0, 0, false);
    return;
  }
  PlatformUpdateFindBar(tab->find_bar_visible, tab->find_query,
                        tab->find_active_ordinal, tab->find_match_count,
                        !tab->find_query.empty());
}

bool CleanWindow::TryLoadLocalPdf(content::WebContents* wc, const GURL& url) {
  if (!wc || !url.is_valid() || !url.SchemeIsFile()) {
    return false;
  }
  base::FilePath file_path;
  if (!net::FileURLToFilePath(url, &file_path)) {
    return false;
  }
  if (!base::EqualsCaseInsensitiveASCII(file_path.Extension(), ".pdf")) {
    return false;
  }
  constexpr size_t kMaxLocalPdfBytes = 256u * 1024u * 1024u;
  std::string bytes;
  if (!base::ReadFileToStringWithMaxSize(file_path, &bytes,
                                         kMaxLocalPdfBytes) ||
      bytes.empty()) {
    return false;
  }
  OnPdfDocumentLoaded(wc, url, file_path.BaseName().value(), std::move(bytes));
  return true;
}

void CleanWindow::LoadURL(const GURL& url) {
  content::WebContents* wc = web_contents();
  if (!wc || !url.is_valid() || IsBlockedScheme(url)) {
    return;
  }
  if (TryLoadLocalPdf(wc, url)) {
    return;
  }
  if (TabEntry* tab = ActiveTab(); tab && tab->has_pdf()) {
    tab->pdf_url = GURL();
    tab->pdf_filename.clear();
    tab->pdf_bytes.clear();
    PlatformClearTabPdf(wc);
    PlatformSetTabViewVisible(wc, true);
  }
  PlatformFocusWebContents(wc);
  content::NavigationController::LoadURLParams params(url);
  params.transition_type = ui::PageTransitionFromInt(
      ui::PAGE_TRANSITION_TYPED | ui::PAGE_TRANSITION_FROM_ADDRESS_BAR);
  wc->GetController().LoadURLWithParams(params);
  PlatformSetURL(url);
}

void CleanWindow::FocusAddressBar() {
  PlatformFocusURLBar();
}

void CleanWindow::GoBackOrForward(int offset) {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return;
  }
  content::NavigationController& controller = wc->GetController();
  if (offset == -1) {
    if (controller.CanGoBack()) {
      controller.GoBack();
    }
  } else if (offset == 1) {
    if (controller.CanGoForward()) {
      controller.GoForward();
    }
  } else if (controller.CanGoToOffset(offset)) {
    controller.GoToOffset(offset);
  }
  PlatformFocusWebContents(wc);
}

void CleanWindow::Reload() {
  TabEntry* tab = ActiveTab();
  if (tab && tab->web_contents) {
    if (tab->has_pdf() && tab->pdf_url.SchemeIsFile()) {
      TryLoadLocalPdf(tab->web_contents.get(), tab->pdf_url);
      return;
    }
    tab->web_contents->GetController().Reload(content::ReloadType::NORMAL,
                                              false);
    tab->web_contents->Focus();
  }
}

void CleanWindow::ReloadBypassingCache() {
  TabEntry* tab = ActiveTab();
  if (tab && tab->web_contents) {
    if (tab->has_pdf() && tab->pdf_url.SchemeIsFile()) {
      TryLoadLocalPdf(tab->web_contents.get(), tab->pdf_url);
      return;
    }
    tab->web_contents->GetController().Reload(
        content::ReloadType::BYPASSING_CACHE, false);
    tab->web_contents->Focus();
  }
}

void CleanWindow::Stop() {
  if (content::WebContents* wc = web_contents()) {
    wc->Stop();
    wc->Focus();
  }
}

void CleanWindow::ZoomIn() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  if (tab->has_pdf()) {
    PlatformZoomPdf(tab->web_contents.get(), +1);
    return;
  }
  double level = content::HostZoomMap::GetZoomLevel(tab->web_contents.get());
  double next = std::min(level + 0.5, blink::ZoomFactorToZoomLevel(3.0));
  content::HostZoomMap::SetZoomLevel(tab->web_contents.get(), next);
}

void CleanWindow::ZoomOut() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  if (tab->has_pdf()) {
    PlatformZoomPdf(tab->web_contents.get(), -1);
    return;
  }
  double level = content::HostZoomMap::GetZoomLevel(tab->web_contents.get());
  double next = std::max(level - 0.5, blink::ZoomFactorToZoomLevel(0.5));
  content::HostZoomMap::SetZoomLevel(tab->web_contents.get(), next);
}

void CleanWindow::ResetZoom() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  if (tab->has_pdf()) {
    PlatformZoomPdf(tab->web_contents.get(), 0);
    return;
  }
  content::HostZoomMap::SetZoomLevel(tab->web_contents.get(), 0.0);
}

void CleanWindow::ShowFindBar() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  tab->find_bar_visible = true;
  SyncActiveFindBarUI();
  PlatformFocusFindBar();
}

void CleanWindow::HideFindBar() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  tab->find_bar_visible = false;
  tab->find_match_count = 0;
  tab->find_active_ordinal = 0;
  tab->find_final_update = false;
  if (tab->has_pdf()) {
    PlatformClearFindInPdf(tab->web_contents.get());
  } else {
    tab->web_contents->StopFinding(content::STOP_FIND_ACTION_CLEAR_SELECTION);
  }
  SyncActiveFindBarUI();
  PlatformFocusWebContents(tab->web_contents.get());
}

void CleanWindow::FindInPage(const std::u16string& query,
                             bool forward,
                             bool new_session) {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  tab->find_bar_visible = true;
  const bool query_changed = (query != tab->find_query);
  tab->find_query = query;

  if (query.empty()) {
    tab->find_match_count = 0;
    tab->find_active_ordinal = 0;
    tab->find_final_update = false;
    if (tab->has_pdf()) {
      PlatformClearFindInPdf(tab->web_contents.get());
    } else {
      tab->web_contents->StopFinding(content::STOP_FIND_ACTION_CLEAR_SELECTION);
    }
    SyncActiveFindBarUI();
    return;
  }

  if (tab->has_pdf()) {
    int active = 0;
    int count = 0;
    PlatformFindInPdf(tab->web_contents.get(), query, forward,
                      new_session || query_changed, &active, &count);
    tab->find_active_ordinal = active;
    tab->find_match_count = count;
    tab->find_final_update = true;
    SyncActiveFindBarUI();
    return;
  }

  auto options = blink::mojom::FindOptions::New();
  options->forward = forward;
  options->match_case = false;
  options->new_session = new_session || query_changed ||
                         (tab->find_request_id == 0);
  options->find_match = true;
  tab->find_final_update = false;
  tab->web_contents->Find(
      query, std::move(options), /*skip_delay=*/true,
      [tab](int request_id) { tab->find_request_id = request_id; });
  SyncActiveFindBarUI();
}

void CleanWindow::FindNext() {
  TabEntry* tab = ActiveTab();
  if (!tab) {
    return;
  }
  if (!tab->find_bar_visible || tab->find_query.empty()) {
    ShowFindBar();
    return;
  }
  FindInPage(tab->find_query, /*forward=*/true, /*new_session=*/false);
}

void CleanWindow::FindPrevious() {
  TabEntry* tab = ActiveTab();
  if (!tab) {
    return;
  }
  if (!tab->find_bar_visible || tab->find_query.empty()) {
    ShowFindBar();
    return;
  }
  FindInPage(tab->find_query, /*forward=*/false, /*new_session=*/false);
}

bool CleanWindow::IsFindBarVisible() const {
  TabEntry* tab = ActiveTab();
  return tab && tab->find_bar_visible;
}

void CleanWindow::OnTabFindReply(content::WebContents* source,
                                 int request_id,
                                 int number_of_matches,
                                 int active_match_ordinal,
                                 bool final_update) {
  TabEntry* tab = FindTab(source);
  if (!tab || request_id != tab->find_request_id) {
    return;
  }
  if (number_of_matches >= 0) {
    tab->find_match_count = number_of_matches;
  }
  if (active_match_ordinal >= 0) {
    tab->find_active_ordinal = active_match_ordinal;
  }
  if (tab->find_match_count == 0) {
    tab->find_active_ordinal = 0;
  }
  tab->find_final_update = final_update;
  if (tab == ActiveTab()) {
    SyncActiveFindBarUI();
  }
}

void CleanWindow::OnPdfDocumentLoaded(content::WebContents* target_contents,
                                      const GURL& url,
                                      const std::string& filename,
                                      std::string pdf_bytes) {
  TabEntry* tab = FindTab(target_contents);
  if (!tab || !tab->web_contents || pdf_bytes.empty()) {
    return;
  }
  // Ignore stale async PDF downloads ONLY if the tab is idle on a different
  // page. While the synthetic placeholder HTML is still committing (including
  // after redirects or cross-site link clicks), GetVisibleURL() can still
  // reflect the referring or pre-redirect URL.
  const GURL current_url = target_contents->GetVisibleURL();
  if (!url.SchemeIsFile() && !target_contents->IsLoading() &&
      current_url.is_valid() && current_url != url) {
    return;
  }

  if (!PlatformSetTabPdf(target_contents, filename, pdf_bytes)) {
    return;
  }

  tab->pdf_url = url;
  tab->pdf_filename = filename;
  tab->pdf_bytes = std::move(pdf_bytes);
  tab->title = base::UTF8ToUTF16(filename.empty() ? "PDF Document" : filename);

  if (tab == ActiveTab()) {
    PlatformSetURL(url);
    PlatformSetTitle(tab->title);
    PlatformSetTabViewVisible(target_contents, true);
    UpdateNavigationControls();
    PlatformUpdateBookmarksUI();
    SyncActiveFindBarUI();
  }
  PlatformUpdateTabStrip();
}

bool CleanWindow::IsActiveTabPdf() const {
  TabEntry* tab = ActiveTab();
  return tab && tab->has_pdf();
}

void CleanWindow::ExportWebContentsToPdf(content::WebContents* wc,
                                         bool for_print) {
  if (!wc) {
    return;
  }
  content::RenderFrameHost* rfh = wc->GetPrimaryMainFrame();
  if (!rfh || !rfh->IsRenderFrameLive()) {
    return;
  }
  auto* print_manager = headless::HeadlessPrintManager::FromWebContents(wc);
  if (!print_manager) {
    headless::HeadlessPrintManager::CreateForWebContents(wc);
    print_manager = headless::HeadlessPrintManager::FromWebContents(wc);
  }
  if (!print_manager) {
    return;
  }

  std::string suggested_name;
  std::u16string page_title = wc->GetTitle();
  if (!page_title.empty()) {
    suggested_name = base::UTF16ToUTF8(page_title);
  }
  if (suggested_name.empty()) {
    GURL url = wc->GetVisibleURL();
    if (url.is_valid() && !url.host().empty()) {
      suggested_name = std::string(url.host());
    } else {
      suggested_name = "page";
    }
  }
  if (!base::EndsWith(suggested_name, ".pdf",
                      base::CompareCase::INSENSITIVE_ASCII)) {
    suggested_name += ".pdf";
  }

  auto params_or_err = print_to_pdf::GetPrintPagesParams(
      rfh->GetLastCommittedURL(),
      /*landscape=*/false,
      /*display_header_footer=*/false,
      /*print_background=*/true,
      /*scale=*/1.0,
      /*paper_width=*/8.5,
      /*paper_height=*/11.0,
      /*margin_top=*/0.4,
      /*margin_bottom=*/0.4,
      /*margin_left=*/0.4,
      /*margin_right=*/0.4,
      /*header_template=*/std::nullopt,
      /*footer_template=*/std::nullopt,
      /*prefer_css_page_size=*/true,
      /*generate_tagged_pdf=*/true,
      /*generate_document_outline=*/true);
  if (!std::holds_alternative<printing::mojom::PrintPagesParamsPtr>(
          params_or_err)) {
    LOG(WARNING) << "PrintToPdf params error: "
                 << std::get<std::string>(params_or_err);
    return;
  }

  print_manager->PrintToPdf(
      rfh, /*page_ranges=*/"",
      std::move(std::get<printing::mojom::PrintPagesParamsPtr>(params_or_err)),
      base::BindOnce(
          [](base::WeakPtr<CleanWindow> weak_win, std::string filename,
             bool for_print, print_to_pdf::PdfPrintResult result,
             scoped_refptr<base::RefCountedMemory> data) {
            if (!weak_win ||
                result != print_to_pdf::PdfPrintResult::kPrintSuccess ||
                !data || data->size() == 0) {
              if (result != print_to_pdf::PdfPrintResult::kPrintSuccess) {
                LOG(WARNING) << "PrintToPdf failed (result="
                             << static_cast<int>(result) << ")";
              }
              return;
            }
            std::string pdf_bytes(reinterpret_cast<const char*>(data->data()),
                                  data->size());
            if (for_print) {
              weak_win->PlatformPrintPdfBytes(filename, pdf_bytes);
            } else {
              weak_win->PlatformSavePdfBytes(filename, pdf_bytes);
            }
          },
          weak_factory_.GetWeakPtr(), std::move(suggested_name), for_print));
}

void CleanWindow::SaveActivePdf() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  if (tab->has_pdf()) {
    PlatformSavePdf(tab->web_contents.get());
  } else {
    ExportWebContentsToPdf(tab->web_contents.get(), /*for_print=*/false);
  }
}

void CleanWindow::PrintActivePdf() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  if (tab->has_pdf()) {
    PlatformPrintPdf(tab->web_contents.get());
  } else {
    ExportWebContentsToPdf(tab->web_contents.get(), /*for_print=*/true);
  }
}

void CleanWindow::Close() {
  if (!PlatformCloseWindow()) {
    delete this;
  }
}

void CleanWindow::ExitTabFullscreen() {
  if (!fullscreen_web_contents_) {
    return;
  }
  content::WebContents* wc = fullscreen_web_contents_;
  fullscreen_web_contents_ = nullptr;
  PlatformSetTabFullscreen(false);
  wc->ExitFullscreen(/*will_cause_resize=*/true);
}

void CleanWindow::OnWindowExitedFullscreen() {
  if (!fullscreen_web_contents_) {
    return;
  }
  content::WebContents* wc = fullscreen_web_contents_;
  fullscreen_web_contents_ = nullptr;
  PlatformSetTabFullscreen(false);
  wc->ExitFullscreen(/*will_cause_resize=*/false);
}

void CleanWindow::ToggleBookmarkForActiveTab() {
  TabEntry* tab = ActiveTab();
  if (!tab || !tab->web_contents) {
    return;
  }
  const GURL& url = tab->web_contents->GetVisibleURL();
  CleanBookmarksStore::Get()->ToggleBookmark(tab->title, url);
}

bool CleanWindow::IsActiveTabBookmarked() const {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return false;
  }
  return CleanBookmarksStore::Get()->IsBookmarked(wc->GetVisibleURL());
}

void CleanWindow::ToggleBookmarksBar() {
  CleanBookmarksStore::Get()->ToggleBarVisible();
}

void CleanWindow::OpenBookmark(size_t index, bool new_tab) {
  const auto& items = CleanBookmarksStore::Get()->items();
  if (index >= items.size()) {
    return;
  }
  const GURL& url = items[index].url;
  if (new_tab) {
    AddTab(url, nullptr, /*select=*/true);
  } else {
    LoadURL(url);
  }
}

void CleanWindow::RemoveBookmark(size_t index) {
  CleanBookmarksStore::Get()->RemoveBookmarkAt(index);
}

void CleanWindow::OnBookmarksChanged() {
  PlatformUpdateBookmarksUI();
}

void CleanWindow::OnDownloadsChanged() {
  PlatformUpdateDownloadsUI();
}

void CleanWindow::OnSettingsChanged() {
  PlatformUpdateSettingsUI();
  PlatformUpdateShieldUI();
}

void CleanWindow::ActionPerformed(int control) {
  switch (control) {
    case kNavBack:
      GoBackOrForward(-1);
      break;
    case kNavForward:
      GoBackOrForward(1);
      break;
    case kNavReload:
      Reload();
      break;
    case kNavStop:
      Stop();
      break;
    default:
      break;
  }
}

void CleanWindow::URLEntered(const std::string& raw_input) {
  GURL url = CleanSettings::Get()->ResolveAddressBarInput(raw_input);
  if (url.is_valid() && !IsBlockedScheme(url)) {
    LoadURL(url);
  }
}

void CleanWindow::OnRequestBlocked(content::WebContents* target_contents,
                                   const GURL& url,
                                   const std::string& resource_type) {
  TabEntry* tab = FindTab(target_contents);
  if (!tab) {
    tab = ActiveTab();
  }
  if (!tab) {
    return;
  }
  ++tab->blocked_count;
  if (tab->blocked_entries.size() >= kMaxBlockedEntriesPerPage) {
    tab->blocked_entries.erase(tab->blocked_entries.begin());
  }
  tab->blocked_entries.push_back({resource_type, url.spec()});
  if (tab == ActiveTab()) {
    PlatformUpdateShieldUI();
  }
}

void CleanWindow::ResetTabBlockedStats(TabEntry* tab) {
  if (!tab) {
    return;
  }
  tab->blocked_count = 0;
  tab->blocked_entries.clear();
  if (tab == ActiveTab()) {
    PlatformUpdateShieldUI();
  }
}

uint64_t CleanWindow::page_blocked_count() const {
  TabEntry* tab = ActiveTab();
  return tab ? tab->blocked_count : 0;
}

const std::vector<BlockedEntry>& CleanWindow::blocked_entries() const {
  static const base::NoDestructor<std::vector<BlockedEntry>> kEmpty;
  TabEntry* tab = ActiveTab();
  return tab ? tab->blocked_entries : *kEmpty;
}

std::string CleanWindow::CurrentHost() const {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return {};
  }
  const GURL& url = wc->GetVisibleURL();
  return url.is_valid() ? std::string(url.host()) : std::string();
}

bool CleanWindow::IsShieldActiveForCurrentSite() const {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return CleanAdblockManager::Get()->IsGlobalEnabled();
  }
  return CleanAdblockManager::Get()->IsActiveForUrl(wc->GetVisibleURL());
}

bool CleanWindow::IsSitePaused() const {
  return CleanAdblockManager::Get()->IsHostPaused(CurrentHost());
}

bool CleanWindow::IsGlobalShieldEnabled() const {
  return CleanAdblockManager::Get()->IsGlobalEnabled();
}

uint64_t CleanWindow::TotalBlockedCount() const {
  return CleanAdblockManager::Get()->total_blocked();
}

uint64_t CleanWindow::LoadedRuleCount() const {
  return CleanAdblockManager::Get()->rule_count();
}

void CleanWindow::SetSiteShieldEnabled(bool enabled) {
  std::string host = CurrentHost();
  if (!host.empty()) {
    CleanAdblockManager::Get()->SetHostPaused(host, !enabled);
    ResetTabBlockedStats(ActiveTab());
    Reload();
  } else {
    PlatformUpdateShieldUI();
  }
}

void CleanWindow::SetGlobalShieldEnabled(bool enabled) {
  CleanAdblockManager::Get()->SetGlobalEnabled(enabled);
  for (CleanWindow* win : windows()) {
    win->ResetTabBlockedStats(win->ActiveTab());
    win->Reload();
  }
  RefreshSettingsWindow();
}

bool CleanWindow::IsSiteMicrophoneAllowed() const {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return false;
  }
  return CleanSitePermissions::Get()->GetDecisionForURL(
             wc->GetVisibleURL(), MediaPermissionKind::kMicrophone,
             is_incognito()) == PermissionDecision::kAllow;
}

bool CleanWindow::IsSiteCameraAllowed() const {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return false;
  }
  return CleanSitePermissions::Get()->GetDecisionForURL(
             wc->GetVisibleURL(), MediaPermissionKind::kCamera,
             is_incognito()) == PermissionDecision::kAllow;
}

void CleanWindow::SetSiteMicrophoneAllowed(bool allowed) {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return;
  }
  const GURL& url = wc->GetVisibleURL();
  if (!url.is_valid() || url.host().empty()) {
    return;
  }
  CleanSitePermissions::Get()->SetDecision(
      url::Origin::Create(url), MediaPermissionKind::kMicrophone,
      allowed ? PermissionDecision::kAllow : PermissionDecision::kDeny,
      is_incognito(), /*persist=*/!is_incognito());
  PlatformUpdateShieldUI();
}

void CleanWindow::SetSiteCameraAllowed(bool allowed) {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return;
  }
  const GURL& url = wc->GetVisibleURL();
  if (!url.is_valid() || url.host().empty()) {
    return;
  }
  CleanSitePermissions::Get()->SetDecision(
      url::Origin::Create(url), MediaPermissionKind::kCamera,
      allowed ? PermissionDecision::kAllow : PermissionDecision::kDeny,
      is_incognito(), /*persist=*/!is_incognito());
  PlatformUpdateShieldUI();
}

void CleanWindow::OnSitePermissionsChanged() {
  PlatformUpdateShieldUI();
}

// static
// static
void CleanWindow::ClearSiteDataForContext(
    content::BrowserContext* browser_context,
    const std::string& host_or_site,
    base::OnceClosure on_done) {
  if (!browser_context || browser_context->ShutdownStarted()) {
    if (on_done) {
      std::move(on_done).Run();
    }
    return;
  }
  const std::string site_domain =
      CleanSitePermissions::SiteKeyForHost(host_or_site);
  if (site_domain.empty()) {
    if (on_done) {
      std::move(on_done).Run();
    }
    return;
  }
  CleanSitePermissions::Get()->ClearForSite(
      site_domain, browser_context->IsOffTheRecord());

  // Use domain-only scoping (never AddOrigin on a filter shared with
  // DATA_TYPE_COOKIES, which violates BrowsingDataFilterBuilder's contract).
  auto filter = content::BrowsingDataFilterBuilder::Create(
      content::BrowsingDataFilterBuilder::Mode::kDelete,
      content::BrowsingDataFilterBuilder::OriginMatchingMode::
          kOriginAndThirdParty);
  filter->AddRegisterableDomain(site_domain);

  content::BrowsingDataRemover* remover =
      browser_context->GetBrowsingDataRemover();
  if (!remover) {
    if (on_done) {
      std::move(on_done).Run();
    }
    return;
  }
  auto* observer =
      new SelfDeletingRemovalObserver(remover, std::move(on_done));
  remover->RemoveWithFilterAndReply(base::Time(), base::Time::Max(),
                                    kAllClearableDataTypes, kAllOriginTypes,
                                    std::move(filter), observer);
}

// static
void CleanWindow::ClearAllDataForContext(
    content::BrowserContext* browser_context,
    base::OnceClosure on_done) {
  if (!browser_context || browser_context->ShutdownStarted()) {
    if (on_done) {
      std::move(on_done).Run();
    }
    return;
  }
  content::BrowsingDataRemover* remover =
      browser_context->GetBrowsingDataRemover();
  if (!remover) {
    if (on_done) {
      std::move(on_done).Run();
    }
    return;
  }
  auto* observer =
      new SelfDeletingRemovalObserver(remover, std::move(on_done));
  remover->RemoveAndReply(base::Time(), base::Time::Max(),
                          kAllClearableDataTypes, kAllOriginTypes, observer);
}

namespace {

// Builds a post-clear reload callback bound to the initiating committed GET
// document. Skips automatic reload when a navigation is already pending, when
// there is no committed HTTP(S) entry, when the entry has POST data (to avoid
// silent form resubmission), or if the tab navigates/closes before completion.
base::OnceClosure BuildPostClearReloadCallback(content::WebContents* wc) {
  if (!wc || wc->HasUncommittedNavigationInPrimaryMainFrame()) {
    return base::DoNothing();
  }
  content::NavigationEntry* entry = wc->GetController().GetLastCommittedEntry();
  if (!entry || entry->GetHasPostData()) {
    return base::DoNothing();
  }
  const GURL committed_url = entry->GetURL();
  if (!committed_url.is_valid() || !committed_url.SchemeIsHTTPOrHTTPS()) {
    return base::DoNothing();
  }
  content::RenderFrameHost* rfh = wc->GetPrimaryMainFrame();
  if (!rfh) {
    return base::DoNothing();
  }
  return base::BindOnce(
      [](base::WeakPtr<content::WebContents> target,
         content::WeakDocumentPtr expected_doc,
         int expected_entry_id,
         GURL expected_url) {
        if (!target || target->HasUncommittedNavigationInPrimaryMainFrame()) {
          return;
        }
        content::RenderFrameHost* expected_rfh =
            expected_doc.AsRenderFrameHostIfValid();
        if (!expected_rfh || target->GetPrimaryMainFrame() != expected_rfh) {
          return;
        }
        content::NavigationEntry* current_entry =
            target->GetController().GetLastCommittedEntry();
        if (!current_entry || current_entry->GetHasPostData() ||
            current_entry->GetUniqueID() != expected_entry_id ||
            current_entry->GetURL() != expected_url ||
            target->GetVisibleURL() != expected_url) {
          return;
        }
        CleanWindow* w = CleanWindow::FromWebContents(target.get());
        if (!w) {
          return;
        }
        // Reload ONLY the initiating WebContents (never ActiveTab()), with
        // check_for_repost=true as defense-in-depth, and do not steal focus if
        // the user switched to another tab while clearing.
        target->GetController().Reload(content::ReloadType::NORMAL,
                                       /*check_for_repost=*/true);
        if (w->web_contents() == target.get()) {
          target->Focus();
        }
      },
      wc->GetWeakPtr(), rfh->GetWeakDocumentPtr(), entry->GetUniqueID(),
      committed_url);
}

}  // namespace

void CleanWindow::ClearCurrentSiteData() {
  content::WebContents* wc = web_contents();
  if (!browser_context_ || !wc) {
    return;
  }
  const GURL url = wc->GetVisibleURL();
  if (!url.is_valid() || url.host().empty()) {
    return;
  }
  ClearSiteDataForContext(browser_context_, std::string(url.host()),
                          BuildPostClearReloadCallback(wc));
  PlatformUpdateShieldUI();
}

void CleanWindow::ClearAllBrowsingData() {
  CleanSitePermissions::Get()->ClearAll(is_incognito());
  PlatformUpdateShieldUI();
  ClearAllDataForContext(browser_context_,
                         BuildPostClearReloadCallback(web_contents()));
}

void CleanWindow::UpdateNavigationControls() {
  content::WebContents* wc = web_contents();
  if (!wc) {
    return;
  }
  PlatformEnableControl(kNavBack, wc->GetController().CanGoBack());
  PlatformEnableControl(kNavForward, wc->GetController().CanGoForward());
  PlatformEnableControl(kNavStop, wc->IsLoading());
}

content::WebContents* CleanWindow::OpenURLFromTab(
    content::WebContents* source,
    const content::OpenURLParams& params,
    base::OnceCallback<void(content::NavigationHandle&)>
        navigation_handle_callback) {
  if (IsBlockedScheme(params.url)) {
    return nullptr;
  }
  if (params.disposition == WindowOpenDisposition::kCurrentTab) {
    base::WeakPtr<content::NavigationHandle> handle =
        source->GetController().LoadURLWithParams(
            content::NavigationController::LoadURLParams(params));
    if (navigation_handle_callback && handle) {
      std::move(navigation_handle_callback).Run(*handle);
    }
    return source;
  }
  if (params.disposition == WindowOpenDisposition::kNewWindow ||
      params.disposition == WindowOpenDisposition::kNewPopup) {
    CleanWindow* win = CreateNewWindow(source->GetBrowserContext(), params.url,
                                       params.source_site_instance, gfx::Size());
    return win->web_contents();
  }
  // Open foreground / background tab links inside the same window.
  bool select =
      (params.disposition != WindowOpenDisposition::kNewBackgroundTab);
  return AddTab(params.url, params.source_site_instance, select);
}

content::WebContents* CleanWindow::AddNewContents(
    content::WebContents* source,
    std::unique_ptr<content::WebContents> new_contents,
    const GURL& target_url,
    WindowOpenDisposition disposition,
    const blink::mojom::WindowFeatures& window_features,
    bool user_gesture,
    bool* was_blocked) {
  if (!user_gesture || IsBlockedScheme(target_url)) {
    if (was_blocked) {
      *was_blocked = true;
    }
    return nullptr;
  }
  if (disposition == WindowOpenDisposition::kNewWindow ||
      disposition == WindowOpenDisposition::kNewPopup) {
    CleanWindow* win =
        CreateFromWebContents(std::move(new_contents), gfx::Size());
    return win->web_contents();
  }
  bool select = (disposition != WindowOpenDisposition::kNewBackgroundTab);
  return AddTabFromWebContents(std::move(new_contents), select);
}

void CleanWindow::LoadingStateChanged(content::WebContents* source,
                                      bool should_show_loading_ui) {
  if (source == web_contents()) {
    UpdateNavigationControls();
  }
}

void CleanWindow::CloseContents(content::WebContents* source) {
  if (auto idx = FindTabIndex(source)) {
    CloseTab(*idx);
  }
}

namespace {

std::u16string ComputeDisplayTitleForWebContents(content::WebContents* source) {
  if (!source) {
    return {};
  }
  const GURL url = source->GetVisibleURL();
  if (!url.is_valid() || url.spec() == url::kAboutBlankURL) {
    return {};
  }
  if (content::NavigationEntry* entry =
          source->GetController().GetVisibleEntry()) {
    if (!entry->GetTitle().empty()) {
      return entry->GetTitle();
    }
  }
  return {};
}

}  // namespace

void CleanWindow::NavigationStateChanged(
    content::WebContents* source,
    content::InvalidateTypes changed_flags) {
  TabEntry* tab = FindTab(source);
  if (tab && !tab->has_pdf() && !source->IsCrashed() &&
      (changed_flags & content::INVALIDATE_TYPE_TITLE)) {
    tab->title = ComputeDisplayTitleForWebContents(source);
    if (source == web_contents()) {
      PlatformSetTitle(tab->title);
    }
  }
  if (source == web_contents()) {
    if (changed_flags & content::INVALIDATE_TYPE_URL) {
      PlatformSetURL(source->GetVisibleURL());
      PlatformUpdateShieldUI();
      PlatformUpdateBookmarksUI();
    }
    UpdateNavigationControls();
  }
  PlatformUpdateTabStrip();
}

bool CleanWindow::HandleContextMenu(content::RenderFrameHost& render_frame_host,
                                    const content::ContextMenuParams& params) {
  return PlatformHandleContextMenu(render_frame_host, params);
}

content::KeyboardEventProcessingResult CleanWindow::PreHandleKeyboardEvent(
    content::WebContents* source,
    const input::NativeWebKeyboardEvent& event) {
  if (PlatformPreHandleKeyboardEvent(event)) {
    return content::KeyboardEventProcessingResult::HANDLED;
  }
  return content::KeyboardEventProcessingResult::NOT_HANDLED;
}

bool CleanWindow::HandleKeyboardEvent(
    content::WebContents* source,
    const input::NativeWebKeyboardEvent& event) {
  return PlatformHandleKeyboardEvent(event);
}

void CleanWindow::ActivateContents(content::WebContents* contents) {
  if (auto idx = FindTabIndex(contents)) {
    if (*idx != active_tab_index_) {
      SelectTab(*idx);
    }
  }
  PlatformActivate(contents);
}

bool CleanWindow::ShouldAllowRunningInsecureContent(
    content::WebContents* web_contents,
    bool allowed_per_prefs,
    const url::Origin& origin,
    const GURL& resource_url) {
  return false;
}

bool CleanWindow::CheckMediaAccessPermission(
    content::RenderFrameHost* render_frame_host,
    const url::Origin& security_origin,
    blink::mojom::MediaStreamType type) {
  if (type == blink::mojom::MediaStreamType::DEVICE_AUDIO_CAPTURE) {
    return CleanSitePermissions::Get()->GetDecision(
               security_origin, MediaPermissionKind::kMicrophone,
               is_incognito()) == PermissionDecision::kAllow;
  }
  if (type == blink::mojom::MediaStreamType::DEVICE_VIDEO_CAPTURE) {
    return CleanSitePermissions::Get()->GetDecision(
               security_origin, MediaPermissionKind::kCamera,
               is_incognito()) == PermissionDecision::kAllow;
  }
  return false;
}

void CleanWindow::RequestMediaAccessPermission(
    content::WebContents* web_contents,
    const content::MediaStreamRequest& request,
    content::MediaResponseCallback callback) {
  HandleMediaAccessPermissionMac(web_contents, request, std::move(callback));
}

bool CleanWindow::CanEnterFullscreenModeForTab(
    content::RenderFrameHost* requesting_frame) {
  if (!requesting_frame) {
    return false;
  }
  content::WebContents* wc =
      content::WebContents::FromRenderFrameHost(requesting_frame);
  return wc && wc == web_contents();
}

void CleanWindow::EnterFullscreenModeForTab(
    content::RenderFrameHost* requesting_frame,
    const blink::mojom::FullscreenOptions& options) {
  if (!requesting_frame) {
    return;
  }
  content::WebContents* wc =
      content::WebContents::FromRenderFrameHost(requesting_frame);
  if (!wc || wc != web_contents()) {
    return;
  }
  fullscreen_web_contents_ = wc;
  PlatformSetTabFullscreen(true);
}

void CleanWindow::ExitFullscreenModeForTab(content::WebContents* web_contents) {
  if (!fullscreen_web_contents_ ||
      (web_contents && web_contents != fullscreen_web_contents_)) {
    return;
  }
  fullscreen_web_contents_ = nullptr;
  PlatformSetTabFullscreen(false);
}

bool CleanWindow::IsFullscreenForTabOrPending(
    const content::WebContents* web_contents) {
  return web_contents && web_contents == fullscreen_web_contents_;
}

void CleanWindow::OnTabTitleChanged(content::WebContents* source,
                                    content::NavigationEntry* entry) {
  TabEntry* tab = FindTab(source);
  if (!tab || !entry || tab->has_pdf() || source->IsCrashed()) {
    return;
  }
  tab->title = entry->GetTitle();
  if (tab == ActiveTab()) {
    PlatformSetTitle(tab->title);
  }
  PlatformUpdateTabStrip();
}

void CleanWindow::OnTabPrimaryPageChanged(content::WebContents* source,
                                          content::Page& page) {
  TabEntry* tab = FindTab(source);
  if (!tab) {
    return;
  }
  ResetTabBlockedStats(tab);
  const GURL& url = source->GetVisibleURL();

  // Clear any inline PDFKit overlay when navigating away to a non-PDF page
  // (e.g., clicking Back, entering a new URL, or following a redirect).
  if (tab->has_pdf() && url != tab->pdf_url) {
    tab->pdf_url = GURL();
    tab->pdf_filename.clear();
    tab->pdf_bytes.clear();
    PlatformClearTabPdf(source);
    if (source == web_contents()) {
      PlatformSetTabViewVisible(source, true);
    }
  }

  // Refresh tab & window title immediately on page swap (essential for
  // Back/Forward Cache restores where TitleWasSet does not re-fire).
  if (!tab->has_pdf() && !source->IsCrashed()) {
    tab->title = ComputeDisplayTitleForWebContents(source);
    if (source == web_contents()) {
      PlatformSetTitle(tab->title);
    }
  }

  // Reset stale find match counters on navigation.
  tab->find_match_count = 0;
  tab->find_active_ordinal = 0;
  tab->find_request_id = 0;
  tab->find_final_update = false;

  std::string new_host = url.is_valid() ? std::string(url.host()) : "";
  if (new_host != tab->last_favicon_host) {
    tab->last_favicon_host = new_host;
    tab->favicon_url = GURL();
    tab->favicon.reset();
  }
  if (tab->is_pinned) {
    PersistPinnedTabs();
  }
  if (source == web_contents()) {
    UpdateNavigationControls();
    SyncActiveFindBarUI();
    // Cross-site navigations swap in a new RenderWidgetHostView on commit.
    // Focus it so page autofocus inputs (e.g. Google's search box) get the
    // blinking cursor immediately, unless the user is typing in the URL bar
    // or on a fresh about:blank tab.
    if (!PlatformIsURLBarFocused() && !tab->find_bar_visible &&
        url.is_valid() && url.spec() != url::kAboutBlankURL) {
      PlatformFocusWebContents(source);
    }
  }
  PlatformUpdateTabStrip();
}

void CleanWindow::OnTabDOMContentLoaded(
    content::WebContents* source,
    content::RenderFrameHost* render_frame_host) {
  if (!render_frame_host || !render_frame_host->IsRenderFrameLive()) {
    return;
  }
  const GURL& url = render_frame_host->GetLastCommittedURL();

  // Fallback to /favicon.ico if the page didn't declare a <link rel="icon">.
  if (render_frame_host->IsInPrimaryMainFrame() && url.is_valid() &&
      (url.SchemeIs("https") || url.SchemeIs("http"))) {
    TabEntry* tab = FindTab(source);
    if (tab && tab->favicon_url.is_empty() && tab->favicon.drawsNothing()) {
      GURL::Replacements rep;
      rep.SetPathStr("/favicon.ico");
      rep.ClearQuery();
      rep.ClearRef();
      GURL fallback = url.ReplaceComponents(rep);
      if (fallback.is_valid()) {
        RequestFaviconDownload(source, fallback);
      }
    }
  }
  // Cosmetic CSS and MAIN-world scriptlets are pushed at
  // ReadyToCommitNavigation and applied at document_start via
  // CleanContentRendererClient::RunScriptsAtDocumentStart (zero FOUC, zero DOM
  // <style> tag).
}

void CleanWindow::OnTabFaviconURLUpdated(
    content::WebContents* source,
    const std::vector<blink::mojom::FaviconURLPtr>& candidates) {
  TabEntry* tab = FindTab(source);
  if (!tab || candidates.empty()) {
    return;
  }

  GURL best_url;
  int best_score = -1;
  for (const auto& candidate : candidates) {
    if (!candidate || !candidate->icon_url.is_valid()) {
      continue;
    }
    int score = 0;
    if (candidate->icon_type == blink::mojom::FaviconIconType::kFavicon) {
      score += 1000;
    } else if (candidate->icon_type ==
               blink::mojom::FaviconIconType::kTouchIcon) {
      score += 200;
    } else {
      score += 100;
    }
    for (const gfx::Size& sz : candidate->icon_sizes) {
      if (sz.width() >= 16 && sz.width() <= 64) {
        score += 500 - std::abs(sz.width() - 32);
      } else if (sz.width() > 64) {
        score += 100;
      }
    }
    if (score > best_score) {
      best_score = score;
      best_url = candidate->icon_url;
    }
  }

  if (!best_url.is_valid() || best_url == tab->favicon_url) {
    return;
  }
  tab->favicon_url = best_url;
  RequestFaviconDownload(source, best_url);
}

void CleanWindow::OnTabRenderProcessGone(content::WebContents* source,
                                         base::TerminationStatus status) {
  TabEntry* tab = FindTab(source);
  if (!tab) {
    return;
  }
  LOG(ERROR) << "Renderer process exited for "
             << source->GetVisibleURL().spec()
             << " (status=" << static_cast<int>(status) << ")";
  if (!base::StartsWith(tab->title, u"Crashed — ")) {
    tab->title = tab->title.empty() ? u"Crashed (⌘R to reload)"
                                    : (u"Crashed — " + tab->title);
  }
  if (tab == ActiveTab()) {
    PlatformSetTitle(tab->title);
  }
  PlatformUpdateTabStrip();
}

void CleanWindow::RequestFaviconDownload(content::WebContents* source,
                                         const GURL& icon_url) {
  if (!source || !icon_url.is_valid()) {
    return;
  }
  source->DownloadImage(
      icon_url, /*is_favicon=*/true, gfx::Size(32, 32), /*max_bitmap_size=*/64,
      /*bypass_cache=*/false,
      base::BindOnce(&CleanWindow::OnTabFaviconDownloaded,
                     weak_factory_.GetWeakPtr(), source->GetWeakPtr()));
}

void CleanWindow::OnTabFaviconDownloaded(
    base::WeakPtr<content::WebContents> weak_wc,
    int id,
    int http_status_code,
    const GURL& image_url,
    const std::vector<SkBitmap>& bitmaps,
    const std::vector<gfx::Size>& sizes) {
  if (!weak_wc || bitmaps.empty()) {
    return;
  }
  TabEntry* tab = FindTab(weak_wc.get());
  if (!tab) {
    return;
  }

  const SkBitmap* best = nullptr;
  int best_diff = 100000;
  for (const SkBitmap& bmp : bitmaps) {
    if (bmp.drawsNothing() || bmp.width() <= 0 || bmp.height() <= 0) {
      continue;
    }
    int diff = std::abs(bmp.width() - 32);
    if (!best || diff < best_diff) {
      best = &bmp;
      best_diff = diff;
    }
  }
  if (!best) {
    return;
  }
  tab->favicon = *best;
  PlatformUpdateTabStrip();
}

}  // namespace clean_engine
