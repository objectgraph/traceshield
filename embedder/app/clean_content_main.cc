#include "traceshield/app/clean_content_main.h"

#include <utility>

#include "traceshield/app/clean_main_delegate.h"
#include "traceshield/app/paths_mac.h"
#include "content/public/app/content_main.h"

int ContentMain(int argc, const char** argv) {
  clean_engine::CleanMainDelegate delegate;
  content::ContentMainParams params(&delegate);
  params.argc = argc;
  params.argv = argv;

  clean_engine::OverrideFrameworkBundlePath();
  clean_engine::OverrideOuterBundlePath();
  clean_engine::OverrideChildProcessPath();
  clean_engine::OverrideBundleID();

  return content::ContentMain(std::move(params));
}
