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
        // tar GNU longname over the 4096 cap is corrupt, not a
        // multi-MB name allocation.
        {
            NSMutableData *tar = [NSMutableData dataWithLength:512];
            uint8_t *h = tar.mutableBytes;
            memcpy(h, "././@LongLink", 13);
            memcpy(h + 124, "00000011610\0", 12); // octal 5000
            h[156] = 'L';
            [tar appendData:[NSMutableData dataWithLength:5120]];
            NSMutableData *deb = [NSMutableData dataWithBytes:"!<arch>\n" length:8];
            char header[61];
            snprintf(header, sizeof(header),
                     "data.tar/       %-12s%-6s%-6s%-8s%-10lu`\n",
                     "0", "0", "0", "100644",
                     (unsigned long)tar.length);
            [deb appendBytes:header length:60];
            [deb appendData:tar];
            if (tar.length % 2) { [deb appendBytes:"\n" length:1]; }
            error = nil;
            CHECK((LCUpdaterDebExtractDylibs(deb, &error) == nil));
            CHECK(error != nil);
        }
        if (failures) { NSLog(@"%d failures", failures); return 1; }
        NSLog(@"Deb tests passed");
    }
    return 0;
}
