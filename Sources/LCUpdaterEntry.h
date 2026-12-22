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

/// Entry is locked to Sources Overlay (plain or Hide Tweaks).
/// Legacy floating/native/replace preferences are migrated or
/// cleared at startup; dock + long-press fallbacks remain if
/// the overlay cannot attach.

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
