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
    // Sanitizing alone collides: Chinese names all become dashes,
    // "a|b" vs "a-b" merge, long IDs truncate together. Append an
    // FNV-1a hash of the full raw identity (bundle + name, length-
    // prefixed so field boundaries cannot shift) so distinct apps
    // keep distinct identifiers while the same app stays stable.
    NSString *identity = [NSString stringWithFormat:@"%lu:%@|%lu:%@",
        (unsigned long)(bundleIdentifier.length),
        bundleIdentifier ?: @"",
        (unsigned long)(appName.length), appName ?: @""];
    NSData *bytes = [identity dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *rawBytes = bytes.bytes;
    uint64_t hash = 1469598103934665603ULL;
    for (NSUInteger i = 0; i < bytes.length; i++) {
        hash ^= rawBytes[i];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"LCAppUpdater.download.%@.%016llx",
            clean, (unsigned long long)hash];
}
