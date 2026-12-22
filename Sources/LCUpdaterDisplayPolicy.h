// LCAppUpdater — pure entry/native-tab policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterNativeTabDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterReplaceSourcesTabDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterEntryModeDefaultsKey;

/// Legacy native-tab bool (derived from Entry Mode; native
/// is always on since beta.11).
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabEnabledFromStoredValue(
    id _Nullable stored);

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

/// Experimental: replace LiveContainer's Sources tab with
/// the Update tab and remove its Tweaks tab (Update / Apps /
/// Settings) instead of appending a fifth. Default OFF;
/// only effective while Native Tab is on.
FOUNDATION_EXPORT BOOL LCUpdaterReplaceSourcesTabEnabledFromStoredValue(
    id _Nullable stored);

/// Whether a canonical host tab title is the Sources tab
/// (EN/zh variants; host-bundle localization is canonicalized
/// by the caller before this check).
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabTitleIsSources(
    NSString * _Nullable title);

/// Index of the Sources tab among canonical titles, or
/// NSNotFound. First match wins.
FOUNDATION_EXPORT NSUInteger LCUpdaterReplaceSourcesTabIndex(
    NSArray<NSString *> * _Nullable canonicalTitles);

/// Whether a canonical host tab title is the Tweaks tab
/// (EN/zh variants; host-bundle localization is
/// canonicalized by the caller before this check).
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabTitleIsTweaks(
    NSString * _Nullable title);

/// Index of the Tweaks tab among canonical titles, or
/// NSNotFound. First match wins.
FOUNDATION_EXPORT NSUInteger LCUpdaterReplaceSourcesTweaksTabIndex(
    NSArray<NSString *> * _Nullable canonicalTitles);

/// The Replace Sources transform is atomic: Update takes
/// the Sources slot AND the host Tweaks tab is removed, so
/// it applies only with Native Tab on, the experiment on,
/// both tabs found (present or retained in the caller's
/// replaced-tab cache), and 4-5 host tabs. Fewer would
/// leave a 2-tab bar (removing two of three); a 5-tab host
/// is allowed because the transform shrinks the total to
/// four instead of refusing a hidden sixth. When either
/// tab cannot be identified the caller falls back to the
/// plain appended tab rather than half-applying.
FOUNDATION_EXPORT BOOL LCUpdaterReplaceSourcesTabShouldApply(
    BOOL nativeTabEnabled,
    BOOL replaceEnabled,
    BOOL sourcesFound,
    BOOL tweaksFound,
    NSUInteger hostTabCount);

/// Host count reconcile should use: the host tabs that
/// remain once the transform has run, i.e. `hostTabCount`
/// minus the removable tabs (Sources / Tweaks) currently
/// present in it. Pre-transform 4-tab host: 4-2=2;
/// post-transform (Update / Apps / Settings, ours
/// excluded): 2-0=2; ours stripped post-transform: still
/// 2, so re-adding is never refused as an empty bar.
/// Never negative.
FOUNDATION_EXPORT NSUInteger LCUpdaterReplaceSourcesEffectiveHostCount(
    NSUInteger hostTabCount,
    NSUInteger removablePresentCount);

typedef NS_ENUM(NSInteger, LCUpdaterNativeTabAction) {
    LCUpdaterNativeTabActionNone = 0,
    LCUpdaterNativeTabActionAdd,
    LCUpdaterNativeTabActionRemove
};

/// Reconcile the extra tab with the preference. `hostTabCount`
/// excludes our tab; five host tabs already fill the bar, so adding
/// a sixth (which iOS would hide behind More) is refused and the
/// dock fallback entry remains available. If the host grows to five
/// while our tab is present, ours is removed instead of being
/// orphaned as the hidden sixth tab.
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
/// update. Re-assert only briefly after the tap that asked for our
/// tab (`desireAge` seconds since that tap, window 1.5s): a later
/// programmatic or VoiceOver switch away carries no tap on our
/// segment, so once the window passes that switch wins instead of
/// being fought forever. The desire is also cleared by tapping
/// another host tab, closing, toggling off, or an install handoff.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabShouldReassertSelection(
    BOOL enabled,
    BOOL present,
    BOOL selectionDesired,
    BOOL pluginSelected,
    NSTimeInterval desireAge);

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

/// Ranking score for a native-tab host candidate, or -1 when the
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
/// (for dock anchoring/diagnostics; injection into it is
/// refused separately) when structural — ranked just below an
/// otherwise equal injectable host so a real UIKit bar wins.
FOUNDATION_EXPORT NSInteger LCUpdaterNativeTabHostCandidateScore(
    NSUInteger knownTabCount,
    NSUInteger viewControllerCount,
    NSUInteger tabBarItemCount,
    BOOL structurallyValid,
    BOOL excluded,
    BOOL containsOurTab,
    NSUInteger depth);

/// Circuit breaker for a host that keeps stripping our tab: YES
/// when `stripTimes` (reference-date seconds) holds at least
/// eight strips inside the trailing ten seconds ending at
/// `now`. The caller then pauses the native tab (dock entry
/// only) and retries after LCUpdaterNativeTabBreakerRetryDelay
/// instead of add/strip fighting SwiftUI or giving up for the
/// whole session.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabStripBreakerTripped(
    NSArray<NSNumber *> *stripTimes,
    NSTimeInterval now);

/// Retry delay after the `giveUpCount`-th breaker trip (1-based):
/// 30s doubling per trip, capped at 240s. Zero when the breaker
/// has not tripped.
FOUNDATION_EXPORT NSTimeInterval LCUpdaterNativeTabBreakerRetryDelay(
    NSUInteger giveUpCount);

/// Rebuild-storm breaker: YES when the host rebuilt its tab list
/// (setter call lacking our tab, re-augmented in place) at least
/// sixty times inside the trailing ten seconds. Normal SwiftUI
/// refreshes stay far below this and never count as strips
/// (Doubao N1); a sustained >=6/s rebuild loop is pathological
/// churn even though each re-add is invisible between ticks.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabRebuildStormTripped(
    NSArray<NSNumber *> *rebuildTimes,
    NSTimeInterval now);

/// Whether the setter may first-adopt a not-yet-recorded host:
/// a 4-tab bar, title evidence (known >= 2), or a shallow bar
/// (ancestorDepth <= 1: window root or its direct child, where
/// a SwiftUI TabView's controller sits) qualify. A deeper
/// embedded 2-3 tab secondary bar with unreadable titles must
/// wait for sync discovery/rerank instead of claiming first.
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabFirstAdoptionAllowed(
    NSUInteger incomingCount,
    NSUInteger knownTabCount,
    NSUInteger ancestorDepth);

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

/// Host tab count for reconcile: SwiftUI may report zero view
/// controllers for a bar with real items, so the count is the
/// larger of the two, minus our tab when present. Never
/// negative.
FOUNDATION_EXPORT NSUInteger LCUpdaterNativeTabHostTabCount(
    NSUInteger viewControllerCount,
    NSUInteger tabBarItemCount,
    BOOL ourTabPresent);

/// Whether appending our container to the host's
/// viewControllers is supported at all. A SwiftUI
/// UIKitTabBarController with zero view controllers manages
/// its content outside UIKit: installing @[container] there
/// could hijack/replace the SwiftUI tabs, so injection is
/// refused and the docked fallback is the visible entry.
/// Injection requires a real UIKit tab list (>= 2).
FOUNDATION_EXPORT BOOL LCUpdaterNativeTabInjectionSupported(
    NSUInteger viewControllerCount);

/// Docked tab-accessory visibility: shown whenever Native Tab
/// is on, we are in the host UI, no modal covers the host, and
/// the real injected tab is not visibly rendered (host found,
/// container in its viewControllers, and its tab-bar item in
/// the bar's items — judged by the caller). It stays visible
/// while the embedded plugin overlay is open, because tapping
/// it again is how the overlay closes. Breaker give-up / no
/// host found do not hide it: that is exactly when it is the
/// only native-tab entry.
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
