// LCAppUpdater — background download notification policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import "LCUpdaterBackgroundDownloadPolicy.h"

BOOL LCUpdaterShouldNotifyDownloadOutcome(BOOL backgrounded,
                                          LCUpdaterDownloadOutcome outcome) {
    if (!backgrounded) { return NO; }
    return outcome == LCUpdaterDownloadOutcomeSucceeded ||
           outcome == LCUpdaterDownloadOutcomeFailed;
}

const NSTimeInterval LCUpdaterPendingDownloadOutcomeLifetime = 24 * 60 * 60;
BOOL LCUpdaterDownloadNotificationTappable(BOOL authorized,
                                           BOOL provisional,
                                           BOOL alertEnabled) {
    return authorized && !provisional && alertEnabled;
}
BOOL LCUpdaterPendingDownloadOutcomeExpired(NSTimeInterval createdAt,
                                            NSTimeInterval now) {
    // Future createdAt (clock skew / restored backup) clamps
    // to now: age 0, not expired outright, and not a negative
    // age deferring expiry until the clock catches up.
    NSTimeInterval start = MIN(createdAt, now);
    return createdAt <= 0 || now - start >
        LCUpdaterPendingDownloadOutcomeLifetime;
}
NSString *LCUpdaterDownloadNotificationIdentifier(
    NSString *bundleIdentifier, NSString *appName, NSString *version) {
    NSString *raw = bundleIdentifier.length
        ? [[bundleIdentifier stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceCharacterSet]] lowercaseString]
        : (appName.length ? appName : @"app");
    NSMutableString *clean = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"];
    for (NSUInteger i = 0; i < raw.length && clean.length < 120; i++) {
        unichar c = [raw characterAtIndex:i];
        [clean appendString:[allowed characterIsMember:c]
            ? [NSString stringWithCharacters:&c length:1] : @"-"];
    }
    if (!clean.length) { clean = [@"app" mutableCopy]; }
    // Sanitizing alone collides: Chinese names all become dashes,
    // "a|b" vs "a-b" merge, long IDs truncate together. Append an
    // FNV-1a hash of the full raw identity (bundle + name, length-
    // prefixed so field boundaries cannot shift) so distinct apps
    // keep distinct identifiers while the same app stays stable.
    // Bundle present: name excluded (spelling must not split).
    NSString *primary = bundleIdentifier.length
        ? [[bundleIdentifier stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceCharacterSet]] lowercaseString]
        : (appName ?: @"");
    NSString *identity = [NSString stringWithFormat:@"%lu:%@|%lu:%@",
        (unsigned long)primary.length, primary,
        (unsigned long)(version.length), version ?: @""];
    NSData *bytes = [identity dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *rawBytes = bytes.bytes;
    uint64_t hash = 1469598103934665603ULL;
    for (NSUInteger i = 0; i < bytes.length; i++) {
        hash ^= rawBytes[i];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"LCAppUpdater.download.%@.%016llx",
            clean, (unsigned long long)hash];
}

static NSString *LCUpdaterPendingOutcomeStringField(
    NSDictionary *record, NSString *key) {
    if (![record isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    id value = record[key];
    if (![value isKindOfClass:[NSString class]] ||
        [(NSString *)value length] == 0 ||
        [(NSString *)value length] > 2048) {
        return nil;
    }
    return value;
}

NSDictionary *LCUpdaterPendingDownloadOutcomeRecord(
    NSDictionary *facts,
    NSString *appName,
    NSString *displayVersion,
    NSString *bundleIdentifier,
    BOOL success,
    NSString *message,
    NSTimeInterval createdAt,
    NSString *token) {
    NSMutableDictionary *record =
        [NSMutableDictionary dictionary];
    for (NSString *key in @[@"archivePath", @"backupPath",
                            @"backupDesignation",
                            @"declaredVersion", @"declaredBuild",
                            @"actualVersion", @"actualBuild",
                            @"sourceKey", @"assetKey",
                            @"fromVersion", @"fromBuild"]) {
        NSString *value =
            LCUpdaterPendingOutcomeStringField(facts, key);
        if (value.length) {
            record[key] = value;
        }
    }
    // Strict identity only ever persists as a genuine @YES;
    // anything else drops (the backup-path fallback in the
    // getter still covers backup-guarded legacy records).
    id strict = [facts isKindOfClass:[NSDictionary class]]
        ? facts[@"strictIdentity"] : nil;
    if ([strict isKindOfClass:[NSNumber class]] &&
        [(NSNumber *)strict boolValue]) {
        record[@"strictIdentity"] = @YES;
    }
    record[@"appName"] = appName ?: @"";
    record[@"version"] = displayVersion ?: @"";
    record[@"bundleIdentifier"] = bundleIdentifier ?: @"";
    record[@"success"] = @(success);
    record[@"message"] = message ?: @"";
    record[@"createdAt"] = @(createdAt);
    record[@"token"] = token ?: @"";
    return [record copy];
}

NSString *LCUpdaterPendingOutcomeDeclaredVersion(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"declaredVersion");
}
NSString *LCUpdaterPendingOutcomeDeclaredBuild(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"declaredBuild");
}
NSString *LCUpdaterPendingOutcomeSourceKey(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"sourceKey");
}
NSString *LCUpdaterPendingOutcomeAssetKey(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"assetKey");
}
NSString *LCUpdaterPendingOutcomeFromVersion(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"fromVersion");
}
NSString *LCUpdaterPendingOutcomeFromBuild(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"fromBuild");
}
BOOL LCUpdaterPendingOutcomeStrictIdentity(
    NSDictionary *record) {
    if (![record isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    id strict = record[@"strictIdentity"];
    if ([strict isKindOfClass:[NSNumber class]] &&
        [(NSNumber *)strict boolValue]) {
        return YES;
    }
    // Legacy record: a persisted backup path means the flow
    // was backup-guarded, hence strict.
    return LCUpdaterPendingOutcomeStringField(
        record, @"backupPath").length > 0;
}
NSString *LCUpdaterPendingOutcomeActualVersion(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"actualVersion");
}
NSString *LCUpdaterPendingOutcomeActualBuild(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"actualBuild");
}

static NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomePathDatesForFields(
    NSDictionary *records, NSTimeInterval now,
    NSArray<NSString *> *fields) {
    NSMutableDictionary<NSString *, NSNumber *> *dates =
        [NSMutableDictionary dictionary];
    if (![records isKindOfClass:[NSDictionary class]]) {
        return [dates copy];
    }
    for (id key in records) {
        NSDictionary *record = records[key];
        id success = [record isKindOfClass:[NSDictionary class]]
            ? record[@"success"] : nil;
        id createdAt = [record isKindOfClass:[NSDictionary class]]
            ? record[@"createdAt"] : nil;
        if (![success isKindOfClass:[NSNumber class]] ||
            ![success boolValue] ||
            ![createdAt isKindOfClass:[NSNumber class]] ||
            LCUpdaterPendingDownloadOutcomeExpired(
                [createdAt doubleValue], now)) {
            continue;
        }
        // Future createdAt clamps to now (see
        // LCUpdaterPendingDownloadOutcomeExpired): reported
        // unclamped, no install marker could ever postdate
        // the pending outcome, so the stale-pending exception
        // stayed blocked until the clock caught up.
        NSTimeInterval created =
            MIN([createdAt doubleValue], now);
        for (NSString *field in fields) {
            NSString *path =
                LCUpdaterPendingOutcomeStringField(record, field);
            if (!path.length) continue;
            NSNumber *existing = dates[path];
            // Latest creation wins: a newer pending outcome
            // referencing the same archive re-arms its
            // protection, so an install marker between the
            // two creations must not stale the newer confirm.
            if (!existing || created > existing.doubleValue) {
                dates[path] = @(created);
            }
        }
    }
    return [dates copy];
}
NSSet<NSString *> *LCUpdaterPendingOutcomeProtectedPaths(
    NSDictionary *records, NSTimeInterval now) {
    return [NSSet setWithArray:
        LCUpdaterPendingOutcomeProtectedPathDates(records, now)
            .allKeys];
}

NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeProtectedPathDates(
    NSDictionary *records, NSTimeInterval now) {
    return LCUpdaterPendingOutcomePathDatesForFields(
        records, now, @[@"archivePath", @"backupPath"]);
}
NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeArchivePathDates(
    NSDictionary *records, NSTimeInterval now) {
    return LCUpdaterPendingOutcomePathDatesForFields(
        records, now, @[@"archivePath"]);
}
NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeBackupPathDates(
    NSDictionary *records, NSTimeInterval now) {
    return LCUpdaterPendingOutcomePathDatesForFields(
        records, now, @[@"backupPath"]);
}
