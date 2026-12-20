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
/// the download reached a terminal success/failure.
BOOL LCUpdaterShouldNotifyDownloadOutcome(BOOL backgrounded,
                                          LCUpdaterDownloadOutcome outcome);
/// Stable notification identifier for one app+version outcome.
/// Bundle ID (when present) is the identity — app-name spelling
/// must not split one app into two notifications; version is part
/// of it so a newer outcome never collides with a stale one.
/// Sanitized + FNV hash of full identity (no truncation collisions).
NSString *LCUpdaterDownloadNotificationIdentifier(
    NSString * _Nullable bundleIdentifier, NSString * _Nullable appName,
    NSString * _Nullable version);
/// A download outcome parked behind its notification is only
/// reachable if the notification is actually visible/tappable:
/// provisional (quiet, Notification-Center-only) or alerts-off
/// settings would hide the confirm. Those must fall back to
/// in-app presentation instead of posting.
BOOL LCUpdaterDownloadNotificationTappable(BOOL authorized,
                                           BOOL provisional,
                                           BOOL alertEnabled);
/// Pending outcomes expire so a dismissed notification cannot
/// leak backup protection or pop a stale confirm forever.
extern const NSTimeInterval LCUpdaterPendingDownloadOutcomeLifetime;
BOOL LCUpdaterPendingDownloadOutcomeExpired(NSTimeInterval createdAt,
                                            NSTimeInterval now);
NS_ASSUME_NONNULL_END
