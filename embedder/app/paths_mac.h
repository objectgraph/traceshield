#ifndef CLEAN_ENGINE_APP_PATHS_MAC_H_
#define CLEAN_ENGINE_APP_PATHS_MAC_H_

#include "base/files/file_path.h"

namespace clean_engine {

void OverrideFrameworkBundlePath();
void OverrideOuterBundlePath();
void OverrideChildProcessPath();
void OverrideBundleID();
base::FilePath GetResourcesPakFilePath();
base::FilePath GetBundledFiltersDatPath();
base::FilePath GetBundledFiltersMetaPath();
base::FilePath GetBundledResourcesJsonPath();
base::FilePath GetUserDataDirectory();

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_APP_PATHS_MAC_H_
