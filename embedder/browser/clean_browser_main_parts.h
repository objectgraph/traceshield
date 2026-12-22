#ifndef CLEAN_ENGINE_BROWSER_CLEAN_BROWSER_MAIN_PARTS_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_BROWSER_MAIN_PARTS_H_

#include <memory>

#include "content/public/browser/browser_main_parts.h"

namespace clean_engine {

class CleanBrowserContext;

class CleanBrowserMainParts : public content::BrowserMainParts {
 public:
  CleanBrowserMainParts();
  CleanBrowserMainParts(const CleanBrowserMainParts&) = delete;
  CleanBrowserMainParts& operator=(const CleanBrowserMainParts&) = delete;
  ~CleanBrowserMainParts() override;

  // content::BrowserMainParts:
  void PreCreateMainMessageLoop() override;
  int PreMainMessageLoopRun() override;
  void WillRunMainMessageLoop(
      std::unique_ptr<base::RunLoop>& run_loop) override;
  void PostMainMessageLoopRun() override;

  CleanBrowserContext* browser_context() { return browser_context_.get(); }
  CleanBrowserContext* off_the_record_browser_context();
  CleanBrowserContext* existing_off_the_record_browser_context() {
    return off_the_record_browser_context_.get();
  }
  void MaybeDestroyOffTheRecordContext();

 private:
  std::unique_ptr<CleanBrowserContext> browser_context_;
  std::unique_ptr<CleanBrowserContext> off_the_record_browser_context_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_BROWSER_MAIN_PARTS_H_
