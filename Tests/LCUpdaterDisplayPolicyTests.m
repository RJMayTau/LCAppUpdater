// LCAppUpdater — macOS tests for floating-button page visibility policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterDisplayPolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

int main(void) {
    int failures = 0;

    struct { id value; LCUpdaterFloatingPageMode expected; NSString *name; } parseCases[] = {
        { nil, LCUpdaterFloatingPageModeAppsOnly, @"missing page mode defaults to Apps only" },
        { @"apps", LCUpdaterFloatingPageModeAppsOnly, @"apps page mode is accepted" },
        { @"sources", LCUpdaterFloatingPageModeSourcesOnly, @"sources page mode is accepted" },
        { @"both", LCUpdaterFloatingPageModeBoth, @"both page mode is accepted" },
        { @"unknown", LCUpdaterFloatingPageModeAppsOnly, @"unknown page mode falls back to Apps only" },
        { @(2), LCUpdaterFloatingPageModeAppsOnly, @"non-string stored value falls back to Apps only" },
    };
    for (NSUInteger i = 0; i < sizeof(parseCases) / sizeof(parseCases[0]); i++) {
        LCUpdaterFloatingPageMode actual = LCUpdaterFloatingPageModeFromStoredValue(parseCases[i].value);
        if (actual != parseCases[i].expected) {
            failures += LCFail(parseCases[i].name);
        } else {
            failures += LCPass(parseCases[i].name);
        }
    }

    if (![LCUpdaterFloatingPageModeStoredValue(LCUpdaterFloatingPageModeAppsOnly) isEqualToString:@"apps"] ||
        ![LCUpdaterFloatingPageModeStoredValue(LCUpdaterFloatingPageModeSourcesOnly) isEqualToString:@"sources"] ||
        ![LCUpdaterFloatingPageModeStoredValue(LCUpdaterFloatingPageModeBoth) isEqualToString:@"both"] ||
        ![LCUpdaterFloatingPageModeStoredValue((LCUpdaterFloatingPageMode)99) isEqualToString:@"apps"]) {
        failures += LCFail(@"stored values round-trip and normalize unknowns");
    } else {
        failures += LCPass(@"stored values round-trip and normalize unknowns");
    }

    struct {
        LCUpdaterFloatingPageMode mode;
        LCUpdaterHostPageKind page;
        BOOL sourcesAvailable;
        BOOL expected;
        NSString *name;
    } visibilityCases[] = {
        { LCUpdaterFloatingPageModeAppsOnly, LCUpdaterHostPageKindApps, YES, YES,
          @"Apps-only shows on Apps page" },
        { LCUpdaterFloatingPageModeAppsOnly, LCUpdaterHostPageKindSources, YES, NO,
          @"Apps-only hides on Sources page" },
        { LCUpdaterFloatingPageModeAppsOnly, LCUpdaterHostPageKindOther, YES, NO,
          @"Apps-only hides on other pages" },
        { LCUpdaterFloatingPageModeSourcesOnly, LCUpdaterHostPageKindSources, YES, YES,
          @"Sources-only shows on Sources page" },
        { LCUpdaterFloatingPageModeSourcesOnly, LCUpdaterHostPageKindApps, YES, NO,
          @"Sources-only hides on Apps page when Sources exists" },
        { LCUpdaterFloatingPageModeSourcesOnly, LCUpdaterHostPageKindApps, NO, YES,
          @"Sources-only falls back to Apps when Sources is unavailable" },
        { LCUpdaterFloatingPageModeSourcesOnly, LCUpdaterHostPageKindOther, NO, NO,
          @"Sources-only fallback never shows on other pages" },
        { LCUpdaterFloatingPageModeBoth, LCUpdaterHostPageKindApps, YES, YES,
          @"Both shows on Apps page" },
        { LCUpdaterFloatingPageModeBoth, LCUpdaterHostPageKindSources, YES, YES,
          @"Both shows on Sources page" },
        { LCUpdaterFloatingPageModeBoth, LCUpdaterHostPageKindOther, YES, NO,
          @"Both hides on other pages" },
        { (LCUpdaterFloatingPageMode)99, LCUpdaterHostPageKindApps, YES, YES,
          @"unknown page mode behaves as Apps only" },
    };
    for (NSUInteger i = 0; i < sizeof(visibilityCases) / sizeof(visibilityCases[0]); i++) {
        BOOL actual = LCUpdaterFloatingPageShouldShow(
            visibilityCases[i].mode,
            visibilityCases[i].page,
            visibilityCases[i].sourcesAvailable);
        if (actual != visibilityCases[i].expected) {
            failures += LCFail(visibilityCases[i].name);
        } else {
            failures += LCPass(visibilityCases[i].name);
        }
    }


    struct { id value; BOOL expected; NSString *name; } nativeCases[] = {
        { nil, NO, @"native tab defaults off" },
        { @YES, YES, @"native tab stored on is accepted" },
        { @NO, NO, @"native tab stored off is accepted" },
        { @"yes", NO, @"native tab non-number falls back off" },
    };
    for (NSUInteger i = 0; i < sizeof(nativeCases) / sizeof(nativeCases[0]); i++) {
        failures += LCUpdaterNativeTabEnabledFromStoredValue(nativeCases[i].value) == nativeCases[i].expected
            ? LCPass(nativeCases[i].name) : LCFail(nativeCases[i].name);
    }
    struct { BOOL enabled; BOOL present; NSUInteger host; LCUpdaterNativeTabAction expected; NSString *name; } reconcileCases[] = {
        { NO, NO, 4, LCUpdaterNativeTabActionNone, @"native tab off and absent is a no-op" },
        { NO, YES, 4, LCUpdaterNativeTabActionRemove, @"native tab off removes the extra tab" },
        { YES, NO, 4, LCUpdaterNativeTabActionAdd, @"native tab on adds a fifth tab" },
        { YES, NO, 2, LCUpdaterNativeTabActionAdd, @"native tab on adds to a two-tab host" },
        { YES, YES, 4, LCUpdaterNativeTabActionNone, @"native tab present is not duplicated" },
        { YES, NO, 0, LCUpdaterNativeTabActionNone, @"native tab waits for a host tab bar" },
        { YES, NO, 5, LCUpdaterNativeTabActionNone, @"native tab never becomes a hidden sixth tab" },
        { YES, YES, 5, LCUpdaterNativeTabActionRemove, @"host growing to five removes our tab instead of orphaning it" },
        { YES, YES, 6, LCUpdaterNativeTabActionRemove, @"host beyond five still removes our tab" },
    };
    for (NSUInteger i = 0; i < sizeof(reconcileCases) / sizeof(reconcileCases[0]); i++) {
        failures += LCUpdaterNativeTabReconcileAction(reconcileCases[i].enabled, reconcileCases[i].present, reconcileCases[i].host) == reconcileCases[i].expected
            ? LCPass(reconcileCases[i].name) : LCFail(reconcileCases[i].name);
    }
    failures += LCUpdaterNativeTabRestoreIndex(2, 4) == 2 ? LCPass(@"native tab removal restores previous host tab") : LCFail(@"native tab removal restores previous host tab");
    failures += LCUpdaterNativeTabRestoreIndex(9, 4) == 3 ? LCPass(@"native tab restore index clamps") : LCFail(@"native tab restore index clamps");
    failures += LCUpdaterNativeTabRestoreIndex(-1, 4) == 0 ? LCPass(@"native tab restore index defaults first") : LCFail(@"native tab restore index defaults first");
    failures += LCUpdaterNativeTabRestoreIndex(2, 0) == 0 ? LCPass(@"native tab restore index handles empty host") : LCFail(@"native tab restore index handles empty host");
    failures += LCUpdaterNativeTabShouldReassertSelection(YES, YES, YES, NO, 0.2) ? LCPass(@"native tab selection reasserts after SwiftUI reset") : LCFail(@"native tab selection reasserts after SwiftUI reset");
    failures += LCUpdaterNativeTabShouldReassertSelection(YES, YES, YES, NO, 1.5) ? LCPass(@"native tab desire still fresh at window edge") : LCFail(@"native tab desire still fresh at window edge");
    failures += !LCUpdaterNativeTabShouldReassertSelection(YES, YES, YES, NO, 1.6) ? LCPass(@"expired desire lets programmatic switch win") : LCFail(@"expired desire lets programmatic switch win");
    failures += !LCUpdaterNativeTabShouldReassertSelection(YES, YES, YES, NO, 3600) ? LCPass(@"stale desire never reasserts") : LCFail(@"stale desire never reasserts");
    failures += !LCUpdaterNativeTabShouldReassertSelection(YES, YES, YES, NO, -1) ? LCPass(@"future desire timestamp does not reassert") : LCFail(@"future desire timestamp does not reassert");
    failures += !LCUpdaterNativeTabShouldReassertSelection(YES, YES, YES, YES, 0.2) ? LCPass(@"native tab selection already selected needs no reassert") : LCFail(@"native tab selection already selected needs no reassert");
    failures += !LCUpdaterNativeTabShouldReassertSelection(YES, YES, NO, NO, 0.2) ? LCPass(@"native tab untapped selection is not forced") : LCFail(@"native tab untapped selection is not forced");
    failures += !LCUpdaterNativeTabShouldReassertSelection(NO, YES, YES, NO, 0.2) ? LCPass(@"native tab off never reasserts") : LCFail(@"native tab off never reasserts");

    failures += LCUpdaterNativeTabHostCandidateScore(0,4,4,NO,NO,YES,0) < LCUpdaterNativeTabHostCandidateScore(0,4,4,YES,NO,NO,0) ? LCPass(@"stale ours below structural fallback") : LCFail(@"stale ours below structural fallback");
    failures += LCUpdaterNativeTabHostCandidateScore(4,4,4,NO,NO,NO,0) < LCUpdaterNativeTabHostCandidateScore(0,4,4,YES,NO,NO,0) ? LCPass(@"nonstructural identified below structural fallback") : LCFail(@"nonstructural identified below structural fallback");
    failures += !LCUpdaterNativeTabStripBreakerTripped(@[], 100) ? LCPass(@"strip breaker quiet with no strips") : LCFail(@"strip breaker quiet with no strips");
    failures += !LCUpdaterNativeTabStripBreakerTripped(@[@97, @98, @99], 100) ? LCPass(@"three strips in window do not trip breaker") : LCFail(@"three strips in window do not trip breaker");
    failures += !LCUpdaterNativeTabStripBreakerTripped(@[@97, @98, @99, @100], 100) ? LCPass(@"four strips in window do not trip breaker") : LCFail(@"four strips in window do not trip breaker");
    failures += LCUpdaterNativeTabStripBreakerTripped(@[@93,@94,@95,@96,@97,@98,@99,@100], 100) ? LCPass(@"eight strips in window trip breaker") : LCFail(@"eight strips in window trip breaker");
    failures += !LCUpdaterNativeTabStripBreakerTripped(@[@80,@82,@84,@86,@88,@89,@100,@100], 100) ? LCPass(@"strips spread beyond window do not trip breaker") : LCFail(@"strips spread beyond window do not trip breaker");
    failures += LCUpdaterNativeTabStripBreakerTripped(@[@90,@95,@96,@97,@98,@99,@100,@100], 100) ? LCPass(@"strip at window edge still counts") : LCFail(@"strip at window edge still counts");
    failures += !LCUpdaterNativeTabStripBreakerTripped(@[@101,@102,@103,@104,@105,@106,@107,@108], 100) ? LCPass(@"future strip timestamps do not trip breaker") : LCFail(@"future strip timestamps do not trip breaker");

    failures += LCUpdaterNativeTabTitleIsKnown(@"Sources") ? LCPass(@"english sources title known") : LCFail(@"english sources title known");
    failures += LCUpdaterNativeTabTitleIsKnown(@"\u6e90") ? LCPass(@"chinese sources title known") : LCFail(@"chinese sources title known");
    failures += LCUpdaterNativeTabTitleIsKnown(@"App") ? LCPass(@"app title known") : LCFail(@"app title known");
    failures += LCUpdaterNativeTabTitleIsKnown(@"\u6a21\u5757") ? LCPass(@"chinese tweaks title known") : LCFail(@"chinese tweaks title known");
    failures += LCUpdaterNativeTabTitleIsKnown(@"\u8bbe\u7f6e") ? LCPass(@"chinese settings title known") : LCFail(@"chinese settings title known");
    failures += !LCUpdaterNativeTabTitleIsKnown(@"Update") ? LCPass(@"own tab title not host-known") : LCFail(@"own tab title not host-known");
    failures += !LCUpdaterNativeTabTitleIsKnown(nil) ? LCPass(@"nil title not host-known") : LCFail(@"nil title not host-known");
    failures += !LCUpdaterNativeTabTitleIsKnown(@"") ? LCPass(@"empty title not host-known") : LCFail(@"empty title not host-known");
    failures += LCUpdaterNativeTabTitleIsKnown(@" Sources ") ? LCPass(@"padded sources title known") : LCFail(@"padded sources title known");
    failures += LCUpdaterNativeTabTitleIsKnown(@"SETTINGS") ? LCPass(@"uppercase settings title known") : LCFail(@"uppercase settings title known");
    failures += LCUpdaterNativeTabTitleIsKnown(@"\tApp\n") ? LCPass(@"tab/newline padded app title known") : LCFail(@"tab/newline padded app title known");
    failures += !LCUpdaterNativeTabTitleIsKnown(@"   ") ? LCPass(@"whitespace-only title not host-known") : LCFail(@"whitespace-only title not host-known");
    failures += !LCUpdaterNativeTabTitleIsKnown(@"Sourcesx") ? LCPass(@"near-miss title not host-known") : LCFail(@"near-miss title not host-known");

    failures += LCUpdaterNativeTabKnownTopLevelTabCount(@[@[@"Sources", @"Settings", @"Apps"]]) == 1 ? LCPass(@"one top-level tab counts once however many known titles") : LCFail(@"one top-level tab counts once however many known titles");
    failures += LCUpdaterNativeTabKnownTopLevelTabCount(@[@[@"Sources"], @[@"Settings"], @[@"Update"]]) == 2 ? LCPass(@"two known top-level tabs count two") : LCFail(@"two known top-level tabs count two");
    failures += LCUpdaterNativeTabKnownTopLevelTabCount(@[@[], @[@"Nope"], @[@" \u6e90 "]]) == 1 ? LCPass(@"empty and unknown top-level tabs do not count") : LCFail(@"empty and unknown top-level tabs do not count");
    failures += LCUpdaterNativeTabKnownTopLevelTabCount(nil) == 0 ? LCPass(@"nil top-level titles count zero") : LCFail(@"nil top-level titles count zero");
    failures += LCUpdaterNativeTabKnownTopLevelTabCount(@[@[@(1)], @"Sources"]) == 0 ? LCPass(@"non-string titles and groups are ignored") : LCFail(@"non-string titles and groups are ignored");

    failures += LCUpdaterNativeTabBreakerRetryDelay(0) == 0 ? LCPass(@"no trip no retry delay") : LCFail(@"no trip no retry delay");
    failures += LCUpdaterNativeTabBreakerRetryDelay(1) == 30 ? LCPass(@"first trip retries in 30s") : LCFail(@"first trip retries in 30s");
    failures += LCUpdaterNativeTabBreakerRetryDelay(2) == 60 ? LCPass(@"second trip retries in 60s") : LCFail(@"second trip retries in 60s");
    failures += LCUpdaterNativeTabBreakerRetryDelay(3) == 120 ? LCPass(@"third trip retries in 120s") : LCFail(@"third trip retries in 120s");
    failures += LCUpdaterNativeTabBreakerRetryDelay(4) == 240 ? LCPass(@"fourth trip retries in 240s") : LCFail(@"fourth trip retries in 240s");
    failures += LCUpdaterNativeTabBreakerRetryDelay(9) == 240 ? LCPass(@"retry delay capped at 240s") : LCFail(@"retry delay capped at 240s");

    {
        NSMutableArray *storm = [NSMutableArray array];
        for (int i = 0; i < 59; i++) { [storm addObject:@100]; }
        failures += !LCUpdaterNativeTabRebuildStormTripped(storm, 100) ? LCPass(@"59 rebuilds in window do not trip storm breaker") : LCFail(@"59 rebuilds in window do not trip storm breaker");
        [storm addObject:@100];
        failures += LCUpdaterNativeTabRebuildStormTripped(storm, 100) ? LCPass(@"60 rebuilds in window trip storm breaker") : LCFail(@"60 rebuilds in window trip storm breaker");
        failures += !LCUpdaterNativeTabRebuildStormTripped(storm, 111) ? LCPass(@"rebuild storm ages out of window") : LCFail(@"rebuild storm ages out of window");
        failures += !LCUpdaterNativeTabRebuildStormTripped(@[@97,@98,@99,@100], 100) ? LCPass(@"normal host refreshes never trip storm breaker") : LCFail(@"normal host refreshes never trip storm breaker");
    }
    failures += LCUpdaterNativeTabFirstAdoptionAllowed(4, 0, 5) ? LCPass(@"four-tab bar first-adopts at any depth") : LCFail(@"four-tab bar first-adopts at any depth");
    failures += LCUpdaterNativeTabFirstAdoptionAllowed(3, 2, 5) ? LCPass(@"title evidence first-adopts at any depth") : LCFail(@"title evidence first-adopts at any depth");
    failures += LCUpdaterNativeTabFirstAdoptionAllowed(2, 0, 0) ? LCPass(@"root two-tab unreadable host first-adopts") : LCFail(@"root two-tab unreadable host first-adopts");
    failures += LCUpdaterNativeTabFirstAdoptionAllowed(3, 0, 1) ? LCPass(@"direct-child three-tab unreadable host first-adopts") : LCFail(@"direct-child three-tab unreadable host first-adopts");
    failures += !LCUpdaterNativeTabFirstAdoptionAllowed(3, 0, 2) ? LCPass(@"deep embedded unreadable bar waits for sync") : LCFail(@"deep embedded unreadable bar waits for sync");
    failures += !LCUpdaterNativeTabFirstAdoptionAllowed(2, 1, 4) ? LCPass(@"deep bar with one known title waits for sync") : LCFail(@"deep bar with one known title waits for sync");

    // Host candidate scoring: known titles outrank the structural
    // fallback, shallow beats deep, invalid shapes never qualify.
    failures += LCUpdaterNativeTabHostCandidateScore(0, 4, 4, YES, NO, NO, 3) >= 0 ? LCPass(@"structural fallback accepts known-zero four-tab host") : LCFail(@"structural fallback accepts known-zero four-tab host");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 2, 2, YES, NO, NO, 3) >= 0 ? LCPass(@"structural fallback accepts two-tab host") : LCFail(@"structural fallback accepts two-tab host");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 4, 0, YES, NO, NO, 3) < 0 ? LCPass(@"structural fallback needs tab-bar items") : LCFail(@"structural fallback needs tab-bar items");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 4, 4, NO, NO, NO, 3) < 0 ? LCPass(@"non-structural candidate never qualifies") : LCFail(@"non-structural candidate never qualifies");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 4, 4, NO, NO, NO, 3) >= 0 ? LCPass(@"identified candidate ranks while view off-window") : LCFail(@"identified candidate ranks while view off-window");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 5, 5, YES, NO, NO, 3) < 0 ? LCPass(@"known-zero five-tab host refused") : LCFail(@"known-zero five-tab host refused");
    failures += LCUpdaterNativeTabHostCandidateScore(1, 5, 5, YES, NO, NO, 3) < 0 ? LCPass(@"one-known five-tab host refused") : LCFail(@"one-known five-tab host refused");
    failures += LCUpdaterNativeTabHostCandidateScore(2, 5, 5, YES, NO, NO, 3) >= 0 ? LCPass(@"identified five-tab host accepted for reconcile") : LCFail(@"identified five-tab host accepted for reconcile");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 1, 1, YES, NO, NO, 3) < 0 ? LCPass(@"single-tab candidate refused") : LCFail(@"single-tab candidate refused");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 0, 0, YES, NO, NO, 3) < 0 ? LCPass(@"empty candidate refused") : LCFail(@"empty candidate refused");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 6, 6, YES, NO, NO, 3) < 0 ? LCPass(@"six tabs without ours refused") : LCFail(@"six tabs without ours refused");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 5, 5, YES, NO, YES, 3) >= 0 ? LCPass(@"bar already containing ours accepted known-zero") : LCFail(@"bar already containing ours accepted known-zero");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 6, 6, YES, NO, YES, 3) >= 0 ? LCPass(@"host grew to five plus ours still managed") : LCFail(@"host grew to five plus ours still managed");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 7, 7, YES, NO, YES, 3) < 0 ? LCPass(@"seven tabs refused even with ours") : LCFail(@"seven tabs refused even with ours");
    failures += LCUpdaterNativeTabHostCandidateScore(2, 4, 4, YES, NO, NO, 20) > LCUpdaterNativeTabHostCandidateScore(0, 4, 4, YES, NO, NO, 1) ? LCPass(@"identified host outranks shallow fallback") : LCFail(@"identified host outranks shallow fallback");
    failures += LCUpdaterNativeTabHostCandidateScore(1, 4, 4, YES, NO, NO, 20) > LCUpdaterNativeTabHostCandidateScore(0, 4, 4, YES, NO, NO, 1) ? LCPass(@"one-known host outranks fallback") : LCFail(@"one-known host outranks fallback");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 4, 4, YES, NO, NO, 2) > LCUpdaterNativeTabHostCandidateScore(0, 4, 4, YES, NO, NO, 9) ? LCPass(@"shallower fallback candidate wins") : LCFail(@"shallower fallback candidate wins");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 5, 5, YES, NO, YES, 20) > LCUpdaterNativeTabHostCandidateScore(4, 4, 4, YES, NO, NO, 1) ? LCPass(@"bar containing ours outranks identified rival") : LCFail(@"bar containing ours outranks identified rival");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 4, 4, YES, NO, NO, 1) > LCUpdaterNativeTabHostCandidateScore(2, 4, 4, YES, NO, NO, 1) ? LCPass(@"more known tabs rank higher") : LCFail(@"more known tabs rank higher");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 4, 4, YES, NO, NO, 10000) >= 0 ? LCPass(@"depth penalty is capped") : LCFail(@"depth penalty is capped");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 4, 4, YES, YES, NO, 1) < 0 ? LCPass(@"excluded candidate never ranks") : LCFail(@"excluded candidate never ranks");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 5, 5, YES, YES, YES, 1) < 0 ? LCPass(@"excluded bar refused even containing ours") : LCFail(@"excluded bar refused even containing ours");
    failures += LCUpdaterNativeTabHostCandidateScore(2, 4, 4, YES, NO, NO, 20) > LCUpdaterNativeTabHostCandidateScore(2, 4, 4, NO, NO, NO, 1) ? LCPass(@"structural identified beats off-window identified") : LCFail(@"structural identified beats off-window identified");
    failures += LCUpdaterNativeTabHostCandidateScore(1, 4, 4, NO, NO, NO, 1) < 0 ? LCPass(@"one-known off-window candidate refused") : LCFail(@"one-known off-window candidate refused");

    return failures == 0 ? 0 : 1;
}
