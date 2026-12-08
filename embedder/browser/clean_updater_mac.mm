#include "traceshield/browser/clean_updater_mac.h"

#import <Cocoa/Cocoa.h>
#import <objc/message.h>

namespace clean_engine {

namespace {

NSString* const kAutoCheckDefaultsKey = @"TraceShieldAutoCheckUpdates";

id g_updater_controller = nil;
BOOL g_sparkle_loaded = NO;

NSString* SparkleFrameworkPath() {
  NSString* frameworks = NSBundle.mainBundle.privateFrameworksPath;
  if (!frameworks) {
    return nil;
  }
  return [frameworks stringByAppendingPathComponent:@"Sparkle.framework"];
}

BOOL EnsureSparkleLoaded() {
  if (g_sparkle_loaded) {
    return YES;
  }
  NSString* path = SparkleFrameworkPath();
  if (!path || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
    return NO;
  }
  NSBundle* bundle = [NSBundle bundleWithPath:path];
  if (!bundle) {
    return NO;
  }
  NSError* error = nil;
  if (![bundle loadAndReturnError:&error]) {
    NSLog(@"TraceShield: failed to load Sparkle.framework: %@", error);
    return NO;
  }
  g_sparkle_loaded = YES;
  return YES;
}

id EnsureUpdaterController() {
  if (g_updater_controller) {
    return g_updater_controller;
  }
  if (!EnsureSparkleLoaded()) {
    return nil;
  }
  Class controller_cls = NSClassFromString(@"SPUStandardUpdaterController");
  if (!controller_cls) {
    return nil;
  }
  // Start with startingUpdater:NO so we can apply the user's explicit
  // automaticallyChecksForUpdates preference BEFORE starting the scheduler.
  SEL init_sel = NSSelectorFromString(
      @"initWithStartingUpdater:updaterDelegate:userDriverDelegate:");
  id instance = [controller_cls alloc];
  g_updater_controller =
      ((id (*)(id, SEL, BOOL, id, id))objc_msgSend)(
          instance, init_sel, NO, nil, nil);
  if (!g_updater_controller) {
    return nil;
  }

  SEL updater_sel = NSSelectorFromString(@"updater");
  if ([g_updater_controller respondsToSelector:updater_sel]) {
    id updater = ((id (*)(id, SEL))objc_msgSend)(g_updater_controller,
                                                 updater_sel);
    SEL set_auto_sel = NSSelectorFromString(@"setAutomaticallyChecksForUpdates:");
    if (updater && [updater respondsToSelector:set_auto_sel]) {
      BOOL auto_on =
          [NSUserDefaults.standardUserDefaults boolForKey:kAutoCheckDefaultsKey];
      ((void (*)(id, SEL, BOOL))objc_msgSend)(updater, set_auto_sel, auto_on);
    }
  }

  SEL start_sel = NSSelectorFromString(@"startUpdater");
  if ([g_updater_controller respondsToSelector:start_sel]) {
    ((void (*)(id, SEL))objc_msgSend)(g_updater_controller, start_sel);
  }

  return g_updater_controller;
}

}  // namespace

// static
bool CleanUpdater::IsSparkleAvailable() {
  NSString* path = SparkleFrameworkPath();
  return path && [NSFileManager.defaultManager fileExistsAtPath:path];
}

// static
bool CleanUpdater::IsAutoCheckEnabled() {
  return [NSUserDefaults.standardUserDefaults boolForKey:kAutoCheckDefaultsKey];
}

// static
void CleanUpdater::SetAutoCheckEnabled(bool enabled) {
  [NSUserDefaults.standardUserDefaults setBool:enabled ? YES : NO
                                        forKey:kAutoCheckDefaultsKey];
  if (!g_updater_controller) {
    if (enabled) {
      EnsureUpdaterController();
    }
    return;
  }
  SEL updater_sel = NSSelectorFromString(@"updater");
  if ([g_updater_controller respondsToSelector:updater_sel]) {
    id updater = ((id (*)(id, SEL))objc_msgSend)(g_updater_controller,
                                                 updater_sel);
    SEL set_auto_sel = NSSelectorFromString(@"setAutomaticallyChecksForUpdates:");
    if (updater && [updater respondsToSelector:set_auto_sel]) {
      ((void (*)(id, SEL, BOOL))objc_msgSend)(updater, set_auto_sel,
                                              enabled ? YES : NO);
    }
  }
}

// static
void CleanUpdater::InitializeIfAutoCheckEnabled() {
  if (!IsAutoCheckEnabled()) {
    return;
  }
  EnsureUpdaterController();
}

// static
void CleanUpdater::CheckForUpdates() {
  id controller = EnsureUpdaterController();
  if (!controller) {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"Updater Not Bundled";
    alert.informativeText =
        @"Sparkle.framework is not bundled in this development build. "
        @"Run scripts/build.sh to bundle Sparkle, or run scripts/update.sh "
        @"<chromium-version> to update locally.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
    return;
  }

  SEL check_sel = NSSelectorFromString(@"checkForUpdates:");
  if ([controller respondsToSelector:check_sel]) {
    ((void (*)(id, SEL, id))objc_msgSend)(controller, check_sel, nil);
  }
}

}  // namespace clean_engine
