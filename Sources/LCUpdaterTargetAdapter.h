// LCAppUpdater — neutral adapter from display source models to target policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterModel.h"
#import "LCUpdaterTargetPolicy.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *LCUpdaterTargetSourceKeyForSourceApp(LCSourceApp *sourceApp);

FOUNDATION_EXPORT LCUpdaterTargetSource *
LCUpdaterTargetSourceFromSourceApp(LCSourceApp *sourceApp);

NS_ASSUME_NONNULL_END
