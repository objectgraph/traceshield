#ifndef CLEAN_ENGINE_BROWSER_CLEAN_ABOUT_MAC_H_
#define CLEAN_ENGINE_BROWSER_CLEAN_ABOUT_MAC_H_

namespace clean_engine {

// Displays (or brings to front) the native "About TraceShield" panel showing
// the Chromium engine version, build age freshness indicator, filter snapshot
// info, and update controls. Zero network calls are made when opening it.
void ShowAboutTraceShieldPanel();

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_BROWSER_CLEAN_ABOUT_MAC_H_
