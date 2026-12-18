// LCAppUpdater — locked source unlock protocol tests.
#import <Foundation/Foundation.h>
#import "LCUpdaterUnlockPolicy.h"

static int failures = 0;
static void Check(BOOL condition, NSString *name) {
    if (!condition) {
        failures++;
        NSLog(@"FAIL: %@", name);
    }
}

int main(void) {
    @autoreleasepool {
        Check(LCUpdaterSourceAppIsLocked(@{@"lock": @"1"}), @"lock string 1");
        Check(LCUpdaterSourceAppIsLocked(@{@"lock": @1}), @"lock number 1");
        Check(LCUpdaterSourceAppIsLocked(@{@"locked": @"true"}), @"locked true");
        Check(!LCUpdaterSourceAppIsLocked(@{@"lock": @"0"}), @"lock 0");
        Check(!LCUpdaterSourceAppIsLocked(@{}), @"no lock key");
        Check(!LCUpdaterSourceAppIsLocked(nil), @"nil dict");

        NSURL *redeem = LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"https://xt.example.com/unlock.php?udid="],
            @"00008110-000A1B2C3D4E5F60", @"ABC 123");
        Check([redeem.absoluteString isEqualToString:
            @"https://xt.example.com/unlock.php?udid=00008110-000A1B2C3D4E5F60&code=ABC%20123"],
            @"redeem fills udid= and appends code");

        NSURL *bare = LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"https://h.example.com/unlock"],
            @"UDID1", @"CODE1");
        Check([bare.absoluteString isEqualToString:
            @"https://h.example.com/unlock?udid=UDID1&code=CODE1"],
            @"redeem bare URL");

        Check(LCUpdaterUnlockRedeemURL(nil, @"u", @"c") == nil, @"nil unlock URL");
        Check(LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"https://h/u"], @" ", @"c") == nil, @"blank udid");
        Check(LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"file:///etc/passwd"], @"u", @"c") == nil,
            @"non-http rejected");

        NSURL *appended = LCUpdaterURLByAppendingUDID(
            [NSURL URLWithString:@"https://h/appstore"], @"UDID1");
        Check([appended.absoluteString isEqualToString:
            @"https://h/appstore?udid=UDID1"], @"append udid");
        NSURL *kept = LCUpdaterURLByAppendingUDID(
            [NSURL URLWithString:@"https://h/appstore?udid=OLD"], @"NEW");
        Check([kept.absoluteString isEqualToString:
            @"https://h/appstore?udid=OLD"], @"existing udid kept");

        NSString *message = nil;
        NSData *ok = [@"{\"code\":1,\"msg\":\"解锁成功\"}"
            dataUsingEncoding:NSUTF8StringEncoding];
        Check(LCUpdaterParseUnlockResponse(ok, &message), @"code 1 success");
        Check([message isEqualToString:@"解锁成功"], @"success msg");
        NSData *bad = [@"{\"code\":0,\"msg\":\"解锁码不存在\"}"
            dataUsingEncoding:NSUTF8StringEncoding];
        Check(!LCUpdaterParseUnlockResponse(bad, &message), @"code 0 failure");
        Check([message isEqualToString:@"解锁码不存在"], @"failure msg");
        Check(!LCUpdaterParseUnlockResponse(nil, &message), @"nil data failure");
        Check(message == nil, @"nil data no msg");

        if (failures) {
            NSLog(@"%d unlock policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"All unlock policy tests passed.");
        return 0;
    }
}
