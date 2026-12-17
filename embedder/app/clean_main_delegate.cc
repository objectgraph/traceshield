#include "traceshield/app/clean_main_delegate.h"

#include <stdio.h>

#include <memory>
#include <utility>

#include "base/command_line.h"
#include "base/logging.h"
#include "base/logging/logging_settings.h"
#include "base/process/current_process.h"
#include "traceshield/app/paths_mac.h"
#include "traceshield/browser/clean_application_mac.h"
#include "traceshield/browser/clean_content_browser_client.h"
#include "traceshield/common/clean_content_client.h"
#include "traceshield/renderer/clean_content_renderer_client.h"
#include "traceshield/utility/clean_content_utility_client.h"
#include "content/public/common/content_switches.h"
#include "sandbox/policy/switches.h"
#include "ui/base/resource/resource_bundle.h"

namespace clean_engine {

CleanMainDelegate::CleanMainDelegate() = default;
CleanMainDelegate::~CleanMainDelegate() = default;

std::optional<int> CleanMainDelegate::BasicStartupComplete() {
  base::CommandLine& cmd = *base::CommandLine::ForCurrentProcess();

  // Enforce non-negotiable security invariants in the browser process.
  if (!cmd.HasSwitch(switches::kProcessType)) {
    if (cmd.HasSwitch(sandbox::policy::switches::kNoSandbox) ||
        cmd.HasSwitch(sandbox::policy::switches::kDisableGpuSandbox) ||
        cmd.HasSwitch(switches::kSingleProcess) ||
        cmd.HasSwitch(switches::kDisableSiteIsolation)) {
      fprintf(stderr,
              "TraceShield refuses to start with sandbox or site isolation "
              "disabled.\n");
      return 1;
    }

    // Strip any DevTools / remote debugging flags.
    cmd.RemoveSwitch(switches::kRemoteDebuggingPort);
    cmd.RemoveSwitch(switches::kRemoteDebuggingPipe);
    cmd.RemoveSwitch(switches::kRemoteAllowOrigins);

    // Always enforce strict Site Isolation.
    if (!cmd.HasSwitch(switches::kSitePerProcess)) {
      cmd.AppendSwitch(switches::kSitePerProcess);
    }
  }

  logging::LoggingSettings log_settings;
  log_settings.logging_dest = logging::LOG_TO_STDERR;
  logging::InitLogging(log_settings);

  return std::nullopt;
}

void CleanMainDelegate::PreSandboxStartup() {
  ui::ResourceBundle::InitSharedInstanceWithPakPath(GetResourcesPakFilePath());
}

std::optional<int> CleanMainDelegate::PreBrowserMain() {
  std::optional<int> exit_code =
      content::ContentMainDelegate::PreBrowserMain();
  if (exit_code.has_value()) {
    return exit_code;
  }
  RegisterCleanCrApp();
  return std::nullopt;
}

std::variant<int, content::MainFunctionParams> CleanMainDelegate::RunProcess(
    const std::string& process_type,
    content::MainFunctionParams main_function_params) {
  if (process_type.empty()) {
    base::CurrentProcess::GetInstance().SetProcessType(
        base::CurrentProcessType::PROCESS_BROWSER);
  }
  return std::move(main_function_params);
}

content::ContentClient* CleanMainDelegate::CreateContentClient() {
  content_client_ = std::make_unique<CleanContentClient>();
  return content_client_.get();
}

content::ContentBrowserClient* CleanMainDelegate::CreateContentBrowserClient() {
  browser_client_ = std::make_unique<CleanContentBrowserClient>();
  return browser_client_.get();
}

content::ContentRendererClient*
CleanMainDelegate::CreateContentRendererClient() {
  renderer_client_ = std::make_unique<CleanContentRendererClient>();
  return renderer_client_.get();
}

content::ContentUtilityClient* CleanMainDelegate::CreateContentUtilityClient() {
  utility_client_ = std::make_unique<CleanContentUtilityClient>();
  return utility_client_.get();
}

}  // namespace clean_engine
