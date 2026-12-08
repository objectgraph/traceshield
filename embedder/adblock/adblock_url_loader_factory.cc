#include "traceshield/adblock/adblock_url_loader_factory.h"

#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "traceshield/adblock/clean_adblock_manager.h"
#include "traceshield/browser/clean_window.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/web_contents.h"
#include "net/base/net_errors.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/url_loader_completion_status.h"
#include "services/network/public/mojom/fetch_api.mojom-shared.h"
#include "services/network/public/mojom/url_loader.mojom.h"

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

  GURL source_url = page_url_;
  if (!source_url.is_valid() && request.request_initiator.has_value()) {
    source_url = request.request_initiator->GetURL();
  }

  auto result = CleanAdblockManager::Get()->CheckNetwork(
      request.url, source_url, resource_type, request.method);

  if (result.should_block && !is_main_doc) {
    content::GetUIThreadTaskRunner({})->PostTask(
        FROM_HERE, base::BindOnce(&NotifyWindowBlockedOnUI, web_contents_,
                                  request.url, std::string(resource_type)));
    mojo::Remote<network::mojom::URLLoaderClient> client_remote(
        std::move(client));
    client_remote->OnComplete(
        network::URLLoaderCompletionStatus(net::ERR_BLOCKED_BY_CLIENT));
    return;
  }

  if (result.rewritten_url.is_valid()) {
    network::ResourceRequest modified = request;
    modified.url = result.rewritten_url;
    target_factory_->CreateLoaderAndStart(std::move(loader), request_id,
                                          options, modified, std::move(client),
                                          traffic_annotation);
    return;
  }

  target_factory_->CreateLoaderAndStart(std::move(loader), request_id, options,
                                        request, std::move(client),
                                        traffic_annotation);
}

}  // namespace clean_engine
