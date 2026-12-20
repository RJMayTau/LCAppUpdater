// LCAppUpdater — background download notification policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import "LCUpdaterBackgroundDownloadPolicy.h"

BOOL LCUpdaterShouldNotifyDownloadOutcome(BOOL backgrounded,
                                          LCUpdaterDownloadOutcome outcome) {
    if (!backgrounded) { return NO; }
    return outcome == LCUpdaterDownloadOutcomeSucceeded ||
           outcome == LCUpdaterDownloadOutcomeFailed;
}

NSString *LCUpdaterDownloadNotificationIdentifier(
    NSString *bundleIdentifier, NSString *appName) {
    NSString *raw = bundleIdentifier.length ? bundleIdentifier
                    : (appName.length ? appName : @"app");
    NSMutableString *clean = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"];
    for (NSUInteger i = 0; i < raw.length && clean.length < 120; i++) {
        unichar c = [raw characterAtIndex:i];
        [clean appendString:[allowed characterIsMember:c]
            ? [NSString stringWithCharacters:&c length:1] : @"-"];
    }
    if (!clean.length) { clean = [@"app" mutableCopy]; }
    return [@"LCAppUpdater.download." stringByAppendingString:clean];
}
