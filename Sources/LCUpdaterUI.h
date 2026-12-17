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
- (void)updateBadgeWithSnapshot:(nullable LCUpdaterSnapshot *)snapshot;
- (void)presentManager;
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
/// Force snapshot + tweak-update refresh and badge recompute now,
/// bypassing the background throttles.
- (void)refreshBadgeAfterInstall;
@end

NS_ASSUME_NONNULL_END
