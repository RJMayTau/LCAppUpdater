// LCAppUpdater — optional local notification for background update
// checks. Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterNotifications.h"
#import "LCUpdaterBadgePolicy.h"
#import "LCUpdaterFollowPolicy.h"
#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterService.h"
#import "LCUpdaterTweaks.h"
#import "LCUpdaterVersionOrder.h"
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

NSString * const LCUpdaterNotifyUpdatesDefaultsKey =
    @"LCAppUpdaterNotifyUpdates";
/// Transient dedupe state, deliberately not in the config-backup
/// whitelist: restoring a backup must not suppress a notification
/// for updates this device has never announced. The ordinary key
/// predates follows: it stored the newline-joined identifier set
/// of the last notified update set. It now stores an array of
/// identifiers (a crafted version/bundle containing a newline
/// split the joined form into phantom marks); the legacy
/// newline-joined string is still read and migrated on write.
static NSString * const kLastNotifiedFingerprintKey =
    @"LCAppUpdaterLastNotifiedUpdateSet";
/// Priority dedupe store: every followed-app update identity
/// ("follow:<bundle>|<version>|<build>") already announced. Never
/// cleared — unfollow/refollow of the same version must not
/// re-notify, and a new version is a new identity. Not in the
/// config-backup whitelist, like the ordinary seen set.
static NSString * const kFollowNotifiedIdentifiersKey =
    @"LCAppUpdaterFollowNotifiedUpdates";
static NSString * const kNotificationIdentifier =
    @"LCAppUpdater.updates";
static NSString * const kFollowNotificationIdentifierPrefix =
    @"LCAppUpdater.follow.";

BOOL LCUpdaterNotifyUpdatesEnabled(void) {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

void LCUpdaterSetNotifyUpdatesEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
        forKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

/// Foreground presentation: without a delegate, iOS suppresses
/// banners while LiveContainer is in the foreground, so an update
/// alert scheduled from a foreground check was invisible. This
/// delegate presents our alert (banner/list/sound) and chains any
/// host delegate instead of clobbering it.
@interface LCUpdaterNotificationDelegate
    : NSObject <UNUserNotificationCenterDelegate>
@property (nonatomic, weak, nullable) id<UNUserNotificationCenterDelegate> hostDelegate;
+ (instancetype)sharedDelegate;
@end

@implementation LCUpdaterNotificationDelegate
+ (instancetype)sharedDelegate {
    static LCUpdaterNotificationDelegate *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterNotificationDelegate alloc] init];
    });
    return instance;
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    NSString *requestIdentifier = notification.request.identifier;
    BOOL ours = [requestIdentifier
            isEqualToString:kNotificationIdentifier] ||
        [requestIdentifier hasPrefix:
            kFollowNotificationIdentifierPrefix];
    UNNotificationPresentationOptions oursOptions =
        UNNotificationPresentationOptionBanner |
        UNNotificationPresentationOptionList |
        UNNotificationPresentationOptionSound;
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if ([host respondsToSelector:
            @selector(userNotificationCenter:willPresentNotification:withCompletionHandler:)]) {
        [host userNotificationCenter:center
             willPresentNotification:notification
               withCompletionHandler:^(UNNotificationPresentationOptions options) {
            completionHandler(ours ? (options | oursOptions) : options);
        }];
        return;
    }
    // No host decision: present ours, preserve the system's
    // foreground suppression for the host's own notifications.
    completionHandler(ours ? oursOptions
                           : UNNotificationPresentationOptionNone);
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler {
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if ([host respondsToSelector:
            @selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)]) {
        [host userNotificationCenter:center
            didReceiveNotificationResponse:response
                     withCompletionHandler:completionHandler];
        return;
    }
    completionHandler();
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    openSettingsForNotification:(UNNotification *)notification {
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if ([host respondsToSelector:
            @selector(userNotificationCenter:openSettingsForNotification:)]) {
        [host userNotificationCenter:center
            openSettingsForNotification:notification];
    }
}
@end

void LCUpdaterInstallUpdateNotificationDelegate(void) {
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    LCUpdaterNotificationDelegate *delegate =
        [LCUpdaterNotificationDelegate sharedDelegate];
    if (center.delegate == delegate) {
        return;
    }
    if (center.delegate != nil) {
        // Chain the host delegate; never clobber it.
        delegate.hostDelegate = center.delegate;
    }
    center.delegate = delegate;
}

void LCUpdaterUpdateNotificationAuthorization(
    void (^completion)(BOOL authorized, BOOL determined)) {
    [[UNUserNotificationCenter currentNotificationCenter]
        getNotificationSettingsWithCompletionHandler:
            ^(UNNotificationSettings *settings) {
        UNAuthorizationStatus status = settings.authorizationStatus;
        BOOL authorized =
            status == UNAuthorizationStatusAuthorized ||
            status == UNAuthorizationStatusProvisional ||
            status == UNAuthorizationStatusEphemeral;
        BOOL determined = status != UNAuthorizationStatusNotDetermined;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(authorized, determined);
            }
        });
    }];
}

void LCUpdaterRequestUpdateNotificationPermission(
    void (^completion)(BOOL granted)) {
    LCUpdaterInstallUpdateNotificationDelegate();
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:
        (UNAuthorizationOptionAlert | UNAuthorizationOptionSound |
         UNAuthorizationOptionBadge)
        completionHandler:^(BOOL granted, NSError * _Nullable error) {
            if (error) {
                LCUpdaterLog(@"Notification permission request failed: %@",
                             LCUpdaterLocalizedErrorMessage(error));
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

/// Background task held across the debounce + evaluation, so
/// backgrounding the app mid-debounce does not lose the alert.
/// The timer also runs in common modes, so it fires while the
/// run loop is tracking (scrolling, modal presentation).
// UIBackgroundTaskInvalid is an extern const, not a compile-time
// constant, so it cannot initialize a file-scope variable; track
// "held" separately instead of using it as the sentinel value.
static UIBackgroundTaskIdentifier kNotificationBackgroundTask;
static BOOL kNotificationBackgroundTaskHeld = NO;

static void LCUpdaterEndNotificationBackgroundTask(void) {
    if (kNotificationBackgroundTaskHeld) {
        kNotificationBackgroundTaskHeld = NO;
        [[UIApplication sharedApplication]
            endBackgroundTask:kNotificationBackgroundTask];
        kNotificationBackgroundTask = UIBackgroundTaskInvalid;
    }
}

static void LCUpdaterBeginNotificationBackgroundTask(void) {
    if (kNotificationBackgroundTaskHeld) {
        return;
    }
    kNotificationBackgroundTask = [[UIApplication sharedApplication]
        beginBackgroundTaskWithName:@"LCAppUpdater.UpdateAlerts"
                  expirationHandler:^{
        // Time is up: evaluate what we have now rather than losing
        // the alert with the suspended debounce timer.
        UIBackgroundTaskIdentifier expiring = kNotificationBackgroundTask;
        BOOL wasHeld = kNotificationBackgroundTaskHeld;
        kNotificationBackgroundTaskHeld = NO;
        kNotificationBackgroundTask = UIBackgroundTaskInvalid;
        if (kNotificationDebounceTimer) {
            [kNotificationDebounceTimer invalidate];
            kNotificationDebounceTimer = nil;
            kNotificationDebounceWaits = kNotificationDebounceMaxWaits;
            LCUpdaterEvaluateUpdateNotificationNow();
        }
        if (wasHeld && expiring != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:expiring];
        }
    }];
    kNotificationBackgroundTaskHeld =
        kNotificationBackgroundTask != UIBackgroundTaskInvalid;
}

static void LCUpdaterArmNotificationDebounce(void) {
    LCUpdaterBeginNotificationBackgroundTask();
    [kNotificationDebounceTimer invalidate];
    kNotificationDebounceTimer = [NSTimer
        timerWithTimeInterval:kNotificationDebounceInterval
                      repeats:NO
                        block:^(__unused NSTimer *timer) {
        kNotificationDebounceTimer = nil;
        LCUpdaterEvaluateUpdateNotificationNow();
    }];
    [[NSRunLoop mainRunLoop] addTimer:kNotificationDebounceTimer
                              forMode:NSRunLoopCommonModes];
}

static void LCUpdaterFinishNotificationEvaluation(void) {
    kNotificationEvaluationInFlight = NO;
    LCUpdaterEndNotificationBackgroundTask();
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
    LCUpdaterInstallUpdateNotificationDelegate();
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
    if (!snapshot ||
        [LCUpdaterService sharedService].refreshInFlight) {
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

/// Stored ordinary seen set: an array of identifiers. The legacy
/// newline-joined string (the pre-follow fingerprint format) is
/// read once and migrated to the array on the next write; every
/// stored identifier is canonicalized on read so a mark stored
/// with a padded version or an unescaped '%' still matches the
/// current candidate instead of re-notifying.
static NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiers(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kLastNotifiedFingerprintKey];
    NSArray *raw = nil;
    if ([stored isKindOfClass:[NSArray class]]) {
        raw = (NSArray *)stored;
    } else if ([stored isKindOfClass:[NSString class]] &&
               [(NSString *)stored length]) {
        raw = [(NSString *)stored
            componentsSeparatedByString:@"\n"];
    } else {
        return @[];
    }
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (id entry in raw) {
        if (![entry isKindOfClass:[NSString class]] ||
            ![(NSString *)entry length]) {
            continue;
        }
        NSString *canonical =
            LCUpdaterCanonicalizedNotificationIdentifier(entry);
        if (canonical.length &&
            ![identifiers containsObject:canonical]) {
            [identifiers addObject:canonical];
        }
    }
    return identifiers;
}

static void LCUpdaterStoreOrdinarySeenIdentifiers(
    NSArray<NSString *> *identifiers) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (identifiers.count) {
        [defaults setObject:identifiers
                     forKey:kLastNotifiedFingerprintKey];
    } else {
        [defaults removeObjectForKey:kLastNotifiedFingerprintKey];
    }
}

static NSArray<NSString *> *LCUpdaterFollowNotifiedIdentifiers(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kFollowNotifiedIdentifiersKey];
    if (![stored isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (id entry in (NSArray *)stored) {
        if (![entry isKindOfClass:[NSString class]] ||
            ![(NSString *)entry length]) {
            continue;
        }
        NSString *canonical =
            LCUpdaterCanonicalizedNotificationIdentifier(entry);
        if (canonical.length &&
            ![identifiers containsObject:canonical]) {
            [identifiers addObject:canonical];
        }
    }
    return identifiers;
}

static void LCUpdaterRecordFollowNotifiedIdentifier(
    NSString *identifier) {
    if (!identifier.length) {
        return;
    }
    NSMutableArray<NSString *> *identifiers =
        [LCUpdaterFollowNotifiedIdentifiers() mutableCopy];
    if (![identifiers containsObject:identifier]) {
        [identifiers addObject:identifier];
        [[NSUserDefaults standardUserDefaults] setObject:identifiers
            forKey:kFollowNotifiedIdentifiersKey];
    }
}

static NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselines(void) {
    return LCUpdaterSanitizedFollowBaselines(
        [[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterFollowBaselinesDefaultsKey]);
}

static NSString *LCUpdaterTrimmedVersionComponent(NSString *value) {
    NSString *trimmed = [value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

/// A library app's newest version can actually be downloaded:
/// not locked, an allowed download URL present. A rejected
/// download URL is present-but-unusable, never downloadable.
static BOOL LCUpdaterLibraryAppIsDownloadable(LCSourceApp *app) {
    return !app.locked && app.latestVersion.downloadURL &&
        !app.latestVersion.downloadRejected;
}

/// Newest source version of a bundle ID across the snapshot
/// library, or nil when no source carries it. With
/// `downloadableOnly`, only downloadable newest versions count
/// (baseline seeding / alert selection: a locked newest version
/// must neither seed the baseline — that would suppress its
/// own alert once unlocked — nor hide an older downloadable
/// version). Version order is the shared comparator; ties keep
/// the first source's spelling. Nil when ANY library source
/// for the bundle is LCAppUpdater's own repo: picking the next
/// mirror instead would defeat the self-plugin exclusion (the
/// plugin update is announced by the self-update check, never
/// as a followed app).
static LCSourceApp *LCUpdaterNewestLibraryAppForBundleKey(
    LCUpdaterSnapshot *snapshot, NSString *bundleKey,
    BOOL downloadableOnly) {
    LCSourceApp *best = nil;
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        if (![LCUpdaterFollowBundleKey(app.bundleIdentifier)
                isEqualToString:bundleKey]) {
            continue;
        }
        if (LCUpdaterAppMatchIsSelfPlugin(app.gitHubFullName,
                app.sourceURL.absoluteString)) {
            return nil;
        }
        if (downloadableOnly &&
            !LCUpdaterLibraryAppIsDownloadable(app)) {
            continue;
        }
        if (!LCUpdaterTrimmedVersionComponent(
                app.latestVersion.version)) {
            continue;
        }
        if (!best ||
            LCUpdaterVersionCompare(app.latestVersion.version,
                                    app.latestVersion.buildVersion,
                                    best.latestVersion.version,
                                    best.latestVersion.buildVersion)
                == NSOrderedDescending) {
            best = app;
        }
    }
    return best;
}

/// Every source identity behind an aggregate match: the display
/// (metadata) source, the locked source, the resolution's target
/// and metadata sources, every version's source, and every
/// library source carrying the bundle. The self-plugin flag is
/// set when ANY of them is the plugin's own repo — checking the
/// metadata source alone let an aggregate mirror defeat it.
static BOOL LCUpdaterMatchIsSelfPlugin(
    LCAppUpdateMatch *match, LCUpdaterSnapshot *snapshot) {
    NSMutableArray<LCUpdaterSourceIdentity *> *identities =
        [NSMutableArray array];
    void (^add)(NSString *, NSString *) =
        ^(NSString *gitHubFullName, NSString *sourceURLString) {
        [identities addObject:
            [LCUpdaterSourceIdentity
                identityWithGitHubFullName:gitHubFullName
                         sourceURLString:sourceURLString]];
    };
    add(match.sourceApp.gitHubFullName,
        match.sourceApp.sourceURL.absoluteString);
    add(match.lockedSourceApp.gitHubFullName,
        match.lockedSourceApp.sourceURL.absoluteString);
    LCUpdaterTargetResolution *resolution = match.targetResolution;
    add(resolution.targetSource.gitHubFullName,
        resolution.targetSource.sourceURL.absoluteString);
    add(resolution.metadataSource.gitHubFullName,
        resolution.metadataSource.sourceURL.absoluteString);
    add(resolution.metadataGitHubFullName,
        resolution.metadataSourceURL.absoluteString);
    for (LCSourceVersion *version in match.allVersions ?: @[]) {
        add(nil, version.sourceURL.absoluteString);
    }
    NSMutableSet<NSString *> *bundleKeys = [NSMutableSet set];
    for (NSString *bundle in @[match.installed.bundleIdentifier ?: @"",
                               match.sourceApp.bundleIdentifier ?: @""]) {
        NSString *key = LCUpdaterFollowBundleKey(bundle);
        if (key) {
            [bundleKeys addObject:key];
        }
    }
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key && [bundleKeys containsObject:key]) {
            add(app.gitHubFullName, app.sourceURL.absoluteString);
        }
    }
    return LCUpdaterAnySourceIdentityIsSelfPlugin(identities);
}

void LCUpdaterSeedFollowBaselineForBundleIdentifier(
    NSString *bundleIdentifier) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!key || !snapshot) {
        return;
    }
    // Seed even when installed: the policy only applies the
    // baseline to source-only candidates, so a pending installed
    // update still alerts, and uninstalling later does not
    // re-alert the version current at follow time. Seed from
    // the newest *downloadable* version only: seeding from a
    // locked/undownloadable newest version made that version
    // the baseline, so unlocking it later never alerted (not
    // strictly newer than itself). With nothing downloadable
    // there is no seed (an existing baseline is left alone):
    // the locked version alerts once it becomes downloadable.
    LCSourceApp *newest =
        LCUpdaterNewestLibraryAppForBundleKey(snapshot, key, YES);
    if (!newest) {
        return;
    }
    NSMutableDictionary *baselines =
        [LCUpdaterFollowBaselines() mutableCopy];
    NSString *version = LCUpdaterTrimmedVersionComponent(
        newest.latestVersion.version);
    NSString *build = LCUpdaterTrimmedVersionComponent(
        newest.latestVersion.buildVersion);
    if (!version) {
        return;
    }
    baselines[key] = build.length
        ? @{@"version": version, @"build": build}
        : @{@"version": version};
    [[NSUserDefaults standardUserDefaults] setObject:baselines
        forKey:LCUpdaterFollowBaselinesDefaultsKey];
}

/// Advance a source-only follow baseline after its priority
/// notification posts, so the announced version becomes the new
/// floor: a later downgrade/respelling past it cannot alert, and
/// only a strictly newer source version does.
static void LCUpdaterAdvanceFollowBaseline(
    LCUpdaterFollowCandidate *candidate) {
    NSString *key =
        LCUpdaterFollowBundleKey(candidate.bundleIdentifier);
    NSString *version =
        LCUpdaterTrimmedVersionComponent(candidate.version);
    if (!key || !version) {
        return;
    }
    NSMutableDictionary *baselines =
        [LCUpdaterFollowBaselines() mutableCopy];
    NSString *build =
        LCUpdaterTrimmedVersionComponent(candidate.buildVersion);
    baselines[key] = build.length
        ? @{@"version": version, @"build": build}
        : @{@"version": version};
    [[NSUserDefaults standardUserDefaults] setObject:baselines
        forKey:LCUpdaterFollowBaselinesDefaultsKey];
}

/// Post the priority notifications one at a time (each followed
/// app gets exactly one, under its own request identifier so they
/// never replace each other), recording dedupe + ordinary-seen
/// marks per success, then run `completion` on the main queue.
/// A failed post records nothing, so the next wave retries it.
static void LCUpdaterPostPriorityNotifications(
    NSArray<LCUpdaterFollowCandidate *> *candidates,
    NSUInteger index,
    void (^completion)(void)) {
    if (index >= candidates.count) {
        completion();
        return;
    }
    LCUpdaterFollowCandidate *candidate = candidates[index];
    // Recheck the follow right before posting: the wave was
    // computed seconds ago (debounce + permission round-trip),
    // and an unfollow meanwhile must not still get the alert —
    // nor burn dedupe/baseline for a later refollow.
    if (![[LCUpdaterService sharedService]
            followedEntryForBundleIdentifier:
                candidate.bundleIdentifier]) {
        LCUpdaterPostPriorityNotifications(candidates, index + 1,
                                           completion);
        return;
    }
    NSString *name = candidate.appName.length
        ? candidate.appName : candidate.bundleIdentifier;
    NSString *version = candidate.version.length
        ? candidate.version : (candidate.buildVersion ?: @"");
    UNMutableNotificationContent *content =
        [[UNMutableNotificationContent alloc] init];
    content.title = LCLocalizedFormat(@"%@ Update Available", name);
    content.body = version.length
        ? LCLocalizedFormat(@"%@ %@ is available.", name, version)
        : LCLocalizedFormat(@"A new version of %@ is available.",
                           name);
    content.sound = [UNNotificationSound defaultSound];
    content.threadIdentifier =
        LCUpdaterFollowBundleKey(candidate.bundleIdentifier);
    NSString *requestIdentifier =
        [kFollowNotificationIdentifierPrefix stringByAppendingString:
            LCUpdaterFollowBundleKey(candidate.bundleIdentifier)
                ?: @""];
    UNNotificationRequest *request =
        [UNNotificationRequest requestWithIdentifier:requestIdentifier
                                             content:content
                                             trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter]
        addNotificationRequest:request
        withCompletionHandler:^(NSError * _Nullable error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) {
                    LCUpdaterLog(
                        @"Follow notification failed: %@",
                        LCUpdaterLocalizedErrorMessage(error));
                } else {
                    LCUpdaterRecordFollowNotifiedIdentifier(
                        LCUpdaterFollowNotificationIdentifier(
                            candidate.bundleIdentifier,
                            candidate.version,
                            candidate.buildVersion));
                    // Mark the ordinary seen set too: unfollowing
                    // this same version later must not make it a
                    // "new" ordinary update.
                    NSString *ordinaryIdentifier =
                        LCUpdaterOrdinaryAppIdentifier(
                            candidate.bundleIdentifier,
                            candidate.version,
                            candidate.buildVersion);
                    if (ordinaryIdentifier) {
                        LCUpdaterStoreOrdinarySeenIdentifiers(
                            LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
                                LCUpdaterOrdinarySeenIdentifiers(),
                                @[ordinaryIdentifier]));
                    }
                    if (!candidate.installed &&
                        [[LCUpdaterService sharedService]
                            followedEntryForBundleIdentifier:
                                candidate.bundleIdentifier]) {
                        LCUpdaterAdvanceFollowBaseline(candidate);
                    }
                }
                LCUpdaterPostPriorityNotifications(candidates,
                                                   index + 1,
                                                   completion);
            });
        }];
}

static void LCUpdaterEvaluateUpdateNotificationNow(void) {
    if (kNotificationEvaluationInFlight) {
        kNotificationEvaluationPending = YES;
        return;
    }
    LCUpdaterBeginNotificationBackgroundTask();
    LCUpdaterTweakManager *tweaks = [LCUpdaterTweakManager sharedManager];
    LCUpdaterSelfUpdate *pluginUpdater = [LCUpdaterSelfUpdate sharedUpdater];
    if ((tweaks.backgroundUpdateCheckRunning ||
         pluginUpdater.updateCheckInFlight ||
         [LCUpdaterService sharedService].refreshInFlight) &&
        kNotificationDebounceWaits < kNotificationDebounceMaxWaits) {
        kNotificationDebounceWaits++;
        LCUpdaterArmNotificationDebounce();
        return;
    }
    kNotificationDebounceWaits = 0;
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!snapshot) {
        // No app snapshot yet (self-update/tweak check landed first):
        // the set is partial, so neither store nor clear any dedupe
        // state — clearing here would renotify the same updates
        // once the refresh lands, and storing a plugin-only set would
        // double-notify. The refresh completion re-evaluates whole.
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }

    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSDictionary<NSString *, NSDictionary *> *followedApps =
        [service followedApps];

    // Installed update candidates. Ignored matches stay in the
    // list: the policy decides (follow wins over ignore for
    // priority; ignored alone stays out of the ordinary set). The
    // self plugin is flagged, not dropped, for the same reason:
    // LCAppUpdater bound/added as an app source is announced once
    // below as the plugin update, never also as an app update
    // (double count seen on device).
    NSMutableArray<LCUpdaterFollowCandidate *> *candidates =
        [NSMutableArray array];
    NSMutableSet<NSString *> *installedBundleKeys =
        [NSMutableSet set];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key) {
            [installedBundleKeys addObject:key];
        }
    }
    for (LCAppUpdateMatch *match in snapshot.updates ?: @[]) {
        LCUpdaterFollowCandidate *candidate =
            [[LCUpdaterFollowCandidate alloc] init];
        candidate.bundleIdentifier = match.installed.bundleIdentifier;
        candidate.appName = match.installed.displayName.length
            ? match.installed.displayName : match.sourceApp.name;
        // Stable identity only: version + build. displayVersion also
        // carries the asset name and a localized pre-release tag,
        // either of which would renotify an unchanged update.
        LCUpdaterTargetCandidate *target =
            match.targetResolution.targetCandidate;
        candidate.version = LCUpdaterTrimmedVersionComponent(
            target.version.length ? target.version
                : match.sourceApp.latestVersion.version) ?: @"";
        candidate.buildVersion = LCUpdaterTrimmedVersionComponent(
            target.version.length
                ? target.buildVersion
                : match.sourceApp.latestVersion.buildVersion);
        candidate.installed = YES;
        candidate.ignored = match.ignored;
        candidate.selfPlugin =
            LCUpdaterMatchIsSelfPlugin(match, snapshot);
        [candidates addObject:candidate];
    }
    // Followed apps that are not installed: the newest source
    // version is the candidate, so following from Sources alerts
    // on new source versions even before install. An installed
    // bundle never takes this path — its match (or lack of an
    // update) is authoritative, so a source version the target
    // resolution rejected cannot alert around it.
    for (NSString *key in followedApps) {
        if ([installedBundleKeys containsObject:key]) {
            continue;
        }
        LCSourceApp *newest =
            LCUpdaterNewestLibraryAppForBundleKey(snapshot, key, NO);
        if (!newest) {
            continue;
        }
        LCSourceApp *downloadable =
            LCUpdaterNewestLibraryAppForBundleKey(snapshot, key, YES);
        // The alert candidate is the newest downloadable
        // version: a locked newest version must not hide an
        // older downloadable update. When the newest overall
        // cannot be downloaded yet (locked/paid, rejected
        // download, no download URL) it is still emitted,
        // flagged unavailable: the policy skips it for priority
        // without burning dedupe or claiming the bundle (the
        // same version alerts once unlocking/a fixed source
        // makes it downloadable), and it stays pending so an
        // ordinary seen mark survives while it is locked.
        NSMutableArray<LCSourceApp *> *sourceApps =
            [NSMutableArray array];
        if (downloadable) {
            [sourceApps addObject:downloadable];
        }
        if (newest != downloadable &&
            !LCUpdaterLibraryAppIsDownloadable(newest)) {
            NSString *newestIdentity = LCUpdaterOrdinaryAppIdentifier(
                newest.bundleIdentifier,
                newest.latestVersion.version,
                newest.latestVersion.buildVersion);
            NSString *downloadableIdentity = downloadable
                ? LCUpdaterOrdinaryAppIdentifier(
                      downloadable.bundleIdentifier,
                      downloadable.latestVersion.version,
                      downloadable.latestVersion.buildVersion)
                : nil;
            // A locked mirror of the downloadable version is
            // the same update, not a second pending candidate.
            if (!downloadableIdentity ||
                ![newestIdentity isEqualToString:
                      downloadableIdentity]) {
                [sourceApps addObject:newest];
            }
        }
        for (LCSourceApp *sourceApp in sourceApps) {
            LCUpdaterFollowCandidate *candidate =
                [[LCUpdaterFollowCandidate alloc] init];
            candidate.bundleIdentifier = sourceApp.bundleIdentifier;
            candidate.appName = sourceApp.name.length
                ? sourceApp.name
                : (followedApps[key][@"appName"] ?: key);
            candidate.version = LCUpdaterTrimmedVersionComponent(
                sourceApp.latestVersion.version) ?: @"";
            candidate.buildVersion =
                LCUpdaterTrimmedVersionComponent(
                    sourceApp.latestVersion.buildVersion);
            candidate.installed = NO;
            candidate.sourceDownloadUnavailable =
                !LCUpdaterLibraryAppIsDownloadable(sourceApp);
            [candidates addObject:candidate];
        }
    }

    NSArray<LCUpdaterFollowCandidate *> *priorityCandidates =
        LCUpdaterPriorityFollowCandidates(
            candidates, followedApps, LCUpdaterFollowBaselines(),
            LCUpdaterFollowNotifiedIdentifiers());

    // Ordinary visible set: non-followed, non-ignored app updates
    // plus tweak and plugin updates. Followed apps are announced
    // by their priority notification only.
    NSArray<NSString *> *visibleAppIdentifiers =
        LCUpdaterOrdinaryVisibleAppIdentifiers(candidates,
                                               followedApps);
    NSArray<NSString *> *tweakIdentifiers =
        [[LCUpdaterTweakManager sharedManager]
            availableTweakUpdateIdentifiers];
    LCUpdaterSelfUpdateInfo *plugin =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    BOOL pluginUpdate = plugin.isNewer && plugin.version.length;
    NSMutableArray<NSString *> *visibleIdentifiers =
        [visibleAppIdentifiers mutableCopy];
    [visibleIdentifiers addObjectsFromArray:tweakIdentifiers];
    if (pluginUpdate) {
        [visibleIdentifiers addObject:
            LCUpdaterPluginUpdateIdentifier(plugin.version)];
    }
    // Pending includes source-only candidates, unavailable
    // (locked) ones too, so pruning keeps their ordinary seen
    // marks while they are current or merely locked.
    NSMutableArray<NSString *> *pendingIdentifiers =
        [LCUpdaterPendingAppIdentifiers(candidates) mutableCopy];
    [pendingIdentifiers addObjectsFromArray:tweakIdentifiers];
    if (pluginUpdate) {
        [pendingIdentifiers addObject:
            LCUpdaterPluginUpdateIdentifier(plugin.version)];
    }

    NSArray<NSString *> *seenIdentifiers =
        LCUpdaterOrdinarySeenIdentifiers();
    BOOL ordinaryEnabled = LCUpdaterNotifyUpdatesEnabled();
    // Consult the follow dedupe store too: a priority-announced
    // version whose ordinary mark was pruned while it had
    // disappeared/locked must not re-fire ordinarily when it
    // returns after an unfollow.
    BOOL ordinaryShouldNotify =
        LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
            ordinaryEnabled, visibleIdentifiers, seenIdentifiers,
            LCUpdaterFollowNotifiedIdentifiers());

    if (LCUpdaterUpdateSetIsAuthoritative(snapshot)) {
        // Authoritative wave (every leg succeeded): prune the
        // ordinary seen set to still-pending marks on every
        // evaluation — even when nothing posts or only priority
        // notifications post — so a disappeared update's mark
        // does not linger and suppress its return. A partial/
        // failed wave never prunes (a missing leg would look
        // like a disappearance). Visible identifiers are marked
        // only when alerts are enabled and none is new (already
        // seen); marking unseen visible updates without posting
        // would suppress the alert when the user later enables
        // alerts or grants permission. The priority dedupe store
        // is never pruned.
        LCUpdaterStoreOrdinarySeenIdentifiers(
            LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
                visibleIdentifiers, seenIdentifiers,
                pendingIdentifiers,
                ordinaryEnabled && !ordinaryShouldNotify));
    }

    if (priorityCandidates.count == 0 && !ordinaryShouldNotify) {
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (visibleAppIdentifiers.count > 0) {
        [parts addObject:LCLocalizedFormat(@"App updates: %lu",
            (unsigned long)visibleAppIdentifiers.count)];
    }
    if (tweakIdentifiers.count > 0) {
        [parts addObject:LCLocalizedFormat(@"Tweak updates: %lu",
            (unsigned long)tweakIdentifiers.count)];
    }
    if (pluginUpdate) {
        [parts addObject:LCLocalizedFormat(@"LCAppUpdater update: %@",
                                           plugin.version)];
    }
    NSString *ordinaryBody = [parts componentsJoinedByString:@" · "];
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
                // and follow flows own the permission request. No
                // announcement is marked seen, so granting
                // permission later lets the next check announce
                // these updates.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterFinishNotificationEvaluation();
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterPostPriorityNotifications(
                    priorityCandidates, 0, ^{
                    if (!ordinaryShouldNotify) {
                        LCUpdaterFinishNotificationEvaluation();
                        return;
                    }
                    UNMutableNotificationContent *content =
                        [[UNMutableNotificationContent alloc] init];
                    content.title =
                        LCLocalized(@"Updates Available");
                    content.body = ordinaryBody;
                    content.sound =
                        [UNNotificationSound defaultSound];
                    UNNotificationRequest *request =
                        [UNNotificationRequest
                            requestWithIdentifier:
                                kNotificationIdentifier
                            content:content trigger:nil];
                    [center addNotificationRequest:request
                        withCompletionHandler:
                            ^(NSError * _Nullable error) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (error) {
                                LCUpdaterLog(
                                    @"Update notification failed: %@",
                                    LCUpdaterLocalizedErrorMessage(
                                        error));
                            } else {
                                // Merge over the seen set as it
                                // stands now (priority posts above
                                // may have added marks): visible
                                // plus still-pending marks.
                                LCUpdaterStoreOrdinarySeenIdentifiers(
                                    LCUpdaterOrdinarySeenIdentifiersAfterNotify(
                                        visibleIdentifiers,
                                        LCUpdaterOrdinarySeenIdentifiers(),
                                        pendingIdentifiers));
                            }
                            LCUpdaterFinishNotificationEvaluation();
                        });
                    }];
                });
            });
        }];
}
