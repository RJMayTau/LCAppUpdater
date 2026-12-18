#import "LCUpdaterIPAInfo.h"
#import <zlib.h>
#include <string.h>

@implementation LCUpdaterIPAInfo
@end

static uint16_t LE16(const uint8_t *p){return p[0]|(p[1]<<8);}
static uint32_t LE32(const uint8_t *p){return p[0]|(p[1]<<8)|(p[2]<<16)|((uint32_t)p[3]<<24);}

LCUpdaterIPAInfo *LCUpdaterReadIPAInfo(NSString *path) {
    if (!path.length) return nil;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return nil;
    @try {
        unsigned long long fileSize = [fh seekToEndOfFile];
        if (fileSize < 22 || fileSize > (unsigned long long)4*1024*1024*1024ULL) return nil;
        // End of central directory: search last 64KB+22.
        unsigned long long tailLen = MIN(fileSize, 65557ULL);
        [fh seekToFileOffset:fileSize - tailLen];
        NSData *tail = [fh readDataOfLength:(NSUInteger)tailLen];
        const uint8_t *tb = tail.bytes;
        NSInteger eocd = -1;
        for (NSInteger i = (NSInteger)tail.length - 22; i >= 0; i--) {
            if (LE32(tb+i) == 0x06054b50) { eocd = i; break; }
        }
        if (eocd < 0) return nil;
        uint32_t cdSize = LE32(tb+eocd+12);
        uint32_t cdOffset = LE32(tb+eocd+16);
        if (cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) return nil; // zip64 unsupported
        if ((unsigned long long)cdOffset + cdSize > fileSize || cdSize > 64*1024*1024) return nil;
        [fh seekToFileOffset:cdOffset];
        NSData *cd = [fh readDataOfLength:cdSize];
        const uint8_t *p = cd.bytes; NSUInteger remaining = cd.length;
        NSString *bestName = nil; uint32_t bestLocal = 0, bestComp = 0, bestUncomp = 0; uint16_t bestMethod = 0;
        while (remaining >= 46 && LE32(p) == 0x02014b50) {
            uint16_t method = LE16(p+10);
            uint32_t comp = LE32(p+20), uncomp = LE32(p+24);
            uint16_t nameLen = LE16(p+28), extraLen = LE16(p+30), commentLen = LE16(p+32);
            uint32_t local = LE32(p+42);
            NSUInteger entryLen = 46 + nameLen + extraLen + commentLen;
            if (entryLen > remaining) break;
            NSString *name = [[NSString alloc] initWithBytes:p+46 length:nameLen encoding:NSUTF8StringEncoding];
            // Payload/<App>.app/Info.plist exactly (not nested PlugIns/Watch).
            NSArray *parts = [name componentsSeparatedByString:@"/"];
            if (parts.count == 3 && [parts[0] isEqualToString:@"Payload"] &&
                [parts[1] hasSuffix:@".app"] && [parts[2] isEqualToString:@"Info.plist"] &&
                uncomp > 0 && uncomp <= 4*1024*1024 && comp <= 4*1024*1024) {
                bestName = name; bestLocal = local; bestComp = comp; bestUncomp = uncomp; bestMethod = method;
                break;
            }
            p += entryLen; remaining -= entryLen;
        }
        if (!bestName) return nil;
        [fh seekToFileOffset:bestLocal];
        NSData *lh = [fh readDataOfLength:30];
        if (lh.length < 30 || LE32(lh.bytes) != 0x04034b50) return nil;
        uint16_t ln = LE16((const uint8_t*)lh.bytes+26), le = LE16((const uint8_t*)lh.bytes+28);
        [fh seekToFileOffset:bestLocal + 30 + ln + le];
        NSData *compData = [fh readDataOfLength:bestComp];
        if (compData.length != bestComp) return nil;
        NSData *plistData = nil;
        if (bestMethod == 0) {
            plistData = compData;
        } else if (bestMethod == 8) {
            NSMutableData *out = [NSMutableData dataWithLength:bestUncomp];
            z_stream zs = {0};
            zs.next_in = (Bytef *)compData.bytes; zs.avail_in = (uInt)compData.length;
            zs.next_out = out.mutableBytes; zs.avail_out = (uInt)out.length;
            if (inflateInit2(&zs, -15) != Z_OK) return nil;
            int rc = inflate(&zs, Z_FINISH);
            inflateEnd(&zs);
            if ((rc != Z_STREAM_END && rc != Z_OK) || zs.total_out != bestUncomp) return nil;
            plistData = out;
        } else return nil;
        id plist = [NSPropertyListSerialization propertyListWithData:plistData options:0 format:NULL error:nil];
        if (![plist isKindOfClass:[NSDictionary class]]) return nil;
        NSDictionary *d = plist;
        LCUpdaterIPAInfo *info = [[LCUpdaterIPAInfo alloc] init];
        info.fileSize = (int64_t)fileSize;
        id v;
        v = d[@"CFBundleIdentifier"]; if ([v isKindOfClass:[NSString class]]) info.bundleIdentifier = v;
        v = d[@"CFBundleShortVersionString"]; if ([v isKindOfClass:[NSString class]]) info.version = v;
        v = d[@"CFBundleVersion"]; if ([v isKindOfClass:[NSString class]]) info.buildVersion = v;
        v = d[@"CFBundleDisplayName"]; if ([v isKindOfClass:[NSString class]] && [v length]) info.displayName = v;
        if (!info.displayName) { v = d[@"CFBundleName"]; if ([v isKindOfClass:[NSString class]]) info.displayName = v; }
        v = d[@"MinimumOSVersion"]; if ([v isKindOfClass:[NSString class]]) info.minimumOSVersion = v;
        if (!info.version.length) info.version = info.buildVersion;
        return info.bundleIdentifier.length || info.version.length ? info : nil;
    } @catch (__unused NSException *e) {
        return nil;
    } @finally {
        [fh closeFile];
    }
}
