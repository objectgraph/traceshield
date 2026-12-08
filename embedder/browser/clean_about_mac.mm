#include "traceshield/browser/clean_about_mac.h"

#import <Cocoa/Cocoa.h>

#include <ctime>
#include <string>

#include "base/files/file.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/strings/sys_string_conversions.h"
#include "traceshield/adblock/clean_adblock_manager.h"
#include "traceshield/app/paths_mac.h"
#include "traceshield/browser/clean_updater_mac.h"

#ifndef CLEAN_ENGINE_BUILD_DATE
#define CLEAN_ENGINE_BUILD_DATE "unknown"
#endif

#ifndef CLEAN_ENGINE_BUILD_EPOCH
#define CLEAN_ENGINE_BUILD_EPOCH 0LL
#endif

#ifndef CLEAN_ENGINE_BUILD_NUMBER
#define CLEAN_ENGINE_BUILD_NUMBER "1"
#endif

namespace {

NSString* FormatFilterSnapshotDate() {
  base::FilePath path = clean_engine::GetBundledFiltersDatPath();
  base::File::Info info;
  if (!path.empty() && base::GetFileInfo(path, &info)) {
    NSDate* mtime = [NSDate
        dateWithTimeIntervalSince1970:info.last_modified.InSecondsFSinceUnixEpoch()];
    NSDateFormatter* fmt = [[NSDateFormatter alloc] init];
    fmt.dateStyle = NSDateFormatterMediumStyle;
    fmt.timeStyle = NSDateFormatterNoStyle;
    return [fmt stringFromDate:mtime];
  }
  return @"unknown";
}

NSString* FormatRuleCount(uint64_t count) {
  NSNumberFormatter* fmt = [[NSNumberFormatter alloc] init];
  fmt.numberStyle = NSNumberFormatterDecimalStyle;
  return [fmt stringFromNumber:@(count)] ?: @"0";
}

}  // namespace

@interface CleanAboutPanelController : NSObject
- (void)showAndRefresh;
@end

@implementation CleanAboutPanelController {
  NSPanel* _panel;
  NSTextField* _ageBadgeLabel;
  NSView* _ageBadgeView;
  NSTextField* _filterLabel;
  NSButton* _autoCheckBox;
}

- (void)ensurePanel {
  if (_panel) {
    return;
  }
  constexpr CGFloat kWidth = 420.0;
  constexpr CGFloat kHeight = 334.0;
  _panel = [[NSPanel alloc]
      initWithContentRect:NSMakeRect(0, 0, kWidth, kHeight)
                styleMask:(NSWindowStyleMaskTitled |
                           NSWindowStyleMaskClosable)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  _panel.title = @"About TraceShield";
  _panel.releasedWhenClosed = NO;

  NSView* root = _panel.contentView;

  // Header icon + title
  NSImageView* iconView =
      [[NSImageView alloc] initWithFrame:NSMakeRect(22, kHeight - 80, 56, 56)];
  iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
  if (NSApp.applicationIconImage) {
    iconView.image = NSApp.applicationIconImage;
  } else {
    NSImage* shieldImg =
        [NSImage imageWithSystemSymbolName:@"shield.lefthalf.filled"
                  accessibilityDescription:@"TraceShield"];
    iconView.image = shieldImg;
    iconView.contentTintColor = [NSColor systemGreenColor];
  }
  [root addSubview:iconView];

  NSTextField* title = [NSTextField labelWithString:@"TraceShield"];
  title.font = [NSFont boldSystemFontOfSize:20];
  title.frame = NSMakeRect(84, kHeight - 54, kWidth - 108, 26);
  [root addSubview:title];

  NSString* verStr = [NSString
      stringWithFormat:@"Version %s (build %s) · Chromium %s",
                       CLEAN_ENGINE_VERSION, CLEAN_ENGINE_BUILD_NUMBER,
                       CLEAN_ENGINE_VERSION];
  NSTextField* subtitle = [NSTextField labelWithString:verStr];
  subtitle.font = [NSFont systemFontOfSize:12];
  subtitle.textColor = [NSColor secondaryLabelColor];
  subtitle.frame = NSMakeRect(84, kHeight - 74, kWidth - 108, 18);
  [root addSubview:subtitle];

  // Build age freshness badge
  _ageBadgeView = [[NSView alloc]
      initWithFrame:NSMakeRect(24, kHeight - 122, kWidth - 48, 32)];
  _ageBadgeView.wantsLayer = YES;
  _ageBadgeView.layer.cornerRadius = 8.0;
  [root addSubview:_ageBadgeView];

  _ageBadgeLabel = [NSTextField labelWithString:@""];
  _ageBadgeLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  _ageBadgeLabel.frame = NSMakeRect(12, 7, kWidth - 72, 18);
  [_ageBadgeView addSubview:_ageBadgeLabel];

  NSBox* sep1 =
      [[NSBox alloc] initWithFrame:NSMakeRect(24, kHeight - 136, kWidth - 48, 1)];
  sep1.boxType = NSBoxSeparator;
  [root addSubview:sep1];

  // Details block
  _filterLabel = [NSTextField labelWithString:@""];
  _filterLabel.font = [NSFont systemFontOfSize:12];
  _filterLabel.frame = NSMakeRect(24, kHeight - 164, kWidth - 48, 18);
  [root addSubview:_filterLabel];

  NSTextField* privacyLine = [NSTextField
      wrappingLabelWithString:
          @"Hardening: macOS Seatbelt sandbox · Zero Google hooks · "
          @"Local-only cookies & storage · In-process adblock-rust Shield"];
  privacyLine.font = [NSFont systemFontOfSize:11];
  privacyLine.textColor = [NSColor secondaryLabelColor];
  privacyLine.frame = NSMakeRect(24, kHeight - 206, kWidth - 48, 34);
  [root addSubview:privacyLine];

  NSTextField* feedLine = [NSTextField
      labelWithString:
          @"Update feed: static.objectgraph.com/downloads/traceshield"];
  feedLine.font = [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightRegular];
  feedLine.textColor = [NSColor secondaryLabelColor];
  feedLine.frame = NSMakeRect(24, kHeight - 230, kWidth - 48, 16);
  [root addSubview:feedLine];

  NSBox* sep2 =
      [[NSBox alloc] initWithFrame:NSMakeRect(24, kHeight - 244, kWidth - 48, 1)];
  sep2.boxType = NSBoxSeparator;
  [root addSubview:sep2];

  // Opt-in automatic update check toggle (OFF by default for strict zero-egress)
  _autoCheckBox =
      [NSButton checkboxWithTitle:
                    @"Automatically check static.objectgraph.com for updates"
                           target:self
                           action:@selector(onAutoCheckToggled:)];
  _autoCheckBox.font = [NSFont systemFontOfSize:12];
  _autoCheckBox.frame = NSMakeRect(24, 56, kWidth - 48, 22);
  [root addSubview:_autoCheckBox];

  NSButton* checkBtn = [NSButton buttonWithTitle:@"Check for Updates…"
                                          target:self
                                          action:@selector(onCheckForUpdates:)];
  checkBtn.bezelStyle = NSBezelStyleRounded;
  checkBtn.keyEquivalent = @"\r";
  checkBtn.frame = NSMakeRect(kWidth - 24 - 156, 16, 156, 28);
  [root addSubview:checkBtn];

  NSButton* closeBtn = [NSButton buttonWithTitle:@"Close"
                                          target:self
                                          action:@selector(onClose:)];
  closeBtn.bezelStyle = NSBezelStyleRounded;
  closeBtn.keyEquivalent = @"\033";
  closeBtn.frame = NSMakeRect(24, 16, 80, 28);
  [root addSubview:closeBtn];

  [_panel center];
}

- (void)refresh {
  long long build_epoch = static_cast<long long>(CLEAN_ENGINE_BUILD_EPOCH);
  long long now_epoch = static_cast<long long>(std::time(nullptr));
  long long age_days =
      (build_epoch > 0 && now_epoch >= build_epoch)
          ? (now_epoch - build_epoch) / 86400LL
          : -1LL;

  NSString* ageText;
  NSColor* tint;
  if (age_days < 0) {
    ageText = [NSString stringWithFormat:@"Built %s", CLEAN_ENGINE_BUILD_DATE];
    tint = [NSColor secondaryLabelColor];
  } else if (age_days <= 14) {
    ageText = [NSString
        stringWithFormat:@"Built %s · %lld day%@ old — Current",
                         CLEAN_ENGINE_BUILD_DATE, age_days,
                         age_days == 1 ? @"" : @"s"];
    tint = [NSColor systemGreenColor];
  } else if (age_days <= 30) {
    ageText = [NSString
        stringWithFormat:@"Built %s · %lld days old — Check for security updates",
                         CLEAN_ENGINE_BUILD_DATE, age_days];
    tint = [NSColor systemOrangeColor];
  } else {
    ageText = [NSString
        stringWithFormat:@"Built %s · %lld days old — Outdated, update recommended",
                         CLEAN_ENGINE_BUILD_DATE, age_days];
    tint = [NSColor systemRedColor];
  }
  _ageBadgeLabel.stringValue = ageText;
  _ageBadgeLabel.textColor = tint;
  _ageBadgeView.layer.backgroundColor = [tint colorWithAlphaComponent:0.14].CGColor;
  _ageBadgeView.layer.borderWidth = 1.0;
  _ageBadgeView.layer.borderColor = [tint colorWithAlphaComponent:0.35].CGColor;

  uint64_t rules = clean_engine::CleanAdblockManager::Get()->rule_count();
  NSString* snapDate = FormatFilterSnapshotDate();
  _filterLabel.stringValue = [NSString
      stringWithFormat:@"Adblock Shield: %@ rules · Snapshot %@",
                       FormatRuleCount(rules), snapDate];

  _autoCheckBox.state = clean_engine::CleanUpdater::IsAutoCheckEnabled()
                            ? NSControlStateValueOn
                            : NSControlStateValueOff;
}

- (void)showAndRefresh {
  [self ensurePanel];
  [self refresh];
  [_panel makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)onAutoCheckToggled:(NSButton*)sender {
  clean_engine::CleanUpdater::SetAutoCheckEnabled(
      sender.state == NSControlStateValueOn);
}

- (void)onCheckForUpdates:(id)sender {
  clean_engine::CleanUpdater::CheckForUpdates();
}

- (void)onClose:(id)sender {
  [_panel close];
}

@end

namespace clean_engine {

void ShowAboutTraceShieldPanel() {
  static CleanAboutPanelController* controller = nil;
  if (!controller) {
    controller = [[CleanAboutPanelController alloc] init];
  }
  [controller showAndRefresh];
}

}  // namespace clean_engine
