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
        NSString *ident = LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0");
        CHECK([ident hasPrefix:@"LCAppUpdater.download.com.example.app."], "identifier");
        CHECK([ident isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0")], "identifier stable");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(nil, @"\u6b32\u671b\u5973\u795e", @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(nil, @"\u522b\u7684\u5e94\u7528", @"1.0")], "chinese names distinct");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(@"a|b", nil, @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"a-b", nil, @"1.0")], "separator collision distinct");
        CHECK([LCUpdaterDownloadNotificationIdentifier(@"Com.Example.App", nil, @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", nil, @"1.0")], "bundle case same");
        NSString *longA = [@"" stringByPaddingToLength:200 withString:@"a" startingAtIndex:0];
        CHECK(![LCUpdaterDownloadNotificationIdentifier([longA stringByAppendingString:@"1"], nil, @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier([longA stringByAppendingString:@"2"], nil, @"1.0")], "truncation distinct");
        NSString *evil = LCUpdaterDownloadNotificationIdentifier(@"a|b\nc d", nil, @"1.0");
        CHECK([evil rangeOfString:@"|"].location == NSNotFound &&
              [evil rangeOfString:@"\n"].location == NSNotFound &&
              [evil rangeOfString:@" "].location == NSNotFound, "identifier sanitized");
        CHECK(LCUpdaterDownloadNotificationIdentifier(nil, nil, @"1.0").length > 0, "identifier fallback");
        CHECK([LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"Renamed", @"1.0")], "name spelling no split");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"2.0")], "version distinct");
        CHECK(LCUpdaterDownloadNotificationTappable(YES, NO, YES), "tappable");
        CHECK(!LCUpdaterDownloadNotificationTappable(YES, YES, YES), "provisional hidden");
        CHECK(!LCUpdaterDownloadNotificationTappable(YES, NO, NO), "alerts off hidden");
        CHECK(!LCUpdaterDownloadNotificationTappable(NO, NO, YES), "unauthorized hidden");
        CHECK(!LCUpdaterPendingDownloadOutcomeExpired(1000, 1000 + 3600), "fresh pending");
        CHECK(LCUpdaterPendingDownloadOutcomeExpired(1000, 1000 + 25*3600), "expired pending");
        CHECK(LCUpdaterPendingDownloadOutcomeExpired(0, 1000), "no timestamp expired");
        if (failures) { NSLog(@"%d background download test(s) failed", failures); return 1; }
        NSLog(@"background download policy tests passed");
    }
    return 0;
}
