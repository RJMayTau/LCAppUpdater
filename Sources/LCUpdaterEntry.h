// LCAppUpdater — floating-button preference, legacy cleanup, and fallback gesture.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterDisplayPolicy.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterShowFloatingButtonDefaultsKey; // LCAppUpdaterShowFloatingButton

#ifdef __cplusplus
extern "C" {
#endif

/// Delete the old virtual Apps-list entry and its data container.
void LCUpdaterRemoveLegacyEntryApp(void);

/// If a previous launch left `selected` pointing at our entry, clear it.
void LCUpdaterClearStaleEntrySelection(void);

/// Attach a long-press on the host tab bar as a fallback entry.
void LCUpdaterAttachFallbackGestures(void);

BOOL LCUpdaterFloatingButtonEnabled(void);
void LCUpdaterSetFloatingButtonEnabled(BOOL enabled);
void LCUpdaterClearLegacyFloatingButtonPreference(void);
LCUpdaterFloatingPageMode LCUpdaterFloatingPageModeGet(void);
void LCUpdaterFloatingPageModeSet(LCUpdaterFloatingPageMode mode);
/// Optional extra tab in LiveContainer's native tab bar (default off;
/// the floating button stays either way).
BOOL LCUpdaterNativeTabEnabled(void);
void LCUpdaterSetNativeTabEnabled(BOOL enabled);
/// Experimental Replace Sources Tab (default off; only
/// effective while Native Tab is on).
BOOL LCUpdaterReplaceSourcesTabEnabled(void);
void LCUpdaterSetReplaceSourcesTabEnabled(BOOL enabled);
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

/// Product decision (1.3.0): the floating pill is always enabled and cannot
/// be hidden. Since 1.5.18 it can be shown on LC's Apps page (default), its
/// Sources page, or both. There is deliberately no hidden mode: the
/// long-press tab-bar fallback is not reliable on every LC version/device.
/// LCUpdaterFloatingButtonEnabled() therefore always returns YES; the old
/// LCAppUpdaterShowFloatingButton default is ignored and deleted at startup
/// (see LCUpdaterClearLegacyFloatingButtonPreference).
/// LCUpdaterSetFloatingButtonEnabled() is kept as a no-op for source
/// compatibility only. The long-press tab-bar entry remains as a backup.

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
