// LCAppUpdater — fallback-source selection policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// When an app download fails, the same bundle ID + version may be
// listed by another configured source. This policy picks which of
// those listings may be tried next, in order, under a hard bound:
// at most LCUpdaterFallbackMaxAttempts fallback downloads per
// user-initiated install, never the same source or the same
// download URL twice. Disabled sources and locked (paid) entries
// are never selected — fallback must not bypass an unlock — and an
// app the user ignored gets no automatic fallback at all. The UI
// builds candidates from the current snapshot's library (which
// already contains enabled sources only) and re-checks the live
// disabled set; the flags below keep every rule testable here
// (Tests/LCUpdaterFallbackPolicyTests.m).
//
// Matching is deliberately narrow: same bundle ID and same clean
// version (a leading "v" is ignored, and a trailing " (build)"
// suffix in the version field is split off — "1.2.3 (45)" matches
// "1.2.3", its build counting for exact-build ranking when no
// explicit build is recorded). A different version is never
// substituted silently — rolling back to a picked older version
// must not turn into the newest build from another source. Within
// the same version an exact build match ranks first; a differing
// or missing build is still eligible, because the post-download
// confirm sheet shows the candidate's own version/build and source
// before anything is handed to LiveContainer.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Stored as an NSNumber BOOL in UserDefaults. Missing/invalid =
/// enabled (the default): fallback only ever retries a download
/// the user already started, from a source they already configured,
/// and still ends at the same confirm sheet, so defaulting ON
/// cannot install anything the user did not ask for.
FOUNDATION_EXPORT NSString * const LCUpdaterFallbackSourceDefaultsKey;

/// Hard bound on fallback downloads per install flow, in addition
/// to the original attempt. No retry loop is possible: the caller
/// counts attempts and the policy returns nothing once the bound
/// is reached.
FOUNDATION_EXTERN const NSUInteger LCUpdaterFallbackMaxAttempts;

/// One source listing of an app version, reduced to what selection
/// needs. `originalVersion` is the caller's LCSourceVersion, kept
/// opaque so this file stays Foundation-only.
@interface LCUpdaterFallbackCandidate : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
/// Clean version (`version`, not display/absolute version).
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
/// Stable source identity (canonical source URL / GitHub key).
/// Empty means unknown: such a candidate can still be selected
/// (dedupe then rests on downloadKey), but it can never be
/// recognized as an already-tried source.
@property (nonatomic, copy) NSString *sourceKey;
/// Canonical download URL identity. Empty = no usable download.
@property (nonatomic, copy) NSString *downloadKey;
/// The source is enabled (not in the user's disabled set).
@property (nonatomic, assign) BOOL sourceEnabled;
/// Locked (paid) source entry. Always skipped, even when the
/// listing happens to carry a download URL: fallback never
/// substitutes for the unlock flow.
@property (nonatomic, assign) BOOL locked;
/// The download URL passed the archive download policy.
@property (nonatomic, assign) BOOL downloadAllowed;
/// The listing declares a SHA-256 (GitHub assets), so the
/// downloaded bytes can be verified, not just sized.
@property (nonatomic, assign) BOOL hasSHA256;
@property (nonatomic, strong, nullable) id originalVersion;
/// Display name for logging only.
@property (nonatomic, copy, nullable) NSString *sourceName;
@end

/// Resolve a stored toggle value: an NSNumber's BOOL, anything
/// else (missing, wrong type from a hand-edited backup) = enabled.
BOOL LCUpdaterFallbackEnabledFromStoredValue(id _Nullable stored);

/// Ordered fallback candidates for one failed download, capped at
/// the attempts remaining under LCUpdaterFallbackMaxAttempts.
/// Empty when the feature is off, the app is ignored, the bound is
/// reached, or nothing eligible remains. Ranking: exact build
/// first, then SHA-256-verifiable listings, then sourceKey /
/// downloadKey order so the result is deterministic. Candidates
/// from a tried source, or pointing at a tried download URL, are
/// excluded, as are duplicate sources / duplicate download URLs
/// within the result.
NSArray<LCUpdaterFallbackCandidate *> *LCUpdaterFallbackCandidates(
    NSArray<LCUpdaterFallbackCandidate *> *entries,
    NSString *bundleIdentifier,
    NSString *version,
    NSString * _Nullable buildVersion,
    NSSet<NSString *> *triedSourceKeys,
    NSSet<NSString *> *triedDownloadKeys,
    BOOL featureEnabled,
    BOOL appIgnored,
    NSUInteger fallbacksAlreadyUsed);

/// Effective toggle from UserDefaults (default ON, see above).
BOOL LCUpdaterFallbackSourceEnabled(void);
/// Store the Settings toggle.
void LCUpdaterSetFallbackSourceEnabled(BOOL enabled);

NS_ASSUME_NONNULL_END
