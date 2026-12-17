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
/// Force snapshot + tweak-update refresh and badge recompute now,
/// bypassing the background throttles.
- (void)refreshBadgeAfterInstall;
@end

NS_ASSUME_NONNULL_END
