// LCAppUpdater — installed release-tag alias policy (issue #32).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// When a source's declared version (e.g. a GitHub release tag 1.2.7)
/// differs from the IPA's internal version (e.g. 1.1.5), installing
/// that release must not re-report as an update forever. On a
/// confirmed install we record declared -> actual, keyed by the
/// INSTALLED bundle ID + source key + declared version + declared
/// build, so another source, another declared build, or a different
/// installed bundle can never be suppressed by it. Records expire
/// (30 days) so a same-tag repack eventually re-reports, are written
/// once (an unexpired record is never overwritten), and are cleared
/// when a later confirmed install's actual version equals the
/// declared version. Legacy records without source/expiry metadata
/// never match (fail closed).
FOUNDATION_EXPORT void LCUpdaterRecordInstalledReleaseAlias(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild);
FOUNDATION_EXPORT BOOL LCUpdaterInstalledReleaseAliasMatches(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);
/// Pure record/match over an alias dictionary (host-testable).
/// `now` is seconds since 1970. Recording returns the new
/// dictionary (or the input unchanged when nothing should change).
FOUNDATION_EXPORT NSDictionary *LCUpdaterReleaseAliasDictionaryRecording(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasDictionaryMatches(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterReleaseAliasKey(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild);
NS_ASSUME_NONNULL_END
