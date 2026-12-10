#include "traceshield/browser/clean_content_browser_client.h"

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/feature_list.h"
#include "base/files/file_util.h"
#include "base/memory/weak_ptr.h"
#include "traceshield/adblock/adblock_url_loader_factory.h"
#include "traceshield/adblock/clean_adblock_manager.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_browser_main_parts.h"
#include "traceshield/browser/clean_storage_encryption.h"
#include "traceshield/browser/clean_webauthn_mac.h"
#include "traceshield/browser/clean_window.h"
#include "components/embedder_support/user_agent_utils.h"
#include "content/public/browser/devtools_manager_delegate.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/service_worker_version_base_info.h"
#include "content/public/browser/web_contents.h"
#include "mojo/public/cpp/bindings/binder_map.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "mojo/public/cpp/bindings/self_owned_receiver.h"
#include "net/base/features.h"
#include "net/base/net_errors.h"
#include "net/dns/public/dns_over_https_config.h"
#include "net/dns/public/insecure_dns_mode.h"
#include "net/dns/public/secure_dns_mode.h"
#include "net/http/http_util.h"
#include "services/network/public/cpp/transferable_directory.h"
#include "services/network/public/cpp/url_loader_factory_builder.h"
#include "services/network/public/mojom/network_context.mojom.h"
#include "services/network/public/mojom/network_service.mojom.h"
#include "services/network/public/mojom/websocket.mojom.h"
#include "third_party/blink/public/common/user_agent/user_agent_metadata.h"
#include "third_party/blink/public/common/web_preferences/web_preferences.h"
#include "third_party/blink/public/mojom/badging/badging.mojom.h"
#include "third_party/blink/public/mojom/css/preferred_color_scheme.mojom-shared.h"
#include "third_party/blink/public/mojom/persistent_renderer_prefs.mojom.h"
#include "third_party/blink/public/mojom/printing/web_printing.mojom.h"
#include "third_party/blink/public/mojom/subapps/sub_apps_service.mojom.h"
#include "third_party/blink/public/mojom/webshare/share_error.mojom.h"
#include "third_party/blink/public/mojom/webshare/webshare.mojom.h"
#include "ui/native_theme/native_theme.h"
#include "url/gurl.h"

namespace clean_engine {

namespace {
CleanContentBrowserClient* g_browser_client = nullptr;

blink::mojom::PreferredColorScheme CurrentSystemColorScheme() {
  return (ui::NativeTheme::GetInstanceForWeb()->preferred_color_scheme() ==
          ui::NativeTheme::PreferredColorScheme::kDark)
             ? blink::mojom::PreferredColorScheme::kDark
             : blink::mojom::PreferredColorScheme::kLight;
}

// No-op App Badging service so web apps (Outlook, Teams, Slack, etc.) calling
// navigator.setAppBadge() / clearAppBadge() resolve cleanly instead of getting
// terminated by Chromium's BrowserInterfaceBroker for an unbound Mojo interface.
class CleanBadgeService final : public blink::mojom::BadgeService {
 public:
  void SetBadge(blink::mojom::BadgeValuePtr value) override {}
  void ClearBadge() override {}
};

// Minimal Web Share stub that cancels cleanly rather than killing the renderer.
class CleanShareService final : public blink::mojom::ShareService {
 public:
  void Share(const std::string& title,
             const std::string& text,
             const GURL& url,
             std::vector<blink::mojom::SharedFilePtr> files,
             ShareCallback callback) override {
    std::move(callback).Run(blink::mojom::ShareError::CANCELED);
  }
};

template <typename Interface>
void EmptyFrameBinder(content::RenderFrameHost*,
                      mojo::PendingReceiver<Interface>) {}

void BindBadgeServiceForFrame(
    content::RenderFrameHost*,
    mojo::PendingReceiver<blink::mojom::BadgeService> receiver) {
  mojo::MakeSelfOwnedReceiver(std::make_unique<CleanBadgeService>(),
                              std::move(receiver));
}

void BindBadgeServiceForServiceWorker(
    const content::ServiceWorkerVersionBaseInfo&,
    mojo::PendingReceiver<blink::mojom::BadgeService> receiver) {
  mojo::MakeSelfOwnedReceiver(std::make_unique<CleanBadgeService>(),
                              std::move(receiver));
}

void BindShareServiceForFrame(
    content::RenderFrameHost*,
    mojo::PendingReceiver<blink::mojom::ShareService> receiver) {
  mojo::MakeSelfOwnedReceiver(std::make_unique<CleanShareService>(),
                              std::move(receiver));
}
}  // namespace

// static
CleanContentBrowserClient* CleanContentBrowserClient::Get() {
  return g_browser_client;
}

CleanContentBrowserClient::CleanContentBrowserClient() {
  g_browser_client = this;
}

CleanContentBrowserClient::~CleanContentBrowserClient() {
  if (g_browser_client == this) {
    g_browser_client = nullptr;
  }
}

CleanBrowserContext* CleanContentBrowserClient::browser_context() {
  return browser_main_parts_ ? browser_main_parts_->browser_context() : nullptr;
}

CleanBrowserContext*
CleanContentBrowserClient::off_the_record_browser_context() {
  return browser_main_parts_
             ? browser_main_parts_->off_the_record_browser_context()
             : nullptr;
}

void CleanContentBrowserClient::MaybeDestroyOffTheRecordContext() {
  if (browser_main_parts_) {
    browser_main_parts_->MaybeDestroyOffTheRecordContext();
  }
}

std::unique_ptr<content::BrowserMainParts>
CleanContentBrowserClient::CreateBrowserMainParts(bool is_integration_test) {
  auto parts = std::make_unique<CleanBrowserMainParts>();
  browser_main_parts_ = parts.get();
  return parts;
}

std::unique_ptr<content::DevToolsManagerDelegate>
CleanContentBrowserClient::CreateDevToolsManagerDelegate() {
  // DevTools is intentionally disabled.
  return nullptr;
}

std::string CleanContentBrowserClient::GetAcceptLangs(
    content::BrowserContext* context) {
  return "en-US,en";
}

std::string CleanContentBrowserClient::GetUserAgent() {
  return embedder_support::GetUserAgent();
}

blink::UserAgentMetadata CleanContentBrowserClient::GetUserAgentMetadata() {
  blink::UserAgentMetadata meta = embedder_support::GetUserAgentMetadata();
  auto has_brand = [](const blink::UserAgentBrandList& list,
                      const std::string& name) {
    for (const auto& entry : list) {
      if (entry.brand == name) {
        return true;
      }
    }
    return false;
  };
  if (!has_brand(meta.brand_version_list, "Google Chrome")) {
    meta.brand_version_list.emplace_back("Google Chrome",
                                         CLEAN_ENGINE_MAJOR_VERSION);
  }
  if (!has_brand(meta.brand_full_version_list, "Google Chrome")) {
    meta.brand_full_version_list.emplace_back("Google Chrome",
                                              CLEAN_ENGINE_VERSION);
  }
  return meta;
}

base::FilePath
CleanContentBrowserClient::GetSandboxedStorageServiceDataDirectory() {
  return browser_context()->GetPath();
}

void CleanContentBrowserClient::OnNetworkServiceCreated(
    network::mojom::NetworkService* network_service) {
  // Explicitly disable automatic DoH upgrades so Chromium never silently probes
  // Google DNS (dns.google) or third-party DoH resolvers.
  network_service->ConfigureStubHostResolver(
      net::InsecureDnsMode::kEnabledBuiltIn,
      base::FeatureList::IsEnabled(net::features::kHappyEyeballsV3),
      net::SecureDnsMode::kOff, net::DnsOverHttpsConfig(),
      /*additional_dns_types_enabled=*/false,
      /*fallback_doh_nameservers=*/{});
}

void CleanContentBrowserClient::ConfigureNetworkContextParams(
    content::BrowserContext* context,
    bool in_memory,
    const base::FilePath& relative_partition_path,
    network::mojom::NetworkContextParams* network_context_params,
    cert_verifier::mojom::CertVerifierCreationParams*
        cert_verifier_creation_params) {
  network_context_params->user_agent = GetUserAgent();
  network_context_params->accept_language =
      net::HttpUtil::GenerateAcceptLanguageHeader(GetAcceptLangs(context));
  network_context_params->enable_zstd = true;
  network_context_params->http_cache_enabled = true;

  // Persist cookies, HSTS, and HTTP cache strictly locally on disk for normal
  // profiles — with macOS Keychain AES-256-GCM encryption for BOTH cookies and
  // the HTTP disk cache. Keep Incognito (off-the-record) sessions 100%
  // in-memory.
  if (!in_memory && context && !context->IsOffTheRecord()) {
    base::FilePath base_path = context->GetPath();
    if (!relative_partition_path.empty()) {
      base_path = base_path.Append(relative_partition_path);
    }

    if (!storage_encryption_) {
      storage_encryption_ =
          std::make_unique<CleanStorageEncryption>(context->GetPath());
    }

    // Remove any legacy unencrypted Cache/ folder from pre-encryption builds so
    // no plaintext cached web resources remain on disk.
    base::FilePath legacy_cache = base_path.Append(FILE_PATH_LITERAL("Cache"));
    if (base::DirectoryExists(legacy_cache)) {
      base::DeletePathRecursively(legacy_cache);
    }

    // Atomically re-encrypt any legacy pre-160 plaintext cookies in-place to
    // AES-256-GCM (+ VACUUM) before the Network Service opens the Cookies DB.
    storage_encryption_->MigrateLegacyPlaintextCookies(base_path);

    network_context_params->enable_encrypted_cookies = true;
    network_context_params->cookie_encryption_provider =
        storage_encryption_->BindCookieEncryptionProvider();
    network_context_params->enable_encrypted_http_cache = true;
    network_context_params->encryption_provider =
        storage_encryption_->BindCacheEncryptionProvider();

    network_context_params->file_paths =
        network::mojom::NetworkContextFilePaths::New();
    network_context_params->file_paths->data_directory =
        base_path.Append(FILE_PATH_LITERAL("Network"));
    network_context_params->file_paths->unsandboxed_data_path = base_path;
    network_context_params->file_paths->http_cache_directory =
        network::TransferableDirectory(
            base_path.Append(FILE_PATH_LITERAL("EncryptedCache")));
    network_context_params->file_paths->cookie_database_name =
        base::FilePath(FILE_PATH_LITERAL("Cookies"));
    network_context_params->file_paths->http_server_properties_file_name =
        base::FilePath(FILE_PATH_LITERAL("Network Persistent State"));
    network_context_params->file_paths->transport_security_persister_file_name =
        base::FilePath(FILE_PATH_LITERAL("TransportSecurity"));
    network_context_params->restore_old_session_cookies = false;
  } else {
    network_context_params->enable_encrypted_cookies = false;
    network_context_params->enable_encrypted_http_cache = false;
  }
}

std::vector<base::FilePath>
CleanContentBrowserClient::GetNetworkContextsParentDirectory() {
  return {browser_context()->GetPath()};
}

void CleanContentBrowserClient::WillCreateURLLoaderFactory(
    content::BrowserContext* browser_context,
    content::RenderFrameHost* frame,
    int render_process_id,
    URLLoaderFactoryType type,
    const url::Origin& request_initiator,
    const net::IsolationInfo& isolation_info,
    std::optional<int64_t> navigation_id,
    ukm::SourceIdObj ukm_source_id,
    network::URLLoaderFactoryBuilder& factory_builder,
    mojo::PendingRemote<network::mojom::TrustedURLLoaderHeaderClient>*
        header_client,
    bool* bypass_redirect_checks,
    bool* disable_secure_dns,
    network::mojom::URLLoaderFactoryOverridePtr* factory_override,
    scoped_refptr<base::SequencedTaskRunner> navigation_response_task_runner,
    bool is_for_network_service) {
  if (type != URLLoaderFactoryType::kDocumentSubResource &&
      type != URLLoaderFactoryType::kNavigation &&
      type != URLLoaderFactoryType::kWorkerMainResource &&
      type != URLLoaderFactoryType::kWorkerSubResource &&
      type != URLLoaderFactoryType::kServiceWorkerScript &&
      type != URLLoaderFactoryType::kServiceWorkerSubResource) {
    return;
  }

  GURL page_url;
  base::WeakPtr<content::WebContents> web_contents;
  if (frame) {
    if (content::WebContents* wc =
            content::WebContents::FromRenderFrameHost(frame)) {
      web_contents = wc->GetWeakPtr();
      page_url = wc->GetLastCommittedURL();
    }
    if (!page_url.is_valid()) {
      page_url = frame->GetMainFrame()->GetLastCommittedURL();
    }
  }
  if (!page_url.is_valid() && !request_initiator.opaque()) {
    page_url = request_initiator.GetURL();
  }

  auto [receiver, target_factory] = factory_builder.Append();
  AdblockURLLoaderFactory::Create(
      std::move(receiver), std::move(target_factory), page_url,
      std::move(web_contents), type == URLLoaderFactoryType::kNavigation);
}

bool CleanContentBrowserClient::WillInterceptWebSocket(
    content::RenderFrameHost* frame,
    content::BrowserContext* browser_context) {
  return CleanAdblockManager::Get()->IsGlobalEnabled();
}

void CleanContentBrowserClient::CreateWebSocket(
    content::RenderFrameHost* frame,
    WebSocketFactory factory,
    const GURL& url,
    const net::SiteForCookies& site_for_cookies,
    const std::optional<std::string>& user_agent,
    mojo::PendingRemote<network::mojom::WebSocketHandshakeClient>
        handshake_client,
    WebSocketOptions options) {
  GURL page_url;
  content::WebContents* wc = nullptr;
  if (frame) {
    wc = content::WebContents::FromRenderFrameHost(frame);
    if (wc) {
      page_url = wc->GetLastCommittedURL();
    }
    if (!page_url.is_valid()) {
      page_url = frame->GetMainFrame()->GetLastCommittedURL();
    }
  }

  auto result = CleanAdblockManager::Get()->CheckNetwork(
      url, page_url, "websocket", "get");
  if (result.should_block) {
    if (wc) {
      if (CleanWindow* win = CleanWindow::FromWebContents(wc)) {
        win->OnRequestBlocked(wc, url, "websocket");
      }
    }
    mojo::Remote<network::mojom::WebSocketHandshakeClient> client(
        std::move(handshake_client));
    client->OnFailure("Blocked by TraceShield", net::ERR_BLOCKED_BY_CLIENT, -1);
    return;
  }

  std::move(factory).Run(url, /*additional_headers=*/{},
                         std::move(handshake_client),
                         mojo::NullRemote(), std::move(options.header_client));
}

void CleanContentBrowserClient::OverrideWebPreferences(
    content::WebContents* web_contents,
    content::SiteInstance& main_frame_site,
    blink::web_pref::WebPreferences* prefs) {
  auto scheme = CurrentSystemColorScheme();
  prefs->preferred_color_scheme = scheme;
  prefs->preferred_root_scrollbar_color_scheme = scheme;
}

bool CleanContentBrowserClient::
    WebPreferencesNeedUpdateForColorRelatedStateChanges(
        content::WebContents& web_contents,
        const content::SiteInstance& main_frame_site) const {
  return web_contents.GetOrCreateWebPreferences().preferred_color_scheme !=
         CurrentSystemColorScheme();
}

bool CleanContentBrowserClient::HasErrorPage(int http_status_code) {
  return http_status_code >= 400 && http_status_code < 600;
}

void CleanContentBrowserClient::RegisterBrowserInterfaceBindersForFrame(
    content::RenderFrameHost* render_frame_host,
    mojo::BinderMapWithContext<content::RenderFrameHost*>* map) {
  map->Add<blink::mojom::BadgeService>(&BindBadgeServiceForFrame);
  map->Add<blink::mojom::ShareService>(&BindShareServiceForFrame);
  map->Add<blink::mojom::PersistentRendererPrefsService>(
      &EmptyFrameBinder<blink::mojom::PersistentRendererPrefsService>);
  map->Add<blink::mojom::SubAppsService>(
      &EmptyFrameBinder<blink::mojom::SubAppsService>);
  map->Add<blink::mojom::WebPrintingService>(
      &EmptyFrameBinder<blink::mojom::WebPrintingService>);
}

void CleanContentBrowserClient::RegisterBrowserInterfaceBindersForServiceWorker(
    content::BrowserContext* browser_context,
    const content::ServiceWorkerVersionBaseInfo& service_worker_version_info,
    mojo::BinderMapWithContext<const content::ServiceWorkerVersionBaseInfo&>*
        map) {
  map->Add<blink::mojom::BadgeService>(&BindBadgeServiceForServiceWorker);
}

content::WebAuthenticationDelegate*
CleanContentBrowserClient::GetWebAuthenticationDelegate() {
  if (!web_authentication_delegate_) {
    web_authentication_delegate_ =
        std::make_unique<CleanWebAuthenticationDelegate>();
  }
  return web_authentication_delegate_.get();
}

std::unique_ptr<content::AuthenticatorRequestClientDelegate>
CleanContentBrowserClient::GetWebAuthenticationRequestDelegate(
    content::RenderFrameHost* render_frame_host) {
  return std::make_unique<CleanAuthenticatorRequestDelegate>(render_frame_host);
}

}  // namespace clean_engine
