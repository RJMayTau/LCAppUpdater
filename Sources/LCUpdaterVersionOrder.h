// LCAppUpdater — shared numerical version ordering and installed identity.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSComparisonResult LCUpdaterVersionCompare(NSString * _Nullable a,
                                                             NSString * _Nullable aBuild,
                                                             NSString * _Nullable b,
                                                             NSString * _Nullable bBuild);

FOUNDATION_EXPORT BOOL LCUpdaterVersionsAreComparable(NSString * _Nullable a,
                                                       NSString * _Nullable b);

FOUNDATION_EXPORT BOOL LCUpdaterVersionIsNumeric(NSString * _Nullable value);

FOUNDATION_EXPORT BOOL LCUpdaterVersionIsOlder(NSString * _Nullable installed,
                                               NSString * _Nullable installedBuild,
                                               NSString * _Nullable latest,
                                               NSString * _Nullable latestBuild);

FOUNDATION_EXPORT BOOL LCUpdaterVersionMatchesInstalled(NSString * _Nullable version,
                                                        NSString * _Nullable buildVersion,
                                                        NSString * _Nullable installedVersion,
                                                        NSString * _Nullable installedBuild);

NS_ASSUME_NONNULL_END
