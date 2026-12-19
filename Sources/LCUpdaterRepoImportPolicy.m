// LCAppUpdater — unified GitHub repo import policy (Foundation only).
// See the header for the contract. Own implementation.

#import "LCUpdaterRepoImportPolicy.h"

static NSString *LCRepoImportSafeString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSArray *LCRepoImportSafeArray(id value) {
    return [value isKindOfClass:[NSArray class]] ? value : nil;
}

static NSDictionary *LCRepoImportSafeDictionary(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

/// Non-draft releases only: a draft's assets are not downloadable
/// by anyone but the repo owner, so they must not route an import.
static BOOL LCRepoImportIsRelease(NSDictionary *release) {
    id draft = release[@"draft"];
    return !([draft respondsToSelector:@selector(boolValue)] &&
             [draft boolValue]);
}

static BOOL LCRepoImportIsIPAName(NSString *lowercaseName) {
    return [lowercaseName hasSuffix:@".ipa"] ||
           [lowercaseName hasSuffix:@".tipa"];
}

static BOOL LCRepoImportIsTweakName(NSString *lowercaseName) {
    return [lowercaseName hasSuffix:@".dylib"] ||
           [lowercaseName hasSuffix:@".deb"];
}

/// Walks every asset name of every non-draft release once,
/// calling `visit` with the original and lowercase spellings.
static void LCRepoImportVisitAssetNames(
    NSArray *releases,
    void (^visit)(NSString *name, NSString *lowercaseName)) {
    for (id item in LCRepoImportSafeArray(releases) ?: @[]) {
        NSDictionary *release = LCRepoImportSafeDictionary(item);
        if (!release || !LCRepoImportIsRelease(release)) {
            continue;
        }
        for (id assetObj in LCRepoImportSafeArray(release[@"assets"]) ?: @[]) {
            NSDictionary *asset = LCRepoImportSafeDictionary(assetObj);
            NSString *name = LCRepoImportSafeString(asset[@"name"]);
            if (name.length) {
                visit(name, name.lowercaseString);
            }
        }
    }
}

LCUpdaterRepoAssetOptions LCUpdaterRepoAssetsInReleases(NSArray *releases) {
    __block LCUpdaterRepoAssetOptions assets = LCUpdaterRepoAssetNone;
    LCRepoImportVisitAssetNames(releases,
        ^(NSString *name, NSString *lowercaseName) {
            (void)name;
            if (LCRepoImportIsIPAName(lowercaseName)) {
                assets |= LCUpdaterRepoAssetIPA;
            } else if (LCRepoImportIsTweakName(lowercaseName)) {
                assets |= LCUpdaterRepoAssetTweak;
            }
        });
    return assets;
}

NSArray<NSString *> *LCUpdaterTweakAssetNamesInReleases(NSArray *releases) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    LCRepoImportVisitAssetNames(releases,
        ^(NSString *name, NSString *lowercaseName) {
            if (!LCRepoImportIsTweakName(lowercaseName) ||
                [seen containsObject:lowercaseName]) {
                return;
            }
            [seen addObject:lowercaseName];
            [names addObject:name];
        });
    return names;
}

LCUpdaterRepoImportRoute LCUpdaterRepoImportRouteForAssets(
    LCUpdaterRepoAssetOptions assets) {
    BOOL hasIPA = (assets & LCUpdaterRepoAssetIPA) != 0;
    BOOL hasTweak = (assets & LCUpdaterRepoAssetTweak) != 0;
    if (hasIPA && hasTweak) {
        return LCUpdaterRepoImportRouteChoice;
    }
    if (hasIPA) {
        return LCUpdaterRepoImportRouteAppSource;
    }
    if (hasTweak) {
        return LCUpdaterRepoImportRouteTweak;
    }
    return LCUpdaterRepoImportRouteGuidance;
}

const NSUInteger LCUpdaterRepoImportWindowReleases = 100;

BOOL LCUpdaterRepoImportScanShouldStop(
    LCUpdaterRepoAssetOptions assets,
    NSUInteger scannedReleases,
    NSUInteger lastPageCount,
    NSUInteger pageSize) {
    BOOL both = (assets & LCUpdaterRepoAssetIPA) != 0 &&
                (assets & LCUpdaterRepoAssetTweak) != 0;
    if (both) {
        return YES;
    }
    if (scannedReleases >= LCUpdaterRepoImportWindowReleases) {
        return YES;
    }
    // A short page means the Release history is exhausted;
    // pageSize 0 is malformed input, treated as exhausted so a
    // caller can never page forever on it.
    return pageSize == 0 || lastPageCount < pageSize;
}

LCUpdaterDuplicateImportAction LCUpdaterDuplicateImportActionForState(
    BOOL enabledCopyExists,
    BOOL disabledCopyExists,
    BOOL boundToUpdateSource) {
    if (enabledCopyExists && disabledCopyExists) {
        return LCUpdaterDuplicateImportConflictPair;
    }
    if (enabledCopyExists) {
        return boundToUpdateSource
            ? LCUpdaterDuplicateImportCheckUpdate
            : LCUpdaterDuplicateImportBindSource;
    }
    if (disabledCopyExists) {
        return LCUpdaterDuplicateImportEnableExisting;
    }
    return LCUpdaterDuplicateImportProceed;
}
