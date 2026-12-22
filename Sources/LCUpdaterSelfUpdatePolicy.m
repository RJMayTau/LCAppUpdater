// LCAppUpdater — pure self-update decision helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSelfUpdatePolicy.h"
#import "LCUpdaterSafeValuePolicy.h"
#import "LCUpdaterVersionOrder.h"

BOOL LCUpdaterSelfUpdateVersionIsNewer(NSString *installedVersion,
                                       NSString *candidateVersion) {
    if (!candidateVersion.length) {
        return NO;
    }
    if (!installedVersion.length) {
        return YES; // unknown installed: latest counts as available
    }
    if (LCUpdaterVersionCompare(installedVersion, nil,
                                candidateVersion, nil) ==
        NSOrderedSame) {
        return NO;
    }
    return LCUpdaterVersionIsOlder(installedVersion, nil,
                                   candidateVersion, nil);
}

NSString *LCUpdaterSelfUpdateVersionFromTag(id tag) {
    NSString *text = LCSafeString(tag);
    if ([text hasPrefix:@"v"] || [text hasPrefix:@"V"]) {
        return [text substringFromIndex:1];
    }
    return text ?: @"";
}

BOOL LCUpdaterIsSHA256HexString(NSString *value) {
    if (value.length != 64) return NO;
    return [value rangeOfCharacterFromSet:
        [[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789abcdefABCDEF"] invertedSet]].location == NSNotFound;
}

NSString *LCUpdaterAssetSHA256FromDigest(id digest) {
    NSString *text = LCSafeString(digest);
    if ([text hasPrefix:@"sha256:"]) {
        return [text substringFromIndex:@"sha256:".length];
    }
    return nil;
}
