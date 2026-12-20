// LCAppUpdater — swipe-to-switch pill cycling policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Sources / Installed: a left flick moves to the next pill
// (All -> each source / next status filter), a right flick to
// the previous one, wrapping at both ends (Hui, 2026-12-20).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Next pill index for a swipe step (+1 left flick, -1 right
/// flick), wrapping around. Returns the current index unchanged
/// when there is nothing to switch to (count <= 1) or the step
/// is 0; an out-of-range current index reads as 0.
NSInteger LCUpdaterSwipeSwitchNextIndex(NSInteger current,
                                        NSInteger count,
                                        NSInteger step);

/// Ordered unique non-empty keys for cycling (dedupe preserving
/// first occurrence; empty/missing keys skipped so a duplicate
/// or unkeyable source can never trap forward cycling).
NSArray<NSString *> *LCUpdaterSwipeSwitchUniqueKeys(NSArray<NSString *> *keys);

NS_ASSUME_NONNULL_END
