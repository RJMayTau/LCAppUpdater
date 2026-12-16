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

    return failures == 0 ? 0 : 1;
}
