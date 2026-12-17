// LCAppUpdater — production NSUserDefaults adapter for injected storage.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterPreferenceStorage.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterUserDefaultsStorage : NSObject <LCUpdaterPreferenceStorage>
- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
