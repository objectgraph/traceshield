#include "traceshield/adblock/adblock_url_loader_factory.h"

#include <algorithm>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/base64.h"
#include "base/byte_size.h"
#include "base/containers/span.h"
#include "base/functional/bind.h"
#include "base/memory/scoped_refptr.h"
#include "base/strings/string_util.h"
#include "base/time/time.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/web_contents.h"
#include "mojo/public/cpp/bindings/receiver.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "mojo/public/cpp/system/data_pipe.h"
#include "net/base/net_errors.h"
#include "net/http/http_response_headers.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/content_security_policy/content_security_policy.h"
#include "services/network/public/cpp/http_request_headers_update_params.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/url_loader_completion_status.h"
#include "services/network/public/mojom/content_security_policy.mojom.h"
#include "services/network/public/mojom/early_hints.mojom.h"
#include "services/network/public/mojom/fetch_api.mojom-shared.h"
#include "services/network/public/mojom/parsed_headers.mojom.h"
#include "services/network/public/mojom/url_loader.mojom.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "traceshield/adblock/clean_adblock_manager.h"
#include "traceshield/browser/clean_window.h"

namespace clean_engine {

namespace {

const char* DestinationToAdblockType(network::mojom::RequestDestination dest,
                                     bool is_outermost_main_frame) {
  if (is_outermost_main_frame) {
    return "document";
  }
  switch (dest) {
    case network::mojom::RequestDestination::kDocument:
    case network::mojom::RequestDestination::kIframe:
    case network::mojom::RequestDestination::kFrame:
    case network::mojom::RequestDestination::kFencedframe:
      return "sub_frame";
    case network::mojom::RequestDestination::kScript:
    case network::mojom::RequestDestination::kServiceWorker:
    case network::mojom::RequestDestination::kSharedWorker:
    case network::mojom::RequestDestination::kWorker:
    case network::mojom::RequestDestination::kAudioWorklet:
    case network::mojom::RequestDestination::kPaintWorklet:
      return "script";
    case network::mojom::RequestDestination::kStyle:
    case network::mojom::RequestDestination::kXslt:
      return "stylesheet";
    case network::mojom::RequestDestination::kImage:
      return "image";
    case network::mojom::RequestDestination::kFont:
      return "font";
    case network::mojom::RequestDestination::kAudio:
    case network::mojom::RequestDestination::kVideo:
    case network::mojom::RequestDestination::kTrack:
      return "media";
    case network::mojom::RequestDestination::kObject:
    case network::mojom::RequestDestination::kEmbed:
      return "object";
    case network::mojom::RequestDestination::kReport:
      return "ping";
    case network::mojom::RequestDestination::kEmpty:
      return "xmlhttprequest";
    default:
      return "other";
  }
}

void NotifyWindowBlockedOnUI(base::WeakPtr<content::WebContents> web_contents,
                             GURL blocked_url,
                             std::string resource_type) {
  if (!web_contents) {
    return;
  }
  if (CleanWindow* win = CleanWindow::FromWebContents(web_contents.get())) {
    win->OnRequestBlocked(web_contents.get(), blocked_url, resource_type);
  }
}

// Parses a `data:<mime>;base64,<payload>` surrogate URI returned by
// adblock-rust and delivers it directly to |client| as an in-memory 200 OK
// response (zero network traffic, keeps pages from triggering anti-adblock).
// Returns false if parsing fails so the caller can fall back to hard block.
bool TryServeSurrogateResponse(
    const std::string& data_url,
    network::mojom::URLLoaderClient* client) {
  constexpr std::string_view kDataPrefix = "data:";
  constexpr std::string_view kBase64Marker = ";base64,";
  if (!base::StartsWith(data_url, kDataPrefix)) {
    return false;
  }
  size_t marker_pos = data_url.find(kBase64Marker, kDataPrefix.size());
  if (marker_pos == std::string::npos) {
    return false;
  }
  std::string mime =
      data_url.substr(kDataPrefix.size(), marker_pos - kDataPrefix.size());
  if (mime.empty()) {
    mime = "application/octet-stream";
  }
  std::string_view b64_payload =
      std::string_view(data_url).substr(marker_pos + kBase64Marker.size());

  std::string body;
  if (!b64_payload.empty() && !base::Base64Decode(b64_payload, &body)) {
    return false;
  }

  auto headers = net::HttpResponseHeaders::TryToCreate("HTTP/1.1 200 OK");
  if (!headers) {
    return false;
  }
  headers->AddHeader("Content-Type", mime);
  headers->AddHeader("Access-Control-Allow-Origin", "*");
  headers->AddHeader("Cache-Control", "no-store");

  auto head = network::mojom::URLResponseHead::New();
  head->headers = headers;
  head->mime_type = mime;
  head->content_length = static_cast<int64_t>(body.size());
  head->encoded_data_length = static_cast<int64_t>(body.size());
  head->request_time = base::Time::Now();
  head->response_time = head->request_time;

  MojoCreateDataPipeOptions pipe_opts;
  pipe_opts.struct_size = sizeof(MojoCreateDataPipeOptions);
  pipe_opts.flags = MOJO_CREATE_DATA_PIPE_FLAG_NONE;
  pipe_opts.element_num_bytes = 1;
  pipe_opts.capacity_num_bytes =
      static_cast<uint32_t>(std::max<size_t>(body.size(), 4096));

  mojo::ScopedDataPipeProducerHandle producer;
  mojo::ScopedDataPipeConsumerHandle consumer;
  if (mojo::CreateDataPipe(&pipe_opts, producer, consumer) != MOJO_RESULT_OK) {
    return false;
  }

  if (!body.empty()) {
    size_t written = 0;
    MojoResult write_res =
        producer->WriteData(base::as_byte_span(body), MOJO_WRITE_DATA_FLAG_NONE,
                            written);
    if (write_res != MOJO_RESULT_OK || written != body.size()) {
      return false;
    }
  }
  // Close producer so the consumer sees EOF immediately after reading |body|.
  producer.reset();

  client->OnReceiveResponse(std::move(head), std::move(consumer), std::nullopt);
  network::URLLoaderCompletionStatus status(net::OK);
  const base::ByteSize body_bytes(body.size());
  status.encoded_data_length = body_bytes;
  status.encoded_body_length = body_bytes;
  status.decoded_body_length = body_bytes;
  client->OnComplete(status);
  return true;
}

void CompleteBlockedRequest(
    const CleanAdblockManager::CheckResult& result,
    base::WeakPtr<content::WebContents> web_contents,
    const GURL& blocked_url,
    const std::string& resource_type,
    network::mojom::URLLoaderClient* client) {
  content::GetUIThreadTaskRunner({})->PostTask(
      FROM_HERE, base::BindOnce(&NotifyWindowBlockedOnUI,
                                std::move(web_contents), blocked_url,
                                resource_type));
  if (!result.redirect_data_url.empty() &&
      TryServeSurrogateResponse(result.redirect_data_url, client)) {
    return;
  }
  client->OnComplete(
      network::URLLoaderCompletionStatus(net::ERR_BLOCKED_BY_CLIENT));
}

// Self-deleting per-request proxy that intercepts HTTP redirects
// (`OnReceiveRedirect`) to block tracker redirect chains and injects `$csp=`
// response headers (`OnReceiveResponse`) on documents and iframes.
class AdblockProxyingURLLoader : public network::mojom::URLLoader,
                                 public network::mojom::URLLoaderClient {
 public:
  AdblockProxyingURLLoader(
      mojo::PendingReceiver<network::mojom::URLLoader> loader_receiver,
      mojo::PendingRemote<network::mojom::URLLoaderClient> client_remote,
      network::mojom::URLLoaderFactory* target_factory,
      int32_t request_id,
      uint32_t options,
      const network::ResourceRequest& request,
      const net::MutableNetworkTrafficAnnotationTag& traffic_annotation,
      GURL source_url,
      std::string resource_type,
      bool is_main_doc,
      base::WeakPtr<content::WebContents> web_contents)
      : source_url_(std::move(source_url)),
        current_url_(request.url),
        method_(request.method),
        resource_type_(std::move(resource_type)),
        is_main_doc_(is_main_doc),
        web_contents_(std::move(web_contents)),
        proxied_loader_receiver_(this, std::move(loader_receiver)),
        forwarding_client_(std::move(client_remote)) {
    proxied_loader_receiver_.set_disconnect_handler(base::BindOnce(
        &AdblockProxyingURLLoader::DestroySelf, base::Unretained(this)));
    forwarding_client_.set_disconnect_handler(base::BindOnce(
        &AdblockProxyingURLLoader::DestroySelf, base::Unretained(this)));

    auto target_client_remote =
        target_client_receiver_.BindNewPipeAndPassRemote();
    target_client_receiver_.set_disconnect_handler(base::BindOnce(
        &AdblockProxyingURLLoader::DestroySelf, base::Unretained(this)));

    target_factory->CreateLoaderAndStart(
        target_loader_.BindNewPipeAndPassReceiver(), request_id, options,
        request, std::move(target_client_remote), traffic_annotation);
  }

  ~AdblockProxyingURLLoader() override = default;

  // network::mojom::URLLoader:
  void FollowRedirect(
      network::HttpRequestHeadersUpdateParams headers_update_params,
      const std::optional<GURL>& new_url) override {
    if (new_url.has_value() && new_url->is_valid()) {
      current_url_ = *new_url;
    }
    if (target_loader_) {
      target_loader_->FollowRedirect(std::move(headers_update_params), new_url);
    }
  }

  void SetPriority(net::RequestPriority priority,
                   int32_t intra_priority_value) override {
    if (target_loader_) {
      target_loader_->SetPriority(priority, intra_priority_value);
    }
  }

  // network::mojom::URLLoaderClient:
  void OnReceiveEarlyHints(network::mojom::EarlyHintsPtr early_hints) override {
    forwarding_client_->OnReceiveEarlyHints(std::move(early_hints));
  }

  void OnReceiveResponse(
      network::mojom::URLResponseHeadPtr head,
      mojo::ScopedDataPipeConsumerHandle body,
      std::optional<mojo_base::BigBuffer> cached_metadata) override {
    if (head &&
        (resource_type_ == "document" || resource_type_ == "sub_frame")) {
      std::string csp = CleanAdblockManager::Get()->GetCspDirectives(
          current_url_, source_url_, resource_type_, method_);
      if (!csp.empty()) {
        if (head->headers) {
          head->headers->AddHeader("Content-Security-Policy", csp);
        }
        if (!head->parsed_headers) {
          head->parsed_headers = network::mojom::ParsedHeaders::New();
        }
        auto parsed = network::ParseContentSecurityPolicies(
            csp, network::mojom::ContentSecurityPolicyType::kEnforce,
            network::mojom::ContentSecurityPolicySource::kHTTP, current_url_);
        for (auto& policy : parsed) {
          head->parsed_headers->content_security_policy.push_back(
              std::move(policy));
        }
      }
    }
    forwarding_client_->OnReceiveResponse(std::move(head), std::move(body),
                                          std::move(cached_metadata));
  }

  void OnReceiveRedirect(const net::RedirectInfo& redirect_info,
                         network::mojom::URLResponseHeadPtr head) override {
    auto result = CleanAdblockManager::Get()->CheckNetwork(
        redirect_info.new_url, source_url_, resource_type_,
        redirect_info.new_method);
    if (result.should_block && !is_main_doc_) {
      target_loader_.reset();
      target_client_receiver_.reset();
      CompleteBlockedRequest(result, web_contents_, redirect_info.new_url,
                             resource_type_, forwarding_client_.get());
      DestroySelf();
      return;
    }

    current_url_ = redirect_info.new_url;
    method_ = redirect_info.new_method;
    forwarding_client_->OnReceiveRedirect(redirect_info, std::move(head));
  }

  void OnUploadProgress(int64_t current_position,
                        int64_t total_size,
                        OnUploadProgressCallback callback) override {
    forwarding_client_->OnUploadProgress(current_position, total_size,
                                         std::move(callback));
  }

  void OnTransferSizeUpdated(int32_t transfer_size_diff) override {
    forwarding_client_->OnTransferSizeUpdated(transfer_size_diff);
  }

  void OnComplete(const network::URLLoaderCompletionStatus& status) override {
    forwarding_client_->OnComplete(status);
    DestroySelf();
  }

 private:
  void DestroySelf() { delete this; }

  GURL source_url_;
  GURL current_url_;
  std::string method_;
  std::string resource_type_;
  bool is_main_doc_ = false;
  base::WeakPtr<content::WebContents> web_contents_;

  mojo::Receiver<network::mojom::URLLoader> proxied_loader_receiver_;
  mojo::Remote<network::mojom::URLLoaderClient> forwarding_client_;
  mojo::Remote<network::mojom::URLLoader> target_loader_;
  mojo::Receiver<network::mojom::URLLoaderClient> target_client_receiver_{this};
};

}  // namespace

// static
void AdblockURLLoaderFactory::Create(
    mojo::PendingReceiver<network::mojom::URLLoaderFactory> factory_receiver,
    mojo::PendingRemote<network::mojom::URLLoaderFactory> target_factory,
    const GURL& page_url,
    base::WeakPtr<content::WebContents> web_contents,
    bool is_navigation_factory) {
  base::MakeSelfDeleting<AdblockURLLoaderFactory>(
      std::move(factory_receiver), std::move(target_factory), page_url,
      std::move(web_contents), is_navigation_factory);
}

AdblockURLLoaderFactory::AdblockURLLoaderFactory(
    mojo::PendingReceiver<network::mojom::URLLoaderFactory> factory_receiver,
    mojo::PendingRemote<network::mojom::URLLoaderFactory> target_factory,
    const GURL& page_url,
    base::WeakPtr<content::WebContents> web_contents,
    bool is_navigation_factory,
    base::SelfDeletingPassKey key)
    : network::SelfDeletingURLLoaderFactory(std::move(factory_receiver), key),
      target_factory_(std::move(target_factory)),
      page_url_(page_url),
      web_contents_(std::move(web_contents)),
      is_navigation_factory_(is_navigation_factory) {
  target_factory_.set_disconnect_handler(
      base::BindOnce(&AdblockURLLoaderFactory::OnTargetFactoryDisconnect,
                     base::Unretained(this)));
}

AdblockURLLoaderFactory::~AdblockURLLoaderFactory() = default;

void AdblockURLLoaderFactory::OnTargetFactoryDisconnect() {
  DisconnectReceiversAndDestroy();
}

void AdblockURLLoaderFactory::CreateLoaderAndStart(
    mojo::PendingReceiver<network::mojom::URLLoader> loader,
    int32_t request_id,
    uint32_t options,
    const network::ResourceRequest& request,
    mojo::PendingRemote<network::mojom::URLLoaderClient> client,
    const net::MutableNetworkTrafficAnnotationTag& traffic_annotation) {
  const bool is_main_doc =
      is_navigation_factory_ && request.is_outermost_main_frame;
  const char* resource_type =
      DestinationToAdblockType(request.destination, is_main_doc);

  // Resolve the live top-level page URL so SPA navigations and early loads
  // never evaluate `$third-party` / `$domain=` rules against a stale URL.
  GURL source_url;
  if (is_main_doc) {
    source_url = request.url;
  } else if (content::BrowserThread::CurrentlyOn(content::BrowserThread::UI) &&
             web_contents_) {
    source_url = web_contents_->GetLastCommittedURL();
  }
  if (!source_url.is_valid() && request.trusted_params.has_value() &&
      request.trusted_params->isolation_info.top_frame_origin().has_value()) {
    source_url =
        request.trusted_params->isolation_info.top_frame_origin()->GetURL();
  }
  if (!source_url.is_valid()) {
    source_url = page_url_;
  }
  if (!source_url.is_valid() && request.request_initiator.has_value()) {
    source_url = request.request_initiator->GetURL();
  }

  auto result = CleanAdblockManager::Get()->CheckNetwork(
      request.url, source_url, resource_type, request.method);

  if (result.should_block && !is_main_doc) {
    mojo::Remote<network::mojom::URLLoaderClient> client_remote(
        std::move(client));
    CompleteBlockedRequest(result, web_contents_, request.url,
                           std::string(resource_type), client_remote.get());
    return;
  }

  network::ResourceRequest forwarded = request;
  if (result.rewritten_url.is_valid()) {
    forwarded.url = result.rewritten_url;
  }

  // Proxy HTTP(S) requests so we also inspect 301/302 redirect chains and
  // inject `$csp=` directives on documents/subframes.
  if (forwarded.url.SchemeIsHTTPOrHTTPS()) {
    new AdblockProxyingURLLoader(
        std::move(loader), std::move(client), target_factory_.get(), request_id,
        options, forwarded, traffic_annotation, std::move(source_url),
        std::string(resource_type), is_main_doc, web_contents_);
    return;
  }

  target_factory_->CreateLoaderAndStart(std::move(loader), request_id, options,
                                        forwarded, std::move(client),
                                        traffic_annotation);
}

}  // namespace clean_engine
