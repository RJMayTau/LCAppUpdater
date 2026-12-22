// LCAppUpdater — pure entry/host-discovery policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Legacy preference keys, kept for migration/backup
/// compatibility: Entry Mode writes the native/replace
/// booleans to their locked values (native on, replace off)
/// so old builds and restored backups stay consistent.
FOUNDATION_EXPORT NSString * const LCUpdaterNativeTabDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterReplaceSourcesTabDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterEntryModeDefaultsKey;

/// Entry mode (beta.21): Sources Overlay is the default —
/// no tab is injected; the plugin container covers the
/// host's own Sources page as a child view controller, so
/// the host keeps owning tab selection. The only other
/// option additionally hides the host Tweaks tab.
/// NativeTab/ReplaceSources enum values remain only so
/// old stored values migrate; they are no longer offered
/// or reachable (parsing and storing normalize them to
/// Sources Overlay).
typedef NS_ENUM(NSInteger, LCUpdaterEntryMode) {
    LCUpdaterEntryModeNativeTab = 0,
    LCUpdaterEntryModeReplaceSources,
    LCUpdaterEntryModeSourcesOverlay,
    LCUpdaterEntryModeSourcesOverlayHideTweaks
};

/// Parse stored entry mode. "sourcesOverlayHideTweaks"
/// -> SourcesOverlayHideTweaks; everything else
/// ("sourcesOverlay", legacy "nativeTab"/"replaceSources"/
/// "floating", unknown, missing) -> SourcesOverlay.
/// B07: the legacy native/replace booleans are gone — they were
/// ignored since beta.21 (every legacy value migrates to
/// Overlay), so callers no longer read or pass them.
FOUNDATION_EXPORT LCUpdaterEntryMode LCUpdaterEntryModeFromStoredValue(
    id _Nullable stored);

/// Canonical stored value ("sourcesOverlay" /
/// "sourcesOverlayHideTweaks"). Legacy and unknown enum
/// values normalize to "sourcesOverlay".
FOUNDATION_EXPORT NSString *LCUpdaterEntryModeStoredValue(
    LCUpdaterEntryMode mode);
/// YES when the stored value is not already the canonical
/// string for its resolved mode (legacy/missing/wrong type).
FOUNDATION_EXPORT BOOL LCUpdaterEntryModeMigrationNeeded(id _Nullable stored);

/// Whether a canonical host tab title is the Sources tab
/// (EN/zh variants; host-bundle localization is canonicalized
/// by the caller before this check). The overlay attaches
/// to the Sources page this identifies.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabTitleIsSources(
    NSString * _Nullable title);

/// Index of the Sources tab among canonical titles, or
/// NSNotFound. First match wins.
FOUNDATION_EXPORT NSUInteger LCUpdaterReplaceSourcesTabIndex(
    NSArray<NSString *> * _Nullable canonicalTitles);

/// Whether a canonical host tab title is the Tweaks tab
/// (EN/zh variants; host-bundle localization is
/// canonicalized by the caller before this check). Used by
/// the overlay's hide-Tweaks option.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabTitleIsTweaks(
    NSString * _Nullable title);

/// Index of the Tweaks tab among canonical titles, or
/// NSNotFound. First match wins.
FOUNDATION_EXPORT NSUInteger LCUpdaterReplaceSourcesTweaksTabIndex(
    NSArray<NSString *> * _Nullable canonicalTitles);

/// Known LiveContainer tab titles in the languages LiveContainer
/// ships (English + Simplified/Traditional Chinese observed on
/// device). Host-bundle localization is checked separately by the
/// caller; this set keeps detection working when the host bundle
/// lookup returns the key/fallback instead of the shown title.
/// Comparison trims surrounding whitespace and ignores case.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabTitleIsKnown(
    NSString * _Nullable title);

/// Count top-level tabs that look like LiveContainer host tabs.
/// `titlesPerTopLevelTab` holds one title list per top-level tab
/// (the tab's own titles plus any collected from its subtree);
/// each top-level tab contributes at most one to the count, so a
/// single tab whose subtree mentions several known titles (a
/// generic app/settings screen) cannot reach the two-tab host
/// threshold on its own.
FOUNDATION_EXPORT NSUInteger LCUpdaterNativeTabKnownTopLevelTabCount(
    NSArray<NSArray<NSString *> *> * _Nullable titlesPerTopLevelTab);

/// Ranking score for a host tab-bar candidate, or -1 when the
/// candidate must not be used. Identification by known titles
/// outranks the structural fallback: SwiftUI `Label` titles are
/// not always readable through tab-bar items or child controllers
/// (beta.7 device: toggle on, no fifth tab, EN and zh), so inside
/// the already host-gated process a structurally valid candidate
/// (normal window, active scene, root ancestor, no presented
/// ancestor — all judged by the caller) with 2-4 tabs and at
/// least one tab-bar item is accepted even when no title is
/// known. Shallower candidates (closer to the window root) win
/// ties, so a nested secondary tab bar does not beat the host.
/// A candidate already containing our tab outranks all others so
/// sync keeps managing the bar our tab actually sits in. A
/// title-identified candidate that is momentarily not structural
/// (view not yet in the window during a SwiftUI rebuild) still
/// ranks, below every structural candidate; `excluded` candidates (a
/// presented ancestor, or a loaded view in a hidden / non-normal
/// / other-scene window) never rank at all.
/// Beta.9 device root cause: SwiftUI's UIKitTabBarController
/// reports viewControllers == [] with 4 real tab-bar items, so
/// a vc==0 candidate with 2-5 items is accepted as the host
/// (for overlay anchoring/diagnostics) when structural — ranked
/// just below an otherwise equal UIKit host so a real UIKit bar
/// wins.
FOUNDATION_EXPORT NSInteger LCUpdaterNativeTabHostCandidateScore(
    NSUInteger knownTabCount,
    NSUInteger viewControllerCount,
    NSUInteger tabBarItemCount,
    BOOL structurallyValid,
    BOOL excluded,
    BOOL containsOurTab,
    NSUInteger depth);

/// Known host titles among tab-bar item titles, counted per
/// item. Device beta.8: SwiftUI's UIKitTabBarController exposes
/// viewControllers == [] while tabBar.items carries the real
/// titles ([Sources, Apps, Tweaks, Settings]), so counting
/// known titles only from child view controllers yields 0 and
/// the real host is rejected. Items are the primary evidence;
/// child-controller titles remain a supplement for bars whose
/// items are unreadable.
FOUNDATION_EXPORT NSUInteger LCUpdaterNativeTabKnownItemTitleCount(
    NSArray<NSString *> * _Nullable itemTitles);

/// Docked tab-accessory visibility: shown whenever the entry
/// is enabled, we are in the host UI, no modal covers the
/// host, and the overlay/real tab is not visibly rendered
/// (judged by the caller). It stays visible while the
/// embedded plugin overlay is open, because tapping it again
/// is how the overlay closes. No host found does not hide
/// it: that is exactly when it is the only entry.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabDockShouldShow(
    BOOL enabled,
    BOOL hostUI,
    BOOL modalPresented,
    BOOL realTabVisible,
    BOOL embeddedOpen);

/// Window-scene fallback ranking for LCUpdaterActiveScene.
/// `activationState` mirrors UISceneActivationState raw values
/// (0 foreground-active, 1 foreground-inactive, 2 background,
/// -1 unattached) so this policy stays Foundation-only.
/// Returns -1 for a scene that must not be chosen: a
/// non-active scene with no windows carries no host UI.
/// Active always wins; among the rest, a key window outranks
/// activation state alone, and any connected scene with
/// windows (even background — device beta.8 logged
/// no-active-scene while the host was on screen) beats nil.
FOUNDATION_EXPORT NSInteger LCUpdaterSceneFallbackRank(
    NSInteger activationState,
    BOOL hasWindows,
    BOOL hasKeyWindow);

NS_ASSUME_NONNULL_END
