// LCAppUpdater — pure floating-button page visibility policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterFloatingPageModeDefaultsKey;

typedef NS_ENUM(NSInteger, LCUpdaterFloatingPageMode) {
    LCUpdaterFloatingPageModeAppsOnly = 0,
    LCUpdaterFloatingPageModeSourcesOnly,
    LCUpdaterFloatingPageModeBoth
};

typedef NS_ENUM(NSInteger, LCUpdaterHostPageKind) {
    LCUpdaterHostPageKindOther = 0,
    LCUpdaterHostPageKindApps,
    LCUpdaterHostPageKindSources
};

/// Parse a stored preference. Missing or unknown values safely fall back to
/// the historical default: Apps page only.
FOUNDATION_EXPORT LCUpdaterFloatingPageMode LCUpdaterFloatingPageModeFromStoredValue(
    id _Nullable stored);

/// Canonical stored value ("apps", "sources", or "both"). Unknown enum values
/// normalize to "apps".
FOUNDATION_EXPORT NSString *LCUpdaterFloatingPageModeStoredValue(
    LCUpdaterFloatingPageMode mode);

/// Whether the pill should be visible on `page` for `mode`. The pill is never
/// shown on other pages. When the user chose Sources-only but LiveContainer
/// exposes no identifiable Sources tab, fall back to the Apps page so there is
/// still a visible primary entry point.
FOUNDATION_EXPORT BOOL LCUpdaterFloatingPageShouldShow(
    LCUpdaterFloatingPageMode mode,
    LCUpdaterHostPageKind page,
    BOOL sourcesAvailable);

NS_ASSUME_NONNULL_END
