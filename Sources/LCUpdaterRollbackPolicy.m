// LCAppUpdater — pre-update backup and rollback eligibility policy.
// See the header for the protection semantics. Foundation only.

#import "LCUpdaterRollbackPolicy.h"
#import "LCUpdaterVersionOrder.h"
#import <math.h>

NSString * const LCUpdaterPreUpdateBackupIndexKey = @"preUpdateBackup";
NSString * const LCUpdaterPreUpdateBackupForVersionIndexKey =
    @"preUpdateBackupForVersion";
NSString * const LCUpdaterPreUpdateBackupSinceIndexKey =
    @"preUpdateBackupSince";
NSString * const LCUpdaterPreUpdateBackupHandoffDateIndexKey =
    @"preUpdateBackupHandoffDate";
NSString * const LCUpdaterPreUpdateBackupUpdateFileIndexKey =
    @"preUpdateBackupUpdateFile";

@implementation LCUpdaterRollbackArchiveCandidate
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(NSString *)bundleIdentifier
                          version:(NSString *)version
                     modifiedDate:(NSDate *)modifiedDate
                             size:(int64_t)size {
    LCUpdaterRollbackArchiveCandidate *candidate =
        [[LCUpdaterRollbackArchiveCandidate alloc] init];
    candidate.path = path ?: @"";
    candidate.bundleIdentifier = bundleIdentifier;
    candidate.version = version ?: @"";
    candidate.modifiedDate = modifiedDate;
    candidate.size = size;
    return candidate;
}
@end

static NSString *LCUpdaterRollbackTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL LCUpdaterRollbackBundleMatches(NSString *candidateBundle,
                                           NSString *bundleIdentifier) {
    NSString *wanted = LCUpdaterRollbackTrimmed(bundleIdentifier);
    NSString *actual = LCUpdaterRollbackTrimmed(candidateBundle);
    return wanted.length > 0 && actual.length > 0 &&
        [actual caseInsensitiveCompare:wanted] == NSOrderedSame;
}

/// Newest-first ordering shared by both selections; the path tie
/// break keeps duplicate copies deterministic.
static BOOL LCUpdaterRollbackCandidateIsNewer(
    LCUpdaterRollbackArchiveCandidate *candidate,
    LCUpdaterRollbackArchiveCandidate *current) {
    if (!current) {
        return YES;
    }
    NSDate *candidateDate = candidate.modifiedDate ?: [NSDate distantPast];
    NSDate *currentDate = current.modifiedDate ?: [NSDate distantPast];
    NSComparisonResult order = [candidateDate compare:currentDate];
    if (order != NSOrderedSame) {
        return order == NSOrderedDescending;
    }
    return [candidate.path compare:current.path] == NSOrderedDescending;
}

BOOL LCUpdaterInstallReplacesInstalledVersion(NSString *currentVersion,
                                              NSString *targetVersion) {
    if (LCUpdaterRollbackTrimmed(currentVersion).length == 0 ||
        LCUpdaterRollbackTrimmed(targetVersion).length == 0) {
        return NO;
    }
    return !LCUpdaterVersionMatchesInstalled(targetVersion, nil,
                                             currentVersion, nil);
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectPreUpdateBackup(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *currentVersion,
    NSString *excludingPath) {
    if (LCUpdaterRollbackTrimmed(currentVersion).length == 0) {
        return nil;
    }
    LCUpdaterRollbackArchiveCandidate *best = nil;
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates ?: @[]) {
        if (candidate.path.length == 0 || candidate.size <= 0 ||
            !LCUpdaterRollbackBundleMatches(candidate.bundleIdentifier,
                                            bundleIdentifier) ||
            !LCUpdaterVersionMatchesInstalled(candidate.version, nil,
                                              currentVersion, nil)) {
            continue;
        }
        if (excludingPath.length &&
            [candidate.path isEqualToString:excludingPath]) {
            continue;
        }
        if (LCUpdaterRollbackCandidateIsNewer(candidate, best)) {
            best = candidate;
        }
    }
    return best;
}

BOOL LCUpdaterArchiveVersionIsRollback(NSString *version,
                                       NSString *installedVersion) {
    if (LCUpdaterRollbackTrimmed(version).length == 0 ||
        LCUpdaterRollbackTrimmed(installedVersion).length == 0 ||
        !LCUpdaterVersionsAreComparable(version, installedVersion)) {
        return NO;
    }
    return LCUpdaterVersionCompare(version, nil,
                                   installedVersion, nil) ==
        NSOrderedAscending;
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectRollbackArchive(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *installedVersion) {
    LCUpdaterRollbackArchiveCandidate *best = nil;
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates ?: @[]) {
        if (candidate.path.length == 0 || candidate.size <= 0 ||
            !LCUpdaterRollbackBundleMatches(candidate.bundleIdentifier,
                                            bundleIdentifier) ||
            !LCUpdaterArchiveVersionIsRollback(candidate.version,
                                               installedVersion)) {
            continue;
        }
        if (!best) {
            best = candidate;
            continue;
        }
        NSComparisonResult order = LCUpdaterVersionCompare(
            candidate.version, nil, best.version, nil);
        if (order == NSOrderedDescending ||
            (order == NSOrderedSame &&
             LCUpdaterRollbackCandidateIsNewer(candidate, best))) {
            best = candidate;
        }
    }
    return best;
}

BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
    NSDictionary *entry,
    NSString **outForVersion,
    NSDate **outDesignatedSince,
    NSDate **outHandoffDate,
    NSString **outUpdateFile) {
    if (outForVersion) { *outForVersion = nil; }
    if (outDesignatedSince) { *outDesignatedSince = nil; }
    if (outHandoffDate) { *outHandoffDate = nil; }
    if (outUpdateFile) { *outUpdateFile = nil; }
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    id flag = entry[LCUpdaterPreUpdateBackupIndexKey];
    if (![flag isKindOfClass:[NSNumber class]] ||
        ![(NSNumber *)flag boolValue]) {
        return NO;
    }
    if (outForVersion) {
        id value = entry[LCUpdaterPreUpdateBackupForVersionIndexKey];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0) {
            *outForVersion = value;
        }
    }
    if (outDesignatedSince) {
        id value = entry[LCUpdaterPreUpdateBackupSinceIndexKey];
        if ([value isKindOfClass:[NSNumber class]]) {
            double seconds = [(NSNumber *)value doubleValue];
            if (isfinite(seconds) && seconds > 0) {
                *outDesignatedSince =
                    [NSDate dateWithTimeIntervalSince1970:seconds];
            }
        }
    }
    if (outHandoffDate) {
        id value = entry[LCUpdaterPreUpdateBackupHandoffDateIndexKey];
        if ([value isKindOfClass:[NSNumber class]]) {
            double seconds = [(NSNumber *)value doubleValue];
            if (isfinite(seconds) && seconds > 0) {
                *outHandoffDate =
                    [NSDate dateWithTimeIntervalSince1970:seconds];
            }
        }
    }
    if (outUpdateFile) {
        id value = entry[LCUpdaterPreUpdateBackupUpdateFileIndexKey];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0 &&
            [(NSString *)value rangeOfString:@"/"].location ==
                NSNotFound) {
            *outUpdateFile = value;
        }
    }
    return YES;
}

LCUpdaterBackupRetentionAction
LCUpdaterBackupRetentionActionAfterInstall(NSUInteger keepCount,
                                           BOOL installConfirmedSucceeded,
                                           BOOL attributionAmbiguous) {
    if (!installConfirmedSucceeded || attributionAmbiguous) {
        return LCUpdaterBackupRetentionKeepProtected;
    }
    return keepCount == 0
        ? LCUpdaterBackupRetentionDeleteAfterConfirm
        : LCUpdaterBackupRetentionReleaseToPruning;
}

BOOL LCUpdaterPreUpdateBackupDesignationExpired(NSDate *designatedSince,
                                                NSDate *handoffDate,
                                                NSDate *now) {
    if (handoffDate || !now) {
        return NO;
    }
    if (!designatedSince) {
        // Our own designations always record the time; a flag
        // without one is malformed and must not protect forever.
        return YES;
    }
    return [now timeIntervalSinceDate:designatedSince] > 24 * 60 * 60;
}
