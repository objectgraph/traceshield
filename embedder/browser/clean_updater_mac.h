#ifndef CLEAN_ENGINE_BROWSER_CLEAN_UPDATER_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_UPDATER_MAC_H_

namespace clean_engine {

class CleanUpdater {
 public:
  // Called at app startup. Only loads Sparkle.framework if the user has
  // explicitly opted into automatic update checks (off by default to preserve
  // zero unsolicited background egress).
  static void InitializeIfAutoCheckEnabled();

  // User-initiated "Check for Updates…" action (loads Sparkle.framework lazily
  // if needed and checks https://static.objectgraph.com/downloads/traceshield/appcast.xml).
  static void CheckForUpdates();

  static bool IsSparkleAvailable();
  static bool IsAutoCheckEnabled();
  static void SetAutoCheckEnabled(bool enabled);
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_UPDATER_MAC_H_
