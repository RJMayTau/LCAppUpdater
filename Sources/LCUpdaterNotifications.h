// LCAppUpdater — optional local notifications for background update
// checks. Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Two independent opt-ins share one coalesced evaluation:
// - Ordinary Update Alerts: default OFF, permission requested only
//   when the user turns the Settings toggle on. The ordinary
//   notification fires when the visible update set (app
//   bundle+version+build, tweak path+version, plugin version)
//   gains an identifier it has not announced before.
// - Follow priority alerts (1.5.24-beta.4): following an app is
//   the opt-in, regardless of the ordinary toggle. A followed
//   app's update posts exactly one priority notification naming
//   the app and version — never also counted in the ordinary
//   notification — deduped per bundle+version+build in its own
//   persisted store. Permission is requested when the user
//   follows an app, never from a background check.

#import <Foundation/Foundation.h>

@class LCSourceStatus;
@class LCUpdaterSnapshot;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterNotifyUpdatesDefaultsKey;
    // LCAppUpdaterNotifyUpdates (NSNumber bool, default NO)

BOOL LCUpdaterNotifyUpdatesEnabled(void);
void LCUpdaterSetNotifyUpdatesEnabled(BOOL enabled);

/// Install the foreground-presentation delegate (banner/list/sound
/// for this plugin's update alerts) if needed. A host delegate is
/// never clobbered: it is kept and chained — its presentation
/// decision stands for its own notifications and is augmented for
/// ours, and responses/settings open forward to it.
void LCUpdaterInstallUpdateNotificationDelegate(void);

/// Current authorization: authorized means presentable
/// (authorized/provisional/ephemeral AND a banner, Notification
/// Center or lock-screen surface enabled, provisional counting
/// alone) and whether the user has determined it at all.
/// Completion on the main queue.
/// The Settings toggle reflects this instead of diverging from it.
void LCUpdaterUpdateNotificationAuthorization(
    void (^completion)(BOOL authorized, BOOL determined));

/// Request UNUserNotificationCenter authorization. Call ONLY from
/// a user action that opts in (enabling the toggle, following an
/// app). Completion runs on the main queue with whether alerts
/// are allowed.
void LCUpdaterRequestUpdateNotificationPermission(
    void (^completion)(BOOL granted));

/// Handler for taps on download completion/failure
/// notifications, called on the main queue with the request
/// identifier. The UI registers it once and presents the
/// pending confirm/error card from it: a backgrounded
/// download's outcome card is presented on notification tap,
/// never auto-popped when LiveContainer returns to the
/// foreground (Hui 2026-12-20).
void LCUpdaterSetDownloadNotificationTapHandler(
    void (^ _Nullable handler)(NSString *identifier,
                               NSString * _Nullable token));
void LCUpdaterRemoveDeliveredDownloadNotification(NSString *identifier);

/// Post a download completion/failure notification (background
/// downloads only; the caller gates on the user having
/// backgrounded the dialog). Completion (main queue) reports
/// whether it was actually posted: without presentable
/// permission it is not, and the caller then presents the
/// outcome card in-app instead of stranding it behind a
/// notification nobody can tap.
void LCUpdaterPostDownloadNotification(NSString *appName,
                                       NSString * _Nullable version,
                                       NSString * _Nullable bundleIdentifier,
                                       BOOL success,
                                       NSString * _Nullable message,
                                       NSString * _Nullable token,
                                       void (^ _Nullable completion)(BOOL posted));

/// Note that a background check leg (app refresh, tweak check, or
/// plugin check) completed. Calls are coalesced with a ~3s
/// debounce (waiting, bounded, for legs still running) so one wave
/// posts at most one ordinary notification for the whole visible
/// update set, plus one priority notification per followed app
/// with a new update. No-op when nothing is new or notification
/// permission is not granted; a partial/failed empty set never
/// clears the ordinary seen set, and the priority dedupe store is
/// never cleared (unfollow/refollow of the same version does not
/// re-notify). Main queue only.
void LCUpdaterEvaluateUpdateNotification(void);

/// Record the follow baseline for a just-followed app: the newest
/// source version currently known. The baseline only suppresses
/// source-only alerts (app not installed), so an installed app's
/// pending update still alerts, while uninstalling it later does
/// not re-alert the version that was current at follow time.
/// No-op when no snapshot/source version is known yet. Call right
/// after saving the follow, before evaluating. Main queue.
void LCUpdaterSeedFollowBaselineForBundleIdentifier(
    NSString *bundleIdentifier);

/// Seed any seed-pending follow baselines from a just-published
/// snapshot, without evaluating or posting anything. Called by
/// the service when a fetched (non-cache-only) snapshot is
/// published — manual, single-source and post-unlock refreshes
/// included — because those refreshes do not evaluate, and
/// seeding only in evaluation left restored/manual follows
/// pending forever under a manual auto-check interval (the
/// next foreground cache-only rebuild overwrote the fetched
/// snapshot's provenance before any evaluation could seed).
/// Seeds only from successfully fetched payloads, exactly as
/// evaluation does; a cache/error-only version stays pending.
/// Also records followed apps' GitHub repo identities while
/// their bundle ID is observable. Main queue (dispatches
/// there when called off it).
void LCUpdaterSeedPendingFollowBaselinesFromSnapshot(
    LCUpdaterSnapshot * _Nullable snapshot);

/// Feed a successfully fetched unlock payload (the redeem
/// preflight / blank-code recovery fetch, which publishes no
/// snapshot) to seed-pending as a fetched observation: every
/// seed-pending followed app the payload lists present with
/// no downloadable version in the payload and none anywhere
/// in the current snapshot clears pending WITHOUT a baseline
/// — not only the unlock target — exactly as a fetched
/// snapshot listing it locked would. Without this, the
/// preflight's still-locked answer was discarded and the
/// post-unlock refresh seeded the unlocked version as the
/// baseline, so the unlock never alerted. Synchronous and
/// persisted (synchronized) before it returns, serialized
/// on the main queue, so the caller can redeem/refresh only
/// after the clear is durable: a kill or a failed redeem
/// cannot resurrect the pending entry. A status that is not
/// a successful network fetch (cache/error) is ignored, and
/// with no current snapshot (none published, or one
/// predating a deferred restore) downloadable-elsewhere is
/// unknown, so nothing clears. The caller gates on the
/// payload being this source; its still-configured/enabled
/// source gate is passed as a block and evaluated on the
/// main queue immediately before the pending store is
/// mutated (a nil gate clears nothing), so a source removed
/// or disabled while the fetch ran observes nothing.
void LCUpdaterClearSeedPendingFollowsForFetchedUnlockStatus(
    LCSourceStatus * _Nullable status,
    BOOL (^ _Nullable stillConfiguredAndEnabled)(void));

/// A config restore replaced the sources/bindings, so the
/// current snapshot predates the restored configuration:
/// until the post-restore refresh publishes a snapshot built
/// from it, notification evaluation and pending-baseline
/// seeding are deferred (a background wave landing in the
/// window must not seed or alert from the stale snapshot).
/// Call after writing the restored keys, before applying
/// restored follows and before refreshing; evaluate again in
/// the refresh completion. Main queue only.
void LCUpdaterDeferUpdateEvaluationUntilRefreshedSnapshot(void);

/// Apply a config restore's follows+baselines pair as one
/// reconciled unit (either argument nil when the backup does
/// not carry that key): baselines for non-followed apps drop,
/// missing baselines seed from the newest downloadable source
/// version currently known, and follows whose current version
/// is not known yet are remembered (persisted) and seeded at
/// the first evaluation where their source appears — before
/// priority selection — so a restored follow never alerts for
/// the version that was current at restore, and never inherits
/// a stale orphan baseline. When evaluation is deferred for
/// a sources/bindings restore (above), no baseline seeds from
/// the pre-restore snapshot: missing baselines stay pending
/// until the post-refresh snapshot. Main queue.
void LCUpdaterApplyRestoredFollowState(
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredBaselines);

NS_ASSUME_NONNULL_END
