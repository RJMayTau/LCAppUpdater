// LCAppUpdater — macOS tests for the Update All batch policy (Jia fork).

#import <Foundation/Foundation.h>
#import "LCUpdaterUpdateAllPolicy.h"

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

static LCUpdaterUpdateAllCandidate *LCCandidate(NSString *bundleID,
                                                BOOL hasUpdate,
                                                BOOL ignored,
                                                BOOL locked,
                                                BOOL allowed) {
    LCUpdaterUpdateAllCandidate *candidate =
        [[LCUpdaterUpdateAllCandidate alloc] init];
    candidate.bundleIdentifier = bundleID;
    candidate.hasUpdate = hasUpdate;
    candidate.ignored = ignored;
    candidate.locked = locked;
    candidate.hasAllowedDownload = allowed;
    return candidate;
}

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // Eligible: update + allowed download, input order kept.
        LCUpdaterUpdateAllPlan *plan = LCUpdaterPlanUpdateAll(@[
            LCCandidate(@"com.a", YES, NO, NO, YES),
            LCCandidate(@"com.b", NO, NO, NO, YES),
            LCCandidate(@"com.c", YES, NO, NO, YES),
        ]);
        failures += LCExpect(
            [plan.eligibleIndexes isEqual:@[@0, @2]],
            @"eligible indexes in input order");
        failures += LCExpect(plan.lockedExcludedCount == 0 &&
                                 plan.ignoredExcludedCount == 0 &&
                                 plan.unavailableExcludedCount == 0,
                             @"no exclusions counted");

        // Ignored, locked-without-download, and unavailable are
        // excluded and counted separately; a locked listing
        // whose download is allowed stays eligible (unlocked).
        plan = LCUpdaterPlanUpdateAll(@[
            LCCandidate(@"com.ignored", YES, YES, NO, YES),
            LCCandidate(@"com.locked", YES, NO, YES, NO),
            LCCandidate(@"com.unlocked", YES, NO, YES, YES),
            LCCandidate(@"com.nolink", YES, NO, NO, NO),
        ]);
        failures += LCExpect(
            [plan.eligibleIndexes isEqual:@[@2]],
            @"locked-but-allowed stays eligible");
        failures += LCExpect(plan.ignoredExcludedCount == 1,
                             @"ignored counted");
        failures += LCExpect(plan.lockedExcludedCount == 1,
                             @"locked excluded counted");
        failures += LCExpect(plan.unavailableExcludedCount == 1,
                             @"unavailable counted");

        // Duplicate bundle IDs (any case) join once; missing
        // bundle ID is unavailable, never eligible.
        plan = LCUpdaterPlanUpdateAll(@[
            LCCandidate(@"Com.Dup", YES, NO, NO, YES),
            LCCandidate(@"com.dup", YES, NO, NO, YES),
            LCCandidate(@"", YES, NO, NO, YES),
            LCCandidate(nil, YES, NO, NO, YES),
        ]);
        failures += LCExpect(
            [plan.eligibleIndexes isEqual:@[@0]],
            @"duplicate bundle joins once");
        failures += LCExpect(plan.unavailableExcludedCount == 2,
                             @"missing bundle counted unavailable");

        // Empty / nil input plans an empty batch.
        failures += LCExpect(
            LCUpdaterPlanUpdateAll(nil).eligibleIndexes.count == 0,
            @"nil candidates empty plan");
        failures += LCExpect(
            LCUpdaterPlanUpdateAll(@[]).eligibleIndexes.count == 0,
            @"empty candidates empty plan");

        // Failure summary: verbatim up to the cap, rest counted,
        // blanks dropped.
        failures += LCExpect(
            [LCUpdaterUpdateAllSummarizeNames(@[@"A", @"B"], 5)
                isEqualToString:@"A, B"],
            @"summary under cap");
        failures += LCExpect(
            [LCUpdaterUpdateAllSummarizeNames(
                 @[@"A", @"B", @"C", @"D", @"E"], 3)
                isEqualToString:@"A, B, C +2"],
            @"summary over cap counts rest");
        failures += LCExpect(
            [LCUpdaterUpdateAllSummarizeNames(@[@"", @"  ", @"A"], 3)
                isEqualToString:@"A"],
            @"summary drops blanks");
        failures += LCExpect(
            [LCUpdaterUpdateAllSummarizeNames(nil, 3) isEqualToString:@""],
            @"summary nil empty");

        // Queue entries need identity + local archive fields.
        failures += LCExpect(
            LCUpdaterUpdateAllQueueEntryIsValid(@{
                @"name": @"A", @"bundleIdentifier": @"com.a",
                @"localPath": @"/tmp/A.ipa", @"to": @"2.0",
                @"url": @"https://example.com/A.ipa"}),
            @"complete queue entry valid");
        failures += LCExpect(
            !LCUpdaterUpdateAllQueueEntryIsValid(@{
                @"name": @"A", @"bundleIdentifier": @"com.a",
                @"to": @"2.0", @"url": @"https://example.com/A.ipa"}),
            @"queue entry without local path invalid");
        failures += LCExpect(
            !LCUpdaterUpdateAllQueueEntryIsValid(nil),
            @"nil queue entry invalid");

        if (failures) {
            fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        printf("All UpdateAll policy tests passed\n");
        return 0;
    }
}
