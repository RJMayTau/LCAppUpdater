// LCAppUpdater — storage cleanup eligibility policy.
// See the header for the category and protection semantics.
// Foundation only.

#import "LCUpdaterStoragePolicy.h"

@implementation LCUpdaterStorageItem
+ (instancetype)itemWithPath:(NSString *)path
                        size:(int64_t)size
                modifiedDate:(NSDate *)modifiedDate
            bundleIdentifier:(NSString *)bundleIdentifier
                     version:(NSString *)version
                  protection:(LCUpdaterStorageProtection)protection {
    LCUpdaterStorageItem *item = [[LCUpdaterStorageItem alloc] init];
    item.path = path ?: @"";
    item.size = size;
    item.modifiedDate = modifiedDate;
    item.bundleIdentifier = bundleIdentifier;
    item.version = version;
    item.protection = protection;
    return item;
}
- (BOOL)isProtected {
    return self.protection != LCUpdaterStorageProtectionNone;
}
@end

@implementation LCUpdaterStorageSummary
@end

static NSString *LCUpdaterStorageTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

LCUpdaterStorageProtection LCUpdaterStorageArchiveProtection(
    BOOL preUpdateBackup, NSDate *handoffExpiry, NSDate *now,
    BOOL activeDownloadMatches) {
    LCUpdaterStorageProtection protection = LCUpdaterStorageProtectionNone;
    if (preUpdateBackup) {
        protection |= LCUpdaterStorageProtectionPreUpdateBackup;
    }
    if (activeDownloadMatches) {
        protection |= LCUpdaterStorageProtectionInUse;
    }
    if (handoffExpiry) {
        // Fail closed when "now" is unknown: an unconfirmed install
        // may still be reading this file.
        if (!now || [handoffExpiry timeIntervalSinceDate:now] > 0) {
            protection |= LCUpdaterStorageProtectionInstallHandoff;
        }
    }
    return protection;
}

NSString *LCUpdaterStorageDuplicateGroupKey(NSString *bundleIdentifier,
                                            NSString *version) {
    NSString *bundle = LCUpdaterStorageTrimmed(bundleIdentifier).lowercaseString;
    NSString *release = LCUpdaterStorageTrimmed(version).lowercaseString;
    if ([release hasPrefix:@"v"] && release.length > 1) {
        unichar next = [release characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            release = [release substringFromIndex:1];
        }
    }
    if (!bundle.length || !release.length) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@\n%@", bundle, release];
}

/// Valid items with duplicate paths collapsed (first occurrence
/// wins), so a path listed twice is never counted or deleted twice.
static NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageDedupedItems(
    NSArray<LCUpdaterStorageItem *> *items) {
    NSMutableArray<LCUpdaterStorageItem *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (LCUpdaterStorageItem *item in items ?: @[]) {
        if (![item isKindOfClass:[LCUpdaterStorageItem class]] ||
            !item.path.length || [seen containsObject:item.path]) {
            continue;
        }
        [seen addObject:item.path];
        [result addObject:item];
    }
    return result;
}

static int64_t LCUpdaterStorageItemBytes(LCUpdaterStorageItem *item) {
    return item.size > 0 ? item.size : 0;
}

LCUpdaterStorageSummary *LCUpdaterStorageCategorySummary(
    NSArray<LCUpdaterStorageItem *> *items) {
    LCUpdaterStorageSummary *summary = [[LCUpdaterStorageSummary alloc] init];
    for (LCUpdaterStorageItem *item in LCUpdaterStorageDedupedItems(items)) {
        int64_t bytes = LCUpdaterStorageItemBytes(item);
        summary.totalCount++;
        summary.totalBytes += bytes;
        if (item.isProtected) {
            summary.protectedCount++;
            summary.protectedBytes += bytes;
        } else {
            summary.eligibleCount++;
            summary.eligibleBytes += bytes;
        }
    }
    return summary;
}

NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageEligibleItems(
    NSArray<LCUpdaterStorageItem *> *items) {
    NSMutableArray<LCUpdaterStorageItem *> *result = [NSMutableArray array];
    for (LCUpdaterStorageItem *item in LCUpdaterStorageDedupedItems(items)) {
        if (!item.isProtected) {
            [result addObject:item];
        }
    }
    return result;
}

/// Newest-first ordering; the path tie break keeps keeper choice
/// deterministic when copies share a modification date.
static BOOL LCUpdaterStorageItemIsNewer(LCUpdaterStorageItem *candidate,
                                        LCUpdaterStorageItem *current) {
    if (!current) {
        return YES;
    }
    NSDate *candidateDate = candidate.modifiedDate ?: [NSDate distantPast];
    NSDate *currentDate = current.modifiedDate ?: [NSDate distantPast];
    NSComparisonResult order = [candidateDate compare:currentDate];
    if (order != NSOrderedSame) {
        return order == NSOrderedDescending;
    }
    return [candidate.path compare:current.path] == NSOrderedDescending;
}

NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageDuplicateItems(
    NSArray<LCUpdaterStorageItem *> *archiveItems) {
    NSMutableDictionary<NSString *, NSMutableArray<LCUpdaterStorageItem *> *>
        *groups = [NSMutableDictionary dictionary];
    for (LCUpdaterStorageItem *item in
         LCUpdaterStorageDedupedItems(archiveItems)) {
        NSString *key = LCUpdaterStorageDuplicateGroupKey(
            item.bundleIdentifier, item.version);
        if (!key || item.size <= 0) {
            continue;
        }
        // Equal size is part of duplicate proof: same bundle +
        // version at a different size is a different build.
        key = [NSString stringWithFormat:@"%@\n%lld", key,
               (long long)item.size];
        NSMutableArray<LCUpdaterStorageItem *> *group = groups[key];
        if (!group) {
            group = [NSMutableArray array];
            groups[key] = group;
        }
        [group addObject:item];
    }
    NSMutableArray<LCUpdaterStorageItem *> *redundant = [NSMutableArray array];
    for (NSString *key in groups) {
        NSArray<LCUpdaterStorageItem *> *group = groups[key];
        if (group.count < 2) {
            continue;
        }
        // Keeper: the newest protected copy when one exists (it can
        // never be deleted, so it is the copy that stays and newer
        // unprotected copies are still redundant), else the newest.
        LCUpdaterStorageItem *keeper = nil;
        for (LCUpdaterStorageItem *item in group) {
            if (item.isProtected &&
                LCUpdaterStorageItemIsNewer(item, keeper)) {
                keeper = item;
            }
        }
        if (!keeper) {
            for (LCUpdaterStorageItem *item in group) {
                if (LCUpdaterStorageItemIsNewer(item, keeper)) {
                    keeper = item;
                }
            }
        }
        for (LCUpdaterStorageItem *item in group) {
            if (item == keeper) {
                continue;
            }
            // When both copies carry an indexed SHA-256 they must
            // match; a mismatch is a different build at the same
            // size, never a proven duplicate.
            if (item.sha256.length && keeper.sha256.length &&
                [item.sha256 caseInsensitiveCompare:keeper.sha256] !=
                    NSOrderedSame) {
                continue;
            }
            [redundant addObject:item];
        }
    }
    return [redundant sortedArrayUsingComparator:
        ^NSComparisonResult(LCUpdaterStorageItem *a,
                            LCUpdaterStorageItem *b) {
            return [a.path compare:b.path];
        }];
}

BOOL LCUpdaterStorageIsAtomicTempFileName(NSString *fileName) {
    if (![fileName isKindOfClass:[NSString class]] ||
        !fileName.length) {
        return NO;
    }
    NSString *name = fileName.lastPathComponent.lowercaseString;
    if ([name hasPrefix:@"."]) {
        return YES; // hidden atomic-write temp (".<name>.XXXXXX")
    }
    if ([name hasSuffix:@".tmp"] || [name hasSuffix:@".part"] ||
        [name hasSuffix:@".partial"] || [name hasSuffix:@"~"] ||
        [name containsString:@".tmp."]) {
        return YES;
    }
    return NO;
}

NSSet<NSString *> *LCUpdaterStorageDuplicateEligiblePaths(
    NSArray<LCUpdaterStorageItem *> *freshArchiveItems,
    NSArray<NSString *> *requestedPaths) {
    NSMutableSet<NSString *> *requested = [NSMutableSet set];
    for (id path in requestedPaths ?: @[]) {
        if ([path isKindOfClass:[NSString class]] &&
            [(NSString *)path length]) {
            [requested addObject:path];
        }
    }
    NSMutableSet<NSString *> *eligible = [NSMutableSet set];
    for (LCUpdaterStorageItem *item in
         LCUpdaterStorageDuplicateItems(freshArchiveItems)) {
        if (!item.isProtected && [requested containsObject:item.path]) {
            [eligible addObject:item.path];
        }
    }
    return [eligible copy];
}

LCUpdaterStorageSummary *LCUpdaterStorageDuplicateSummary(
    NSArray<LCUpdaterStorageItem *> *archiveItems) {
    return LCUpdaterStorageCategorySummary(
        LCUpdaterStorageDuplicateItems(archiveItems));
}

int64_t LCUpdaterStorageGrandTotalBytes(
    NSArray<LCUpdaterStorageSummary *> *summaries) {
    int64_t total = 0;
    for (LCUpdaterStorageSummary *summary in summaries ?: @[]) {
        if ([summary isKindOfClass:[LCUpdaterStorageSummary class]] &&
            summary.totalBytes > 0) {
            total += summary.totalBytes;
        }
    }
    return total;
}
