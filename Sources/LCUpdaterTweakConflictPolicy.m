// LCAppUpdater — tweak enable-conflict precheck policy.
// See header.

#import "LCUpdaterTweakConflictPolicy.h"

@implementation LCUpdaterTweakConflictDescriptor
+ (instancetype)descriptorWithRelativePath:(NSString *)relativePath
                               displayName:(NSString *)displayName
                                 isEnabled:(BOOL)isEnabled
                                  isFolder:(BOOL)isFolder
                             isTweakLoader:(BOOL)isTweakLoader
                            sourceIdentity:(NSString *)sourceIdentity {
    LCUpdaterTweakConflictDescriptor *descriptor =
        [[LCUpdaterTweakConflictDescriptor alloc] init];
    descriptor.relativePath = relativePath ?: @"";
    descriptor.displayName = displayName ?: @"";
    descriptor.isEnabled = isEnabled;
    descriptor.isFolder = isFolder;
    descriptor.isTweakLoader = isTweakLoader;
    descriptor.sourceIdentity = sourceIdentity;
    return descriptor;
}
@end

@implementation LCUpdaterTweakConflict
@end

static NSString *LCUpdaterTrimmed(NSString *value) {
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

NSString *LCUpdaterTweakConflictSourceIdentity(NSString *kind,
                                               NSString *repo,
                                               NSString *urlString) {
    NSString *normalizedKind = LCUpdaterTrimmed(kind).lowercaseString;
    if (!normalizedKind.length) {
        return nil;
    }
    if ([normalizedKind isEqualToString:@"github"]) {
        NSString *value = LCUpdaterTrimmed(repo);
        // Accept a pasted repo URL as well as bare owner/repo.
        for (NSString *prefix in @[@"https://github.com/",
                                   @"http://github.com/",
                                   @"github.com/"]) {
            if ([value.lowercaseString hasPrefix:prefix]) {
                value = [value substringFromIndex:prefix.length];
                break;
            }
        }
        while ([value hasSuffix:@"/"]) {
            value = [value substringToIndex:value.length - 1];
        }
        if ([value.lowercaseString hasSuffix:@".git"]) {
            value = [value substringToIndex:value.length - 4];
        }
        value = value.lowercaseString;
        return value.length
            ? [NSString stringWithFormat:@"github|%@", value] : nil;
    }
    NSString *value = LCUpdaterTrimmed(urlString);
    if (!value.length) {
        // Non-GitHub kinds key on the URL; a repo-only binding of
        // another kind still identifies one source.
        value = LCUpdaterTrimmed(repo).lowercaseString;
        return value.length
            ? [NSString stringWithFormat:@"%@|%@", normalizedKind, value]
            : nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithString:value];
    if (components.scheme.length && components.host.length) {
        components.scheme = components.scheme.lowercaseString;
        components.host = components.host.lowercaseString;
        NSString *normalized = components.string;
        if (normalized.length) {
            value = normalized;
        }
    }
    while ([value hasSuffix:@"/"]) {
        value = [value substringToIndex:value.length - 1];
    }
    return [NSString stringWithFormat:@"%@|%@", normalizedKind, value];
}

NSString *LCUpdaterTweakConflictNormalizedName(NSString *displayName) {
    NSString *name = LCUpdaterTrimmed(displayName);
    while ([name.lowercaseString hasSuffix:@".disabled"]) {
        name = LCUpdaterTrimmed(
            [name substringToIndex:name.length - @".disabled".length]);
    }
    return name.lowercaseString;
}

/// Folder scope of a relative path: @"" for global (root), else
/// the directory part, lowercased.
static NSString *LCUpdaterTweakConflictScope(NSString *relativePath) {
    NSString *path = LCUpdaterTrimmed(relativePath);
    NSRange slash = [path rangeOfString:@"/" options:NSBackwardsSearch];
    if (slash.location == NSNotFound || slash.location == 0) {
        return @"";
    }
    return [path substringToIndex:slash.location].lowercaseString;
}

BOOL LCUpdaterTweakConflictScopesOverlap(NSString *relativePathA,
                                         NSString *relativePathB) {
    NSString *scopeA = LCUpdaterTweakConflictScope(relativePathA);
    NSString *scopeB = LCUpdaterTweakConflictScope(relativePathB);
    if (!scopeA.length || !scopeB.length) {
        return YES; // global overlaps every scope
    }
    return [scopeA isEqualToString:scopeB] ||
        [scopeA hasPrefix:[scopeB stringByAppendingString:@"/"]] ||
        [scopeB hasPrefix:[scopeA stringByAppendingString:@"/"]];
}

static BOOL LCUpdaterTweakConflictEligible(
    LCUpdaterTweakConflictDescriptor *descriptor) {
    return descriptor && !descriptor.isFolder &&
        !descriptor.isTweakLoader && descriptor.relativePath.length;
}

static void LCUpdaterAddConflicts(
    NSMutableArray<LCUpdaterTweakConflict *> *conflicts,
    LCUpdaterTweakConflictDescriptor *candidate,
    LCUpdaterTweakConflictDescriptor *existing) {
    if (!LCUpdaterTweakConflictEligible(candidate) ||
        !LCUpdaterTweakConflictEligible(existing)) {
        return;
    }
    // Self: the exact same file. A disabled twin beside an
    // enabled copy (Foo.dylib.disabled vs Foo.dylib) is a
    // different file and must still warn.
    if ([candidate.relativePath.lowercaseString
            isEqualToString:existing.relativePath.lowercaseString]) {
        return;
    }
    if (!LCUpdaterTweakConflictScopesOverlap(candidate.relativePath,
                                             existing.relativePath)) {
        return;
    }
    NSString *candidateName =
        LCUpdaterTweakConflictNormalizedName(candidate.displayName);
    NSString *existingName =
        LCUpdaterTweakConflictNormalizedName(existing.displayName);
    if (candidateName.length && [candidateName isEqualToString:existingName]) {
        LCUpdaterTweakConflict *conflict =
            [[LCUpdaterTweakConflict alloc] init];
        conflict.candidatePath = candidate.relativePath;
        conflict.candidateName = candidate.displayName;
        conflict.existingPath = existing.relativePath;
        conflict.existingName = existing.displayName;
        conflict.kind = LCUpdaterTweakConflictDuplicateName;
        conflict.existingIsEnabled = existing.isEnabled;
        [conflicts addObject:conflict];
    }
    NSString *candidateAsset = LCUpdaterTrimmed(candidate.sourceAssetName).lowercaseString;
    NSString *existingAsset = LCUpdaterTrimmed(existing.sourceAssetName).lowercaseString;
    BOOL assetMatch = !candidateAsset.length || !existingAsset.length ||
        [candidateAsset isEqualToString:existingAsset];
    BOOL debSiblings = candidate.sourceIsDebPackage &&
        existing.sourceIsDebPackage &&
        ![candidateName isEqualToString:existingName];
    if (candidate.sourceIdentity.length &&
        [candidate.sourceIdentity isEqualToString:existing.sourceIdentity] &&
        assetMatch && !debSiblings) {
        LCUpdaterTweakConflict *conflict =
            [[LCUpdaterTweakConflict alloc] init];
        conflict.candidatePath = candidate.relativePath;
        conflict.candidateName = candidate.displayName;
        conflict.existingPath = existing.relativePath;
        conflict.existingName = existing.displayName;
        conflict.kind = LCUpdaterTweakConflictSameSource;
        conflict.existingIsEnabled = existing.isEnabled;
        [conflicts addObject:conflict];
    }
}

NSArray<LCUpdaterTweakConflict *> *LCUpdaterTweakConflictsForCandidates(
    NSArray<LCUpdaterTweakConflictDescriptor *> *candidates,
    NSArray<LCUpdaterTweakConflictDescriptor *> *all) {
    NSMutableArray<LCUpdaterTweakConflict *> *conflicts =
        [NSMutableArray array];
    for (LCUpdaterTweakConflictDescriptor *candidate in candidates) {
        if (!LCUpdaterTweakConflictEligible(candidate) ||
            candidate.isEnabled) {
            continue; // already enabled: enabling is a no-op
        }
        for (LCUpdaterTweakConflictDescriptor *existing in all) {
            if (!existing.isEnabled) {
                continue;
            }
            LCUpdaterAddConflicts(conflicts, candidate, existing);
        }
    }
    // Candidates against each other (batch enable): neither is
    // enabled yet, so the loop above cannot see the pair. Each
    // unordered pair is reported once.
    for (NSUInteger i = 0; i < candidates.count; i++) {
        LCUpdaterTweakConflictDescriptor *candidate = candidates[i];
        if (!LCUpdaterTweakConflictEligible(candidate) ||
            candidate.isEnabled) {
            continue;
        }
        for (NSUInteger j = i + 1; j < candidates.count; j++) {
            LCUpdaterTweakConflictDescriptor *other = candidates[j];
            if (!LCUpdaterTweakConflictEligible(other) ||
                other.isEnabled) {
                continue;
            }
            LCUpdaterAddConflicts(conflicts, other, candidate);
        }
    }
    return conflicts;
}
