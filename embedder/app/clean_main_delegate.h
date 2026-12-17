#ifndef CLEAN_ENGINE_APP_CLEAN_MAIN_DELEGATE_H_
#define CLEAN_ENGINE_APP_CLEAN_MAIN_DELEGATE_H_

#include <memory>
#include <optional>
#include <string>
#include <variant>

#include "content/public/app/content_main_delegate.h"

namespace clean_engine {

class CleanContentBrowserClient;
class CleanContentClient;
class CleanContentRendererClient;
class CleanContentUtilityClient;

class CleanMainDelegate : public content::ContentMainDelegate {
 public:
  CleanMainDelegate();
  CleanMainDelegate(const CleanMainDelegate&) = delete;
  CleanMainDelegate& operator=(const CleanMainDelegate&) = delete;
  ~CleanMainDelegate() override;

  // content::ContentMainDelegate:
  std::optional<int> BasicStartupComplete() override;
  void PreSandboxStartup() override;
  std::optional<int> PreBrowserMain() override;
  std::variant<int, content::MainFunctionParams> RunProcess(
      const std::string& process_type,
      content::MainFunctionParams main_function_params) override;
  content::ContentClient* CreateContentClient() override;
  content::ContentBrowserClient* CreateContentBrowserClient() override;
  content::ContentRendererClient* CreateContentRendererClient() override;
  content::ContentUtilityClient* CreateContentUtilityClient() override;

 private:
  std::unique_ptr<CleanContentClient> content_client_;
  std::unique_ptr<CleanContentBrowserClient> browser_client_;
  std::unique_ptr<CleanContentRendererClient> renderer_client_;
  std::unique_ptr<CleanContentUtilityClient> utility_client_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_APP_CLEAN_MAIN_DELEGATE_H_
