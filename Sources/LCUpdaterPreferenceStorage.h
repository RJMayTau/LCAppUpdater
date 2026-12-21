// LCAppUpdater — injected key/value storage for preferences and archive index.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol LCUpdaterPreferenceStorage <NSObject>
- (nullable id)objectForKey:(NSString *)key;
- (void)setObject:(nullable id)value forKey:(NSString *)key;
- (void)removeObjectForKey:(NSString *)key;
@end

// A07/A11: typed restore helpers — externally rewritten records
// never flow into callers as the wrong class.
static inline NSString * _Nullable LCUpdaterStorageString(id<LCUpdaterPreferenceStorage> s, NSString *k) {
    id v = [s objectForKey:k]; return [v isKindOfClass:[NSString class]] ? v : nil;
}
static inline NSNumber * _Nullable LCUpdaterStorageNumber(id<LCUpdaterPreferenceStorage> s, NSString *k) {
    id v = [s objectForKey:k]; return [v isKindOfClass:[NSNumber class]] ? v : nil;
}
static inline NSArray * _Nullable LCUpdaterStorageArray(id<LCUpdaterPreferenceStorage> s, NSString *k) {
    id v = [s objectForKey:k]; return [v isKindOfClass:[NSArray class]] ? v : nil;
}
static inline NSDictionary * _Nullable LCUpdaterStorageDictionary(id<LCUpdaterPreferenceStorage> s, NSString *k) {
    id v = [s objectForKey:k]; return [v isKindOfClass:[NSDictionary class]] ? v : nil;
}
NS_ASSUME_NONNULL_END
