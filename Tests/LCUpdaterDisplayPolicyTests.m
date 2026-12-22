// LCAppUpdater — macOS tests for entry/host-discovery policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterDisplayPolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "::error::FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

int main(void) {
    int failures = 0;

    failures += LCUpdaterNativeTabHostCandidateScore(0,4,4,NO,NO,YES,0) < LCUpdaterNativeTabHostCandidateScore(0,4,4,YES,NO,NO,0) ? LCPass(@"stale ours below structural fallback") : LCFail(@"stale ours below structural fallback");
    failures += LCUpdaterNativeTabHostCandidateScore(4,4,4,NO,NO,NO,0) < LCUpdaterNativeTabHostCandidateScore(0,4,4,YES,NO,NO,0) ? LCPass(@"nonstructural identified below structural fallback") : LCFail(@"nonstructural identified below structural fallback");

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
    NSMutableArray *malformedGroups = [NSMutableArray array];
    [malformedGroups addObject:@[@(1)]];
    [malformedGroups addObject:@"Sources"];
    failures += LCUpdaterNativeTabKnownTopLevelTabCount(malformedGroups) == 0 ? LCPass(@"non-string titles and groups are ignored") : LCFail(@"non-string titles and groups are ignored");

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

    // Beta.9 device root cause: SwiftUI UIKitTabBarController
    // vc=0 items=4 known=4 structural=1 depth=5 was score=-1.
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 4, YES, NO, NO, 5) >= 0 ? LCPass(@"swiftui vc0 items4 known4 host accepted") : LCFail(@"swiftui vc0 items4 known4 host accepted");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 4, YES, NO, NO, 5) < LCUpdaterNativeTabHostCandidateScore(4, 4, 4, YES, NO, NO, 5) ? LCPass(@"injectable host outranks vc0 host") : LCFail(@"injectable host outranks vc0 host");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 4, YES, NO, NO, 5) > LCUpdaterNativeTabHostCandidateScore(0, 4, 4, YES, NO, NO, 1) ? LCPass(@"identified vc0 host outranks fallback rival") : LCFail(@"identified vc0 host outranks fallback rival");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 0, 4, YES, NO, NO, 5) >= 0 ? LCPass(@"vc0 structural fallback accepts items4 known0") : LCFail(@"vc0 structural fallback accepts items4 known0");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 0, 2, YES, NO, NO, 5) >= 0 ? LCPass(@"vc0 structural fallback accepts items2") : LCFail(@"vc0 structural fallback accepts items2");
    failures += LCUpdaterNativeTabHostCandidateScore(1, 0, 4, YES, NO, NO, 5) > LCUpdaterNativeTabHostCandidateScore(0, 0, 4, YES, NO, NO, 5) ? LCPass(@"vc0 one-known outranks vc0 fallback") : LCFail(@"vc0 one-known outranks vc0 fallback");
    failures += LCUpdaterNativeTabHostCandidateScore(2, 0, 5, YES, NO, NO, 5) >= 0 ? LCPass(@"identified vc0 five-item host accepted for anchoring") : LCFail(@"identified vc0 five-item host accepted for anchoring");
    failures += LCUpdaterNativeTabHostCandidateScore(0, 0, 5, YES, NO, NO, 5) < 0 ? LCPass(@"unreadable vc0 five-item bar refused") : LCFail(@"unreadable vc0 five-item bar refused");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 6, YES, NO, NO, 5) < 0 ? LCPass(@"vc0 six-item bar refused") : LCFail(@"vc0 six-item bar refused");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 1, YES, NO, NO, 5) < 0 ? LCPass(@"vc0 single-item bar refused") : LCFail(@"vc0 single-item bar refused");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 0, YES, NO, NO, 5) < 0 ? LCPass(@"vc0 itemless bar refused") : LCFail(@"vc0 itemless bar refused");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 4, NO, NO, NO, 5) < 0 ? LCPass(@"vc0 non-structural host refused") : LCFail(@"vc0 non-structural host refused");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 4, YES, YES, NO, 5) < 0 ? LCPass(@"vc0 excluded host refused") : LCFail(@"vc0 excluded host refused");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 1, 4, YES, NO, NO, 5) < 0 ? LCPass(@"single view controller candidate still refused") : LCFail(@"single view controller candidate still refused");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 5, YES, NO, YES, 5) > LCUpdaterNativeTabHostCandidateScore(4, 4, 4, YES, NO, NO, 1) ? LCPass(@"vc0 host containing our UITab outranks rivals") : LCFail(@"vc0 host containing our UITab outranks rivals");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 5, NO, NO, YES, 5) >= 0 ? LCPass(@"vc0 host containing ours ranks off-window") : LCFail(@"vc0 host containing ours ranks off-window");
    failures += LCUpdaterNativeTabHostCandidateScore(4, 0, 7, YES, NO, YES, 5) < 0 ? LCPass(@"vc0 seven items refused even containing ours") : LCFail(@"vc0 seven items refused even containing ours");

    // Known titles counted from tab-bar items directly.
    failures += LCUpdaterNativeTabKnownItemTitleCount(@[@"Sources", @"Apps", @"Tweaks", @"Settings"]) == 4 ? LCPass(@"known titles counted from items") : LCFail(@"known titles counted from items");
    failures += LCUpdaterNativeTabKnownItemTitleCount(@[@"\u6e90", @"App", @"\u6a21\u5757", @"\u8bbe\u7f6e"]) == 4 ? LCPass(@"chinese item titles counted") : LCFail(@"chinese item titles counted");
    failures += LCUpdaterNativeTabKnownItemTitleCount(@[@"Sources", @"Nope", @"Update"]) == 1 ? LCPass(@"unknown and own item titles not counted") : LCFail(@"unknown and own item titles not counted");
    failures += LCUpdaterNativeTabKnownItemTitleCount(nil) == 0 ? LCPass(@"nil item titles count zero") : LCFail(@"nil item titles count zero");
    NSMutableArray *malformedTitles =
        [NSMutableArray arrayWithObjects:@(1), @"Apps", nil];
    failures += LCUpdaterNativeTabKnownItemTitleCount(malformedTitles) == 1 ? LCPass(@"non-string item titles ignored") : LCFail(@"non-string item titles ignored");

    // Dock visibility decision.
    failures += LCUpdaterNativeTabDockShouldShow(YES, YES, NO, NO, NO) ? LCPass(@"dock shows when real tab not visible") : LCFail(@"dock shows when real tab not visible");
    failures += LCUpdaterNativeTabDockShouldShow(YES, YES, NO, NO, YES) ? LCPass(@"dock stays while embedded open for tap-to-close") : LCFail(@"dock stays while embedded open for tap-to-close");
    failures += !LCUpdaterNativeTabDockShouldShow(NO, YES, NO, NO, NO) ? LCPass(@"dock hidden when toggle off") : LCFail(@"dock hidden when toggle off");
    failures += !LCUpdaterNativeTabDockShouldShow(YES, NO, NO, NO, NO) ? LCPass(@"dock hidden outside host UI") : LCFail(@"dock hidden outside host UI");
    failures += !LCUpdaterNativeTabDockShouldShow(YES, YES, YES, NO, NO) ? LCPass(@"dock hidden under modal") : LCFail(@"dock hidden under modal");
    failures += !LCUpdaterNativeTabDockShouldShow(YES, YES, YES, NO, YES) ? LCPass(@"dock hidden under modal even embedded") : LCFail(@"dock hidden under modal even embedded");
    failures += !LCUpdaterNativeTabDockShouldShow(YES, YES, NO, YES, NO) ? LCPass(@"dock hidden when real tab visible") : LCFail(@"dock hidden when real tab visible");

    // Scene fallback ranking (0 active, 1 inactive, 2 background, -1 unattached).
    failures += LCUpdaterSceneFallbackRank(0, YES, YES) > LCUpdaterSceneFallbackRank(1, YES, YES) ? LCPass(@"active scene outranks inactive") : LCFail(@"active scene outranks inactive");
    failures += LCUpdaterSceneFallbackRank(0, NO, NO) > LCUpdaterSceneFallbackRank(2, YES, YES) ? LCPass(@"active windowless scene still wins at launch") : LCFail(@"active windowless scene still wins at launch");
    failures += LCUpdaterSceneFallbackRank(1, YES, NO) > LCUpdaterSceneFallbackRank(2, YES, NO) ? LCPass(@"inactive outranks background") : LCFail(@"inactive outranks background");
    failures += LCUpdaterSceneFallbackRank(2, YES, YES) > LCUpdaterSceneFallbackRank(2, YES, NO) ? LCPass(@"key window scene preferred") : LCFail(@"key window scene preferred");
    failures += LCUpdaterSceneFallbackRank(2, YES, NO) >= 0 ? LCPass(@"background scene with windows is a fallback") : LCFail(@"background scene with windows is a fallback");
    failures += LCUpdaterSceneFallbackRank(-1, YES, NO) >= 0 ? LCPass(@"unattached scene with windows is a fallback") : LCFail(@"unattached scene with windows is a fallback");
    failures += LCUpdaterSceneFallbackRank(2, NO, NO) < 0 ? LCPass(@"background windowless scene refused") : LCFail(@"background windowless scene refused");
    failures += LCUpdaterSceneFallbackRank(1, NO, YES) < 0 ? LCPass(@"inactive windowless scene refused") : LCFail(@"inactive windowless scene refused");

    // Entry mode + legacy migration (mutually exclusive).
    failures += LCUpdaterEntryModeFromStoredValue(nil) == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode defaults sources overlay") : LCFail(@"entry mode defaults sources overlay");
    failures += LCUpdaterEntryModeFromStoredValue(@"nativeTab") == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode legacy native migrates overlay") : LCFail(@"entry mode legacy native migrates overlay");
    failures += LCUpdaterEntryModeFromStoredValue(@"replaceSources") == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode legacy replace migrates overlay") : LCFail(@"entry mode legacy replace migrates overlay");
    failures += LCUpdaterEntryModeFromStoredValue(nil) == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode missing migrates overlay") : LCFail(@"entry mode missing migrates overlay");
    failures += LCUpdaterEntryModeFromStoredValue(@"floating") == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode legacy floating migrates overlay") : LCFail(@"entry mode legacy floating migrates overlay");
    failures += LCUpdaterEntryModeFromStoredValue(@"bogus") == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode bogus falls back overlay") : LCFail(@"entry mode bogus falls back overlay");
    failures += LCUpdaterEntryModeFromStoredValue(@"sourcesOverlay") == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode stored sources overlay") : LCFail(@"entry mode stored sources overlay");
    failures += LCUpdaterEntryModeFromStoredValue(@"sourcesOverlayHideTweaks") == LCUpdaterEntryModeSourcesOverlayHideTweaks ? LCPass(@"entry mode stored overlay hide tweaks") : LCFail(@"entry mode stored overlay hide tweaks");
    failures += [LCUpdaterEntryModeStoredValue(LCUpdaterEntryModeSourcesOverlay) isEqualToString:@"sourcesOverlay"] ? LCPass(@"entry mode stored sources overlay value") : LCFail(@"entry mode stored sources overlay value");
    failures += [LCUpdaterEntryModeStoredValue(LCUpdaterEntryModeSourcesOverlayHideTweaks) isEqualToString:@"sourcesOverlayHideTweaks"] ? LCPass(@"entry mode stored overlay hide tweaks value") : LCFail(@"entry mode stored overlay hide tweaks value");
    failures += [LCUpdaterEntryModeStoredValue(LCUpdaterEntryModeNativeTab) isEqualToString:@"sourcesOverlay"] ? LCPass(@"entry mode legacy native normalizes overlay") : LCFail(@"entry mode legacy native normalizes overlay");
    failures += [LCUpdaterEntryModeStoredValue((LCUpdaterEntryMode)99) isEqualToString:@"sourcesOverlay"] ? LCPass(@"entry mode unknown normalizes overlay") : LCFail(@"entry mode unknown normalizes overlay");
    failures += LCUpdaterEntryModeMigrationNeeded(nil) ? LCPass(@"migration needed nil") : LCFail(@"migration needed nil");
    failures += LCUpdaterEntryModeMigrationNeeded(@YES) ? LCPass(@"migration needed wrong type") : LCFail(@"migration needed wrong type");
    failures += LCUpdaterEntryModeMigrationNeeded(@"nativeTab") ? LCPass(@"migration needed legacy") : LCFail(@"migration needed legacy");
    failures += LCUpdaterEntryModeMigrationNeeded(@"bogus") ? LCPass(@"migration needed bogus") : LCFail(@"migration needed bogus");
    failures += !LCUpdaterEntryModeMigrationNeeded(@"sourcesOverlay") ? LCPass(@"migration not needed canonical") : LCFail(@"migration not needed canonical");
    failures += !LCUpdaterEntryModeMigrationNeeded(@"sourcesOverlayHideTweaks") ? LCPass(@"migration not needed hide tweaks") : LCFail(@"migration not needed hide tweaks");

    // Sources/Tweaks title + index (overlay attach / hide Tweaks).
    failures += LCUpdaterNativeTabTitleIsSources(@"Sources") ? LCPass(@"sources title EN") : LCFail(@"sources title EN");
    failures += LCUpdaterNativeTabTitleIsSources(@" sources ") ? LCPass(@"sources title trimmed case") : LCFail(@"sources title trimmed case");
    failures += LCUpdaterNativeTabTitleIsSources(@"\u6e90") ? LCPass(@"sources title zh") : LCFail(@"sources title zh");
    failures += LCUpdaterNativeTabTitleIsSources(@"\u4f86\u6e90") ? LCPass(@"sources title zh-Hant") : LCFail(@"sources title zh-Hant");
    failures += !LCUpdaterNativeTabTitleIsSources(@"Apps") ? LCPass(@"apps is not sources") : LCFail(@"apps is not sources");
    failures += !LCUpdaterNativeTabTitleIsSources(nil) ? LCPass(@"nil is not sources") : LCFail(@"nil is not sources");
    failures += LCUpdaterReplaceSourcesTabIndex(@[@"Sources", @"Apps", @"Tweaks", @"Settings"]) == 0 ? LCPass(@"sources index first") : LCFail(@"sources index first");
    failures += LCUpdaterReplaceSourcesTabIndex(@[@"Apps", @"Sources"]) == 1 ? LCPass(@"sources index later") : LCFail(@"sources index later");
    failures += LCUpdaterReplaceSourcesTabIndex(@[@"Apps", @"Tweaks"]) == NSNotFound ? LCPass(@"sources index missing") : LCFail(@"sources index missing");
    failures += LCUpdaterReplaceSourcesTabIndex(nil) == NSNotFound ? LCPass(@"sources index nil") : LCFail(@"sources index nil");
    failures += LCUpdaterNativeTabTitleIsTweaks(@"Tweaks") ? LCPass(@"tweaks title EN") : LCFail(@"tweaks title EN");
    failures += LCUpdaterNativeTabTitleIsTweaks(@" tweaks ") ? LCPass(@"tweaks title trimmed case") : LCFail(@"tweaks title trimmed case");
    failures += LCUpdaterNativeTabTitleIsTweaks(@"\u6a21\u5757") ? LCPass(@"tweaks title zh") : LCFail(@"tweaks title zh");
    failures += LCUpdaterNativeTabTitleIsTweaks(@"\u88dc\u4e01") ? LCPass(@"tweaks title zh-Hant") : LCFail(@"tweaks title zh-Hant");
    failures += LCUpdaterNativeTabTitleIsTweaks(@"\u8865\u4e01") ? LCPass(@"tweaks title zh-Hans patch") : LCFail(@"tweaks title zh-Hans patch");
    failures += LCUpdaterNativeTabTitleIsTweaks(@"\u6a21\u7d44") ? LCPass(@"tweaks title zh-Hant module") : LCFail(@"tweaks title zh-Hant module");
    failures += LCUpdaterEntryModeFromStoredValue(@"bogus") == LCUpdaterEntryModeSourcesOverlay ? LCPass(@"entry mode bogus never resurrects replace") : LCFail(@"entry mode bogus never resurrects replace");
    failures += !LCUpdaterNativeTabTitleIsTweaks(@"Sources") ? LCPass(@"sources is not tweaks") : LCFail(@"sources is not tweaks");
    failures += !LCUpdaterNativeTabTitleIsTweaks(nil) ? LCPass(@"nil is not tweaks") : LCFail(@"nil is not tweaks");
    failures += LCUpdaterReplaceSourcesTweaksTabIndex(@[@"Sources", @"Apps", @"Tweaks", @"Settings"]) == 2 ? LCPass(@"tweaks index host order") : LCFail(@"tweaks index host order");
    failures += LCUpdaterReplaceSourcesTweaksTabIndex(@[@"Tweaks", @"Sources"]) == 0 ? LCPass(@"tweaks index first") : LCFail(@"tweaks index first");
    failures += LCUpdaterReplaceSourcesTweaksTabIndex(@[@"Apps", @"Settings"]) == NSNotFound ? LCPass(@"tweaks index missing") : LCFail(@"tweaks index missing");
    failures += LCUpdaterReplaceSourcesTweaksTabIndex(nil) == NSNotFound ? LCPass(@"tweaks index nil") : LCFail(@"tweaks index nil");

    return failures == 0 ? 0 : 1;
}
