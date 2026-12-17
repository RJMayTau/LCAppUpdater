// LCAppUpdater — production NSUserDefaults adapter for injected storage.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUserDefaultsStorage.h"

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
    return [_defaults objectForKey:key];
}

- (void)setObject:(id)value forKey:(NSString *)key {
    if (value) {
        [_defaults setObject:value forKey:key];
    } else {
        [_defaults removeObjectForKey:key];
    }
}

- (void)removeObjectForKey:(NSString *)key {
    [_defaults removeObjectForKey:key];
}
@end
