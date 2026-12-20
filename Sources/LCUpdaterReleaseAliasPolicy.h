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
/// installed app. Reverse attribution is GitHub-only: a JSON
/// source key is shared by every listing in that source, so
/// bundle+sourceKey would match them all. For a GitHub repo
/// (one repo, one app) attribution is independent of the
/// currently installed version/build — upgrading or rolling
/// back through another route must not lose the link, and a
/// same-version reinstall must not be what revives it; the
/// exact-alias Matches check above remains the only
/// update-suppression test. An unlink tombstone for this
/// bundle+source blocks reverse attribution (suppression is
/// kept). Matching fallback for a GitHub source whose declared
/// bundle is nil/unmatched (#32). Callers that aggregate must
/// still pick only the most recent source (below): a fork and
/// the official repo both having aliases must not merge.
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
/// The single GitHub source key reverse attribution may use for
/// this bundle: the live, non-tombstoned alias with the most
/// recent recordedAt (deterministic tie-break). Nil when none.
/// Compute once per installed app and compare listing keys
/// against it — never re-derive per listing.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(
    NSDictionary * _Nullable aliases,
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSTimeInterval now);
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterInstalledReleaseAliasMostRecentSourceKey(
    NSString * _Nullable installedBundleIdentifier);
/// HasSource over explicit dictionaries (host-testable).
FOUNDATION_EXPORT BOOL
LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(
    NSDictionary * _Nullable aliases,
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSTimeInterval now);
/// Unlink tombstones: bundle+source pairs the user explicitly
/// unlinked. They clear reverse attribution and block
/// auto-rebinding until an explicit manual Link clears them;
/// exact-alias update suppression is deliberately unaffected.
FOUNDATION_EXPORT NSDictionary *
LCUpdaterReleaseAliasTombstonesRecording(
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSTimeInterval now);
/// Clear tombstones for one bundle+source, or every tombstone
/// for the bundle when sourceKey is nil (explicit manual Link).
FOUNDATION_EXPORT NSDictionary *
LCUpdaterReleaseAliasTombstonesClearing(
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasTombstoneBlocks(
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
/// Persist an unlink tombstone (posts the change notification
/// when it changes anything).
FOUNDATION_EXPORT void LCUpdaterRecordInstalledReleaseAliasUnlink(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
/// Clear unlink tombstones on explicit manual Link (one
/// bundle+source, or the whole bundle when sourceKey is nil).
FOUNDATION_EXPORT void LCUpdaterClearInstalledReleaseAliasUnlink(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
FOUNDATION_EXPORT BOOL LCUpdaterInstalledReleaseAliasUnlinkBlocks(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
/// Post the alias-change notification without recording: an
/// auto-binding created/repointed outside alias recording
/// (actual == declared records no alias) must still refresh
/// snapshot classification.
FOUNDATION_EXPORT void
LCUpdaterPostInstalledReleaseAliasDidChange(void);
/// Auto-binding decision for a proven GitHub install. Create
/// only when the source's declared bundle is nil/mismatched
/// (a declared match needs no binding and must not lock the
/// app to this repo); repoint only an existing AUTO binding
/// (genuine auto=@YES) to a newer proven repo; never touch a
/// manual binding; a tombstone blocks both.
typedef NS_ENUM(NSInteger, LCUpdaterAutoBindingDecision) {
    LCUpdaterAutoBindingDecisionNone = 0,
    LCUpdaterAutoBindingDecisionCreate,
    LCUpdaterAutoBindingDecisionRepoint,
};
FOUNDATION_EXPORT LCUpdaterAutoBindingDecision
LCUpdaterAutoBindingDecisionFor(
    NSDictionary * _Nullable existingBinding,
    NSString * _Nullable declaredBundleIdentifier,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    BOOL tombstoneBlocks);
/// YES only for a genuine auto=@YES marker (never a truthy
/// string/number from a malformed import).
FOUNDATION_EXPORT BOOL LCUpdaterBindingIsAuto(
    NSDictionary * _Nullable binding);
NS_ASSUME_NONNULL_END
