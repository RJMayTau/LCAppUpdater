// LCAppUpdater — background download policy tests.
#import <Foundation/Foundation.h>
#import "LCUpdaterBackgroundDownloadPolicy.h"
static int failures = 0;
#define CHECK(cond, name) do { if (!(cond)) { failures++; \
    NSLog(@"FAIL: %s", name); } } while (0)
int main(void) {
    @autoreleasepool {
        CHECK(LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomeSucceeded), "bg success notifies");
        CHECK(LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomeFailed), "bg failure notifies");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomeCancelled), "cancel silent");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomePaused), "pause silent");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(NO, LCUpdaterDownloadOutcomeSucceeded), "fg success silent");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(NO, LCUpdaterDownloadOutcomeFailed), "fg failure silent");
        NSString *ident = LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App");
        CHECK([ident isEqualToString:@"LCAppUpdater.download.com.example.app"], "identifier");
        NSString *evil = LCUpdaterDownloadNotificationIdentifier(@"a|b\nc d", nil);
        CHECK([evil rangeOfString:@"|"].location == NSNotFound &&
              [evil rangeOfString:@"\n"].location == NSNotFound &&
              [evil rangeOfString:@" "].location == NSNotFound, "identifier sanitized");
        CHECK(LCUpdaterDownloadNotificationIdentifier(nil, nil).length > 0, "identifier fallback");
        if (failures) { NSLog(@"%d background download test(s) failed", failures); return 1; }
        NSLog(@"background download policy tests passed");
    }
    return 0;
}
