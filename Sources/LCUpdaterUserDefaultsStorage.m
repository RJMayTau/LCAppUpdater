// LCAppUpdater — production NSUserDefaults adapter for injected storage.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUserDefaultsStorage.h"

// A-07 typed-storage contract, write side: only property-list
// values may reach NSUserDefaults (it raises on anything else).
// A non-plist value (incl. nested, or a non-string dict key) is
// dropped instead of crashing the host app; depth is capped so
// a cyclic structure cannot recurse forever.
static BOOL LCUpdaterIsPlistValue(id value, NSUInteger depth) {
    if (depth > 32) { return NO; }
    if ([value isKindOfClass:[NSString class]] ||
        [value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSDate class]] ||
        [value isKindOfClass:[NSData class]]) {
        return YES;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        for (id item in value) {
            if (!LCUpdaterIsPlistValue(item, depth + 1)) { return NO; }
        }
        return YES;
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        for (id key in value) {
            if (![key isKindOfClass:[NSString class]] ||
                !LCUpdaterIsPlistValue(value[key], depth + 1)) {
                return NO;
            }
        }
        return YES;
    }
    return NO;
}

@implementation LCUpdaterUserDefaultsStorage {
    NSUserDefaults *_defaults;
}

- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults {
    self = [super init];
    if (self) {
        _defaults = defaults;
    }
    return self;
}

- (id)objectForKey:(NSString *)key {
    // NSUserDefaults raises on a nil key; the storage contract
    // is fail-soft like the non-plist write drop below.
    if (!key.length) { return nil; }
    return [_defaults objectForKey:key];
}

- (void)setObject:(id)value forKey:(NSString *)key {
    if (!key.length) { return; }
    if (value) {
        if (!LCUpdaterIsPlistValue(value, 0)) { return; }
        [_defaults setObject:value forKey:key];
    } else {
        [_defaults removeObjectForKey:key];
    }
}

- (void)removeObjectForKey:(NSString *)key {
    if (!key.length) { return; }
    [_defaults removeObjectForKey:key];
}
@end
