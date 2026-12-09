#ifndef CLEAN_ENGINE_BROWSER_CLEAN_PINNED_TABS_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_PINNED_TABS_H_

#include <string>
#include <vector>

#include "url/gurl.h"

namespace clean_engine {

struct PinnedTabRecord {
  std::u16string title;
  GURL url;
};

// Local-only persistence for pinned tabs stored in
// ~/Library/Application Support/TraceShield/pinned_tabs.json (zero cloud sync).
class CleanPinnedTabsStore {
 public:
  static CleanPinnedTabsStore* Get();

  CleanPinnedTabsStore();
  CleanPinnedTabsStore(const CleanPinnedTabsStore&) = delete;
  CleanPinnedTabsStore& operator=(const CleanPinnedTabsStore&) = delete;
  ~CleanPinnedTabsStore();

  const std::vector<PinnedTabRecord>& items();
  void SaveItems(std::vector<PinnedTabRecord> items);

 private:
  void EnsureLoaded();

  bool loaded_ = false;
  std::vector<PinnedTabRecord> items_;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_PINNED_TABS_H_
