// LCAppUpdater — macOS tests for browse-page layout/sort/filter policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterBrowsePolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCCheck(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

int main(void) {
    int failures = 0;

    // Stored-value parsing and round-trips.
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(nil) == LCUpdaterBrowseLayoutList,
                        @"missing layout defaults to list");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"grid3") == LCUpdaterBrowseLayoutGrid3,
                        @"grid3 layout is accepted");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"grid4") == LCUpdaterBrowseLayoutGrid4,
                        @"grid4 layout is accepted");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"cards") == LCUpdaterBrowseLayoutCards,
                        @"cards layout is accepted");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"unknown") == LCUpdaterBrowseLayoutList,
                        @"unknown layout falls back to list");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@(2)) == LCUpdaterBrowseLayoutList,
                        @"non-string layout falls back to list");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(nil) == LCUpdaterBrowseSortDefault,
                        @"missing sort defaults to default order");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@"recent") == LCUpdaterBrowseSortRecent,
                        @"recent sort is accepted");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@"name") == LCUpdaterBrowseSortName,
                        @"name sort is accepted");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@"unknown") == LCUpdaterBrowseSortDefault,
                        @"unknown sort falls back to default order");

    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList), @(LCUpdaterBrowseLayoutGrid3),
                                     @(LCUpdaterBrowseLayoutGrid4), @(LCUpdaterBrowseLayoutCards)];
    BOOL layoutRoundTrip = YES;
    for (NSNumber *value in layouts) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)value.integerValue;
        if (LCUpdaterBrowseLayoutFromStoredValue(LCUpdaterBrowseLayoutStoredValue(layout)) != layout) {
            layoutRoundTrip = NO;
        }
    }
    failures += LCCheck(layoutRoundTrip, @"layout stored values round-trip");
    failures += LCCheck([LCUpdaterBrowseLayoutStoredValue((LCUpdaterBrowseLayout)99)
                            isEqualToString:@"list"],
                        @"unknown layout enum normalizes to list");

    NSArray<NSNumber *> *sorts = @[@(LCUpdaterBrowseSortDefault), @(LCUpdaterBrowseSortRecent),
                                   @(LCUpdaterBrowseSortName)];
    BOOL sortRoundTrip = YES;
    for (NSNumber *value in sorts) {
        LCUpdaterBrowseSort sort = (LCUpdaterBrowseSort)value.integerValue;
        if (LCUpdaterBrowseSortFromStoredValue(LCUpdaterBrowseSortStoredValue(sort)) != sort) {
            sortRoundTrip = NO;
        }
    }
    failures += LCCheck(sortRoundTrip, @"sort stored values round-trip");
    failures += LCCheck([LCUpdaterBrowseSortStoredValue((LCUpdaterBrowseSort)99)
                            isEqualToString:@"default"],
                        @"unknown sort enum normalizes to default");

    // Persistence round-trip through a defaults suite (the same keys the
    // config-backup whitelist carries).
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"LCAppUpdaterBrowsePolicyTests"];
    [defaults setObject:LCUpdaterBrowseLayoutStoredValue(LCUpdaterBrowseLayoutGrid4)
                 forKey:LCUpdaterBrowseLayoutDefaultsKey];
    [defaults setObject:LCUpdaterBrowseSortStoredValue(LCUpdaterBrowseSortRecent)
                 forKey:LCUpdaterBrowseSortDefaultsKey];
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(
                            [defaults objectForKey:LCUpdaterBrowseLayoutDefaultsKey]) ==
                            LCUpdaterBrowseLayoutGrid4,
                        @"layout persists through defaults");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(
                            [defaults objectForKey:LCUpdaterBrowseSortDefaultsKey]) ==
                            LCUpdaterBrowseSortRecent,
                        @"sort persists through defaults");
    failures += LCCheck([LCUpdaterBrowseLayoutDefaultsKey isEqualToString:@"LCAppUpdaterBrowseLayout"] &&
                        [LCUpdaterBrowseSortDefaultsKey isEqualToString:@"LCAppUpdaterBrowseSort"],
                        @"defaults keys are stable for config backup");
    [defaults removeObjectForKey:LCUpdaterBrowseLayoutDefaultsKey];
    [defaults removeObjectForKey:LCUpdaterBrowseSortDefaultsKey];

    // Column counts.
    failures += LCCheck(LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutList) == 1 &&
                        LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutGrid3) == 3 &&
                        LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutGrid4) == 4 &&
                        LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutCards) == 1,
                        @"column counts per layout");

    // Pill selection resolution.
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(nil, @[@"a", @"b"]) == nil,
                        @"no selection means all sources");
    failures += LCCheck([LCUpdaterBrowseEffectiveSourceKey(@"b", @[@"a", @"b"]) isEqualToString:@"b"],
                        @"existing selection is kept");
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(@"gone", @[@"a", @"b"]) == nil,
                        @"removed source falls back to all sources");
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(@"a", @[]) == nil,
                        @"selection with no sources falls back to all");
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(@"", @[@"a"]) == nil,
                        @"empty selection means all sources");

    // Search matching.
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"", @"WeChat", @"com.tencent.xin", @"Src", nil),
                        @"empty query matches everything");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"  ", @"WeChat", nil, nil, nil),
                        @"whitespace query matches everything");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(nil, @"WeChat", nil, nil, nil),
                        @"nil query matches everything");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"wechat", @"WeChat", nil, nil, nil),
                        @"name match is case-insensitive");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"TENCENT", @"WeChat", @"com.tencent.xin", nil, nil),
                        @"bundle ID match is case-insensitive");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"mysource", @"App", @"com.a", @"MySource", nil),
                        @"source name matches");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"owner/repo", @"App", nil, nil, @"owner/repo"),
                        @"GitHub full name matches");
    failures += LCCheck(!LCUpdaterBrowseMatchesQuery(@"zzz", @"WeChat", @"com.tencent.xin", @"Src", @"o/r"),
                        @"non-matching query is rejected");
    failures += LCCheck(!LCUpdaterBrowseMatchesQuery(@"app", nil, nil, nil, nil),
                        @"all-nil fields do not match a real query");

    // Sorting. Items are dictionaries: name, date (optional), source, bundle.
    NSDate *jan = [NSDate dateWithTimeIntervalSince1970:1704067200]; // 2024-01-01
    NSDate *jun = [NSDate dateWithTimeIntervalSince1970:1717200000]; // 2024-06-01
    NSArray<NSDictionary *> *items = @[
        @{@"name": @"Beta", @"date": jan, @"source": @"S1", @"bundle": @"com.beta"},
        @{@"name": @"Alpine", @"date": jun, @"source": @"S2", @"bundle": @"com.alpine"},
        @{@"name": @"Gamma", @"source": @"S1", @"bundle": @"com.gamma"},
        @{@"name": @"Delta", @"date": jun, @"source": @"S1", @"bundle": @"com.delta"},
        @{@"name": @"Alpha", @"date": jun, @"source": @"S1", @"bundle": @"com.alpha2"},
    ];
    NSString *(^nameOf)(id) = ^NSString *(NSDictionary *item) { return item[@"name"]; };
    NSDate *(^dateOf)(id) = ^NSDate *(NSDictionary *item) { return item[@"date"]; };
    NSString *(^sourceOf)(id) = ^NSString *(NSDictionary *item) { return item[@"source"]; };
    NSString *(^bundleOf)(id) = ^NSString *(NSDictionary *item) { return item[@"bundle"]; };

    NSArray *byDefault = LCUpdaterBrowseSortedItems(items, LCUpdaterBrowseSortDefault,
                                                    nameOf, dateOf, sourceOf, bundleOf);
    failures += LCCheck([byDefault isEqualToArray:items],
                        @"default sort preserves input order");

    NSArray<NSDictionary *> *byRecent = LCUpdaterBrowseSortedItems(items, LCUpdaterBrowseSortRecent,
                                                                   nameOf, dateOf, sourceOf, bundleOf);
    // June entries first (name tie-break: Alpha, Alpine, Delta),
    // then January, undated last.
    NSArray<NSString *> *recentNames = [byRecent valueForKey:@"name"];
    failures += LCCheck([recentNames isEqualToArray:@[@"Alpha", @"Alpine", @"Delta", @"Beta", @"Gamma"]],
                        @"recent sort is newest first, undated last, name tie-break");

    NSArray<NSDictionary *> *byName = LCUpdaterBrowseSortedItems(items, LCUpdaterBrowseSortName,
                                                                 nameOf, dateOf, sourceOf, bundleOf);
    NSArray<NSString *> *nameOrder = [byName valueForKey:@"name"];
    failures += LCCheck([nameOrder isEqualToArray:@[@"Alpha", @"Alpine", @"Beta", @"Delta", @"Gamma"]],
                        @"name sort is A-Z with source tie-break");

    failures += LCCheck(LCUpdaterBrowseSortedItems(@[], LCUpdaterBrowseSortRecent,
                                                   nameOf, dateOf, sourceOf, bundleOf).count == 0,
                        @"sorting an empty list is empty");
    failures += LCCheck(LCUpdaterBrowseSortedItems(items, (LCUpdaterBrowseSort)99,
                                                   nameOf, dateOf, sourceOf, bundleOf).count == items.count,
                        @"unknown sort behaves like default");

    if (failures == 0) {
        printf("All browse policy tests passed.\n");
    }
    return failures == 0 ? 0 : 1;
}
