// LCAppUpdater — Update All batch selection policy (Jia fork).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUpdateAllPolicy.h"

@implementation LCUpdaterUpdateAllCandidate
@end

@implementation LCUpdaterUpdateAllPlan
@end

LCUpdaterUpdateAllPlan *LCUpdaterPlanUpdateAll(
    NSArray<LCUpdaterUpdateAllCandidate *> *candidates) {
    LCUpdaterUpdateAllPlan *plan = [[LCUpdaterUpdateAllPlan alloc] init];
    NSMutableArray<NSNumber *> *eligible = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSUInteger locked = 0;
    NSUInteger ignored = 0;
    NSUInteger unavailable = 0;
    for (NSUInteger i = 0; i < candidates.count; i++) {
        LCUpdaterUpdateAllCandidate *candidate = candidates[i];
        if (![candidate isKindOfClass:[LCUpdaterUpdateAllCandidate class]] ||
            !candidate.hasUpdate) {
            continue;
        }
        NSString *bundleID = [candidate.bundleIdentifier
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!bundleID.length) {
            unavailable++;
            continue;
        }
        NSString *key = bundleID.lowercaseString;
        if ([seen containsObject:key]) {
            continue;
        }
        [seen addObject:key];
        if (candidate.ignored) {
            ignored++;
            continue;
        }
        if (!candidate.hasAllowedDownload) {
            if (candidate.locked) {
                locked++;
            } else {
                unavailable++;
            }
            continue;
        }
        [eligible addObject:@(i)];
    }
    plan.eligibleIndexes = eligible;
    plan.lockedExcludedCount = locked;
    plan.ignoredExcludedCount = ignored;
    plan.unavailableExcludedCount = unavailable;
    return plan;
}

NSString *LCUpdaterUpdateAllSummarizeNames(
    NSArray<NSString *> *names, NSUInteger maxShown) {
    NSMutableArray<NSString *> *clean = [NSMutableArray array];
    for (id name in names ?: @[]) {
        if (![name isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *trimmed = [name stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length) {
            [clean addObject:trimmed];
        }
    }
    if (clean.count == 0) {
        return @"";
    }
    NSUInteger shown = MIN(clean.count, MAX(maxShown, (NSUInteger)1));
    NSString *joined = [[clean subarrayWithRange:NSMakeRange(0, shown)]
        componentsJoinedByString:@", "];
    if (clean.count > shown) {
        return [NSString stringWithFormat:@"%@ +%lu", joined,
                (unsigned long)(clean.count - shown)];
    }
    return joined;
}

BOOL LCUpdaterUpdateAllQueueEntryIsValid(NSDictionary *entry) {
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    for (NSString *key in @[@"name", @"bundleIdentifier", @"localPath",
                            @"to", @"url"]) {
        id value = entry[key];
        if (![value isKindOfClass:[NSString class]] ||
            ![value stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
            return NO;
        }
    }
    return YES;
}
