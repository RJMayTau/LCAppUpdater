// LCAppUpdater — entry preference, legacy cleanup, and fallback gesture.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterDisplayPolicy.h"

NS_ASSUME_NONNULL_BEGIN


#ifdef __cplusplus
extern "C" {
#endif

/// Delete the old virtual Apps-list entry and its data container.
void LCUpdaterRemoveLegacyEntryApp(void);

/// If a previous launch left `selected` pointing at our entry, clear it.
void LCUpdaterClearStaleEntrySelection(void);

/// Attach a long-press on the host tab bar as a fallback entry.
void LCUpdaterAttachFallbackGestures(void);

void LCUpdaterClearLegacyFloatingButtonPreference(void);
/// Native tab entry (always on since beta.11; setter kept
/// for compatibility, disabling is a no-op).
BOOL LCUpdaterNativeTabEnabled(void);
/// Legacy Replace Sources flag: mode removed in beta.21,
/// always NO (kept so old call sites stay inert).
BOOL LCUpdaterReplaceSourcesTabEnabled(void);
void LCUpdaterSetReplaceSourcesTabEnabled(BOOL enabled);
/// Sources Overlay (default since beta.21): no tab
/// injection; the plugin container covers the host
/// Sources page. YES for both overlay variants.
BOOL LCUpdaterSourcesOverlayEnabled(void);
/// Sources Overlay + Hide Tweaks variant.
BOOL LCUpdaterSourcesOverlayHideTweaksEnabled(void);
/// Primary entry mode (mutually exclusive). Getter is a pure
/// read; call LCUpdaterEntryModeMigrateIfNeeded() once at
/// startup to persist legacy/unknown values. Setter keeps the
/// legacy bools in sync for backup compatibility.
LCUpdaterEntryMode LCUpdaterEntryModeGet(void);
void LCUpdaterEntryModeMigrateIfNeeded(void);
void LCUpdaterEntryModeSet(LCUpdaterEntryMode mode);

/// Diagnostic state for the long-press fallback entry (Settings shows this).
/// tabBarFound = a real UITabBar was found and got a recognizer; windowAttached
/// = the window-level fallback recognizer (bottom ~100pt band) is installed.
/// At least one of the two must be YES for "long-press the bottom bar" to work.
BOOL LCUpdaterFallbackTabBarFound(void);
BOOL LCUpdaterFallbackWindowAttached(void);

/// Beta.11: the floating button is removed; the native tab
/// is the only entry mode (plus Replace Sources). Legacy
/// floating preferences are deleted/migrated at startup, and
/// the dock + long-press fallbacks remain if injection fails.

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
