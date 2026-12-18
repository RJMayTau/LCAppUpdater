// LCAppUpdater — locked (paid) JSON source unlock protocol.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUnlockPolicy.h"

static BOOL LCUpdaterLockValueIsTrue(id value) {
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value boolValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
        return [text isEqualToString:@"1"] || [text isEqualToString:@"true"] ||
               [text isEqualToString:@"yes"];
    }
    return NO;
}

BOOL LCUpdaterSourceAppIsLocked(NSDictionary *appDictionary) {
    if (![appDictionary isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    for (NSString *key in @[@"lock", @"locked", @"islock", @"isLocked", @"is_locked"]) {
        if (appDictionary[key] != nil) {
            return LCUpdaterLockValueIsTrue(appDictionary[key]);
        }
    }
    return NO;
}

static NSString *LCUpdaterTrimmed(NSString *value) {
    return [value isKindOfClass:[NSString class]]
        ? [value stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
}

NSURL *LCUpdaterURLByAppendingUDID(NSURL *url, NSString *udid) {
    NSString *trimmed = LCUpdaterTrimmed(udid);
    if (!url || trimmed.length == 0) {
        return url;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return url;
    }
    NSMutableArray<NSURLQueryItem *> *items =
        [components.queryItems mutableCopy] ?: [NSMutableArray array];
    for (NSURLQueryItem *item in items) {
        if ([item.name caseInsensitiveCompare:@"udid"] == NSOrderedSame) {
            return url;
        }
    }
    [items addObject:[NSURLQueryItem queryItemWithName:@"udid" value:trimmed]];
    components.queryItems = items;
    return components.URL ?: url;
}

NSURL *LCUpdaterUnlockRedeemURL(NSURL *unlockURL, NSString *udid, NSString *code) {
    NSString *trimmedUDID = LCUpdaterTrimmed(udid);
    NSString *trimmedCode = LCUpdaterTrimmed(code);
    if (!unlockURL || trimmedUDID.length == 0 || trimmedCode.length == 0) {
        return nil;
    }
    NSString *scheme = unlockURL.scheme.lowercaseString;
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) {
        return nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:unlockURL resolvingAgainstBaseURL:NO];
    if (!components) {
        return nil;
    }
    NSMutableArray<NSURLQueryItem *> *items =
        [components.queryItems mutableCopy] ?: [NSMutableArray array];
    BOOL hasUDID = NO;
    BOOL hasCode = NO;
    for (NSUInteger i = 0; i < items.count; i++) {
        NSURLQueryItem *item = items[i];
        if ([item.name caseInsensitiveCompare:@"udid"] == NSOrderedSame) {
            // Manifest shape "unlock.php?udid=": fill the empty value;
            // a pre-filled udid is replaced by the entered one.
            items[i] = [NSURLQueryItem queryItemWithName:@"udid" value:trimmedUDID];
            hasUDID = YES;
        } else if ([item.name caseInsensitiveCompare:@"code"] == NSOrderedSame) {
            items[i] = [NSURLQueryItem queryItemWithName:@"code" value:trimmedCode];
            hasCode = YES;
        }
    }
    if (!hasUDID) {
        [items addObject:[NSURLQueryItem queryItemWithName:@"udid" value:trimmedUDID]];
    }
    if (!hasCode) {
        [items addObject:[NSURLQueryItem queryItemWithName:@"code" value:trimmedCode]];
    }
    components.queryItems = items;
    return components.URL;
}

BOOL LCUpdaterParseUnlockResponse(NSData *data, NSString **message) {
    id json = data.length
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
        : nil;
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    NSString *msg = [dict[@"msg"] isKindOfClass:[NSString class]] ? dict[@"msg"] : nil;
    if (msg.length == 0) {
        msg = [dict[@"message"] isKindOfClass:[NSString class]] ? dict[@"message"] : nil;
    }
    BOOL success = NO;
    id code = dict[@"code"];
    if ([code isKindOfClass:[NSNumber class]]) {
        success = [(NSNumber *)code integerValue] == 1;
    } else if ([code isKindOfClass:[NSString class]]) {
        success = [(NSString *)code isEqualToString:@"1"];
    }
    if (!success && msg.length &&
        ([msg containsString:@"成功"] ||
         [msg.lowercaseString containsString:@"success"])) {
        // Some servers answer msg-only; a failure msg never says 成功
        // except "解锁码不存在"-style negations, which contain no 成功.
        success = dict[@"code"] == nil;
    }
    if (message) {
        *message = msg.length ? msg : nil;
    }
    return success;
}
