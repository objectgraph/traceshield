#ifndef CLEAN_ENGINE_UTILITY_CLEAN_CONTENT_UTILITY_CLIENT_H_
#define CLEAN_ENGINE_UTILITY_CLEAN_CONTENT_UTILITY_CLIENT_H_

#include "content/public/utility/content_utility_client.h"

namespace clean_engine {

class CleanContentUtilityClient : public content::ContentUtilityClient {
 public:
  CleanContentUtilityClient();
  CleanContentUtilityClient(const CleanContentUtilityClient&) = delete;
  CleanContentUtilityClient& operator=(const CleanContentUtilityClient&) =
      delete;
  ~CleanContentUtilityClient() override;

  // content::ContentUtilityClient:
  void RegisterMainThreadServices(mojo::ServiceFactory& services) override;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_UTILITY_CLEAN_CONTENT_UTILITY_CLIENT_H_
