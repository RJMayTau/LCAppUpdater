// LCAppUpdater — badge aggregation policy (Foundation only, testable).
//
// Decides which cached tweak-update results count toward the floating
// badge and which are stale. Kept free of UIKit/UserDefaults so the
// delete/rename/restore and nested same-name cases have executable
// coverage (Tests/LCUpdaterBadgePolicyTests.m).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One cached tweak-update result, reduced to what counting needs.
@interface LCUpdaterBadgePolicyEntry : NSObject
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic, assign) BOOL available;
/// Fingerprint stamped on the result when it was checked ("" if none).
@property (nonatomic, copy) NSString *resultFingerprint;
/// Fingerprint of the source currently registered for the path, or
/// nil when no source is registered anymore (deleted/renamed).
@property (nonatomic, copy, nullable) NSString *currentFingerprint;
@end

/// A result is stale when its source is gone, or was re-identified
/// (fingerprint changed) after the result was cached.
BOOL LCUpdaterBadgeEntryIsStale(LCUpdaterBadgePolicyEntry *entry);

/// Whether a cached key is LCAppUpdater itself, which the self-update
/// check already counts separately. With a resolved own path, only
/// that path (and its .disabled form) is excluded. Unresolved, only a
/// top-level file with the plugin's name can be the plugin; a nested
/// managed tweak sharing the name still counts.
BOOL LCUpdaterBadgeKeyIsSelfPlugin(NSString *relativePath,
                                   NSString *_Nullable ownRelativePath);

/// Badge contribution of the cached results: available, non-stale,
/// and not the plugin itself.
NSUInteger LCUpdaterBadgeTweakUpdateCount(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries,
    NSString *_Nullable ownRelativePath);

/// Keys whose cached results should be pruned.
NSArray<NSString *> *LCUpdaterBadgeStaleKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries);

/// Keys from a finished background check whose results may be stored.
/// A tweak deleted, renamed, or re-sourced while the check ran is
/// stale by merge time and must not be stored (ghost badge).
NSArray<NSString *> *LCUpdaterBadgeMergeStoreKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *freshEntries);

/// Badge observers are notified after pruning only when something
/// was actually removed.
BOOL LCUpdaterBadgeShouldNotifyAfterPrune(NSArray<NSString *> *staleKeys);

NS_ASSUME_NONNULL_END
