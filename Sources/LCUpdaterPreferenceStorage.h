// LCAppUpdater — injected key/value storage for preferences and archive index.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol LCUpdaterPreferenceStorage <NSObject>
- (nullable id)objectForKey:(NSString *)key;
- (void)setObject:(nullable id)value forKey:(NSString *)key;
- (void)removeObjectForKey:(NSString *)key;
@end

NS_ASSUME_NONNULL_END
