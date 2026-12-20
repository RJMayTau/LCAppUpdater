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

/// De-zeroed numeric run ("007" -> "7", "000" -> "0"), kept as a
/// string so components past longLong range stay distinct in
/// canonical identity even where ordering saturates.
static NSString *LCUpdaterDezeroedRun(NSString *run) {
    NSUInteger i = 0;
    while (i + 1 < run.length && [run characterAtIndex:i] == '0') {
        i++;
    }
    return i ? [run substringFromIndex:i] : run;
}

/// YES when every character is alphanumeric or one of the
/// comparator's suffix separators. A clean suffix canonicalizes
/// to alpha/numeric tokens; anything else (crafted punctuation,
/// identity separators) must keep its exact spelling so two
/// different components can never collapse into one identity.
static BOOL LCUpdaterSuffixIsClean(NSString *suffix) {
    NSCharacterSet *clean = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyz"
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            @"0123456789.-+_: "];
    return [suffix rangeOfCharacterFromSet:
                [clean invertedSet]].location == NSNotFound;
}

/// Canonical suffix: lowercased alpha/numeric tokens joined by
/// ".", separators dropped, numeric tokens de-zeroed. This is
/// the one suffix shape both ordering and identity use, so
/// "beta.1" / "beta1" / "Beta01" / ":beta" respellings compare
/// equal AND dedupe equal. A dirty suffix keeps its lowercased
/// exact spelling (separators trimmed) for ordering.
static NSString *LCUpdaterCanonicalSuffix(NSString *rest) {
    NSString *trimmed = [rest stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:
            @".-+_: "]];
    if (!trimmed.length) {
        return @"";
    }
    if (!LCUpdaterSuffixIsClean(trimmed)) {
        return trimmed.lowercaseString;
    }
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    NSUInteger i = 0;
    NSUInteger len = trimmed.length;
    while (i < len) {
        unichar ch = [trimmed characterAtIndex:i];
        BOOL digit = ch >= '0' && ch <= '9';
        BOOL alpha = (ch >= 'a' && ch <= 'z') ||
                     (ch >= 'A' && ch <= 'Z');
        if (!digit && !alpha) {
            i++; // separator between tokens
            continue;
        }
        NSUInteger start = i;
        while (i < len) {
            unichar c = [trimmed characterAtIndex:i];
            BOOL cDigit = c >= '0' && c <= '9';
            BOOL cAlpha = (c >= 'a' && c <= 'z') ||
                          (c >= 'A' && c <= 'Z');
            if (digit ? !cDigit : !cAlpha) {
                break;
            }
            i++;
        }
        NSString *token =
            [trimmed substringWithRange:NSMakeRange(start, i - start)];
        [tokens addObject:digit ? LCUpdaterDezeroedRun(token)
                                : token.lowercaseString];
    }
    return [tokens componentsJoinedByString:@"."];
}

/// The one shared parse: numeric dot components plus the
/// canonical suffix. Ordering, comparability and canonical
/// identity all read this, never a private re-parse.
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
        *outSuffix = LCUpdaterCanonicalSuffix(
            [text substringFromIndex:i]);
    }
}

NSString *LCUpdaterVersionCanonicalComponent(NSString *value,
                                             BOOL isBuild) {
    NSString *text = [LCUpdaterVersionSafeString(value)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        return @"";
    }
    NSString *body = text;
    if (body.length > 1 &&
        ([body characterAtIndex:0] == 'v' ||
         [body characterAtIndex:0] == 'V')) {
        unichar next = [body characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            body = [body substringFromIndex:1];
        }
    }
    // Numeric dot components, parsed exactly as the comparator
    // parses them (a dot is consumed even when no digit follows,
    // leaving the rest to the suffix).
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    NSUInteger i = 0;
    NSUInteger len = body.length;
    while (i < len) {
        unichar ch = [body characterAtIndex:i];
        if (ch < '0' || ch > '9') {
            break;
        }
        NSUInteger start = i;
        while (i < len) {
            unichar d = [body characterAtIndex:i];
            if (d < '0' || d > '9') {
                break;
            }
            i++;
        }
        [components addObject:LCUpdaterDezeroedRun(
            [body substringWithRange:NSMakeRange(start, i - start)])];
        if (i < len && [body characterAtIndex:i] == '.') {
            i++;
            continue;
        }
        break;
    }
    NSString *rest = i < len ? [body substringFromIndex:i] : @"";
    if (!components.count) {
        // Non-numeric component ("Beta01"): the whole text is
        // the suffix. Clean spellings tokenize like a suffix;
        // dirty ones keep their lowercased exact spelling.
        return LCUpdaterSuffixIsClean(body)
            ? LCUpdaterCanonicalSuffix(body)
            : text.lowercaseString;
    }
    if (isBuild) {
        // The comparator ignores a numeric build's suffix
        // entirely ("20a" == "20b" == "20"), so identity must
        // too, or the respelling re-alerts.
        rest = @"";
    } else if (rest.length && !LCUpdaterSuffixIsClean(rest)) {
        // Crafted punctuation in a version suffix: exact
        // trimmed spelling, never a collapsed identity.
        return text;
    }
    NSUInteger minimum = isBuild ? 1 : 2;
    while (components.count > minimum &&
           [components.lastObject isEqualToString:@"0"]) {
        [components removeLastObject];
    }
    while (components.count < minimum) {
        [components addObject:@"0"];
    }
    NSString *normalized = [components componentsJoinedByString:@"."];
    NSString *suffix = LCUpdaterCanonicalSuffix(rest);
    return suffix.length
        ? [NSString stringWithFormat:@"%@-%@", normalized, suffix]
        : normalized;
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
            // Neither build is numeric: compare canonical
            // spellings, so "Beta01" and "beta1" are the same
            // build here exactly as they are in dedupe identity.
            NSString *ab = LCUpdaterVersionCanonicalComponent(
                aBuild, YES);
            NSString *bb = LCUpdaterVersionCanonicalComponent(
                bBuild, YES);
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
