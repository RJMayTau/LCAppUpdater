// LCAppUpdater — unified GitHub repo import policy (Foundation only).
//
// One GitHub import entry serves both app sources and tweaks
// (Issue #30): the user enters owner/repo once and the Release
// assets decide where it goes. This module is the pure part of
// that decision — asset classification, tweak asset names, and
// the routing verdict — so host tests can cover it directly.
// Networking and presentation live in LCUpdaterService /
// LCUpdaterSelfUpdate / LCUpdaterUI. Own implementation.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Installable asset kinds found across a repo's Releases.
/// `.ipa` / `.tipa` make it an app source; `.dylib` / `.deb`
/// make it a tweak repo. A repo can be both.
typedef NS_OPTIONS(NSUInteger, LCUpdaterRepoAssetOptions) {
    LCUpdaterRepoAssetNone = 0,
    LCUpdaterRepoAssetIPA = 1 << 0,
    LCUpdaterRepoAssetTweak = 1 << 1,
};

/// Where a unified GitHub import should go, from assets alone.
/// The entry point the user came from only decides whether a
/// cross-route (app entry -> tweak, tweak entry -> app) asks
/// first; the verdict itself is entry-independent.
typedef NS_ENUM(NSInteger, LCUpdaterRepoImportRoute) {
    /// `.ipa` only: add as an app source.
    LCUpdaterRepoImportRouteAppSource = 0,
    /// `.dylib` / `.deb` only: import as a tweak.
    LCUpdaterRepoImportRouteTweak,
    /// Both kinds present: let the user choose.
    LCUpdaterRepoImportRouteChoice,
    /// Neither kind present: guidance error, nothing to import.
    LCUpdaterRepoImportRouteGuidance,
};

/// Classifies the assets of a raw `releases` array (newest
/// first, as the API returns). Draft releases are skipped,
/// matching every other Release scan in the plugin. Defensive
/// about malformed entries: non-dictionary releases/assets and
/// non-string names are ignored, never crash.
LCUpdaterRepoAssetOptions LCUpdaterRepoAssetsInReleases(
    NSArray *_Nullable releases);

/// Unique `.dylib` / `.deb` asset names across the Releases,
/// in Release order, for the tweak asset picker. Drafts are
/// skipped; duplicates collapse case-insensitively, keeping
/// the first spelling seen.
NSArray<NSString *> *LCUpdaterTweakAssetNamesInReleases(
    NSArray *_Nullable releases);

/// Routing verdict for a classification. Pure and total:
/// every option combination maps to exactly one route.
LCUpdaterRepoImportRoute LCUpdaterRepoImportRouteForAssets(
    LCUpdaterRepoAssetOptions assets);

NS_ASSUME_NONNULL_END
