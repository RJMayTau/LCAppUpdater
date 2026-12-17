// LCAppUpdater — shared numerical version ordering and installed identity.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterVersionOrder.h"

static NSString *LCUpdaterVersionSafeString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

static void LCUpdaterParseVersion(NSString *raw,
                                  NSMutableArray<NSNumber *> **outNums,
                                  NSString **outSuffix) {
    *outNums = [NSMutableArray array];
    *outSuffix = @"";
    NSString *text = [LCUpdaterVersionSafeString(raw) stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return;
    }
    if ([text.lowercaseString hasPrefix:@"v"] && text.length > 1) {
        unichar c = [text characterAtIndex:1];
        if (c >= '0' && c <= '9') {
            text = [text substringFromIndex:1];
        }
    }
    NSMutableString *suffix = [NSMutableString string];
    NSUInteger i = 0;
    NSUInteger len = text.length;
    while (i < len) {
        unichar ch = [text characterAtIndex:i];
        if (ch >= '0' && ch <= '9') {
            NSUInteger start = i;
            while (i < len) {
                unichar d = [text characterAtIndex:i];
                if (d < '0' || d > '9') {
                    break;
                }
                i++;
            }
            long long value = [[text substringWithRange:NSMakeRange(start, i - start)] longLongValue];
            [*outNums addObject:@(value)];
            if (i < len && [text characterAtIndex:i] == '.') {
                i++;
                continue;
            }
            break;
        } else {
            break;
        }
    }
    if (i < len) {
        NSString *rest = [[text substringFromIndex:i] stringByTrimmingCharactersInSet:
                          [NSCharacterSet characterSetWithCharactersInString:@".-+_ "]];
        if (rest.length) {
            [suffix appendString:rest.lowercaseString];
        }
    }
    *outSuffix = [suffix copy];
}

NSComparisonResult LCUpdaterVersionCompare(NSString *a,
                                           NSString *aBuild,
                                           NSString *b,
                                           NSString *bBuild) {
    NSMutableArray<NSNumber *> *an = nil;
    NSMutableArray<NSNumber *> *bn = nil;
    NSString *as = nil;
    NSString *bs = nil;
    LCUpdaterParseVersion(a, &an, &as);
    LCUpdaterParseVersion(b, &bn, &bs);
    NSUInteger count = MAX(an.count, bn.count);
    for (NSUInteger i = 0; i < count; i++) {
        long long av = i < an.count ? an[i].longLongValue : 0;
        long long bv = i < bn.count ? bn[i].longLongValue : 0;
        if (av < bv) {
            return NSOrderedAscending;
        }
        if (av > bv) {
            return NSOrderedDescending;
        }
    }
    BOOL aPre = as.length > 0;
    BOOL bPre = bs.length > 0;
    if (aPre != bPre) {
        return aPre ? NSOrderedAscending : NSOrderedDescending;
    }
    if (aPre && bPre) {
        NSComparisonResult suffix = [as compare:bs options:NSNumericSearch];
        if (suffix != NSOrderedSame) {
            return suffix;
        }
    }
    if (LCUpdaterVersionSafeString(aBuild).length || LCUpdaterVersionSafeString(bBuild).length) {
        NSMutableArray<NSNumber *> *abn = nil;
        NSMutableArray<NSNumber *> *bbn = nil;
        NSString *absuf = nil;
        NSString *bbsuf = nil;
        LCUpdaterParseVersion(aBuild, &abn, &absuf);
        LCUpdaterParseVersion(bBuild, &bbn, &bbsuf);
        if (abn.count || bbn.count) {
            NSUInteger bcount = MAX(abn.count, bbn.count);
            for (NSUInteger i = 0; i < bcount; i++) {
                long long av = i < abn.count ? abn[i].longLongValue : 0;
                long long bv = i < bbn.count ? bbn[i].longLongValue : 0;
                if (av < bv) {
                    return NSOrderedAscending;
                }
                if (av > bv) {
                    return NSOrderedDescending;
                }
            }
        } else {
            NSString *ab = LCUpdaterVersionSafeString(aBuild) ?: @"";
            NSString *bb = LCUpdaterVersionSafeString(bBuild) ?: @"";
            NSComparisonResult build = [ab compare:bb options:NSNumericSearch];
            if (build != NSOrderedSame) {
                return build;
            }
        }
    }
    return NSOrderedSame;
}

BOOL LCUpdaterVersionsAreComparable(NSString *a, NSString *b) {
    NSMutableArray<NSNumber *> *an = nil;
    NSMutableArray<NSNumber *> *bn = nil;
    NSString *as = nil;
    NSString *bs = nil;
    LCUpdaterParseVersion(a, &an, &as);
    LCUpdaterParseVersion(b, &bn, &bs);
    return an.count > 0 && bn.count > 0;
}

BOOL LCUpdaterVersionIsNumeric(NSString *value) {
    NSMutableArray<NSNumber *> *numbers = nil;
    NSString *suffix = nil;
    LCUpdaterParseVersion(value, &numbers, &suffix);
    return numbers.count > 0;
}

BOOL LCUpdaterVersionIsOlder(NSString *installed,
                             NSString *installedBuild,
                             NSString *latest,
                             NSString *latestBuild) {
    if (LCUpdaterVersionSafeString(latest).length == 0) {
        return NO;
    }
    if (LCUpdaterVersionSafeString(installed).length == 0) {
        return YES;
    }
    if (!LCUpdaterVersionsAreComparable(installed, latest)) {
        NSString *ia = [LCUpdaterVersionSafeString(installed) lowercaseString] ?: @"";
        NSString *lb = [LCUpdaterVersionSafeString(latest) lowercaseString] ?: @"";
        if ([ia isEqualToString:lb]) {
            NSString *ib = LCUpdaterVersionSafeString(installedBuild) ?: @"";
            NSString *lbb = LCUpdaterVersionSafeString(latestBuild) ?: @"";
            return ib.length && lbb.length
                ? ![ib isEqualToString:lbb] &&
                    [ib compare:lbb options:NSNumericSearch] == NSOrderedAscending
                : NO;
        }
        return NO;
    }
    return LCUpdaterVersionCompare(installed, installedBuild, latest, latestBuild) == NSOrderedAscending;
}

BOOL LCUpdaterVersionMatchesInstalled(NSString *version,
                                      NSString *buildVersion,
                                      NSString *installedVersion,
                                      NSString *installedBuild) {
    NSString *iv = LCUpdaterVersionSafeString(installedVersion) ?: @"";
    NSString *sv = LCUpdaterVersionSafeString(version) ?: @"";
    if (iv.length == 0 || sv.length == 0) {
        return NO;
    }
    if (LCUpdaterVersionCompare(iv, installedBuild, sv, buildVersion) == NSOrderedSame) {
        return YES;
    }
    NSString *ia = iv.lowercaseString;
    NSString *sb = sv.lowercaseString;
    if ([ia hasPrefix:@"v"]) {
        ia = [ia substringFromIndex:1];
    }
    if ([sb hasPrefix:@"v"]) {
        sb = [sb substringFromIndex:1];
    }
    // Equal version (ignoring a leading v) is current when either
    // build is unknown; only two known, different builds differ.
    return [ia isEqualToString:sb] &&
        (LCUpdaterVersionSafeString(installedBuild).length == 0 ||
         LCUpdaterVersionSafeString(buildVersion).length == 0 ||
         [LCUpdaterVersionSafeString(installedBuild) isEqualToString:
          LCUpdaterVersionSafeString(buildVersion)]);
}
