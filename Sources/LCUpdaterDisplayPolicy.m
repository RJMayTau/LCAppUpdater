// LCAppUpdater — pure floating-button page visibility policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDisplayPolicy.h"

NSString * const LCUpdaterFloatingPageModeDefaultsKey = @"LCAppUpdaterFloatingPageMode";
NSString * const LCUpdaterNativeTabDefaultsKey = @"LCAppUpdaterNativeTab";
NSString * const LCUpdaterReplaceSourcesTabDefaultsKey = @"LCAppUpdaterReplaceSourcesTab";
NSString * const LCUpdaterEntryModeDefaultsKey = @"LCAppUpdaterEntryMode";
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

BOOL LCUpdaterNativeTabEnabledFromStoredValue(id stored) {
    return [stored isKindOfClass:[NSNumber class]] && [stored boolValue];
}

LCUpdaterEntryMode LCUpdaterEntryModeFromStoredValue(
    id stored, BOOL legacyNativeTab, BOOL legacyReplaceSources) {
    if ([stored isKindOfClass:[NSString class]]) {
        if ([stored isEqualToString:@"nativeTab"]) {
            return LCUpdaterEntryModeNativeTab;
        }
        if ([stored isEqualToString:@"replaceSources"]) {
            return LCUpdaterEntryModeReplaceSources;
        }
        if ([stored isEqualToString:@"floating"]) {
            return LCUpdaterEntryModeFloating;
        }
    }
    if (legacyNativeTab && legacyReplaceSources) {
        return LCUpdaterEntryModeReplaceSources;
    }
    if (legacyNativeTab) {
        return LCUpdaterEntryModeNativeTab;
    }
    return LCUpdaterEntryModeFloating;
}

NSString *LCUpdaterEntryModeStoredValue(LCUpdaterEntryMode mode) {
    if (mode == LCUpdaterEntryModeNativeTab) {
        return @"nativeTab";
    }
    if (mode == LCUpdaterEntryModeReplaceSources) {
        return @"replaceSources";
    }
    return @"floating";
}

BOOL LCUpdaterReplaceSourcesTabEnabledFromStoredValue(id stored) {
    return [stored isKindOfClass:[NSNumber class]] && [stored boolValue];
}

BOOL LCUpdaterNativeTabTitleIsSources(NSString *title) {
    if (![title isKindOfClass:[NSString class]] || title.length == 0) {
        return NO;
    }
    NSString *normalized = [[title stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSArray<NSString *> *sources = @[
        @"sources", @"\u6e90", @"\u4f86\u6e90",
        @"\u8f6f\u4ef6\u6e90",
    ];
    return [sources containsObject:normalized];
}

NSUInteger LCUpdaterReplaceSourcesTabIndex(
    NSArray<NSString *> *canonicalTitles) {
    if (![canonicalTitles isKindOfClass:[NSArray class]]) {
        return NSNotFound;
    }
    for (NSUInteger i = 0; i < canonicalTitles.count; i++) {
        if (LCUpdaterNativeTabTitleIsSources(canonicalTitles[i])) {
            return i;
        }
    }
    return NSNotFound;
}

BOOL LCUpdaterReplaceSourcesTabShouldApply(
    BOOL nativeTabEnabled, BOOL replaceEnabled,
    BOOL sourcesFound, NSUInteger hostTabCount) {
    return nativeTabEnabled && replaceEnabled && sourcesFound &&
        hostTabCount >= 3 && hostTabCount <= 5;
}

NSUInteger LCUpdaterReplaceSourcesEffectiveHostCount(
    NSUInteger hostTabCount, BOOL replacementInEffect) {
    if (replacementInEffect && hostTabCount > 0) {
        return hostTabCount - 1;
    }
    return hostTabCount;
}

LCUpdaterNativeTabAction LCUpdaterNativeTabReconcileAction(
    BOOL enabled, BOOL present, NSUInteger hostTabCount) {
    if (!enabled) {
        return present ? LCUpdaterNativeTabActionRemove
                       : LCUpdaterNativeTabActionNone;
    }
    if (present) {
        // Host grew to fill the bar while ours was present: remove
        // ours rather than orphan it behind More.
        return hostTabCount >= 5 ? LCUpdaterNativeTabActionRemove
                                 : LCUpdaterNativeTabActionNone;
    }
    if (hostTabCount == 0 || hostTabCount >= 5) {
        return LCUpdaterNativeTabActionNone;
    }
    return LCUpdaterNativeTabActionAdd;
}

NSUInteger LCUpdaterNativeTabRestoreIndex(NSInteger previousIndex,
                                          NSUInteger remainingCount) {
    if (remainingCount == 0 || previousIndex < 0) {
        return 0;
    }
    return MIN((NSUInteger)previousIndex, remainingCount - 1);
}

BOOL LCUpdaterNativeTabShouldReassertSelection(BOOL enabled,
                                               BOOL present,
                                               BOOL selectionDesired,
                                               BOOL pluginSelected,
                                               NSTimeInterval desireAge) {
    return enabled && present && selectionDesired && !pluginSelected &&
        desireAge >= 0 && desireAge <= 1.5;
}

BOOL LCUpdaterNativeTabTitleIsKnown(NSString *title) {
    if (![title isKindOfClass:[NSString class]] || title.length == 0) {
        return NO;
    }
    NSString *normalized = [[title stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (normalized.length == 0) {
        return NO;
    }
    NSArray<NSString *> *known = @[
        @"sources", @"apps", @"my apps", @"tweaks", @"settings",
        @"\u6e90", @"app", @"\u6a21\u5757", @"\u8bbe\u7f6e",
        @"\u4f86\u6e90", @"\u88dc\u4e01", @"\u8a2d\u5b9a",
    ];
    return [known containsObject:normalized];
}

NSUInteger LCUpdaterNativeTabKnownTopLevelTabCount(
    NSArray<NSArray<NSString *> *> *titlesPerTopLevelTab) {
    if (![titlesPerTopLevelTab isKindOfClass:[NSArray class]]) {
        return 0;
    }
    NSUInteger count = 0;
    for (NSArray<NSString *> *titles in titlesPerTopLevelTab) {
        if (![titles isKindOfClass:[NSArray class]]) {
            continue;
        }
        for (NSString *title in titles) {
            if (LCUpdaterNativeTabTitleIsKnown(title)) {
                count++; // at most one per top-level tab
                break;
            }
        }
    }
    return count;
}

NSInteger LCUpdaterNativeTabHostCandidateScore(
    NSUInteger knownTabCount,
    NSUInteger viewControllerCount,
    NSUInteger tabBarItemCount,
    BOOL structurallyValid,
    BOOL excluded,
    BOOL containsOurTab,
    NSUInteger depth) {
    if (excluded) {
        return -1;
    }
    NSInteger depthPenalty = (NSInteger)MIN(depth, (NSUInteger)99);
    if (viewControllerCount == 0 && containsOurTab) {
        // Our UITab already sits in this vc==0 host: it must
        // outrank every rival so sync keeps managing it
        // (mirrors the contains-ours vc path below).
        if (tabBarItemCount > 6) {
            return -1;
        }
        return structurallyValid
            ? 5000 + (NSInteger)knownTabCount * 100 - depthPenalty
            : 1500 + (NSInteger)knownTabCount * 10 - depthPenalty;
    }
    if (viewControllerCount == 0 && !containsOurTab) {
        // SwiftUI UIKitTabBarController (beta.9 device root
        // cause): no UIKit view controllers, real tab-bar
        // items. Accept as host for dock anchoring and
        // diagnostics only; LCUpdaterNativeTabInjectionSupported
        // refuses appending into it. Structural is mandatory —
        // an off-window vc==0 bar proves nothing. Ranked 50
        // below the injectable equivalent so a real UIKit host
        // always wins when both exist.
        if (!structurallyValid || tabBarItemCount < 2 ||
            tabBarItemCount > 5) {
            return -1;
        }
        if (knownTabCount >= 2) {
            return 4000 + (NSInteger)knownTabCount * 100 - 50 -
                depthPenalty;
        }
        if (tabBarItemCount > 4) {
            return -1; // five unreadable tabs: not identifiable
        }
        if (knownTabCount == 1) {
            return 3000 - 50 - depthPenalty;
        }
        return 2000 - 50 - depthPenalty;
    }
    if (viewControllerCount < 2) {
        return -1;
    }
    if (containsOurTab) {
        // Ours plus up to five host tabs (host grew while present).
        if (viewControllerCount > 6) {
            return -1;
        }
        // Non-structural (off-window / sheet-embedded) ranks
        // below every structural candidate, incl. the known=0
        // fallback, so a stale bar holding our tab cannot beat
        // the live host.
        return structurallyValid
            ? 5000 + (NSInteger)knownTabCount * 100 - depthPenalty
            : 1500 + (NSInteger)knownTabCount * 10 - depthPenalty;
    }
    if (viewControllerCount > 5) {
        return -1;
    }
    if (knownTabCount >= 2) {
        return structurallyValid
            ? 4000 + (NSInteger)knownTabCount * 100 - depthPenalty
            : 1000 + (NSInteger)knownTabCount * 10 - depthPenalty;
    }
    if (!structurallyValid) {
        return -1; // fallback paths require full structure
    }
    if (viewControllerCount > 4) {
        return -1; // five host tabs fill the bar; never a sixth
    }
    if (knownTabCount == 1) {
        return 3000 - depthPenalty;
    }
    // Structural fallback: no readable title at all. Require a
    // real tab bar (items present) so an empty placeholder
    // controller cannot qualify on shape alone.
    if (tabBarItemCount == 0) {
        return -1;
    }
    return 2000 - depthPenalty;
}

BOOL LCUpdaterNativeTabStripBreakerTripped(NSArray<NSNumber *> *stripTimes,
                                           NSTimeInterval now) {
    NSUInteger recent = 0;
    for (NSNumber *time in stripTimes) {
        if (![time isKindOfClass:[NSNumber class]]) {
            continue;
        }
        NSTimeInterval age = now - time.doubleValue;
        if (age >= 0 && age <= 10.0) {
            recent++;
        }
    }
    return recent >= 8;
}

NSTimeInterval LCUpdaterNativeTabBreakerRetryDelay(NSUInteger giveUpCount) {
    if (giveUpCount == 0) {
        return 0;
    }
    // 30, 60, 120, then capped at 240 (the doubling formula's
    // own ceiling at the fourth trip, kept flat after that).
    NSUInteger doublings = MIN(giveUpCount - 1, (NSUInteger)3);
    return MIN(30.0 * (NSTimeInterval)(1 << doublings), 240.0);
}

BOOL LCUpdaterNativeTabRebuildStormTripped(
    NSArray<NSNumber *> *rebuildTimes, NSTimeInterval now) {
    NSUInteger recent = 0;
    for (NSNumber *time in rebuildTimes) {
        if (![time isKindOfClass:[NSNumber class]]) {
            continue;
        }
        NSTimeInterval age = now - time.doubleValue;
        if (age >= 0 && age <= 10.0) {
            recent++;
        }
    }
    return recent >= 60;
}

BOOL LCUpdaterNativeTabFirstAdoptionAllowed(NSUInteger incomingCount,
                                           NSUInteger knownTabCount,
                                           NSUInteger ancestorDepth) {
    return incomingCount == 4 || knownTabCount >= 2 ||
        ancestorDepth <= 1;
}

NSUInteger LCUpdaterNativeTabKnownItemTitleCount(
    NSArray<NSString *> *itemTitles) {
    if (![itemTitles isKindOfClass:[NSArray class]]) {
        return 0;
    }
    NSUInteger count = 0;
    for (NSString *title in itemTitles) {
        if (LCUpdaterNativeTabTitleIsKnown(title)) {
            count++;
        }
    }
    return count;
}

NSUInteger LCUpdaterNativeTabHostTabCount(
    NSUInteger viewControllerCount,
    NSUInteger tabBarItemCount,
    BOOL ourTabPresent) {
    NSUInteger count = MAX(viewControllerCount, tabBarItemCount);
    if (ourTabPresent && count > 0) {
        count--;
    }
    return count;
}

BOOL LCUpdaterNativeTabInjectionSupported(
    NSUInteger viewControllerCount) {
    return viewControllerCount >= 2;
}

BOOL LCUpdaterNativeTabDockShouldShow(BOOL enabled,
                                      BOOL hostUI,
                                      BOOL modalPresented,
                                      BOOL realTabVisible,
                                      BOOL embeddedOpen) {
    (void)embeddedOpen; // stays up: tap again closes the overlay
    return enabled && hostUI && !modalPresented && !realTabVisible;
}

NSInteger LCUpdaterSceneFallbackRank(NSInteger activationState,
                                     BOOL hasWindows,
                                     BOOL hasKeyWindow) {
    if (activationState == 0) {
        // Foreground-active wins even before its windows exist
        // (launch transient); callers already handle empty.
        return 400 + (hasKeyWindow ? 50 : 0) + (hasWindows ? 10 : 0);
    }
    if (!hasWindows) {
        return -1;
    }
    NSInteger base;
    if (activationState == 1) {
        base = 300; // foreground-inactive
    } else if (activationState == 2) {
        base = 200; // background
    } else {
        base = 100; // unattached / unknown
    }
    return base + (hasKeyWindow ? 50 : 0) + 10;
}
