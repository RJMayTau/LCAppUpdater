// LCAppUpdater — automatic update-check interval policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterAutoCheckPolicy.h"

NSString * const LCUpdaterAutoCheckIntervalDefaultsKey = @"LCAppUpdaterAutoCheckInterval";

const NSTimeInterval LCUpdaterAutoCheckManualInterval = -1;
const NSTimeInterval LCUpdaterAutoCheckDefaultInterval = 60 * 60;
static const NSTimeInterval kAutoCheckForcedFloorSeconds = 5;
static const NSTimeInterval kAutoCheckManualFloorSeconds = 120;
static const NSTimeInterval kAutoCheckAutomaticFloorSeconds = 60;

NSArray<NSNumber *> *LCUpdaterAutoCheckIntervalChoices(void) {
    return @[@(1 * 60 * 60), @(3 * 60 * 60), @(6 * 60 * 60),
             @(12 * 60 * 60), @(24 * 60 * 60),
             @(LCUpdaterAutoCheckManualInterval)];
}

NSTimeInterval LCUpdaterAutoCheckIntervalFromStoredValue(id stored) {
    if ([stored isKindOfClass:[NSNumber class]]) {
        NSTimeInterval value = [(NSNumber *)stored doubleValue];
        for (NSNumber *choice in LCUpdaterAutoCheckIntervalChoices()) {
            if (value == choice.doubleValue) {
                return value;
            }
        }
    }
    return LCUpdaterAutoCheckDefaultInterval;
}

BOOL LCUpdaterAutoCheckIsDue(NSTimeInterval interval,
                             NSDate *lastCheck,
                             NSDate *now) {
    if (interval == LCUpdaterAutoCheckManualInterval) {
        return NO;
    }
    if (!lastCheck) {
        return YES;
    }
    NSTimeInterval elapsed = [now timeIntervalSinceDate:lastCheck];
    if (elapsed < 0) {
        return YES; // future timestamp: self-heal instead of locking out
    }
    return elapsed >= interval;
}

NSDate *LCUpdaterAutoCheckFailureStampDate(NSTimeInterval interval,
                                           NSDate *now) {
    NSTimeInterval resolved =
        LCUpdaterAutoCheckIntervalFromStoredValue(@(interval));
    if (resolved == LCUpdaterAutoCheckManualInterval) {
        return now;
    }
    NSTimeInterval retryDelay = MIN(15 * 60, resolved);
    return [now dateByAddingTimeInterval:-(resolved - retryDelay)];
}

static NSString *LCUpdaterAutoCheckLastCheckKey(LCUpdaterAutoCheckLeg leg) {
    switch (leg) {
        case LCUpdaterAutoCheckLegSelfUpdate:
            return @"LCAppUpdaterLastAutoCheckSelfUpdate";
        case LCUpdaterAutoCheckLegTweaks:
            return @"LCAppUpdaterLastAutoCheckTweaks";
        case LCUpdaterAutoCheckLegApps:
        default:
            return @"LCAppUpdaterLastAutoCheckApps";
    }
}

NSTimeInterval LCUpdaterAutoCheckInterval(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterAutoCheckIntervalDefaultsKey];
    return LCUpdaterAutoCheckIntervalFromStoredValue(stored);
}

void LCUpdaterSetAutoCheckInterval(NSTimeInterval interval) {
    NSTimeInterval normalized =
        LCUpdaterAutoCheckIntervalFromStoredValue(@(interval));
    [[NSUserDefaults standardUserDefaults] setObject:@(normalized)
                                              forKey:LCUpdaterAutoCheckIntervalDefaultsKey];
}

NSDate *LCUpdaterAutoCheckLastCheckDate(LCUpdaterAutoCheckLeg leg) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterAutoCheckLastCheckKey(leg)];
    return [stored isKindOfClass:[NSDate class]] ? stored : nil;
}

void LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLeg leg) {
    [[NSUserDefaults standardUserDefaults] setObject:[NSDate date]
                                              forKey:LCUpdaterAutoCheckLastCheckKey(leg)];
}

void LCUpdaterAutoCheckMarkFailed(LCUpdaterAutoCheckLeg leg) {
    NSDate *stamp = LCUpdaterAutoCheckFailureStampDate(
        LCUpdaterAutoCheckInterval(), [NSDate date]);
    NSDate *existing = LCUpdaterAutoCheckLastCheckDate(leg);
    if (existing && [existing compare:stamp] != NSOrderedDescending) {
        return; // already due at or before the retry time
    }
    [[NSUserDefaults standardUserDefaults] setObject:stamp
                                              forKey:LCUpdaterAutoCheckLastCheckKey(leg)];
}

BOOL LCUpdaterAutoCheckDueForLeg(LCUpdaterAutoCheckLeg leg) {
    return LCUpdaterAutoCheckIsDue(LCUpdaterAutoCheckInterval(),
                                   LCUpdaterAutoCheckLastCheckDate(leg),
                                   [NSDate date]);
}

BOOL LCUpdaterSelfUpdateCheckShouldStart(BOOL forced,
                                         BOOL hasCompletion,
                                         BOOL channelRerun,
                                         NSTimeInterval secondsSinceLastAttempt) {
    if (channelRerun || secondsSinceLastAttempt < 0) {
        return YES;
    }
    if (forced && hasCompletion) {
        return secondsSinceLastAttempt >= kAutoCheckForcedFloorSeconds;
    }
    if (forced) {
        return secondsSinceLastAttempt >= kAutoCheckManualFloorSeconds;
    }
    return secondsSinceLastAttempt >= kAutoCheckAutomaticFloorSeconds;
}
