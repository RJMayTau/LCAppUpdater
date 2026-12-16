// LCAppUpdater — pure floating-button page visibility policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDisplayPolicy.h"

NSString * const LCUpdaterFloatingPageModeDefaultsKey = @"LCAppUpdaterFloatingPageMode";
static NSString * const kLCUpdaterFloatingPageApps = @"apps";
static NSString * const kLCUpdaterFloatingPageSources = @"sources";
static NSString * const kLCUpdaterFloatingPageBoth = @"both";

LCUpdaterFloatingPageMode LCUpdaterFloatingPageModeFromStoredValue(id stored) {
    if (![stored isKindOfClass:[NSString class]]) {
        return LCUpdaterFloatingPageModeAppsOnly;
    }
    NSString *value = (NSString *)stored;
    if ([value isEqualToString:kLCUpdaterFloatingPageSources]) {
        return LCUpdaterFloatingPageModeSourcesOnly;
    }
    if ([value isEqualToString:kLCUpdaterFloatingPageBoth]) {
        return LCUpdaterFloatingPageModeBoth;
    }
    return LCUpdaterFloatingPageModeAppsOnly;
}

NSString *LCUpdaterFloatingPageModeStoredValue(LCUpdaterFloatingPageMode mode) {
    if (mode == LCUpdaterFloatingPageModeSourcesOnly) {
        return kLCUpdaterFloatingPageSources;
    }
    if (mode == LCUpdaterFloatingPageModeBoth) {
        return kLCUpdaterFloatingPageBoth;
    }
    return kLCUpdaterFloatingPageApps;
}

BOOL LCUpdaterFloatingPageShouldShow(LCUpdaterFloatingPageMode mode,
                                     LCUpdaterHostPageKind page,
                                     BOOL sourcesAvailable) {
    if (mode != LCUpdaterFloatingPageModeSourcesOnly &&
        mode != LCUpdaterFloatingPageModeBoth) {
        mode = LCUpdaterFloatingPageModeAppsOnly;
    }
    if (page == LCUpdaterHostPageKindSources) {
        return mode == LCUpdaterFloatingPageModeSourcesOnly ||
               mode == LCUpdaterFloatingPageModeBoth;
    }
    if (page == LCUpdaterHostPageKindApps) {
        if (mode == LCUpdaterFloatingPageModeAppsOnly ||
            mode == LCUpdaterFloatingPageModeBoth) {
            return YES;
        }
        return !sourcesAvailable;
    }
    return NO;
}
