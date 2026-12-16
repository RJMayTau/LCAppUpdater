// LCAppUpdater — pure browse-page layout/sort/filter policy (1.5.20).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterBrowsePolicy.h"

NSString * const LCUpdaterBrowseLayoutDefaultsKey = @"LCAppUpdaterBrowseLayout";
NSString * const LCUpdaterBrowseSortDefaultsKey = @"LCAppUpdaterBrowseSort";

static NSString * const kLCUpdaterBrowseLayoutList = @"list";
static NSString * const kLCUpdaterBrowseLayoutGrid3 = @"grid3";
static NSString * const kLCUpdaterBrowseLayoutGrid4 = @"grid4";
static NSString * const kLCUpdaterBrowseLayoutCards = @"cards";
static NSString * const kLCUpdaterBrowseSortDefault = @"default";
static NSString * const kLCUpdaterBrowseSortRecent = @"recent";
static NSString * const kLCUpdaterBrowseSortName = @"name";

LCUpdaterBrowseLayout LCUpdaterBrowseLayoutFromStoredValue(id stored) {
    if (![stored isKindOfClass:[NSString class]]) {
        return LCUpdaterBrowseLayoutList;
    }
    NSString *value = (NSString *)stored;
    if ([value isEqualToString:kLCUpdaterBrowseLayoutGrid3]) {
        return LCUpdaterBrowseLayoutGrid3;
    }
    if ([value isEqualToString:kLCUpdaterBrowseLayoutGrid4]) {
        return LCUpdaterBrowseLayoutGrid4;
    }
    if ([value isEqualToString:kLCUpdaterBrowseLayoutCards]) {
        return LCUpdaterBrowseLayoutCards;
    }
    return LCUpdaterBrowseLayoutList;
}

LCUpdaterBrowseSort LCUpdaterBrowseSortFromStoredValue(id stored) {
    if (![stored isKindOfClass:[NSString class]]) {
        return LCUpdaterBrowseSortDefault;
    }
    NSString *value = (NSString *)stored;
    if ([value isEqualToString:kLCUpdaterBrowseSortRecent]) {
        return LCUpdaterBrowseSortRecent;
    }
    if ([value isEqualToString:kLCUpdaterBrowseSortName]) {
        return LCUpdaterBrowseSortName;
    }
    return LCUpdaterBrowseSortDefault;
}

NSString *LCUpdaterBrowseLayoutStoredValue(LCUpdaterBrowseLayout layout) {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3:
            return kLCUpdaterBrowseLayoutGrid3;
        case LCUpdaterBrowseLayoutGrid4:
            return kLCUpdaterBrowseLayoutGrid4;
        case LCUpdaterBrowseLayoutCards:
            return kLCUpdaterBrowseLayoutCards;
        case LCUpdaterBrowseLayoutList:
        default:
            return kLCUpdaterBrowseLayoutList;
    }
}

NSString *LCUpdaterBrowseSortStoredValue(LCUpdaterBrowseSort sort) {
    switch (sort) {
        case LCUpdaterBrowseSortRecent:
            return kLCUpdaterBrowseSortRecent;
        case LCUpdaterBrowseSortName:
            return kLCUpdaterBrowseSortName;
        case LCUpdaterBrowseSortDefault:
        default:
            return kLCUpdaterBrowseSortDefault;
    }
}

NSUInteger LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayout layout) {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3:
            return 3;
        case LCUpdaterBrowseLayoutGrid4:
            return 4;
        case LCUpdaterBrowseLayoutList:
        case LCUpdaterBrowseLayoutCards:
        default:
            return 1;
    }
}

NSString *LCUpdaterBrowseEffectiveSourceKey(NSString *selectedKey,
                                            NSArray<NSString *> *availableKeys) {
    if (selectedKey.length == 0) {
        return nil;
    }
    return [availableKeys containsObject:selectedKey] ? selectedKey : nil;
}

static BOOL LCUpdaterBrowseFieldContainsQuery(NSString *field, NSString *query) {
    return field.length > 0 &&
           [field.lowercaseString containsString:query];
}

BOOL LCUpdaterBrowseMatchesQuery(NSString *query,
                                 NSString *name,
                                 NSString *bundleIdentifier,
                                 NSString *sourceName,
                                 NSString *gitHubFullName) {
    NSString *normalized = [query stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if (normalized.length == 0) {
        return YES;
    }
    return LCUpdaterBrowseFieldContainsQuery(name, normalized) ||
           LCUpdaterBrowseFieldContainsQuery(bundleIdentifier, normalized) ||
           LCUpdaterBrowseFieldContainsQuery(sourceName, normalized) ||
           LCUpdaterBrowseFieldContainsQuery(gitHubFullName, normalized);
}

static NSComparisonResult LCUpdaterBrowseCompareStrings(NSString *a, NSString *b) {
    return [(a ?: @"") localizedStandardCompare:(b ?: @"")];
}

NSArray *LCUpdaterBrowseSortedItems(NSArray *items,
                                    LCUpdaterBrowseSort sort,
                                    NSString *(^nameOf)(id item),
                                    NSDate *(^dateOf)(id item),
                                    NSString *(^sourceNameOf)(id item),
                                    NSString *(^bundleIdentifierOf)(id item)) {
    if (sort != LCUpdaterBrowseSortRecent && sort != LCUpdaterBrowseSortName) {
        return [items copy] ?: @[];
    }
    return [items sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        if (sort == LCUpdaterBrowseSortRecent) {
            NSDate *dateA = dateOf ? dateOf(a) : nil;
            NSDate *dateB = dateOf ? dateOf(b) : nil;
            if (dateA && dateB) {
                NSComparisonResult byDate = [dateB compare:dateA];
                if (byDate != NSOrderedSame) {
                    return byDate;
                }
            } else if (dateA) {
                return NSOrderedAscending; // dated before undated
            } else if (dateB) {
                return NSOrderedDescending;
            }
        }
        NSComparisonResult byName = LCUpdaterBrowseCompareStrings(
            nameOf ? nameOf(a) : nil, nameOf ? nameOf(b) : nil);
        if (byName != NSOrderedSame) {
            return byName;
        }
        NSComparisonResult bySource = LCUpdaterBrowseCompareStrings(
            sourceNameOf ? sourceNameOf(a) : nil,
            sourceNameOf ? sourceNameOf(b) : nil);
        if (bySource != NSOrderedSame) {
            return bySource;
        }
        return LCUpdaterBrowseCompareStrings(
            bundleIdentifierOf ? bundleIdentifierOf(a) : nil,
            bundleIdentifierOf ? bundleIdentifierOf(b) : nil);
    }];
}
