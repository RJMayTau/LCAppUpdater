// LCAppUpdater — pure browse-page layout/sort/filter policy (1.5.20).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterPreferenceStorage.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterBrowseLayoutDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterBrowseSortDefaultsKey;

typedef NS_ENUM(NSInteger, LCUpdaterBrowseLayout) {
    LCUpdaterBrowseLayoutList = 0,
    LCUpdaterBrowseLayoutGrid3,
    LCUpdaterBrowseLayoutGrid4
};

typedef NS_ENUM(NSInteger, LCUpdaterBrowseSort) {
    /// Historical order: sources by name, apps by name within each source.
    LCUpdaterBrowseSortDefault = 0,
    /// Latest-version release date, newest first; undated entries last.
    LCUpdaterBrowseSortRecent,
    /// App name A-Z (localized standard compare).
    LCUpdaterBrowseSortName
};

/// Parse stored preferences. Missing, unknown, or removed-layout values
/// (legacy "cards") fall back to the defaults (list layout, default
/// sort), so a saved Cards preference migrates to List on load.
FOUNDATION_EXPORT LCUpdaterBrowseLayout LCUpdaterBrowseLayoutFromStoredValue(
    id _Nullable stored);
FOUNDATION_EXPORT LCUpdaterBrowseSort LCUpdaterBrowseSortFromStoredValue(
    id _Nullable stored);

/// Canonical stored values ("list"/"grid3"/"grid4" and
/// "default"/"recent"/"name"). Unknown enum values normalize to defaults.
FOUNDATION_EXPORT NSString *LCUpdaterBrowseLayoutStoredValue(
    LCUpdaterBrowseLayout layout);
FOUNDATION_EXPORT NSString *LCUpdaterBrowseSortStoredValue(
    LCUpdaterBrowseSort sort);

/// Grid column count for a layout (list is single-column).
FOUNDATION_EXPORT NSUInteger LCUpdaterBrowseColumnCount(
    LCUpdaterBrowseLayout layout);

/// Resolve a remembered source-pill selection against the sources that
/// currently exist. Returns the selected key when it is still available,
/// otherwise nil (meaning "all sources") — e.g. after the selected source
/// was removed or renamed.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterBrowseEffectiveSourceKey(
    NSString * _Nullable selectedKey,
    NSArray<NSString *> *availableKeys);

/// One whitespace rule for query, fields, debounce, count, empty/error state,
/// and Retry: trim Unicode edge whitespace/newlines and collapse each internal
/// whitespace run to one ordinary space.
FOUNDATION_EXPORT NSString *LCUpdaterNormalizeBrowseQuery(NSString * _Nullable query);
FOUNDATION_EXPORT NSString *LCUpdaterNormalizeBrowseSearchableField(NSString * _Nullable field);

typedef NS_ENUM(NSInteger, LCUpdaterBrowsePresentationState) {
    LCUpdaterBrowsePresentationStateLoading = 0,
    LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty,
    LCUpdaterBrowsePresentationStateNoSources,
    LCUpdaterBrowsePresentationStateNoMatches,
    LCUpdaterBrowsePresentationStateEmptySelectedSource,
    LCUpdaterBrowsePresentationStateEmptyAllSources,
    LCUpdaterBrowsePresentationStateContent
};

@interface LCUpdaterBrowseStateResolution : NSObject
@property (nonatomic, assign) LCUpdaterBrowsePresentationState state;
@property (nonatomic, copy) NSString *effectiveQuery;
@property (nonatomic, assign) BOOL effectiveQueryIsEmpty;
@property (nonatomic, assign) BOOL showsTopErrorBar;
@property (nonatomic, assign) BOOL showsRetry;
@property (nonatomic, readonly) BOOL showsContent;
@property (nonatomic, readonly) BOOL showsCommonEmptyState;
@end

/// Ordered state table shared by list and grid layouts.
FOUNDATION_EXPORT LCUpdaterBrowseStateResolution *LCUpdaterResolveBrowseState(
    BOOL hasSnapshot,
    BOOL selectedSourceExists,
    BOOL selectedSourceFailed,
    NSUInteger selectedSourceUsableCount,
    NSUInteger sourceCount,
    NSString * _Nullable query,
    NSUInteger displayedCount);

/// Persist and load browse preferences exclusively through injected storage.
/// Existing defaults keys and stored values remain unchanged.
FOUNDATION_EXPORT LCUpdaterBrowseLayout LCUpdaterLoadBrowseLayout(
    id<LCUpdaterPreferenceStorage> _Nullable storage);
FOUNDATION_EXPORT void LCUpdaterSaveBrowseLayout(
    id<LCUpdaterPreferenceStorage> _Nullable storage, LCUpdaterBrowseLayout layout);
FOUNDATION_EXPORT LCUpdaterBrowseSort LCUpdaterLoadBrowseSort(
    id<LCUpdaterPreferenceStorage> _Nullable storage);
FOUNDATION_EXPORT void LCUpdaterSaveBrowseSort(
    id<LCUpdaterPreferenceStorage> _Nullable storage, LCUpdaterBrowseSort sort);

/// Search matching for one browse entry, same semantics as the historical
/// browse search: the query is trimmed and lowercased, an empty query
/// matches everything, otherwise any of name / bundle ID / source name /
/// GitHub full name containing the query (case-insensitive) matches.
FOUNDATION_EXPORT BOOL LCUpdaterBrowseMatchesQuery(
    NSString * _Nullable query,
    NSString * _Nullable name,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable sourceName,
    NSString * _Nullable gitHubFullName);

/// Sort browse entries. Items are opaque; the extractor blocks supply the
/// fields each ordering needs (any may return nil). Default sort returns
/// the input order unchanged (the caller supplies sources-by-name,
/// apps-by-name order). Recent sorts by date descending with undated
/// entries last; ties fall back to name, then source name, then bundle ID
/// so the result is deterministic. Name sorts by localized standard
/// compare with the same tie-breakers.
FOUNDATION_EXPORT NSArray *LCUpdaterBrowseSortedItems(
    NSArray *items,
    LCUpdaterBrowseSort sort,
    NSString * _Nullable (^nameOf)(id item),
    NSDate * _Nullable (^dateOf)(id item),
    NSString * _Nullable (^sourceNameOf)(id item),
    NSString * _Nullable (^bundleIdentifierOf)(id item));

NS_ASSUME_NONNULL_END
