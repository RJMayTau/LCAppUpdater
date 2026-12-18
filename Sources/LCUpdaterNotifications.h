// LCAppUpdater — optional local notification for background update
// checks. Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Default OFF. Permission is requested only when the user turns the
// Settings toggle on; evaluating a check never prompts. The same
// update set (app bundle+version, tweak path+version, plugin
// version) is notified once — the fingerprint of the last notified
// set is persisted and compared before scheduling.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterNotifyUpdatesDefaultsKey;
    // LCAppUpdaterNotifyUpdates (NSNumber bool, default NO)

BOOL LCUpdaterNotifyUpdatesEnabled(void);
void LCUpdaterSetNotifyUpdatesEnabled(BOOL enabled);

/// Request UNUserNotificationCenter authorization. Call ONLY from
/// the user enabling the toggle. Completion runs on the main queue
/// with whether alerts are allowed.
void LCUpdaterRequestUpdateNotificationPermission(
    void (^completion)(BOOL granted));

/// Evaluate the currently known updates (latest snapshot + cached
/// tweak results + plugin self-update) after a background check
/// completes, and schedule one local notification when the set is
/// new. No-op when disabled, empty, already notified, or when
/// notification permission is not granted. Main queue only.
void LCUpdaterEvaluateUpdateNotification(void);

NS_ASSUME_NONNULL_END
