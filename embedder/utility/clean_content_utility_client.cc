#include "traceshield/utility/clean_content_utility_client.h"

#include <memory>
#include <utility>

#include "components/services/print_compositor/print_compositor_impl.h"
#include "components/services/print_compositor/public/mojom/print_compositor.mojom.h"
#include "content/public/utility/utility_thread.h"
#include "mojo/public/cpp/bindings/service_factory.h"

namespace clean_engine {

namespace {

auto RunPrintCompositor(
    mojo::PendingReceiver<printing::mojom::PrintCompositor> receiver) {
  return std::make_unique<printing::PrintCompositorImpl>(
      std::move(receiver), /*initialize_environment=*/true,
      content::UtilityThread::Get()->GetIOTaskRunner());
}

}  // namespace

CleanContentUtilityClient::CleanContentUtilityClient() = default;
CleanContentUtilityClient::~CleanContentUtilityClient() = default;

void CleanContentUtilityClient::RegisterMainThreadServices(
    mojo::ServiceFactory& services) {
  services.Add(RunPrintCompositor);
}

}  // namespace clean_engine
