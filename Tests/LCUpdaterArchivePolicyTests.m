// LCAppUpdater — macOS tests for archive retention, handoff and delete policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterArchivePolicy.h"
#import <errno.h>
#import <sys/stat.h>

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCExpect(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static BOOL LCWriteText(NSString *path, NSString *text) {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent
  withIntermediateDirectories:YES
                   attributes:nil
                        error:nil];
    return [[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:YES];
}

static NSString *LCReadText(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static LCUpdaterArchivePlanEntry *LCEntry(NSString *path, NSString *group, int64_t size) {
    return [LCUpdaterArchivePlanEntry entryWithPath:path groupKey:group size:size];
}

static NSArray<NSString *> *LCPaths(NSArray<LCUpdaterArchivePlanEntry *> *entries) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (LCUpdaterArchivePlanEntry *entry in entries) {
        [paths addObject:entry.path];
    }
    return paths;
}

static int LCExpectPaths(NSString *name,
                         NSArray<LCUpdaterArchivePlanEntry *> *input,
                         NSUInteger keep,
                         int64_t cap,
                         NSSet<NSString *> *protectedPaths,
                         NSString *exceptPath,
                         NSArray<NSString *> *expected) {
    NSArray<LCUpdaterArchivePlanEntry *> *plan = LCUpdaterPlanArchivePruning(
        input, keep, cap, protectedPaths, exceptPath);
    NSArray<NSString *> *actual = LCPaths(plan);
    if (![actual isEqual:expected]) {
        fprintf(stderr, "  expected %s, got %s\n",
                expected.description.UTF8String, actual.description.UTF8String);
        return LCFail(name);
    }
    return LCPass(name);
}

int main(void) {
    int failures = 0;

    // Stored preference normalization and migration compatibility.
    struct { id value; NSUInteger expected; NSString *name; } keepCases[] = {
        { nil, 2, @"missing keep count defaults to 2" },
        { @0, 0, @"0 copies is accepted" },
        { @1, 1, @"1 copy is accepted" },
        { @2, 2, @"2 copies is accepted" },
        { @3, 3, @"3 copies is accepted" },
        { @(-1), 2, @"negative keep count falls back to 2" },
        { @4, 2, @"out-of-range keep count falls back to 2" },
        { @1.5, 2, @"fractional keep count falls back to 2" },
        { @(NAN), 2, @"non-finite keep count falls back to 2" },
        { @(INFINITY), 2, @"infinite keep count falls back to 2" },
        { @(-INFINITY), 2, @"negative infinite keep count falls back to 2" },
        { @NO, 2, @"Boolean false keep count falls back to 2" },
        { @YES, 2, @"Boolean true keep count falls back to 2" },
        { @"0", 2, @"non-number keep count falls back to 2" },
        { @"false", 2, @"numeric string false keep count falls back to 2" },
    };
    for (NSUInteger i = 0; i < sizeof(keepCases) / sizeof(keepCases[0]); i++) {
        NSUInteger actual = LCUpdaterNormalizeAppArchiveKeepCount(keepCases[i].value);
        if (actual != keepCases[i].expected) {
            failures += LCFail(keepCases[i].name);
        } else {
            failures += LCPass(keepCases[i].name);
        }
    }

    struct { id value; BOOL expected; NSString *name; } numericCases[] = {
        { @0, YES, @"numeric zero is a valid finite config number" },
        { @1.5, YES, @"finite fractional config number is valid" },
        { @(-3), YES, @"finite negative config number is valid for range checks" },
        { @NO, NO, @"JSON/Objective-C Boolean false is rejected as numeric config" },
        { @YES, NO, @"JSON/Objective-C Boolean true is rejected as numeric config" },
        { @"false", NO, @"string false is rejected as numeric config" },
        { @"12", NO, @"numeric string is rejected as numeric config" },
        { [NSNull null], NO, @"null is rejected as numeric config" },
        { nil, NO, @"missing numeric config is rejected" },
        { @(NAN), NO, @"NaN is rejected as numeric config" },
        { @(INFINITY), NO, @"positive infinity is rejected as numeric config" },
        { @(-INFINITY), NO, @"negative infinity is rejected as numeric config" },
    };
    for (NSUInteger i = 0; i < sizeof(numericCases) / sizeof(numericCases[0]); i++) {
        BOOL actual = LCUpdaterConfigNumberIsValid(numericCases[i].value);
        failures += LCExpect(actual == numericCases[i].expected, numericCases[i].name);
    }

    NSArray<LCUpdaterArchivePlanEntry *> *twoPerApp = @[
        LCEntry(@"/a/v3.ipa", @"app.a", 100),
        LCEntry(@"/a/v2.ipa", @"app.a", 100),
        LCEntry(@"/a/v1.ipa", @"app.a", 100),
        LCEntry(@"/b/v2.ipa", @"app.b", 100),
        LCEntry(@"/b/v1.ipa", @"app.b", 100),
    ];
    failures += LCExpectPaths(@"keep=0 never prunes per app", twoPerApp, 0, 100000,
                              [NSSet set], nil, @[]);
    failures += LCExpectPaths(@"keep=1 removes older versions per app", twoPerApp, 1, 100000,
                              [NSSet set], nil, @[@"/a/v2.ipa", @"/a/v1.ipa", @"/b/v1.ipa"]);
    failures += LCExpectPaths(@"keep=2 removes only the per-app overflow", twoPerApp, 2, 100000,
                              [NSSet set], nil, @[@"/a/v1.ipa"]);
    failures += LCExpectPaths(@"keep=3 keeps up to three versions", twoPerApp, 3, 100000,
                              [NSSet set], nil, @[]);

    failures += LCExpectPaths(@"just-archived file is never pruned", twoPerApp, 0, 250,
                              [NSSet set], @"/a/v3.ipa",
                              @[@"/b/v1.ipa", @"/b/v2.ipa", @"/a/v1.ipa"]);
    failures += LCExpectPaths(@"protected files are skipped during per-app pruning", twoPerApp, 1, 100000,
                              [NSSet setWithObject:@"/a/v2.ipa"], nil, @[@"/a/v1.ipa", @"/b/v1.ipa"]);
    failures += LCExpectPaths(@"protected files are skipped during global cap pruning", twoPerApp, 0, 250,
                              [NSSet setWithArray:@[@"/a/v1.ipa", @"/b/v1.ipa"]], nil,
                              @[@"/b/v2.ipa", @"/a/v2.ipa", @"/a/v3.ipa"]);
    failures += LCExpectPaths(@"global cap compares by bytes, not entry count", @[
        LCEntry(@"/c.ipa", @"c", 400),
        LCEntry(@"/b.ipa", @"b", 300),
        LCEntry(@"/a.ipa", @"a", 300),
    ], 0, 600, [NSSet set], nil, @[@"/a.ipa", @"/b.ipa"]);
    failures += LCExpectPaths(@"total equal to cap is allowed", @[
        LCEntry(@"/b.ipa", @"b", 300),
        LCEntry(@"/a.ipa", @"a", 300),
    ], 0, 600, [NSSet set], nil, @[]);
    failures += LCExpectPaths(@"keep=0 still enforces the 2 GB-style global cap", @[
        LCEntry(@"/new.ipa", @"a", 60),
        LCEntry(@"/old.ipa", @"a", 60),
    ], 0, 60, [NSSet set], @"/new.ipa", @[@"/old.ipa"]);
    failures += LCExpectPaths(@"empty archive list is safe", @[], 0, 0, [NSSet set], nil, @[]);

    NSDate *handoff = [NSDate dateWithTimeIntervalSince1970:1000];
    NSDate *before = [NSDate dateWithTimeIntervalSince1970:999];
    NSDate *at = [NSDate dateWithTimeIntervalSince1970:1000];
    NSDate *after = [NSDate dateWithTimeIntervalSince1970:1001];

    LCUpdaterInstalledAppMarker *oldMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                      installationDate:before
                                                                                            bundlePath:nil
                                                                                 installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *atMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                     installationDate:at
                                                                                           bundlePath:nil
                                                                                installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *newMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                      installationDate:after
                                                                                            bundlePath:nil
                                                                                 installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *signFailedMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                            installationDate:after
                                                                                                  bundlePath:nil
                                                                                       installationSucceeded:NO];
    LCUpdaterInstalledAppMarker *otherMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.b"
                                                                                        installationDate:after
                                                                                              bundlePath:nil
                                                                                   installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *nilDate = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                 installationDate:nil
                                                                                       bundlePath:nil
                                                                            installationSucceeded:YES];

    if (LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[oldMarker])) {
        failures += LCFail(@"older installation does not confirm handoff");
    } else {
        failures += LCPass(@"older installation does not confirm handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[atMarker])) {
        failures += LCFail(@"installation at handoff timestamp confirms handoff");
    } else {
        failures += LCPass(@"installation at handoff timestamp confirms handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"APP.A", handoff, @[newMarker])) {
        failures += LCFail(@"matching bundle is case-insensitive");
    } else {
        failures += LCPass(@"matching bundle is case-insensitive");
    }
    if (LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[otherMarker])) {
        failures += LCFail(@"other app completion does not confirm handoff");
    } else {
        failures += LCPass(@"other app completion does not confirm handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[nilDate, otherMarker, newMarker])) {
        failures += LCFail(@"valid marker after nil/other markers confirms handoff");
    } else {
        failures += LCPass(@"valid marker after nil/other markers confirms handoff");
    }
    if (LCUpdaterInstallHandoffFinished(nil, handoff, @[otherMarker])) {
        failures += LCFail(@"handoff without bundle ID never confirms an install");
    } else {
        failures += LCPass(@"handoff without bundle ID never confirms an install");
    }
    if (LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[nilDate])) {
        failures += LCFail(@"missing installation date never confirms handoff");
    } else {
        failures += LCPass(@"missing installation date never confirms handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[signFailedMarker])) {
        failures += LCFail(@"finished install releases manual-delete protection even if signing failed");
    } else {
        failures += LCPass(@"finished install releases manual-delete protection even if signing failed");
    }
    if (LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[signFailedMarker])) {
        failures += LCFail(@"signature-failed install is not confirmed successful");
    } else {
        failures += LCPass(@"signature-failed install is not confirmed successful");
    }
    if (!LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[newMarker])) {
        failures += LCFail(@"verified install is confirmed successful");
    } else {
        failures += LCPass(@"verified install is confirmed successful");
    }

    struct {
        BOOL executableExists;
        BOOL signingSkipped;
        BOOL signatureValid;
        BOOL expected;
        NSString *name;
    } usableCases[] = {
        { YES, NO, YES, YES, @"valid signature makes the bundle usable" },
        { YES, NO, NO, NO, @"invalid signature keeps the bundle unconfirmed" },
        { YES, YES, NO, NO, @"untrusted skipped-signing flag does not confirm success" },
        { NO, NO, YES, NO, @"missing executable is never usable" },
        { NO, YES, YES, NO, @"missing executable is not rescued by skipped signing" },
    };
    for (NSUInteger i = 0; i < sizeof(usableCases) / sizeof(usableCases[0]); i++) {
        BOOL actual = LCUpdaterInstalledBundleIsUsable(
            usableCases[i].executableExists,
            usableCases[i].signingSkipped,
            usableCases[i].signatureValid);
        if (actual != usableCases[i].expected) {
            failures += LCFail(usableCases[i].name);
        } else {
            failures += LCPass(usableCases[i].name);
        }
    }

    NSDictionary *forgedSkipMetadata = @{
        @"doUseLCBundleId": @YES,
        @"LCOrignalBundleIdentifier": @"app.a",
        @"dontSign": @YES,
        @"is32bit": @YES,
    };
    NSString *observedForgedIdentity =
        LCUpdaterObservedInstalledBundleIdentifier(@"com.example.other", forgedSkipMetadata);
    LCUpdaterInstalledAppMarker *forgedIdentityMarker =
        [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:observedForgedIdentity ?: @""
                                              installationDate:after
                                                    bundlePath:nil
                                         installationSucceeded:YES];
    failures += LCExpect([observedForgedIdentity isEqualToString:@"com.example.other"] &&
                         !LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[forgedIdentityMarker]),
                         @"LCAppInfo bundle-ID override cannot forge an expected handoff match");
    NSString *observedLegitimateIdentity =
        LCUpdaterObservedInstalledBundleIdentifier(@"app.a", forgedSkipMetadata);
    LCUpdaterInstalledAppMarker *legitimateIdentityMarker =
        [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:observedLegitimateIdentity ?: @""
                                              installationDate:after
                                                    bundlePath:nil
                                         installationSucceeded:YES];
    failures += LCExpect([observedLegitimateIdentity isEqualToString:@"app.a"] &&
                         LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[legitimateIdentityMarker]),
                         @"installed Info.plist identity still matches its expected handoff");

    // An install completion releases manual protection for every handoff
    // whose bundle finished, but keep=0 auto-deletion requires unambiguous
    // attribution: exactly one pending handoff for that bundle and a
    // verified usable installation. Overlapping handoffs for the same bundle
    // retain every archive instead of guessing which one LiveContainer used.
    LCUpdaterPendingHandoffSummary *olderA =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/a/v1.ipa"
                                       bundleIdentifier:@"app.a"
                                            handoffDate:handoff];
    LCUpdaterPendingHandoffSummary *newerA =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/a/v2.ipa"
                                       bundleIdentifier:@"APP.A"
                                            handoffDate:at];
    LCUpdaterPendingHandoffSummary *futureA =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/a/v3.ipa"
                                       bundleIdentifier:@"app.a"
                                            handoffDate:[NSDate dateWithTimeIntervalSince1970:1002]];
    LCUpdaterPendingHandoffSummary *otherB =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/b/v1.ipa"
                                       bundleIdentifier:@"app.b"
                                            handoffDate:handoff];
    LCUpdaterPendingHandoffSummary *missingBundle =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/missing.ipa"
                                       bundleIdentifier:nil
                                            handoffDate:after];
    LCUpdaterInstalledAppMarker *finishedA = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                    installationDate:after
                                                                                          bundlePath:nil
                                                                               installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *finishedB = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.b"
                                                                                    installationDate:after
                                                                                          bundlePath:nil
                                                                               installationSucceeded:YES];
    finishedA.installedVersion = @"1.0";
    finishedB.installedVersion = @"1.0";
    olderA.targetVersion = @"1.0";
    newerA.targetVersion = @"1.0";
    futureA.targetVersion = @"1.0";
    otherB.targetVersion = @"1.0";
    NSArray<LCUpdaterPendingHandoffSummary *> *overlappingPending = @[olderA, newerA, futureA, otherB, missingBundle];
    NSSet<NSString *> *finishedPaths = LCUpdaterFinishedHandoffPaths(overlappingPending, @[finishedA, finishedB]);
    if (![finishedPaths isEqualToSet:[NSSet setWithArray:@[@"/a/v1.ipa", @"/a/v2.ipa", @"/b/v1.ipa"]]]) {
        failures += LCFail(@"finished handoffs release protection by bundle and time");
    } else {
        failures += LCPass(@"finished handoffs release protection by bundle and time");
    }
    NSSet<NSString *> *ambiguousAutoDelete = LCUpdaterAutoDeleteHandoffPaths(overlappingPending, @[finishedA, finishedB]);
    if (![ambiguousAutoDelete isEqualToSet:[NSSet set]]) {
        failures += LCFail(@"bundle-less pending overlap blocks identified auto-delete");
    } else {
        failures += LCPass(@"bundle-less pending overlap blocks identified auto-delete");
    }
    NSArray<LCUpdaterPendingHandoffSummary *> *identifiedOnly = @[olderA, newerA, futureA, otherB];
    NSSet<NSString *> *resolvedAmbiguityAutoDelete =
        LCUpdaterAutoDeleteHandoffPaths(identifiedOnly, @[finishedA, finishedB]);
    if (![resolvedAmbiguityAutoDelete isEqualToSet:[NSSet setWithObject:@"/b/v1.ipa"]]) {
        failures += LCFail(@"identified auto-delete resumes when bundle-less ambiguity is gone");
    } else {
        failures += LCPass(@"identified auto-delete resumes when bundle-less ambiguity is gone");
    }
    NSSet<NSString *> *uniqueAutoDelete = LCUpdaterAutoDeleteHandoffPaths(@[olderA, otherB], @[finishedA, finishedB]);
    if (![uniqueAutoDelete isEqualToSet:[NSSet setWithArray:@[@"/a/v1.ipa", @"/b/v1.ipa"]]]) {
        failures += LCFail(@"unique verified handoff is eligible for auto-delete");
    } else {
        failures += LCPass(@"unique verified handoff is eligible for auto-delete");
    }
    NSSet<NSString *> *failedSignAutoDelete = LCUpdaterAutoDeleteHandoffPaths(@[olderA, otherB], @[signFailedMarker, finishedB]);
    if (![failedSignAutoDelete isEqualToSet:[NSSet setWithObject:@"/b/v1.ipa"]]) {
        failures += LCFail(@"unverified signing blocks keep=0 auto-delete");
    } else {
        failures += LCPass(@"unverified signing blocks keep=0 auto-delete");
    }

    struct { NSUInteger keep; BOOL confirmed; BOOL busy; BOOL expected; NSString *name; } autoDeleteCases[] = {
        { 0, YES, NO, YES, @"keep=0 confirmed idle file auto-deletes" },
        { 0, NO, NO, NO, @"keep=0 failed/cancelled/unconfirmed keeps file" },
        { 0, YES, YES, NO, @"keep=0 busy file is kept for retry" },
        { 1, YES, NO, NO, @"keep=1 confirmed install keeps file" },
        { 2, YES, NO, NO, @"keep=2 confirmed install keeps file" },
        { 3, YES, NO, NO, @"keep=3 confirmed install keeps file" },
    };
    for (NSUInteger i = 0; i < sizeof(autoDeleteCases) / sizeof(autoDeleteCases[0]); i++) {
        BOOL actual = LCUpdaterShouldAutoDeleteAfterInstall(
            autoDeleteCases[i].keep,
            autoDeleteCases[i].confirmed,
            autoDeleteCases[i].busy);
        if (actual != autoDeleteCases[i].expected) {
            failures += LCFail(autoDeleteCases[i].name);
        } else {
            failures += LCPass(autoDeleteCases[i].name);
        }
    }

    // Deletion error classification, including wrapped POSIX errors.
    NSError *enoent = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil];
    NSError *ebusy = [NSError errorWithDomain:NSPOSIXErrorDomain code:EBUSY userInfo:nil];
    NSError *eacces = [NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:nil];
    NSError *erofs = [NSError errorWithDomain:NSPOSIXErrorDomain code:EROFS userInfo:nil];
    NSError *cocoaMissing = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
    NSError *cocoaPermission = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:nil];
    NSError *cocoaLocked = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileLockingError userInfo:nil];
    NSError *wrappedBusy = [NSError errorWithDomain:NSCocoaErrorDomain
                                                code:NSFileWriteUnknownError
                                            userInfo:@{NSUnderlyingErrorKey: ebusy}];
    NSError *other = [NSError errorWithDomain:@"Test" code:1 userInfo:nil];
    struct { NSError *error; LCUpdaterArchiveDeleteFailure expected; NSString *name; } errorCases[] = {
        { enoent, LCUpdaterArchiveDeleteFailureNotFound, @"ENOENT is not-found" },
        { ebusy, LCUpdaterArchiveDeleteFailureBusy, @"EBUSY is busy" },
        { eacces, LCUpdaterArchiveDeleteFailurePermissionDenied, @"EACCES is permission denied" },
        { erofs, LCUpdaterArchiveDeleteFailurePermissionDenied, @"EROFS is permission denied" },
        { cocoaMissing, LCUpdaterArchiveDeleteFailureNotFound, @"Cocoa missing-file error is not-found" },
        { cocoaPermission, LCUpdaterArchiveDeleteFailurePermissionDenied, @"Cocoa permission error is permission denied" },
        { cocoaLocked, LCUpdaterArchiveDeleteFailureBusy, @"Cocoa locking error is busy" },
        { wrappedBusy, LCUpdaterArchiveDeleteFailureBusy, @"wrapped POSIX EBUSY is busy" },
        { other, LCUpdaterArchiveDeleteFailureOther, @"unknown errors stay generic" },
        { nil, LCUpdaterArchiveDeleteFailureOther, @"nil errors stay generic" },
    };
    for (NSUInteger i = 0; i < sizeof(errorCases) / sizeof(errorCases[0]); i++) {
        LCUpdaterArchiveDeleteFailure actual = LCUpdaterClassifyArchiveDeleteError(errorCases[i].error);
        if (actual != errorCases[i].expected) {
            failures += LCFail(errorCases[i].name);
        } else {
            failures += LCPass(errorCases[i].name);
        }
    }

    // Archive containment uses a canonical root and rejects symlinks below
    // it. Deletion revalidates the complete path via directory descriptors and
    // unlinks only a regular file, leaving outside sentinels untouched.
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcappupdater-archive-policy-%@", NSUUID.UUID.UUIDString]];
    NSString *archiveRoot = [tempRoot stringByAppendingPathComponent:@"LCAppUpdaterDownloads"];
    NSString *outsideRoot = [tempRoot stringByAppendingPathComponent:@"Outside"];
    [fm createDirectoryAtPath:archiveRoot withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:outsideRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *regularArchive = [archiveRoot stringByAppendingPathComponent:@"App_12345678_1.0.ipa"];
    NSString *nestedArchive = [archiveRoot stringByAppendingPathComponent:@"Safe/Nested.ipa"];
    LCWriteText(regularArchive, @"regular-ipa");
    LCWriteText(nestedArchive, @"nested-ipa");
    failures += LCExpect(LCUpdaterPathIsContainedInDirectory(regularArchive, archiveRoot, YES) &&
                         LCUpdaterPathIsContainedInDirectory(nestedArchive, archiveRoot, YES) &&
                         !LCUpdaterPathIsContainedInDirectory(archiveRoot, archiveRoot, YES) &&
                         !LCUpdaterPathIsContainedInDirectory([tempRoot stringByAppendingPathComponent:@"Missing.ipa"],
                                                              archiveRoot, YES),
                         @"archive containment accepts regular descendants and rejects root/missing paths");

    NSString *outsideSentinel = [outsideRoot stringByAppendingPathComponent:@"Sentinel.ipa"];
    LCWriteText(outsideSentinel, @"keep-outside");
    NSString *ancestorLink = [archiveRoot stringByAppendingPathComponent:@"LinkedDir"];
    [fm createSymbolicLinkAtPath:ancestorLink withDestinationPath:outsideRoot error:nil];
    NSString *throughAncestor = [ancestorLink stringByAppendingPathComponent:@"Sentinel.ipa"];
    NSError *removeError = nil;
    BOOL refusedAncestor = !LCUpdaterPathIsContainedInDirectory(throughAncestor, archiveRoot, YES) &&
        !LCUpdaterRemoveContainedRegularFile(throughAncestor, archiveRoot, &removeError) &&
        [LCReadText(outsideSentinel) isEqualToString:@"keep-outside"];
    failures += LCExpect(refusedAncestor,
                         @"archive containment/removal rejects symlinked ancestor without deleting outside file");

    NSString *finalLink = [archiveRoot stringByAppendingPathComponent:@"FinalLink.ipa"];
    [fm createSymbolicLinkAtPath:finalLink withDestinationPath:outsideSentinel error:nil];
    removeError = nil;
    BOOL refusedFinalLink = !LCUpdaterPathIsContainedInDirectory(finalLink, archiveRoot, YES) &&
        !LCUpdaterRemoveContainedRegularFile(finalLink, archiveRoot, &removeError) &&
        [LCReadText(outsideSentinel) isEqualToString:@"keep-outside"];
    failures += LCExpect(refusedFinalLink,
                         @"archive containment/removal rejects a symlinked final file");

    NSString *regularDir = [archiveRoot stringByAppendingPathComponent:@"RegularDir"];
    NSString *insideRegularDir = [regularDir stringByAppendingPathComponent:@"child.ipa"];
    LCWriteText(insideRegularDir, @"child");
    removeError = nil;
    failures += LCExpect(!LCUpdaterRemoveContainedRegularFile(regularDir, archiveRoot, &removeError) &&
                         [LCReadText(insideRegularDir) isEqualToString:@"child"],
                         @"archive removal refuses directories instead of recursively deleting them");

    removeError = nil;
    BOOL removedRegular = LCUpdaterRemoveContainedRegularFile(regularArchive, archiveRoot, &removeError);
    removeError = nil;
    BOOL removedMissing = LCUpdaterRemoveContainedRegularFile(regularArchive, archiveRoot, &removeError);
    failures += LCExpect(removedRegular && !removedMissing &&
                         LCUpdaterClassifyArchiveDeleteError(removeError) == LCUpdaterArchiveDeleteFailureNotFound,
                         @"archive removal deletes a regular file and reports missing retries as ENOENT");

    NSDictionary *validRecord = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSString *parsedPath = nil;
    NSString *parsedBundle = nil;
    NSDate *parsedDate = nil;
    BOOL parsedValid = LCUpdaterParseInstallHandoffRecord(validRecord, archiveRoot,
                                                         &parsedPath, &parsedBundle, &parsedDate);
    failures += LCExpect(parsedValid &&
                         [parsedPath isEqualToString:nestedArchive.stringByStandardizingPath] &&
                         [parsedBundle isEqualToString:@"app.example"] &&
                         (NSInteger)[parsedDate timeIntervalSince1970] == 1000,
                         @"valid handoff record parses with normalized path/identity/date");

    NSDictionary *tamperedOutside = @{
        @"path": outsideSentinel,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSDictionary *tamperedSymlink = @{
        @"path": throughAncestor,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSDictionary *tamperedBooleanDate = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @YES,
        @"completed": @YES,
    };
    NSDictionary *tamperedNonFiniteDate = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @(NAN),
        @"completed": @YES,
    };
    NSDictionary *tamperedBundleType = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @42,
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSDictionary *tamperedDirectory = @{
        @"path": regularDir,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    failures += LCExpect(!LCUpdaterParseInstallHandoffRecord(tamperedOutside, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedSymlink, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedBooleanDate, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedNonFiniteDate, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedBundleType, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedDirectory, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(@"not-a-dictionary", archiveRoot, NULL, NULL, NULL),
                         @"restored handoffs reject outside/symlink paths, nonregular targets, and tampered fields");

    NSString *parsedApp = nil;
    NSString *parsedVersion = nil;
    LCUpdaterParseArchiveFileName(
        @"origin_My_App_1.2.3_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"My_App"] &&
                         [parsedVersion isEqualToString:@"1.2.3"],
                         @"origin slot filename parses app/version without the digest");
    LCUpdaterParseArchiveFileName(
        @"origin_App_2.0_123_0123456789abcdef0123456789abcdef.tipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"App"] &&
                         [parsedVersion isEqualToString:@"2.0_123"],
                         @"origin slot filename keeps underscored version suffix");
    LCUpdaterParseArchiveFileName(
        @"origin_My_App_2.0_beta_123_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"My_App"] &&
                         [parsedVersion isEqualToString:@"2.0_beta_123"],
                         @"origin slot filename keeps app and version underscores");
    LCUpdaterParseArchiveFileName(
        @"origin_App_1.0_deadbeef_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"App"] &&
                         [parsedVersion isEqualToString:@"1.0_deadbeef"],
                         @"origin slot filename keeps hex-like version suffix");
    LCUpdaterParseArchiveFileName(
        @"origin_App_1.2_3.4_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"App"] &&
                         [parsedVersion isEqualToString:@"1.2_3.4"],
                         @"origin slot filename keeps repeated dotted version suffix");
    LCUpdaterParseArchiveFileName(@"Legacy_12345678_8.0.60_123.ipa",
                                  &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"Legacy"] &&
                         [parsedVersion isEqualToString:@"8.0.60_123"],
                         @"legacy hash filename still parses");
    LCUpdaterParseArchiveFileName(@"Plain_1.0.ipa", &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"Plain"] &&
                         [parsedVersion isEqualToString:@"1.0"],
                         @"plain legacy filename still parses");

    // --- B3: marker target version/build attribution.
    failures += LCExpect(
        LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                            @"1.3.0", @"50") &&
        !LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                             @"1.3.0", @"49") &&
        !LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                             @"1.2.0", @"50") &&
        !LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                             @"1.3.0", nil) &&
        LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", nil,
                                            @"1.3.0", @"49") &&
        !LCUpdaterMarkerMatchesTargetVersion(nil, nil,
                                            @"9.9", @"1"),
        @"marker matches target version and build exactly");
    // Finished/auto-delete require target match when recorded.
    {
        NSDate *handoffDate =
            [NSDate dateWithTimeIntervalSince1970:2000];
        LCUpdaterPendingHandoffSummary *summary =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/update.ipa"
               bundleIdentifier:@"app.a"
                    handoffDate:handoffDate];
        summary.targetVersion = @"1.3.0";
        summary.targetBuild = @"50";
        LCUpdaterInstalledAppMarker *wrongBuild =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.a"
                          installationDate:
                              [NSDate dateWithTimeIntervalSince1970:3000]
                                bundlePath:@"/apps/a.app"
                     installationSucceeded:YES];
        wrongBuild.installedVersion = @"1.3.0";
        wrongBuild.installedBuild = @"49";
        // Strict actual target: a different installed build
        // (cancelled handoff + other-route install) must not
        // finish/auto-delete this archive.
        failures += LCExpect(
            ![LCUpdaterFinishedHandoffPaths(@[summary],
                                           @[wrongBuild])
                containsObject:@"/a/update.ipa"] &&
            ![LCUpdaterAutoDeleteHandoffPaths(@[summary],
                                             @[wrongBuild])
                containsObject:@"/a/update.ipa"],
            @"wrong actual build never finishes/deletes");
        // No actual target recorded: fail closed.
        summary.targetVersion = nil;
        summary.targetBuild = nil;
        wrongBuild.installedBuild = @"50";
        failures += LCExpect(
            ![LCUpdaterFinishedHandoffPaths(@[summary],
                                           @[wrongBuild])
                containsObject:@"/a/update.ipa"] &&
            ![LCUpdaterAutoDeleteHandoffPaths(@[summary],
                                             @[wrongBuild])
                containsObject:@"/a/update.ipa"],
            @"legacy no-actual-target fail-closed");
        summary.targetVersion = @"1.3.0";
        summary.targetBuild = @"50";
        wrongBuild.installedBuild = @"50";
        failures += LCExpect(
            [LCUpdaterAutoDeleteHandoffPaths(@[summary],
                                             @[wrongBuild])
                containsObject:@"/a/update.ipa"],
            @"exact target marker auto-deletes");
    }
    // --- D7: unchanged fd delete.
    {
        NSString *root = [tempRoot
            stringByAppendingPathComponent:@"unchanged"];
        NSString *file = [root stringByAppendingPathComponent:@"f.bin"];
        LCWriteText(file, @"hello");
        struct stat st;
        memset(&st, 0, sizeof(st));
        lstat(file.fileSystemRepresentation, &st);
        failures += LCExpect(
            !LCUpdaterRemoveContainedRegularFileIfUnchanged(
                file, root, (uint64_t)st.st_ino + 1, 5,
                (int64_t)st.st_mtimespec.tv_sec,
                (int64_t)st.st_mtimespec.tv_nsec, nil) &&
            [fm fileExistsAtPath:file],
            @"changed inode kept by unchanged delete");
        failures += LCExpect(
            LCUpdaterRemoveContainedRegularFileIfUnchanged(
                file, root, (uint64_t)st.st_ino, 5,
                (int64_t)st.st_mtimespec.tv_sec,
                (int64_t)st.st_mtimespec.tv_nsec, nil) &&
            ![fm fileExistsAtPath:file],
            @"unchanged file deleted by fd");
        NSString *outside = [tempRoot
            stringByAppendingPathComponent:@"outside.bin"];
        LCWriteText(outside, @"secret");
        NSString *link = [root stringByAppendingPathComponent:@"link.bin"];
        [fm createSymbolicLinkAtPath:link
                 withDestinationPath:outside error:nil];
        struct stat linkStat;
        memset(&linkStat, 0, sizeof(linkStat));
        lstat(link.fileSystemRepresentation, &linkStat);
        failures += LCExpect(
            !LCUpdaterRemoveContainedRegularFileIfUnchanged(
                link, root, (uint64_t)linkStat.st_ino,
                (int64_t)linkStat.st_size,
                (int64_t)linkStat.st_mtimespec.tv_sec,
                (int64_t)linkStat.st_mtimespec.tv_nsec, nil) &&
            [fm fileExistsAtPath:outside],
            @"symlink escape never deletes outside file");
        // Single-file root (translation cache shape).
        NSString *single = [tempRoot
            stringByAppendingPathComponent:@"single.json"];
        LCWriteText(single, @"{}");
        memset(&st, 0, sizeof(st));
        lstat(single.fileSystemRepresentation, &st);
        failures += LCExpect(
            LCUpdaterRemoveContainedRegularFileIfUnchanged(
                single, single, (uint64_t)st.st_ino, 2,
                (int64_t)st.st_mtimespec.tv_sec,
                (int64_t)st.st_mtimespec.tv_nsec, nil),
            @"single-file root unchanged delete");
    }

    [fm removeItemAtPath:tempRoot error:nil];

    return failures == 0 ? 0 : 1;
}
