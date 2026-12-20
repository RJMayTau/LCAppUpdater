// LCAppUpdater — installed release-tag alias policy (issue #32).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// When a source's declared version (e.g. a GitHub release tag 1.2.7)
/// differs from the IPA's internal version (e.g. 1.1.5), installing
/// that release must not re-report as an update forever. On a
/// confirmed install we record declared -> actual, keyed by the
/// INSTALLED bundle ID + source key + declared version + declared
/// build + asset identity (the canonical download URL of the exact
/// asset installed), so another source, another declared build, a
/// different asset variant of the same release, or a different
/// installed bundle can never be suppressed by it. Records expire
/// (30 days) so a same-tag repack eventually re-reports; a later
/// proven install of the same asset overwrites the record and
/// extends the expiry (a repack's new actual version/build is what
/// must be suppressed, not the first one seen). A proven install
/// whose actual version and build equal the declared ones clears
/// the record; actual == declared with a different build records
/// that build instead. Legacy records without source/asset/expiry
/// metadata never match (fail closed): recording or matching
/// without an asset identity is a no-op. A declared version
/// carrying its build as a trailing " (build)" suffix with no
/// separate declared build normalizes to that version + build,
/// so the split (record) and raw (query) spellings key alike.
/// Posted (on the recording thread) whenever recording actually
/// changes the stored alias dictionary — a new/overwritten alias
/// or a cleared one. Snapshot classification reads aliases, so
/// observers must refresh the snapshot/badge/detail from it:
/// without this the recorded alias only took effect on some
/// later unrelated refresh and the detail kept showing
/// "Update available" for the release just installed (#32).
FOUNDATION_EXPORT NSString * const
    LCUpdaterInstalledReleaseAliasDidChangeNotification;
FOUNDATION_EXPORT void LCUpdaterRecordInstalledReleaseAlias(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild);
/// Whether any recorded alias proves this source produced the
/// installed app (installed bundle + source key + recorded actual
/// version/build == installed). Matching fallback for a GitHub
/// source whose declared bundle is nil/unmatched (name-based
/// suggestion failed): the alias recorded at install time is the
/// only link back to the installed actual bundle, and without it
/// the app shows "No matching source" forever (#32).
FOUNDATION_EXPORT BOOL LCUpdaterInstalledReleaseAliasHasSource(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);
FOUNDATION_EXPORT BOOL LCUpdaterInstalledReleaseAliasMatches(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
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
    NSString * _Nullable assetKey,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasDictionaryMatches(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasDictionaryHasSource(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterReleaseAliasKey(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey);
NS_ASSUME_NONNULL_END
