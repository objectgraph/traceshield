#include "traceshield/browser/clean_browser_main_parts.h"

#include <memory>
#include <utility>
#include <vector>

#include "base/command_line.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/memory/ref_counted_memory.h"
#include "base/run_loop.h"
#include "traceshield/adblock/clean_adblock_manager.h"
#include "traceshield/browser/clean_browser_context.h"
#include "traceshield/browser/clean_pinned_tabs.h"
#include "traceshield/browser/clean_settings.h"
#include "traceshield/browser/clean_site_permissions.h"
#include "traceshield/browser/clean_window.h"
#include "content/public/common/url_constants.h"
#include "net/base/filename_util.h"
#include "net/base/module/net_module.h"
#include "net/grit/net_resources.h"
#include "ui/base/resource/resource_bundle.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"

namespace clean_engine {

namespace {

std::vector<GURL> GetStartupURLs(bool start_incognito) {
  const base::CommandLine* cmd = base::CommandLine::ForCurrentProcess();
  const base::CommandLine::StringVector& args = cmd->GetArgs();
  if (args.empty()) {
    if (!start_incognito) {
      std::string homepage = CleanSettings::Get()->GetHomepageURL();
      if (!homepage.empty()) {
        GURL home_url(homepage);
        if (home_url.is_valid() && home_url.SchemeIsHTTPOrHTTPS()) {
          return {std::move(home_url)};
        }
      }
    }
    // Clean default — NEVER phones home to Google or any remote server.
    return {GURL(url::kAboutBlankURL)};
  }
  std::vector<GURL> urls;
  for (const auto& arg : args) {
    GURL url(arg);
    if (url.is_valid() && url.has_scheme()) {
      urls.push_back(std::move(url));
    } else {
      urls.push_back(net::FilePathToFileURL(
          base::MakeAbsoluteFilePath(base::FilePath(arg))));
    }
  }
  return urls;
}

scoped_refptr<base::RefCountedMemory> NetResourceProvider(int key) {
  if (key == IDR_DIR_HEADER_HTML) {
    return ui::ResourceBundle::GetSharedInstance().LoadDataResourceBytes(
        IDR_DIR_HEADER_HTML);
  }
  return nullptr;
}

}  // namespace

CleanBrowserMainParts::CleanBrowserMainParts() = default;
CleanBrowserMainParts::~CleanBrowserMainParts() = default;

CleanBrowserContext* CleanBrowserMainParts::off_the_record_browser_context() {
  if (!off_the_record_browser_context_) {
    off_the_record_browser_context_ = std::make_unique<CleanBrowserContext>(true);
  }
  return off_the_record_browser_context_.get();
}

void CleanBrowserMainParts::MaybeDestroyOffTheRecordContext() {
  if (!off_the_record_browser_context_) {
    return;
  }
  for (CleanWindow* win : CleanWindow::windows()) {
    if (win->is_incognito()) {
      return;
    }
  }
  CleanSitePermissions::Get()->ClearAll(/*off_the_record=*/true);
  off_the_record_browser_context_.reset();
}

int CleanBrowserMainParts::PreMainMessageLoopRun() {
  CleanAdblockManager::Get()->Initialize();

  const bool start_incognito =
      base::CommandLine::ForCurrentProcess()->HasSwitch("incognito");
  browser_context_ = std::make_unique<CleanBrowserContext>(false);

  CleanWindow::InitializePlatform();
  net::NetModule::SetResourceProvider(NetResourceProvider);

  CleanBrowserContext* initial_ctx =
      start_incognito ? off_the_record_browser_context()
                      : browser_context_.get();

  if (base::CommandLine::ForCurrentProcess()->HasSwitch("clear-data")) {
    CleanWindow::ClearAllDataForContext(browser_context_.get(),
                                        base::OnceClosure());
  }

  const bool has_cli_urls =
      !base::CommandLine::ForCurrentProcess()->GetArgs().empty();
  const std::vector<PinnedTabRecord> pinned =
      (!start_incognito && !has_cli_urls)
          ? CleanPinnedTabsStore::Get()->items()
          : std::vector<PinnedTabRecord>{};

  if (!pinned.empty()) {
    CleanWindow* win = CleanWindow::CreateNewWindow(
        initial_ctx, pinned[0].url, nullptr, gfx::Size());
    win->SetTabPinned(0, true, /*persist=*/false);
    for (size_t i = 1; i < pinned.size(); ++i) {
      win->AddTab(pinned[i].url, nullptr, /*select=*/false);
      win->SetTabPinned(i, true, /*persist=*/false);
    }
    win->SelectTab(0);
  } else {
    std::vector<GURL> urls = GetStartupURLs(start_incognito);
    CleanWindow* win = CleanWindow::CreateNewWindow(initial_ctx, urls[0],
                                                    nullptr, gfx::Size());
    for (size_t i = 1; i < urls.size(); ++i) {
      win->AddTab(urls[i], nullptr, /*select=*/(i == urls.size() - 1));
    }
  }
  return 0;
}

void CleanBrowserMainParts::WillRunMainMessageLoop(
    std::unique_ptr<base::RunLoop>& run_loop) {
  CleanWindow::SetMainMessageLoopQuitClosure(run_loop->QuitClosure());
}

void CleanBrowserMainParts::PostMainMessageLoopRun() {
  CleanWindow::Shutdown();
  CleanSitePermissions::Get()->ClearAll(/*off_the_record=*/true);
  off_the_record_browser_context_.reset();
  browser_context_.reset();
  CleanWindow::ShutdownPlatform();
}

}  // namespace clean_engine
