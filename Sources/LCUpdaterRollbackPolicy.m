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
NSString * const LCUpdaterPreUpdateBackupDesignationsIndexKey =
    @"preUpdateBackupDesignations";
NSString * const LCUpdaterPreUpdateBackupForBuildIndexKey =
    @"preUpdateBackupForBuild";


void LCUpdaterSplitArchiveVersion(NSString *version,
                                  NSString **outCleanVersion,
                                  NSString **outBuildVersion) {
    if (outCleanVersion) { *outCleanVersion = nil; }
    if (outBuildVersion) { *outBuildVersion = nil; }
    if (![version isKindOfClass:[NSString class]]) {
        return;
    }
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *clean = trimmed;
    NSString *build = nil;
    // Archive versions carry the build as a trailing " (build)"
    // (LCUpdaterArchiveVersionForSourceVersion). Only a final
    // parenthesised group with no nested parens/space inside is a
    // build; anything else is part of the version as written.
    if ([trimmed hasSuffix:@")"]) {
        NSRange open = [trimmed rangeOfString:@" ("
                                      options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *inner = [trimmed substringWithRange:
                NSMakeRange(open.location + 2,
                            trimmed.length - open.location - 3)];
            NSString *innerTrimmed = [inner
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
            if (innerTrimmed.length &&
                [innerTrimmed rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"() \t"]].location == NSNotFound) {
                clean = [trimmed substringToIndex:open.location];
                build = innerTrimmed;
            }
        }
    }
    if (outCleanVersion) { *outCleanVersion = clean; }
    if (outBuildVersion) { *outBuildVersion = build; }
}

@implementation LCUpdaterRollbackArchiveCandidate
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(NSString *)bundleIdentifier
                          version:(NSString *)version
                     modifiedDate:(NSDate *)modifiedDate
                             size:(int64_t)size {
    return [self candidateWithPath:path
                  bundleIdentifier:bundleIdentifier
                           version:version
                      buildVersion:nil
                      modifiedDate:modifiedDate
                              size:size];
}
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(NSString *)bundleIdentifier
                          version:(NSString *)version
                     buildVersion:(NSString *)buildVersion
                     modifiedDate:(NSDate *)modifiedDate
                             size:(int64_t)size {
    LCUpdaterRollbackArchiveCandidate *candidate =
        [[LCUpdaterRollbackArchiveCandidate alloc] init];
    NSString *clean = nil;
    NSString *suffixBuild = nil;
    LCUpdaterSplitArchiveVersion(version, &clean, &suffixBuild);
    candidate.path = path ?: @"";
    candidate.bundleIdentifier = bundleIdentifier;
    candidate.version = clean ?: @"";
    NSString *explicitBuild = [buildVersion
        isKindOfClass:[NSString class]]
        ? [buildVersion stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    candidate.buildVersion =
        explicitBuild.length ? explicitBuild : suffixBuild;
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

BOOL LCUpdaterInstallReplacesInstalledVersionBuild(
    NSString *currentVersion, NSString *currentBuild,
    NSString *targetVersion, NSString *targetBuild) {
    NSString *currentClean = nil;
    NSString *currentSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(currentVersion, &currentClean,
                                 &currentSuffixBuild);
    NSString *targetClean = nil;
    NSString *targetSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(targetVersion, &targetClean,
                                 &targetSuffixBuild);
    if (!currentClean.length || !targetClean.length) {
        return NO;
    }
    NSString *effectiveCurrentBuild =
        LCUpdaterRollbackTrimmed(currentBuild).length
            ? LCUpdaterRollbackTrimmed(currentBuild)
            : currentSuffixBuild;
    NSString *effectiveTargetBuild =
        LCUpdaterRollbackTrimmed(targetBuild).length
            ? LCUpdaterRollbackTrimmed(targetBuild)
            : targetSuffixBuild;
    return !LCUpdaterVersionMatchesInstalled(
        targetClean, effectiveTargetBuild,
        currentClean, effectiveCurrentBuild);
}

BOOL LCUpdaterInstallReplacesInstalledVersion(NSString *currentVersion,
                                              NSString *targetVersion) {
    return LCUpdaterInstallReplacesInstalledVersionBuild(
        currentVersion, nil, targetVersion, nil);
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectPreUpdateBackupWithBuild(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *currentVersion,
    NSString *currentBuild,
    NSString *excludingPath) {
    NSString *currentClean = nil;
    NSString *currentSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(currentVersion, &currentClean,
                                 &currentSuffixBuild);
    if (!currentClean.length) {
        return nil;
    }
    NSString *wantedBuild =
        LCUpdaterRollbackTrimmed(currentBuild).length
            ? LCUpdaterRollbackTrimmed(currentBuild)
            : currentSuffixBuild;
    LCUpdaterRollbackArchiveCandidate *bestExactBuild = nil;
    LCUpdaterRollbackArchiveCandidate *bestUnknownBuild = nil;
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates ?: @[]) {
        if (candidate.path.length == 0 || candidate.size <= 0 ||
            !LCUpdaterRollbackBundleMatches(candidate.bundleIdentifier,
                                            bundleIdentifier) ||
            !LCUpdaterVersionMatchesInstalled(candidate.version, nil,
                                              currentClean, nil)) {
            continue;
        }
        if (excludingPath.length &&
            [candidate.path isEqualToString:excludingPath]) {
            continue;
        }
        NSString *candidateBuild =
            LCUpdaterRollbackTrimmed(candidate.buildVersion);
        if (wantedBuild.length && candidateBuild.length &&
            ![candidateBuild isEqualToString:wantedBuild]) {
            // Same version, different build: not a copy of the
            // installed build, so it cannot restore it.
            continue;
        }
        if (wantedBuild.length &&
            [candidateBuild isEqualToString:wantedBuild]) {
            if (LCUpdaterRollbackCandidateIsNewer(candidate,
                                                  bestExactBuild)) {
                bestExactBuild = candidate;
            }
        } else if (LCUpdaterRollbackCandidateIsNewer(
                       candidate, bestUnknownBuild)) {
            bestUnknownBuild = candidate;
        }
    }
    return bestExactBuild ?: bestUnknownBuild;
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectPreUpdateBackup(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *currentVersion,
    NSString *excludingPath) {
    return LCUpdaterSelectPreUpdateBackupWithBuild(
        candidates, bundleIdentifier, currentVersion, nil,
        excludingPath);
}

BOOL LCUpdaterArchiveVersionBuildIsRollback(NSString *version,
                                            NSString *buildVersion,
                                            NSString *installedVersion,
                                            NSString *installedBuild) {
    NSString *clean = nil;
    NSString *suffixBuild = nil;
    LCUpdaterSplitArchiveVersion(version, &clean, &suffixBuild);
    NSString *installedClean = nil;
    NSString *installedSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(installedVersion, &installedClean,
                                 &installedSuffixBuild);
    if (!clean.length || !installedClean.length ||
        !LCUpdaterVersionsAreComparable(clean, installedClean)) {
        return NO;
    }
    NSString *effectiveBuild =
        LCUpdaterRollbackTrimmed(buildVersion).length
            ? LCUpdaterRollbackTrimmed(buildVersion) : suffixBuild;
    NSString *effectiveInstalledBuild =
        LCUpdaterRollbackTrimmed(installedBuild).length
            ? LCUpdaterRollbackTrimmed(installedBuild)
            : installedSuffixBuild;
    NSComparisonResult cleanOrder = LCUpdaterVersionCompare(
        clean, nil, installedClean, nil);
    if (cleanOrder != NSOrderedSame) {
        return cleanOrder == NSOrderedAscending;
    }
    // Same clean version: only a known, strictly older build is a
    // rollback. Unknown builds cannot prove it.
    if (!effectiveBuild.length || !effectiveInstalledBuild.length) {
        return NO;
    }
    return LCUpdaterVersionCompare(clean, effectiveBuild,
                                   installedClean,
                                   effectiveInstalledBuild) ==
        NSOrderedAscending;
}

BOOL LCUpdaterArchiveVersionIsRollback(NSString *version,
                                       NSString *installedVersion) {
    return LCUpdaterArchiveVersionBuildIsRollback(
        version, nil, installedVersion, nil);
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectRollbackArchiveWithBuild(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuild) {
    LCUpdaterRollbackArchiveCandidate *best = nil;
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates ?: @[]) {
        if (candidate.path.length == 0 || candidate.size <= 0 ||
            !LCUpdaterRollbackBundleMatches(candidate.bundleIdentifier,
                                            bundleIdentifier) ||
            !LCUpdaterArchiveVersionBuildIsRollback(
                candidate.version, candidate.buildVersion,
                installedVersion, installedBuild)) {
            continue;
        }
        if (!best) {
            best = candidate;
            continue;
        }
        NSComparisonResult order = LCUpdaterVersionCompare(
            candidate.version, candidate.buildVersion,
            best.version, best.buildVersion);
        if (order == NSOrderedDescending ||
            (order == NSOrderedSame &&
             LCUpdaterRollbackCandidateIsNewer(candidate, best))) {
            best = candidate;
        }
    }
    return best;
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectRollbackArchive(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *installedVersion) {
    return LCUpdaterSelectRollbackArchiveWithBuild(
        candidates, bundleIdentifier, installedVersion, nil);
}

BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
    NSDictionary *entry,
    NSString **outForVersion,
    NSString **outForBuild,
    NSDate **outDesignatedSince,
    NSDate **outHandoffDate,
    NSString **outUpdateFile,
    NSArray<NSString *> **outDesignations) {
    if (outForVersion) { *outForVersion = nil; }
    if (outForBuild) { *outForBuild = nil; }
    if (outDesignations) { *outDesignations = @[]; }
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
    if (outForBuild) {
        id value = entry[LCUpdaterPreUpdateBackupForBuildIndexKey];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0) {
            *outForBuild = value;
        }
    }
    if (outDesignations) {
        id value = entry[LCUpdaterPreUpdateBackupDesignationsIndexKey];
        if ([value isKindOfClass:[NSArray class]]) {
            NSMutableArray<NSString *> *tokens = [NSMutableArray array];
            for (id token in (NSArray *)value) {
                if ([token isKindOfClass:[NSString class]] &&
                    [(NSString *)token length] > 0 &&
                    [(NSString *)token length] <= 128 &&
                    ![tokens containsObject:token]) {
                    [tokens addObject:token];
                }
                if (tokens.count >= 64) {
                    break;
                }
            }
            *outDesignations = [tokens copy];
        }
    }
    return YES;
}

BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
    NSDictionary *entry,
    NSString **outForVersion,
    NSDate **outDesignatedSince,
    NSDate **outHandoffDate,
    NSString **outUpdateFile) {
    return LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
        entry, outForVersion, NULL, outDesignatedSince,
        outHandoffDate, outUpdateFile, NULL);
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
