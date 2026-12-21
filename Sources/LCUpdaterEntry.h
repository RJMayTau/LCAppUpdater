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
/// Experimental Replace Sources Tab (default off; only
/// effective while Native Tab is on): Update replaces the
/// host Sources tab and the host Tweaks tab is removed
/// (Update / Apps / Settings).
BOOL LCUpdaterReplaceSourcesTabEnabled(void);
void LCUpdaterSetReplaceSourcesTabEnabled(BOOL enabled);
/// Experimental Sources Overlay (beta.20): no tab injection;
/// the plugin container covers the host Sources page.
BOOL LCUpdaterSourcesOverlayEnabled(void);
/// Primary entry mode (mutually exclusive). Getter migrates
/// legacy Native/Replace bools on first read; setter keeps
/// the legacy bools in sync for backup compatibility.
LCUpdaterEntryMode LCUpdaterEntryModeGet(void);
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
