// LCAppUpdater — background download notification policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, LCUpdaterDownloadOutcome) {
    LCUpdaterDownloadOutcomeSucceeded = 0,
    LCUpdaterDownloadOutcomeFailed,
    LCUpdaterDownloadOutcomeCancelled,
    LCUpdaterDownloadOutcomePaused,
};
/// Notify only when the user backgrounded the download dialog and
/// the download reached a terminal success/failure. Pause/cancel
/// are user actions in front of the user — never notify for them,
/// and a foreground download already shows its confirm/alert.
BOOL LCUpdaterShouldNotifyDownloadOutcome(BOOL backgrounded,
                                          LCUpdaterDownloadOutcome outcome);
/// Stable per-app notification identifier (replacing any earlier
/// one for the same app), sanitized so a crafted bundle ID cannot
/// inject separators/newlines into the identifier space.
NSString *LCUpdaterDownloadNotificationIdentifier(
    NSString * _Nullable bundleIdentifier, NSString * _Nullable appName);
NS_ASSUME_NONNULL_END
