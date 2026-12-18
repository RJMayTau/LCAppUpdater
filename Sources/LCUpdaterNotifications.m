// LCAppUpdater — optional local notification for background update
// checks. Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterNotifications.h"
#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterService.h"
#import "LCUpdaterTweaks.h"
#import <UserNotifications/UserNotifications.h>

NSString * const LCUpdaterNotifyUpdatesDefaultsKey =
    @"LCAppUpdaterNotifyUpdates";
/// Transient dedupe state, deliberately not in the config-backup
/// whitelist: restoring a backup must not suppress a notification
/// for updates this device has never announced.
static NSString * const kLastNotifiedFingerprintKey =
    @"LCAppUpdaterLastNotifiedUpdateSet";
static NSString * const kNotificationIdentifier =
    @"LCAppUpdater.updates";

BOOL LCUpdaterNotifyUpdatesEnabled(void) {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

void LCUpdaterSetNotifyUpdatesEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
        forKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

void LCUpdaterRequestUpdateNotificationPermission(
    void (^completion)(BOOL granted)) {
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:
        (UNAuthorizationOptionAlert | UNAuthorizationOptionSound |
         UNAuthorizationOptionBadge)
        completionHandler:^(BOOL granted, NSError * _Nullable error) {
            if (error) {
                LCUpdaterLog(@"Notification permission request failed: %@",
                             error.localizedDescription);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(granted);
                }
            });
        }];
}

/// One evaluation posts at a time (main queue only): the fingerprint
/// is stored only after the async settings/add round-trip, so two
/// overlapping evaluations of the same set would otherwise both pass
/// the dedupe check and post twice. An evaluation that arrives while
/// one is in flight is replayed once it finishes, against the then
/// current set.
static BOOL kNotificationEvaluationInFlight = NO;
static BOOL kNotificationEvaluationPending = NO;

/// Coalescing: a background wave lands in legs — app refresh,
/// plugin check and tweak check each call LCUpdaterEvaluate… as
/// they finish, seconds apart. Evaluating each leg immediately
/// posted one notification per growing set (fingerprint changed
/// every leg). Instead every call (re)arms a ~3s debounce; only
/// the quiet-period expiry evaluates, once, against the whole set.
/// If a leg is still running at expiry, wait another interval
/// (bounded, so a hung check cannot suppress notifications
/// forever) rather than announcing a partial set.
static NSTimer *kNotificationDebounceTimer = nil;
static NSUInteger kNotificationDebounceWaits = 0;
static const NSTimeInterval kNotificationDebounceInterval = 3.0;
static const NSUInteger kNotificationDebounceMaxWaits = 10;

static void LCUpdaterEvaluateUpdateNotificationNow(void);

static void LCUpdaterArmNotificationDebounce(void) {
    [kNotificationDebounceTimer invalidate];
    kNotificationDebounceTimer = [NSTimer
        scheduledTimerWithTimeInterval:kNotificationDebounceInterval
                               repeats:NO
                                 block:^(__unused NSTimer *timer) {
        kNotificationDebounceTimer = nil;
        LCUpdaterEvaluateUpdateNotificationNow();
    }];
}

static void LCUpdaterFinishNotificationEvaluation(void) {
    kNotificationEvaluationInFlight = NO;
    if (kNotificationEvaluationPending) {
        kNotificationEvaluationPending = NO;
        LCUpdaterArmNotificationDebounce();
    }
}

void LCUpdaterEvaluateUpdateNotification(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterEvaluateUpdateNotification();
        });
        return;
    }
    if (kNotificationEvaluationInFlight) {
        kNotificationEvaluationPending = YES;
        return;
    }
    LCUpdaterArmNotificationDebounce();
}

/// YES when an empty update set can be trusted as "nothing
/// pending": every leg of the wave has finished successfully.
/// A partial/failed empty (source error, tweak/plugin check not
/// run yet or failed) must not clear the dedupe fingerprint —
/// clearing would renotify the same updates once the missing leg
/// lands.
static BOOL LCUpdaterUpdateSetIsAuthoritative(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return NO;
    }
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if (status.errorMessage.length) {
            return NO;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if (status.errorMessage.length) {
            return NO;
        }
    }
    LCUpdaterTweakManager *tweaks = [LCUpdaterTweakManager sharedManager];
    if (tweaks.backgroundUpdateCheckRunning ||
        !tweaks.backgroundUpdateCheckCompleted) {
        return NO;
    }
    LCUpdaterSelfUpdate *plugin = [LCUpdaterSelfUpdate sharedUpdater];
    if (plugin.updateCheckInFlight || !plugin.lastUpdateCheckSucceeded) {
        return NO;
    }
    return YES;
}

static void LCUpdaterEvaluateUpdateNotificationNow(void) {
    if (kNotificationEvaluationInFlight) {
        kNotificationEvaluationPending = YES;
        return;
    }
    LCUpdaterTweakManager *tweaks = [LCUpdaterTweakManager sharedManager];
    LCUpdaterSelfUpdate *pluginUpdater = [LCUpdaterSelfUpdate sharedUpdater];
    if ((tweaks.backgroundUpdateCheckRunning ||
         pluginUpdater.updateCheckInFlight) &&
        kNotificationDebounceWaits < kNotificationDebounceMaxWaits) {
        kNotificationDebounceWaits++;
        LCUpdaterArmNotificationDebounce();
        return;
    }
    kNotificationDebounceWaits = 0;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!snapshot) {
        // No app snapshot yet (self-update/tweak check landed first):
        // the set is partial, so neither store nor clear the dedupe
        // fingerprint — clearing here would renotify the same updates
        // once the refresh lands, and storing a plugin-only set would
        // double-notify. The refresh completion re-evaluates whole.
        return;
    }
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSUInteger appCount = 0;
    for (LCAppUpdateMatch *match in snapshot.updates ?: @[]) {
        if (match.ignored) {
            continue;
        }
        NSString *bundleID = match.installed.bundleIdentifier ?: @"";
        // Stable identity only: version + build. displayVersion also
        // carries the asset name and a localized pre-release tag,
        // either of which would renotify an unchanged update.
        LCUpdaterTargetCandidate *target =
            match.targetResolution.targetCandidate;
        NSString *version = target.version.length ? target.version
            : match.sourceApp.latestVersion.version ?: @"";
        NSString *build = target.version.length ? target.buildVersion
            : match.sourceApp.latestVersion.buildVersion;
        [identifiers addObject:
            [NSString stringWithFormat:@"app:%@|%@|%@",
                                       bundleID.lowercaseString, version,
                                       build ?: @""]];
        appCount++;
    }
    NSArray<NSString *> *tweakIdentifiers =
        [[LCUpdaterTweakManager sharedManager]
            availableTweakUpdateIdentifiers];
    [identifiers addObjectsFromArray:tweakIdentifiers];
    LCUpdaterSelfUpdateInfo *plugin =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    BOOL pluginUpdate = plugin.isNewer && plugin.version.length;
    if (pluginUpdate) {
        [identifiers addObject:
            [@"plugin:" stringByAppendingString:plugin.version]];
    }

    NSString *fingerprint = LCUpdaterUpdateSetFingerprint(identifiers);
    if (fingerprint.length == 0) {
        // Nothing pending: forget the last set so the same updates
        // reappearing later (after an install/uninstall cycle)
        // notify again instead of being deduped forever — but only
        // when this empty is authoritative. A partial/failed empty
        // keeps the fingerprint.
        if (LCUpdaterUpdateSetIsAuthoritative(snapshot)) {
            [defaults removeObjectForKey:kLastNotifiedFingerprintKey];
        }
        return;
    }
    if (!LCUpdaterShouldNotifyUpdateSet(
            LCUpdaterNotifyUpdatesEnabled(), identifiers,
            [defaults stringForKey:kLastNotifiedFingerprintKey])) {
        return;
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (appCount > 0) {
        [parts addObject:LCLocalizedFormat(@"App updates: %lu",
                                           (unsigned long)appCount)];
    }
    if (tweakIdentifiers.count > 0) {
        [parts addObject:LCLocalizedFormat(@"Tweak updates: %lu",
            (unsigned long)tweakIdentifiers.count)];
    }
    if (pluginUpdate) {
        [parts addObject:LCLocalizedFormat(@"LCAppUpdater update: %@",
                                           plugin.version)];
    }
    NSString *body = [parts componentsJoinedByString:@" · "];

    kNotificationEvaluationInFlight = YES;
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
            UNAuthorizationStatus status = settings.authorizationStatus;
            BOOL allowed = status == UNAuthorizationStatusAuthorized ||
                status == UNAuthorizationStatusProvisional ||
                status == UNAuthorizationStatusEphemeral;
            if (!allowed) {
                // Never prompt from a background check; the toggle
                // flow owns the permission request. The fingerprint
                // is not stored, so granting permission later lets
                // the next check announce this set.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterFinishNotificationEvaluation();
                });
                return;
            }
            UNMutableNotificationContent *content =
                [[UNMutableNotificationContent alloc] init];
            content.title = LCLocalized(@"Updates Available");
            content.body = body;
            content.sound = [UNNotificationSound defaultSound];
            UNNotificationRequest *request =
                [UNNotificationRequest requestWithIdentifier:
                    kNotificationIdentifier
                    content:content trigger:nil];
            [center addNotificationRequest:request
                withCompletionHandler:^(NSError * _Nullable error) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (error) {
                            LCUpdaterLog(
                                @"Update notification failed: %@",
                                error.localizedDescription);
                        } else {
                            [[NSUserDefaults standardUserDefaults]
                                setObject:fingerprint
                                   forKey:kLastNotifiedFingerprintKey];
                        }
                        LCUpdaterFinishNotificationEvaluation();
                    });
                }];
        }];
}
