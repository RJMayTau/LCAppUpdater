// LCAppUpdater — Update All coordinator (Jia fork).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Restores the "Update All" flow removed upstream in v1.5.22,
// adapted to the current download-then-confirm pipeline:
//   1. Confirm the batch list (eligible apps + exclusions).
//   2. Download each IPA one at a time through the existing
//      single-app pipeline (archive reuse, fallback sources,
//      SHA/size verify, identity check, pre-update backup).
//      A failure skips that app and is summarized at the end;
//      cancelling a download stops the batch download phase.
//   3. Downloaded apps enter the persisted pending-install
//      queue; each install then gets its own confirm sheet.
//      Confirming hands off to LiveContainer (which owns the
//      install UI, so installs cannot chain in-process); the
//      remaining queue resumes from the Installed page's
//      "Continue Installing" button, across plugin restarts.
//      Cancelling a confirm drops that app from the queue
//      (its IPA stays in Download Manager) and moves to the
//      next confirm.

#import "LCUpdaterUIInternal.h"

static NSString *const kPendingInstallQueueKey =
    @"LCAppUpdaterPendingInstallQueue";
static BOOL LCUpdaterUpdateAllRunning = NO;
// Strong holder for the recursive batch-download block while a
// batch runs (guarded by LCUpdaterUpdateAllRunning); cleared
// when the download phase finishes. Referencing this instead
// of capturing the block itself avoids a retain cycle.
static void (^LCUpdaterUpdateAllDownloadNext)(NSUInteger);

#pragma mark - Plan

LCUpdaterUpdateAllPlan *LCUpdaterUpdateAllPlanForMatches(
    NSArray<LCAppUpdateMatch *> *matches) {
    NSMutableArray<LCUpdaterUpdateAllCandidate *> *candidates =
        [NSMutableArray arrayWithCapacity:matches.count];
    for (LCAppUpdateMatch *match in matches ?: @[]) {
        LCUpdaterUpdateAllCandidate *candidate =
            [[LCUpdaterUpdateAllCandidate alloc] init];
        candidate.bundleIdentifier = match.installed.bundleIdentifier;
        candidate.hasUpdate = match.hasUpdate;
        candidate.ignored = match.ignored;
        candidate.locked = match.sourceApp.locked ||
            match.lockedSourceApp != nil;
        LCUpdaterTargetResolution *resolution =
            LCUpdaterResolutionForMatch(match);
        candidate.hasAllowedDownload =
            resolution.hasAllowedDownload &&
            LCUpdaterTargetVersionForResolution(resolution) != nil;
        [candidates addObject:candidate];
    }
    return LCUpdaterPlanUpdateAll(candidates);
}

BOOL LCUpdaterUpdateAllInFlight(void) {
    return LCUpdaterUpdateAllRunning;
}

#pragma mark - Pending-install queue

/// Whitelist + canonicalize a queue entry before it touches
/// disk: only known keys, only plist scalar values, URLs in
/// canonical (credential-redacted) form. Returns nil for an
/// entry the resume flow could not use.
static NSDictionary *LCUpdaterSanitizedPendingInstall(
    NSDictionary *entry) {
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    static NSSet<NSString *> *stringKeys;
    static NSSet<NSString *> *numberKeys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        stringKeys = [NSSet setWithArray:@[
            @"name", @"from", @"to", @"bundleIdentifier", @"localPath",
            @"sourceName", @"sourceKey", @"archiveVersion",
            @"declaredVersion", @"declaredBuild", @"expectedSHA256",
            @"confirmTitle", @"backupPath", @"backupDesignation",
            @"backupStatus", @"fromBuild", @"actualVersion",
            @"actualBuild", @"assetKey", @"notes",
            @"sourceDisplayName"]];
        numberKeys = [NSSet setWithArray:@[
            @"sourceIsGitHub", @"expectedSize",
            @"backupStatusWarning", @"strictIdentity", @"releaseDate"]];
    });
    NSMutableDictionary *clean = [NSMutableDictionary dictionary];
    for (NSString *key in stringKeys) {
        NSString *value = LCSafeString(entry[key]);
        if (value.length) {
            clean[key] = value;
        }
    }
    for (NSString *key in numberKeys) {
        NSNumber *value = LCSafeNumber(entry[key]);
        if (value) {
            clean[key] = value;
        }
    }
    NSString *canonicalURL = LCUpdaterCanonicalArchiveURLStringFromString(
        LCSafeString(entry[@"canonicalDownloadURL"]) ?:
            LCSafeString(entry[@"url"]));
    if (!canonicalURL.length) {
        return nil;
    }
    clean[@"url"] = canonicalURL;
    clean[@"canonicalDownloadURL"] = canonicalURL;
    NSString *canonicalSource =
        LCUpdaterCanonicalArchiveURLStringFromString(
            LCSafeString(entry[@"sourceURL"]));
    if (canonicalSource.length) {
        clean[@"sourceURL"] = canonicalSource;
    }
    NSString *canonicalIcon =
        LCUpdaterCanonicalArchiveURLStringFromString(
            LCSafeString(entry[@"iconURL"]));
    if (canonicalIcon.length) {
        clean[@"iconURL"] = canonicalIcon;
    }
    NSNumber *expectedSize =
        LCUpdaterNormalizedDeclaredSize(clean[@"expectedSize"]);
    if (expectedSize) {
        clean[@"expectedSize"] = expectedSize;
    } else {
        [clean removeObjectForKey:@"expectedSize"];
    }
    NSString *expectedSHA =
        LCUpdaterNormalizedDeclaredSHA256(clean[@"expectedSHA256"]);
    if (expectedSHA.length) {
        clean[@"expectedSHA256"] = expectedSHA;
    } else {
        [clean removeObjectForKey:@"expectedSHA256"];
    }
    return LCUpdaterUpdateAllQueueEntryIsValid(clean) ? clean : nil;
}

static NSArray<NSDictionary *> *LCUpdaterPendingInstallQueue(void) {
    NSArray *stored = [[NSUserDefaults standardUserDefaults]
        arrayForKey:kPendingInstallQueueKey];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    BOOL changed = NO;
    for (id item in stored ?: @[]) {
        NSDictionary *clean =
            LCUpdaterSanitizedPendingInstall(LCSafeDictionary(item));
        if (clean) {
            [out addObject:clean];
            if (![clean isEqualToDictionary:item]) {
                changed = YES;
            }
        } else {
            changed = YES;
        }
    }
    if (changed) {
        [[NSUserDefaults standardUserDefaults] setObject:out
                                                  forKey:kPendingInstallQueueKey];
    }
    return out;
}

static void LCUpdaterSavePendingInstallQueue(
    NSArray<NSDictionary *> *queue) {
    NSMutableArray<NSDictionary *> *clean = [NSMutableArray array];
    for (NSDictionary *entry in queue ?: @[]) {
        NSDictionary *sanitized =
            LCUpdaterSanitizedPendingInstall(entry);
        if (sanitized) {
            [clean addObject:sanitized];
        }
    }
    [[NSUserDefaults standardUserDefaults] setObject:clean
                                              forKey:kPendingInstallQueueKey];
}

NSUInteger LCUpdaterPendingInstallCount(void) {
    return LCUpdaterPendingInstallQueue().count;
}

/// In-memory archive pins for queued IPAs (keep-0 prune must
/// not delete an IPA waiting for its install confirm). The
/// confirm sheet pins again on its own; these pins cover the
/// time between download and confirm, and are re-armed from
/// the persisted queue on plugin open.
static NSMutableSet<NSString *> *LCUpdaterPinnedPendingPaths(void) {
    static NSMutableSet<NSString *> *pinned;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pinned = [NSMutableSet set];
    });
    return pinned;
}

static void LCUpdaterPinPendingPath(NSString *path) {
    if (!path.length ||
        [LCUpdaterPinnedPendingPaths() containsObject:path]) {
        return;
    }
    [LCUpdaterPinnedPendingPaths() addObject:path];
    [[LCUpdaterAppDownloadManager sharedManager]
        beginConfirmPresentingForArchiveAtPath:path];
}

static void LCUpdaterUnpinPendingPath(NSString *path) {
    if (!path.length ||
        ![LCUpdaterPinnedPendingPaths() containsObject:path]) {
        return;
    }
    [LCUpdaterPinnedPendingPaths() removeObject:path];
    [[LCUpdaterAppDownloadManager sharedManager]
        endConfirmPresentingForArchiveAtPath:path];
}

void LCUpdaterPinPendingInstallArchives(void) {
    for (NSDictionary *entry in LCUpdaterPendingInstallQueue()) {
        LCUpdaterPinPendingPath(LCSafeString(entry[@"localPath"]));
    }
}

/// Remove one entry (matched by bundle ID + local path) from
/// the persisted queue; returns the removed entry or nil.
static NSDictionary *LCUpdaterRemovePendingInstall(
    NSDictionary *entry) {
    NSMutableArray<NSDictionary *> *queue =
        [LCUpdaterPendingInstallQueue() mutableCopy];
    NSString *bundleID = LCSafeString(entry[@"bundleIdentifier"]);
    NSString *localPath = LCSafeString(entry[@"localPath"]);
    for (NSUInteger i = 0; i < queue.count; i++) {
        NSDictionary *candidate = queue[i];
        if ([LCSafeString(candidate[@"bundleIdentifier"])
                caseInsensitiveCompare:bundleID ?: @""] ==
                NSOrderedSame &&
            [LCSafeString(candidate[@"localPath"])
                isEqualToString:localPath ?: @""]) {
            [queue removeObjectAtIndex:i];
            LCUpdaterSavePendingInstallQueue(queue);
            return candidate;
        }
    }
    return nil;
}

static void LCUpdaterReleasePendingBackup(NSDictionary *entry) {
    NSString *backupPath = LCSafeString(entry[@"backupPath"]);
    if (backupPath.length) {
        [[LCUpdaterAppDownloadManager sharedManager]
            releasePreUpdateBackupAtPath:backupPath
                             designation:LCSafeString(
                                             entry[@"backupDesignation"])];
    }
}

#pragma mark - Resume installs

static LCSourceVersion *LCUpdaterVersionFromPendingInstall(
    NSDictionary *entry) {
    LCSourceVersion *version = [[LCSourceVersion alloc] init];
    version.version = LCSafeString(entry[@"declaredVersion"]) ?:
        LCSafeString(entry[@"archiveVersion"]) ?: @"";
    version.buildVersion = LCSafeString(entry[@"declaredBuild"]);
    version.downloadURL =
        [NSURL URLWithString:LCSafeString(entry[@"url"]) ?: @""];
    NSString *sourceString = LCSafeString(entry[@"sourceURL"]);
    version.sourceURL = sourceString.length
        ? [NSURL URLWithString:sourceString] : nil;
    version.sourceName = LCSafeString(entry[@"sourceName"]);
    version.sourceKey =
        LCUpdaterNormalizedSourceKey(LCSafeString(entry[@"sourceKey"]));
    version.isGitHub = [LCSafeNumber(entry[@"sourceIsGitHub"]) boolValue];
    version.size = LCUpdaterNormalizedDeclaredSize(entry[@"expectedSize"]);
    version.assetSHA256 =
        LCUpdaterNormalizedDeclaredSHA256(entry[@"expectedSHA256"]);
    version.localizedDescription = LCSafeString(entry[@"notes"]);
    NSNumber *releaseDate = LCSafeNumber(entry[@"releaseDate"]);
    if (releaseDate) {
        version.releaseDate = [NSDate
            dateWithTimeIntervalSince1970:releaseDate.doubleValue];
    }
    return version;
}

void LCUpdaterResumePendingInstalls(UIViewController *host,
                                    void (^onStateChange)(void)) {
    NSArray<NSDictionary *> *queue = LCUpdaterPendingInstallQueue();
    if (queue.count == 0) {
        if (onStateChange) { onStateChange(); }
        return;
    }
    NSDictionary *entry = queue.firstObject;
    NSString *name = LCSafeString(entry[@"name"]) ?: @"";
    NSString *bundleID = LCSafeString(entry[@"bundleIdentifier"]);
    NSString *localPath = LCSafeString(entry[@"localPath"]);
    LCSourceVersion *version =
        LCUpdaterVersionFromPendingInstall(entry);
    __weak UIViewController *weakHost = host;
    void (^dropAndContinue)(NSString *) = ^(NSString *message) {
        LCUpdaterRemovePendingInstall(entry);
        LCUpdaterReleasePendingBackup(entry);
        LCUpdaterUnpinPendingPath(localPath);
        if (onStateChange) { onStateChange(); }
        UIViewController *controller =
            LCUpdaterHostTopViewController() ?: weakHost;
        if (!message.length || !controller) {
            if (controller) {
                LCUpdaterResumePendingInstalls(controller,
                                               onStateChange);
            }
            return;
        }
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Update All")
                             message:message
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"OK")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            UIViewController *next =
                LCUpdaterHostTopViewController() ?: weakHost;
            if (next) {
                LCUpdaterResumePendingInstalls(next, onStateChange);
            }
        }]];
        LCUpdaterPresentResult(controller, alert);
    };
    if (!localPath.length ||
        ![[NSFileManager defaultManager] fileExistsAtPath:localPath]) {
        dropAndContinue(LCLocalizedFormat(
            @"%@ was skipped: its downloaded IPA is no longer in Download Manager.",
            name));
        return;
    }
    LCUpdaterPinPendingPath(localPath);
    void (^presentConfirm)(void) = ^{
        UIViewController *controller =
            LCUpdaterHostTopViewController() ?: weakHost;
        if (!controller) {
            return;
        }
        LCUpdaterSourceDisplayIdentity *identity = nil;
        NSString *displayName =
            LCSafeString(entry[@"sourceDisplayName"]) ?:
                LCSafeString(entry[@"sourceName"]);
        if (displayName.length) {
            identity = [[LCUpdaterSourceDisplayIdentity alloc] init];
            identity.humanName = displayName;
            identity.wideDisplayName = displayName;
            identity.gridDisplayName = displayName;
            identity.accessibleLabel = displayName;
        }
        NSUInteger remaining = LCUpdaterPendingInstallCount();
        NSString *footnote = remaining > 1
            ? LCLocalizedFormat(
                  @"Update All: %lu more app(s) will ask to install after this one. Cancel keeps this IPA in Settings > Download Manager.",
                  (unsigned long)(remaining - 1))
            : nil;
        NSString *iconString = LCSafeString(entry[@"iconURL"]);
        LCUpdaterConfirmInstallQueued(
            controller, YES, name, LCSafeString(entry[@"from"]),
            LCSafeString(entry[@"to"]), version, identity,
            LCSafeString(entry[@"confirmTitle"]),
            iconString.length ? [NSURL URLWithString:iconString] : nil,
            nil, localPath, bundleID,
            LCSafeString(entry[@"backupStatus"]),
            [LCSafeNumber(entry[@"backupStatusWarning"]) boolValue],
            LCSafeString(entry[@"declaredVersion"]),
            LCSafeString(entry[@"declaredBuild"]),
            LCSafeNumber(entry[@"expectedSize"]),
            [LCSafeNumber(entry[@"strictIdentity"]) boolValue],
            LCSafeString(entry[@"fromBuild"]), footnote,
            ^(NSString *actualBundleIdentifier) {
                LCUpdaterRemovePendingInstall(entry);
                NSString *handoffBundle =
                    actualBundleIdentifier.length
                        ? actualBundleIdentifier : bundleID;
                [[LCUpdaterAppDownloadManager sharedManager]
                    beginInstallHandoffForPath:localPath
                              bundleIdentifier:handoffBundle
                                 targetVersion:version.version
                                   targetBuild:version.buildVersion
                                     sourceKey:LCSafeString(
                                                   entry[@"sourceKey"])
                                      assetKey:LCSafeString(
                                                   entry[@"assetKey"])
                                    backupPath:LCSafeString(
                                                   entry[@"backupPath"])
                             backupDesignation:LCSafeString(
                                                   entry[@"backupDesignation"])];
                LCUpdaterUnpinPendingPath(localPath);
                if (onStateChange) { onStateChange(); }
                NSString *pollVersion = nil;
                NSString *pollBuild = nil;
                LCUpdaterBadgePollTargetIdentity(
                    LCSafeString(entry[@"actualVersion"]),
                    LCSafeString(entry[@"actualBuild"]),
                    version.version, version.buildVersion,
                    &pollVersion, &pollBuild);
                LCUpdaterLog(@"Install handoff (Update All): %@ %@",
                             name, localPath.lastPathComponent);
                LCDismissAndInstall(
                    LCUpdaterHostTopViewController() ?: weakHost,
                    [NSURL fileURLWithPath:localPath], handoffBundle,
                    pollVersion, pollBuild);
            },
            ^{
                // Cancel: drop this app (IPA stays archived),
                // release its backup hold, ask about the next.
                LCUpdaterRemovePendingInstall(entry);
                LCUpdaterReleasePendingBackup(entry);
                LCUpdaterUnpinPendingPath(localPath);
                if (onStateChange) { onStateChange(); }
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIViewController *next =
                        LCUpdaterHostTopViewController() ?: weakHost;
                    if (next &&
                        LCUpdaterPendingInstallCount() > 0) {
                        LCUpdaterResumePendingInstalls(next,
                                                       onStateChange);
                    }
                });
            });
    };
    // Re-verify the archived file before asking: it may have
    // been replaced or corrupted while queued across restarts.
    LCUpdaterAppDownloadRequest *request =
        LCUpdaterDownloadRequestForVersion(name, bundleID, version);
    if (!request) {
        presentConfirm();
        return;
    }
    [[LCUpdaterAppDownloadManager sharedManager]
        verifyArchiveForRequest:request
                       filePath:localPath
                     completion:^(BOOL valid, BOOL provenanceMiss) {
        if (valid || provenanceMiss) {
            // Provenance miss is not corruption (the confirm
            // sheet re-reads the IPA identity itself).
            presentConfirm();
        } else {
            dropAndContinue(LCLocalizedFormat(
                @"%@ was skipped: its downloaded IPA failed verification.",
                name));
        }
    }];
}

#pragma mark - Start batch

void LCUpdaterStartUpdateAll(
    UIViewController *host, NSArray<LCAppUpdateMatch *> *matches,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
    void (^onStateChange)(void)) {
    if (LCUpdaterUpdateAllRunning || !host) {
        return;
    }
    LCUpdaterUpdateAllPlan *plan =
        LCUpdaterUpdateAllPlanForMatches(matches);
    NSMutableArray<LCAppUpdateMatch *> *eligible =
        [NSMutableArray array];
    for (NSNumber *index in plan.eligibleIndexes) {
        [eligible addObject:matches[index.unsignedIntegerValue]];
    }
    if (eligible.count == 0) {
        return;
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSUInteger shown = MIN(eligible.count, (NSUInteger)12);
    for (NSUInteger i = 0; i < shown; i++) {
        LCAppUpdateMatch *match = eligible[i];
        LCUpdaterTargetResolution *resolution =
            LCUpdaterResolutionForMatch(match);
        LCSourceVersion *version =
            LCUpdaterTargetVersionForResolution(resolution);
        [lines addObject:[NSString stringWithFormat:@"%@  %@ → %@",
            match.installed.displayName ?: @"",
            match.installed.version ?: @"?",
            LCUpdaterResolutionVersionString(
                resolution, version.displayVersion) ?: @"?"]];
    }
    if (eligible.count > shown) {
        [lines addObject:LCLocalizedFormat(@"…and %lu more",
            (unsigned long)(eligible.count - shown))];
    }
    if (plan.lockedExcludedCount > 0) {
        NSMutableArray<NSString *> *lockedNames = [NSMutableArray array];
        for (LCAppUpdateMatch *match in matches) {
            if (match.hasUpdate && !match.ignored &&
                (match.sourceApp.locked ||
                 match.lockedSourceApp != nil) &&
                !LCUpdaterResolutionForMatch(match)
                     .hasAllowedDownload) {
                [lockedNames addObject:
                    match.installed.displayName ?: @""];
            }
        }
        [lines addObject:LCLocalizedFormat(
            @"Skipped (locked, unlock first): %@",
            LCUpdaterUpdateAllSummarizeNames(lockedNames, 5))];
    }
    if (plan.unavailableExcludedCount > 0) {
        [lines addObject:LCLocalizedFormat(
            @"Skipped (no downloadable update): %lu",
            (unsigned long)plan.unavailableExcludedCount)];
    }
    [lines addObject:LCLocalized(
        @"Downloads run one at a time; each app then asks before installing. Cancelling a download stops the batch.")];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalizedFormat(
                                     @"Update All (%lu)?",
                                     (unsigned long)eligible.count)
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel handler:nil]];
    __weak UIViewController *weakHost = host;
    UIAlertAction *confirm = [UIAlertAction
        actionWithTitle:LCLocalizedFormat(@"Update All (%lu)",
                                          (unsigned long)eligible.count)
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        UIViewController *controller = weakHost;
        if (!controller || LCUpdaterUpdateAllRunning) {
            return;
        }
        LCUpdaterUpdateAllRunning = YES;
        if (onStateChange) { onStateChange(); }
        NSMutableArray<NSDictionary *> *ready = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *failures =
            [NSMutableArray array];
        __block BOOL cancelled = NO;
        __block NSUInteger attempted = 0;
        __block void (^downloadNext)(NSUInteger);
        __block BOOL downloadsFinished = NO;
        void (^finishDownloads)(void) = ^{
            if (downloadsFinished) {
                return;
            }
            downloadsFinished = YES;
            LCUpdaterUpdateAllRunning = NO;
            void (^finishedNext)(NSUInteger) =
                LCUpdaterUpdateAllDownloadNext;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (LCUpdaterUpdateAllDownloadNext == finishedNext) {
                    LCUpdaterUpdateAllDownloadNext = nil;
                }
            });
            // Enqueue ready entries, replacing any older queued
            // entry for the same app.
            NSMutableArray<NSDictionary *> *queue =
                [LCUpdaterPendingInstallQueue() mutableCopy];
            for (NSDictionary *entry in ready) {
                NSString *bundleID =
                    LCSafeString(entry[@"bundleIdentifier"]);
                for (NSInteger i = (NSInteger)queue.count - 1;
                     i >= 0; i--) {
                    if ([LCSafeString(queue[i][@"bundleIdentifier"])
                            caseInsensitiveCompare:bundleID ?: @""] ==
                            NSOrderedSame) {
                        LCUpdaterReleasePendingBackup(queue[i]);
                        LCUpdaterUnpinPendingPath(
                            LCSafeString(queue[i][@"localPath"]));
                        [queue removeObjectAtIndex:(NSUInteger)i];
                    }
                }
                NSDictionary *clean =
                    LCUpdaterSanitizedPendingInstall(entry);
                if (clean) {
                    [queue addObject:clean];
                    LCUpdaterPinPendingPath(
                        LCSafeString(clean[@"localPath"]));
                }
            }
            LCUpdaterSavePendingInstallQueue(queue);
            if (onStateChange) { onStateChange(); }
            UIViewController *top =
                LCUpdaterHostTopViewController() ?: weakHost;
            if (!top) {
                return;
            }
            if (failures.count == 0 && !cancelled &&
                ready.count > 0) {
                LCUpdaterResumePendingInstalls(top, onStateChange);
                return;
            }
            NSMutableArray<NSString *> *summary =
                [NSMutableArray array];
            [summary addObject:LCLocalizedFormat(
                @"Downloaded and ready to install: %lu",
                (unsigned long)ready.count)];
            if (cancelled) {
                [summary addObject:LCLocalizedFormat(
                    @"Batch stopped: %lu app(s) were not attempted.",
                    (unsigned long)(eligible.count - attempted))];
            }
            if (failures.count > 0) {
                NSMutableArray<NSString *> *names =
                    [NSMutableArray array];
                for (NSDictionary *failure in failures) {
                    [names addObject:failure[@"name"] ?: @""];
                }
                [summary addObject:LCLocalizedFormat(
                    @"Failed (skipped): %@",
                    LCUpdaterUpdateAllSummarizeNames(names, 5))];
                NSString *firstMessage =
                    failures.firstObject[@"message"];
                if (firstMessage.length) {
                    [summary addObject:firstMessage];
                }
            }
            UIAlertController *result = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Update All")
                                 message:[summary
                                     componentsJoinedByString:@"\n"]
                          preferredStyle:UIAlertControllerStyleAlert];
            if (ready.count > 0) {
                [result addAction:[UIAlertAction
                    actionWithTitle:LCLocalizedFormat(
                                        @"Continue Installing (%lu)",
                                        (unsigned long)
                                            LCUpdaterPendingInstallCount())
                              style:UIAlertActionStyleDefault
                            handler:^(__unused UIAlertAction *a) {
                    UIViewController *next =
                        LCUpdaterHostTopViewController() ?: weakHost;
                    if (next) {
                        LCUpdaterResumePendingInstalls(
                            next, onStateChange);
                    }
                }]];
                [result addAction:[UIAlertAction
                    actionWithTitle:LCLocalized(@"Later")
                              style:UIAlertActionStyleCancel
                            handler:nil]];
            } else {
                [result addAction:[UIAlertAction
                    actionWithTitle:LCLocalized(@"OK")
                              style:UIAlertActionStyleDefault
                            handler:nil]];
            }
            LCUpdaterPresentResult(top, result);
        };
        downloadNext = ^(NSUInteger index) {
            if (index >= eligible.count) {
                finishDownloads();
                return;
            }
            LCAppUpdateMatch *match = eligible[index];
            LCUpdaterTargetResolution *resolution =
                LCUpdaterResolutionForMatch(match);
            LCSourceVersion *version =
                LCUpdaterTargetVersionForResolution(resolution);
            if (!version) {
                [failures addObject:@{
                    @"name": match.installed.displayName ?: @"",
                    @"message": LCLocalized(
                        @"No downloadable update.")}];
                LCUpdaterUpdateAllDownloadNext(index + 1);
                return;
            }
            attempted++;
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForResolutionSource(
                    resolution.targetSource, displayMap ?: @{});
            NSString *targetVersion =
                LCUpdaterResolutionVersionString(
                    resolution, version.displayVersion);
            UIViewController *top =
                LCUpdaterHostTopViewController() ?: weakHost;
            if (!top) {
                cancelled = YES;
                finishDownloads();
                return;
            }
            LCUpdaterDownloadForUpdateAll(
                top, match.installed.displayName,
                match.installed.version, targetVersion, version,
                match.installed.bundleIdentifier,
                LCLocalizedFormat(@"Update to %@", targetVersion),
                identity, match.sourceApp.iconURL,
                match.installed.icon,
                ^(NSDictionary *entry) {
                    NSMutableDictionary *stored =
                        [entry mutableCopy];
                    if (identity.wideDisplayName.length) {
                        stored[@"sourceDisplayName"] =
                            identity.wideDisplayName;
                    }
                    [ready addObject:stored];
                    LCUpdaterPinPendingPath(
                        LCSafeString(stored[@"localPath"]));
                    LCUpdaterUpdateAllDownloadNext(index + 1);
                },
                ^(NSString *message) {
                    [failures addObject:@{
                        @"name": match.installed.displayName ?: @"",
                        @"message": message ?: @""}];
                    LCUpdaterUpdateAllDownloadNext(index + 1);
                },
                ^{
                    cancelled = YES;
                    finishDownloads();
                });
        };
        LCUpdaterUpdateAllDownloadNext = downloadNext;
        downloadNext(0);
    }];
    [alert addAction:confirm];
    alert.preferredAction = confirm;
    LCUpdaterPresentFromHost(host, alert);
}
