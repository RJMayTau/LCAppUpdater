// LCAppUpdater — macOS tests for expanded hit-region policy.
//
// Covers the PR #27 review gap: 44pt hit geometry, overlap priority,
// and reroute eligibility for compact controls.

#import <Foundation/Foundation.h>
#import "LCUpdaterHitPolicy.h"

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

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // 32pt pill grows to 44pt, centered; width unchanged.
        CGRect pill = CGRectMake(14, 4, 80, 32);
        CGRect grown = LCUpdaterExpandedHitFrame(pill);
        failures += LCExpect(
            CGRectGetHeight(grown) == 44 && CGRectGetMinY(grown) == -2 &&
            CGRectGetWidth(grown) == 80 && CGRectGetMinX(grown) == 14,
            @"32pt frame grows to centered 44pt");

        // Already-tall frames unchanged.
        CGRect tall = CGRectMake(0, 0, 100, 50);
        failures += LCExpect(CGRectEqualToRect(LCUpdaterExpandedHitFrame(tall), tall),
                             @"tall frame unchanged");

        // Touch in the expansion strip hits; outside misses.
        NSArray<NSValue *> *frames = @[LCUpdaterHitValueWithFrame(pill)];
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(50, 0)) == 0,
            @"expansion strip above pill hits");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(50, 40)) == 0,
            @"expansion strip below pill hits");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(50, 44)) == NSNotFound,
            @"beyond expansion misses");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(200, 20)) == NSNotFound,
            @"horizontal outside misses (no width growth)");

        // Stacked menu buttons 8pt apart: expansions overlap in the
        // gap; first in traversal order wins, each visual center
        // still hits its own button.
        CGRect sort = CGRectMake(16, 0, 200, 32);
        CGRect layout = CGRectMake(16, 40, 200, 32);
        NSArray<NSValue *> *stacked = @[LCUpdaterHitValueWithFrame(sort),
                                        LCUpdaterHitValueWithFrame(layout)];
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(stacked, CGPointMake(100, 16)) == 0,
            @"sort center hits sort");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(stacked, CGPointMake(100, 56)) == 1,
            @"layout center hits layout");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(stacked, CGPointMake(100, 36)) == 0,
            @"gap overlap resolves to first button");

        // Empty candidate list never hits.
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(@[], CGPointMake(0, 0)) == NSNotFound,
            @"no candidates no hit");

        // Reroute only from plain areas.
        failures += LCExpect(LCUpdaterHitShouldReroute(LCUpdaterHitKindPlainArea),
                             @"plain area reroutes");
        failures += LCExpect(!LCUpdaterHitShouldReroute(LCUpdaterHitKindControl),
                             @"control touch never stolen");
        failures += LCExpect(!LCUpdaterHitShouldReroute(LCUpdaterHitKindScrollableList),
                             @"list touch never stolen");

        if (failures) {
            fprintf(stderr, "%d hit policy test(s) failed\n", failures);
            return 1;
        }
        printf("All hit policy tests passed\n");
        return 0;
    }
}
