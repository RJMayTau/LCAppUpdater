// LCAppUpdater — host tests for log redaction policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterLogPolicy.h"

static int LCPass(NSString *name) {
    NSLog(@"PASS %@", name);
    return 0;
}
static int LCFail(NSString *name) {
    NSLog(@"FAIL %@", name);
    return 1;
}
#define CHECK(cond, name) failures += (cond) ? LCPass(name) : LCFail(name)

int main(void) {
    @autoreleasepool {
        int failures = 0;
        CHECK([LCUpdaterLogRedactedLine(nil, nil, nil) isEqualToString:@""],
              @"nil line empty");
        CHECK([LCUpdaterLogRedactedLine(@"token abcdef123456 end",
                                        @"abcdef123456", nil)
                  isEqualToString:@"token *** end"],
              @"exact token redacted");
        CHECK([LCUpdaterLogRedactedLine(@"x abcde y", @"abcde", nil)
                  isEqualToString:@"x abcde y"],
              @"short token kept");
        CHECK([LCUpdaterLogRedactedLine(@"Bearer xyz123", nil, nil)
                  isEqualToString:@"***"],
              @"bearer redacted");
        CHECK([LCUpdaterLogRedactedLine(@"key sk-12345678 end", nil, nil)
                  isEqualToString:@"key *** end"],
              @"sk key redacted");
        CHECK([LCUpdaterLogRedactedLine(@"key sk-1234567 end", nil, nil)
                  isEqualToString:@"key sk-1234567 end"],
              @"short sk kept");
        CHECK([LCUpdaterLogRedactedLine(@"udid=ABC123&x=1", nil, nil)
                  isEqualToString:@"***&x=1"],
              @"udid param redacted");
        CHECK([LCUpdaterLogRedactedLine(@"id 00008030-001234567890ABCD end",
                                        nil, nil)
                  isEqualToString:@"id *** end"],
              @"udid shape redacted");
        CHECK([LCUpdaterLogRedactedLine(@"/home/user/file", nil, @"/home/user")
                  isEqualToString:@"~/file"],
              @"home shortened");
        CHECK([LCUpdaterLogRedactedLine(@"version 1.5.25", nil, nil)
                  isEqualToString:@"version 1.5.25"],
              @"plain line untouched");
        if (failures) {
            NSLog(@"%d failures", failures);
            return 1;
        }
        NSLog(@"all log policy tests passed");
        return 0;
    }
}
