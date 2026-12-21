// LCAppUpdater — pure floating-button page visibility policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterFloatingPageModeDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterNativeTabDefaultsKey;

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

/// Optional LiveContainer native-tab entry. Default OFF: the
/// floating button remains the primary entry until the user opts in.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabEnabledFromStoredValue(
    id _Nullable stored);

typedef NS_ENUM(NSInteger, LCUpdaterNativeTabAction) {
    LCUpdaterNativeTabActionNone = 0,
    LCUpdaterNativeTabActionAdd,
    LCUpdaterNativeTabActionRemove
};

/// Reconcile the extra tab with the preference. `hostTabCount`
/// excludes our tab; five host tabs already fill the bar, so adding
/// a sixth (which iOS would hide behind More) is refused and the
/// floating entry remains available.
FOUNDATION_EXPORT LCUpdaterNativeTabAction LCUpdaterNativeTabReconcileAction(
    BOOL enabled,
    BOOL present,
    NSUInteger hostTabCount);

/// Index to select after removing our tab: the last host tab the
/// user was on, clamped to what remains (0 when nothing remains).
FOUNDATION_EXPORT NSUInteger LCUpdaterNativeTabRestoreIndex(
    NSInteger previousIndex,
    NSUInteger remainingCount);

/// SwiftUI owns LiveContainer's TabView selection binding and may
/// reset an unknown extra tab back to the previous tab on a body
/// update. Re-assert while the user is in our tab; the desire is
/// cleared by tapping another host tab, closing, toggling off, or
/// an install handoff, so those switches always win.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabShouldReassertSelection(
    BOOL enabled,
    BOOL present,
    BOOL selectionDesired,
    BOOL pluginSelected);

NS_ASSUME_NONNULL_END
