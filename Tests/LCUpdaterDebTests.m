// LCAppUpdater — .deb extraction tests (D06).
#import <Foundation/Foundation.h>
#import "LCUpdaterDeb.h"
static int failures = 0;
#define CHECK(c) do { if (!(c)) { failures++; NSLog(@"FAIL %d %s", __LINE__, #c); } } while (0)
int main(void) {
    @autoreleasepool {
        NSError *error = nil;
        CHECK((LCUpdaterDebExtractDylibs([NSData data], &error) == nil));
        CHECK(error != nil);
        error = nil;
        CHECK((LCUpdaterDebExtractDylibs([@"not an archive" dataUsingEncoding:NSUTF8StringEncoding], &error) == nil));
        // ar magic but no data member
        NSMutableData *ar = [NSMutableData dataWithBytes:"!<arch>\n" length:8];
        error = nil;
        CHECK((LCUpdaterDebExtractDylibs(ar, &error) == nil));
        if (failures) { NSLog(@"%d failures", failures); return 1; }
        NSLog(@"Deb tests passed");
    }
    return 0;
}
