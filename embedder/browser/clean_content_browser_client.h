#ifndef CLEAN_ENGINE_BROWSER_CLEAN_CONTENT_BROWSER_CLIENT_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_CONTENT_BROWSER_CLIENT_H_

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/memory/raw_ptr.h"
#include "content/public/browser/content_browser_client.h"

namespace clean_engine {

class CleanBrowserContext;
class CleanBrowserMainParts;
class CleanStorageEncryption;
class CleanWebAuthenticationDelegate;

class CleanContentBrowserClient : public content::ContentBrowserClient {
 public:
  static CleanContentBrowserClient* Get();

  CleanContentBrowserClient();
  CleanContentBrowserClient(const CleanContentBrowserClient&) = delete;
  CleanContentBrowserClient& operator=(const CleanContentBrowserClient&) =
      delete;
  ~CleanContentBrowserClient() override;

  CleanBrowserContext* browser_context();
  CleanBrowserContext* off_the_record_browser_context();
  CleanBrowserContext* existing_off_the_record_browser_context();
  void MaybeDestroyOffTheRecordContext();

  // content::ContentBrowserClient:
  std::unique_ptr<content::BrowserMainParts> CreateBrowserMainParts(
      bool is_integration_test) override;
  std::unique_ptr<content::DevToolsManagerDelegate>
  CreateDevToolsManagerDelegate() override;
  std::string GetAcceptLangs(content::BrowserContext* context) override;
  std::string GetUserAgent() override;
  blink::UserAgentMetadata GetUserAgentMetadata() override;
  base::FilePath GetSandboxedStorageServiceDataDirectory() override;
  void OnNetworkServiceCreated(
      network::mojom::NetworkService* network_service) override;
  void ConfigureNetworkContextParams(
      content::BrowserContext* context,
      bool in_memory,
      const base::FilePath& relative_partition_path,
      network::mojom::NetworkContextParams* network_context_params,
      cert_verifier::mojom::CertVerifierCreationParams*
          cert_verifier_creation_params) override;
  std::vector<base::FilePath> GetNetworkContextsParentDirectory() override;
  void WillCreateURLLoaderFactory(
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
      bool is_for_network_service) override;
  bool WillInterceptWebSocket(
      content::RenderFrameHost* frame,
      content::BrowserContext* browser_context) override;
  void CreateWebSocket(
      content::RenderFrameHost* frame,
      WebSocketFactory factory,
      const GURL& url,
      const net::SiteForCookies& site_for_cookies,
      const std::optional<std::string>& user_agent,
      mojo::PendingRemote<network::mojom::WebSocketHandshakeClient>
          handshake_client,
      WebSocketOptions options) override;
  void OverrideWebPreferences(content::WebContents* web_contents,
                              content::SiteInstance& main_frame_site,
                              blink::web_pref::WebPreferences* prefs) override;
  bool WebPreferencesNeedUpdateForColorRelatedStateChanges(
      content::WebContents& web_contents,
      const content::SiteInstance& main_frame_site) const override;
  bool HasErrorPage(int http_status_code) override;
  void RegisterBrowserInterfaceBindersForFrame(
      content::RenderFrameHost* render_frame_host,
      mojo::BinderMapWithContext<content::RenderFrameHost*>* map) override;
  void RegisterAssociatedInterfaceBindersForRenderFrameHost(
      content::RenderFrameHost& render_frame_host,
      blink::AssociatedInterfaceRegistry& associated_registry) override;
  void RegisterBrowserInterfaceBindersForServiceWorker(
      content::BrowserContext* browser_context,
      const content::ServiceWorkerVersionBaseInfo& service_worker_version_info,
      mojo::BinderMapWithContext<const content::ServiceWorkerVersionBaseInfo&>*
          map) override;
  content::WebAuthenticationDelegate* GetWebAuthenticationDelegate() override;
  std::unique_ptr<content::AuthenticatorRequestClientDelegate>
  GetWebAuthenticationRequestDelegate(
      content::RenderFrameHost* render_frame_host) override;
  download::QuarantineConnectionCallback GetQuarantineConnectionCallback()
      override;

 private:
  raw_ptr<CleanBrowserMainParts, DanglingUntriaged> browser_main_parts_ =
      nullptr;
  std::unique_ptr<CleanStorageEncryption> storage_encryption_;
  std::unique_ptr<CleanWebAuthenticationDelegate> web_authentication_delegate_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_CONTENT_BROWSER_CLIENT_H_
