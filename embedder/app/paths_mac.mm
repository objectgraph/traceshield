#include "traceshield/app/paths_mac.h"

#import <Foundation/Foundation.h>

#include "base/apple/bundle_locations.h"
#include "base/apple/foundation_util.h"
#include "base/base_paths.h"
#include "base/check_op.h"
#include "base/command_line.h"
#include "base/files/file_util.h"
#include "base/path_service.h"
#include "base/strings/sys_string_conversions.h"
#include "content/public/common/content_paths.h"

namespace clean_engine {

namespace {

base::FilePath GetContentsPath() {
  base::FilePath path;
  base::PathService::Get(base::FILE_EXE, &path);

  if (base::apple::IsBackgroundOnlyProcess()) {
    // Helper executable sits 9 levels inside Contents:
    // CleanEngine.app/Contents/Frameworks/CleanEngine Framework.framework/
    // Versions/C/Helpers/CleanEngine Helper.app/Contents/MacOS/CleanEngine Helper
    path = path.DirName()
               .DirName()
               .DirName()
               .DirName()
               .DirName()
               .DirName()
               .DirName()
               .DirName()
               .DirName();
  } else {
    path = path.DirName().DirName();
  }
  DCHECK_EQ("Contents", path.BaseName().value());
  return path;
}

base::FilePath GetFrameworksPath() {
  return GetContentsPath().Append("Frameworks");
}

}  // namespace

void OverrideFrameworkBundlePath() {
  base::FilePath framework_path =
      GetFrameworksPath().Append(CLEAN_ENGINE_PRODUCT_NAME " Framework.framework");
  base::apple::SetOverrideFrameworkBundlePath(framework_path);
}

void OverrideOuterBundlePath() {
  base::apple::SetOverrideOuterBundlePath(GetContentsPath().DirName());
}

void OverrideChildProcessPath() {
  base::FilePath helper_path =
      base::apple::FrameworkBundlePath()
          .Append("Helpers")
          .Append(CLEAN_ENGINE_PRODUCT_NAME " Helper.app")
          .Append("Contents")
          .Append("MacOS")
          .Append(CLEAN_ENGINE_PRODUCT_NAME " Helper");

  base::PathService::OverrideAndCreateIfNeeded(
      content::CHILD_PROCESS_EXE, helper_path, /*is_absolute=*/true,
      /*create=*/false);
}

void OverrideBundleID() {
  NSBundle* bundle = base::apple::OuterBundle();
  base::apple::SetBaseBundleIDOverride(
      base::SysNSStringToUTF8(bundle.bundleIdentifier));
}

base::FilePath GetResourcesPakFilePath() {
  NSString* pak_path =
      [base::apple::FrameworkBundle() pathForResource:@"traceshield"
                                               ofType:@"pak"];
  CHECK(pak_path) << "traceshield.pak missing from Framework bundle";
  return base::FilePath([pak_path fileSystemRepresentation]);
}

base::FilePath GetBundledFiltersDatPath() {
  NSString* path = [base::apple::FrameworkBundle() pathForResource:@"filters"
                                                            ofType:@"dat"];
  if (!path) {
    return base::FilePath();
  }
  return base::FilePath([path fileSystemRepresentation]);
}

base::FilePath GetBundledFiltersMetaPath() {
  NSString* path =
      [base::apple::FrameworkBundle() pathForResource:@"filters.dat"
                                               ofType:@"meta"];
  if (!path) {
    return base::FilePath();
  }
  return base::FilePath([path fileSystemRepresentation]);
}

base::FilePath GetBundledResourcesJsonPath() {
  NSString* path =
      [base::apple::FrameworkBundle() pathForResource:@"resources"
                                               ofType:@"json"];
  if (!path) {
    return base::FilePath();
  }
  return base::FilePath([path fileSystemRepresentation]);
}

base::FilePath GetUserDataDirectory() {
  const base::CommandLine* cmd = base::CommandLine::ForCurrentProcess();
  base::FilePath dir;
  if (cmd->HasSwitch("user-data-dir")) {
    dir = cmd->GetSwitchValuePath("user-data-dir");
    if (!dir.IsAbsolute()) {
      dir = base::MakeAbsoluteFilePath(dir);
    }
  }
  if (dir.empty()) {
    CHECK(base::PathService::Get(base::DIR_APP_DATA, &dir));
    dir = dir.Append(CLEAN_ENGINE_PRODUCT_NAME);
  }
  if (!base::PathExists(dir)) {
    base::CreateDirectory(dir);
  }
  return dir;
}

}  // namespace clean_engine
