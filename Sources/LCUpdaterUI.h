// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterUI : NSObject <UITabBarControllerDelegate>
+ (instancetype)sharedUI;
- (void)installOverlay;
- (void)removeOverlay;
- (void)reloadOverlayPreference;
/// YES when the native tab is not rendered and the dock /
/// long-press fallback is the visible entry (Settings notice).
- (BOOL)entryFallbackActive;
- (void)updateBadgeWithSnapshot:(nullable LCUpdaterSnapshot *)snapshot;
- (void)presentManager;
/// Close from a plugin root page: dismiss the fallback sheet,
/// or switch back to the previous LiveContainer tab when the plugin
/// is embedded as the optional native tab.
- (void)closeManagerFromController:(UIViewController *)controller;
/// Rebuild the manager UI in place after a language change, in
/// whichever entry (sheet or native tab) is currently showing it.
- (void)rebuildManagerForLanguageFromController:(UIViewController *)controller;
/// Mark that an install was handed off (app IPA jump or tweak
/// replace): on the next foreground return the snapshot and tweak
/// updates are force-refreshed so badges do not stay stale.
- (void)noteInstallHandoff;
/// As above, carrying the install target when the caller knows it:
/// the badge poll then stops as soon as the installed version matches
/// the target (update-count change remains the fallback signal).
- (void)noteInstallHandoffForBundleIdentifier:(nullable NSString *)bundleIdentifier
                                targetVersion:(nullable NSString *)targetVersion
                           targetBuildVersion:(nullable NSString *)targetBuildVersion;
/// Install handoff from inside the native tab (no modal to
/// dismiss): switch the host back to the previous LiveContainer
/// tab so its install UI is what the user sees.
- (void)switchHostTabAwayFromNativeTabForInstall;
/// The user flipped the Native Tab toggle: forget any strip
/// circuit-breaker state so re-enabling gets a fresh attempt.
- (void)resetNativeTabCircuitBreaker;
/// Language changed: replace the native-tab container (title +
/// pages) in place. Without `replacingSelected`, a container the
/// user is currently in is left alone (config restore from inside
/// it keeps the relaunch-note behavior); a non-selected container
/// is replaced without stealing the host selection.
- (void)invalidateNativeTabContainerForLanguageChangeReplacingSelected:
    (BOOL)replacingSelected;
/// Force snapshot + tweak-update refresh and badge recompute now,
/// bypassing the background throttles.
- (void)refreshBadgeAfterInstall;
@end

NS_ASSUME_NONNULL_END
