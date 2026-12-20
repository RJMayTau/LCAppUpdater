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
        CHECK([ident hasPrefix:@"LCAppUpdater.download.com.example.app."], "identifier");
        CHECK([ident isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App")], "identifier stable");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(nil, @"\u6b32\u671b\u5973\u795e") isEqualToString:LCUpdaterDownloadNotificationIdentifier(nil, @"\u522b\u7684\u5e94\u7528")], "chinese names distinct");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(@"a|b", nil) isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"a-b", nil)], "separator collision distinct");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(@"Com.Example.App", nil) isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", nil)], "case distinct");
        NSString *longA = [@"" stringByPaddingToLength:200 withString:@"a" startingAtIndex:0];
        CHECK(![LCUpdaterDownloadNotificationIdentifier([longA stringByAppendingString:@"1"], nil) isEqualToString:LCUpdaterDownloadNotificationIdentifier([longA stringByAppendingString:@"2"], nil)], "truncation distinct");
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
