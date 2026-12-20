// LCAppUpdater — installed release-tag alias policy (issue #32).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// When a bound GitHub release tag (declared version, e.g. 1.2.7)
/// differs from the IPA's internal version (e.g. 1.1.5), installing
/// that release must not re-report as an update forever. On a
/// confirmed install we record declared -> actual for the bundle;
/// target resolution then treats that exact declared version as
/// current while the installed version is the recorded actual.
FOUNDATION_EXPORT void LCUpdaterRecordInstalledReleaseAlias(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild);
FOUNDATION_EXPORT BOOL LCUpdaterInstalledReleaseAliasMatches(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);
/// Pure match over an alias dictionary (host-testable).
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasDictionaryMatches(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterReleaseAliasKey(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable declaredVersion);
NS_ASSUME_NONNULL_END
