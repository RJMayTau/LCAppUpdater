// LCAppUpdater — badge aggregation policy. See the header.

#import "LCUpdaterBadgePolicy.h"

@implementation LCUpdaterBadgePolicyEntry
@end

BOOL LCUpdaterBadgeEntryIsStale(LCUpdaterBadgePolicyEntry *entry) {
    if (!entry.currentFingerprint) {
        return YES;
    }
    return entry.resultFingerprint.length &&
        ![entry.resultFingerprint isEqualToString:entry.currentFingerprint];
}

BOOL LCUpdaterBadgeKeyIsSelfPlugin(NSString *relativePath,
                                   NSString *ownRelativePath) {
    if (ownRelativePath.length) {
        return [relativePath isEqualToString:ownRelativePath] ||
            [relativePath isEqualToString:
                [ownRelativePath stringByAppendingString:@".disabled"]];
    }
    if ([relativePath containsString:@"/"]) {
        return NO;
    }
    NSString *base = relativePath.lowercaseString;
    return [base isEqualToString:@"lcappupdater.dylib"] ||
        [base isEqualToString:@"lcappupdater.dylib.disabled"];
}

BOOL LCUpdaterAppMatchIsSelfPlugin(NSString *gitHubFullName,
                                   NSString *sourceURLString) {
    NSString *repo = [gitHubFullName stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if ([repo isEqualToString:@"rainhuih/lcappupdater"]) {
        return YES;
    }
    NSString *url = sourceURLString.lowercaseString ?: @"";
    // Boundary after the repo name so RainHuih/LCAppUpdater2 (a
    // different repo) is not mistaken for the plugin itself.
    for (NSString *needle in @[@"github.com/rainhuih/lcappupdater",
                               @"api.github.com/repos/rainhuih/lcappupdater"]) {
        NSRange range = [url rangeOfString:needle];
        if (range.location == NSNotFound) { continue; }
        NSUInteger end = NSMaxRange(range);
        if (end >= url.length) { return YES; }
        unichar next = [url characterAtIndex:end];
        if (next == '/' || next == '.' || next == '?' || next == '#') {
            return YES;
        }
    }
    return NO;
}

NSUInteger LCUpdaterBadgeTweakUpdateCount(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries,
    NSString *ownRelativePath) {
    NSUInteger count = 0;
    for (LCUpdaterBadgePolicyEntry *entry in entries) {
        if (!entry.available || entry.disabled ||
            LCUpdaterBadgeKeyIsSelfPlugin(entry.relativePath, ownRelativePath) ||
            LCUpdaterBadgeEntryIsStale(entry)) {
            continue;
        }
        count++;
    }
    return count;
}

NSArray<NSString *> *LCUpdaterBadgeStaleKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (LCUpdaterBadgePolicyEntry *entry in entries) {
        if (LCUpdaterBadgeEntryIsStale(entry)) {
            [keys addObject:entry.relativePath];
        }
    }
    return keys;
}

NSArray<NSString *> *LCUpdaterBadgeMergeStoreKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *freshEntries) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (LCUpdaterBadgePolicyEntry *entry in freshEntries) {
        if (!LCUpdaterBadgeEntryIsStale(entry)) {
            [keys addObject:entry.relativePath];
        }
    }
    return keys;
}

BOOL LCUpdaterBadgeShouldNotifyAfterPrune(NSArray<NSString *> *staleKeys) {
    return staleKeys.count > 0;
}

NSString *LCUpdaterTweakPathByStrippingDisabled(NSString *relativePath) {
    NSString *path = relativePath ?: @"";
    if ([path.lowercaseString hasSuffix:@".disabled"]) {
        path = [path substringToIndex:path.length - @".disabled".length];
    }
    return path;
}

NSString *LCUpdaterTweakUpdateIdentifier(NSString *relativePath,
                                         NSString *version,
                                         NSString *sha256) {
    return [NSString stringWithFormat:@"tweak:%@|%@|%@",
        LCUpdaterTweakPathByStrippingDisabled(relativePath),
        version ?: @"", (sha256 ?: @"").lowercaseString];
}
