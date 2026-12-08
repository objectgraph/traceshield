#ifndef CLEAN_ENGINE_ADBLOCK_ADBLOCK_URL_LOADER_FACTORY_H_
#define CLEAN_ENGINE_ADBLOCK_ADBLOCK_URL_LOADER_FACTORY_H_

#include "base/memory/self_deleting.h"
#include "base/memory/weak_ptr.h"
#include "mojo/public/cpp/bindings/pending_receiver.h"
#include "mojo/public/cpp/bindings/pending_remote.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "services/network/public/cpp/self_deleting_url_loader_factory.h"
#include "url/gurl.h"

namespace content {
class WebContents;
}

namespace clean_engine {

// Proxying URLLoaderFactory that evaluates every subresource, worker, and
// subframe request against adblock-rust before forwarding to the network
// service. Blocked requests are cancelled immediately with
// net::ERR_BLOCKED_BY_CLIENT without performing any DNS lookup or socket I/O.
class AdblockURLLoaderFactory : public network::SelfDeletingURLLoaderFactory {
 public:
  static void Create(
      mojo::PendingReceiver<network::mojom::URLLoaderFactory> factory_receiver,
      mojo::PendingRemote<network::mojom::URLLoaderFactory> target_factory,
      const GURL& page_url,
      base::WeakPtr<content::WebContents> web_contents,
      bool is_navigation_factory);

  AdblockURLLoaderFactory(
      mojo::PendingReceiver<network::mojom::URLLoaderFactory> factory_receiver,
      mojo::PendingRemote<network::mojom::URLLoaderFactory> target_factory,
      const GURL& page_url,
      base::WeakPtr<content::WebContents> web_contents,
      bool is_navigation_factory,
      base::SelfDeletingPassKey key);

  AdblockURLLoaderFactory(const AdblockURLLoaderFactory&) = delete;
  AdblockURLLoaderFactory& operator=(const AdblockURLLoaderFactory&) = delete;

 private:
  ~AdblockURLLoaderFactory() override;

  // network::mojom::URLLoaderFactory:
  void CreateLoaderAndStart(
      mojo::PendingReceiver<network::mojom::URLLoader> loader,
      int32_t request_id,
      uint32_t options,
      const network::ResourceRequest& request,
      mojo::PendingRemote<network::mojom::URLLoaderClient> client,
      const net::MutableNetworkTrafficAnnotationTag& traffic_annotation)
      override;

  void OnTargetFactoryDisconnect();

  mojo::Remote<network::mojom::URLLoaderFactory> target_factory_;
  GURL page_url_;
  base::WeakPtr<content::WebContents> web_contents_;
  bool is_navigation_factory_ = false;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_ADBLOCK_ADBLOCK_URL_LOADER_FACTORY_H_
