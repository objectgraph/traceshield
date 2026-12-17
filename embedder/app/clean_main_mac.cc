#include <dlfcn.h>
#include <errno.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <memory>

#include "base/allocator/early_zone_registration_apple.h"
#include "base/compiler_specific.h"

#if defined(HELPER_EXECUTABLE)
#include "sandbox/mac/seatbelt_exec.h"  // nogncheck
#endif

namespace {
using ContentMainPtr = int (*)(int, char**);
}  // namespace

int main(int argc, char* argv[]) {
  partition_alloc::EarlyMallocZoneRegistration();

  uint32_t exec_path_size = 0;
  int rv = _NSGetExecutablePath(nullptr, &exec_path_size);
  if (rv != -1) {
    fprintf(stderr, "_NSGetExecutablePath: get length failed\n");
    abort();
  }

  std::unique_ptr<char[]> exec_path(new char[exec_path_size]);
  rv = _NSGetExecutablePath(exec_path.get(), &exec_path_size);
  if (rv != 0) {
    fprintf(stderr, "_NSGetExecutablePath: get path failed\n");
    abort();
  }

#if defined(HELPER_EXECUTABLE)
  // Restore default SIGTERM handling in child helpers so they do not inherit
  // SIG_IGN from the browser process's dispatch_source signal handler.
  signal(SIGTERM, SIG_DFL);

  sandbox::SeatbeltExecServer::CreateFromArgumentsResult seatbelt =
      sandbox::SeatbeltExecServer::CreateFromArguments(exec_path.get(), argc,
                                                       argv);
  if (seatbelt.sandbox_required) {
    if (!seatbelt.server) {
      fprintf(stderr, "Failed to create seatbelt sandbox server.\n");
      abort();
    }
    if (!seatbelt.server->InitializeSandbox()) {
      fprintf(stderr, "Failed to initialize seatbelt sandbox.\n");
      abort();
    }
  }

  const char rel_path[] = "../../../../" CLEAN_ENGINE_PRODUCT_NAME " Framework";
#else
  const char rel_path[] =
      "../Frameworks/" CLEAN_ENGINE_PRODUCT_NAME
      " Framework.framework/" CLEAN_ENGINE_PRODUCT_NAME " Framework";
#endif

  const char* parent_dir = dirname(exec_path.get());
  if (!parent_dir) {
    UNSAFE_TODO(
        fprintf(stderr, "dirname %s: %s\n", exec_path.get(), strerror(errno)));
    abort();
  }

  const size_t parent_dir_len = UNSAFE_TODO(strlen(parent_dir));
  const size_t rel_path_len = UNSAFE_TODO(strlen(rel_path));
  const size_t framework_path_size = parent_dir_len + rel_path_len + 2;
  std::unique_ptr<char[]> framework_path(new char[framework_path_size]);
  UNSAFE_TODO(snprintf(framework_path.get(), framework_path_size, "%s/%s",
                       parent_dir, rel_path));

  void* library =
      dlopen(framework_path.get(), RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST);
  if (!library) {
    UNSAFE_TODO(
        fprintf(stderr, "dlopen %s: %s\n", framework_path.get(), dlerror()));
    abort();
  }

  const ContentMainPtr content_main =
      reinterpret_cast<ContentMainPtr>(dlsym(library, "ContentMain"));
  if (!content_main) {
    UNSAFE_TODO(fprintf(stderr, "dlsym ContentMain: %s\n", dlerror()));
    abort();
  }

  rv = content_main(argc, argv);
  exit(rv);
}
