// LCAppUpdater — swipe-to-switch pill cycling policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSwipeSwitchPolicy.h"

NSInteger LCUpdaterSwipeSwitchNextIndex(NSInteger current,
                                        NSInteger count,
                                        NSInteger step) {
    if (count <= 1 || step == 0) {
        return (current >= 0 && current < count) ? current : 0;
    }
    NSInteger base = (current >= 0 && current < count) ? current : 0;
    NSInteger next = (base + step) % count;
    if (next < 0) {
        next += count;
    }
    return next;
}

NSArray<NSString *> *LCUpdaterSwipeSwitchUniqueKeys(NSArray<NSString *> *keys) {
    NSMutableArray<NSString *> *unique = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *key in keys) {
        if (![key isKindOfClass:[NSString class]] || key.length == 0 ||
            [seen containsObject:key]) {
            continue;
        }
        [seen addObject:key];
        [unique addObject:key];
    }
    return [unique copy];
}
