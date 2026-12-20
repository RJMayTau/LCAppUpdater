// LCAppUpdater — installed release-tag alias policy (issue #32).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import "LCUpdaterReleaseAliasPolicy.h"

static NSString *LCUpdaterAliasCleanVersion(NSString *version) {
    if (![version isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange paren = [trimmed rangeOfString:@" (" options:NSBackwardsSearch];
    if (paren.location != NSNotFound && [trimmed hasSuffix:@")"]) {
        trimmed = [trimmed substringToIndex:paren.location];
    }
    if (trimmed.length > 1 &&
        ([trimmed hasPrefix:@"v"] || [trimmed hasPrefix:@"V"])) {
        unichar next = [trimmed characterAtIndex:1];
        if (next >= '0' && next <= '9') trimmed = [trimmed substringFromIndex:1];
    }
    return trimmed.length ? trimmed.lowercaseString : nil;
}
static NSString *LCUpdaterAliasCleanBundle(NSString *bundle) {
    if (![bundle isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [bundle stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed.lowercaseString : nil;
}
NSString *LCUpdaterReleaseAliasKey(NSString *bundleIdentifier,
                                   NSString *declaredVersion) {
    NSString *bundle = LCUpdaterAliasCleanBundle(bundleIdentifier);
    NSString *declared = LCUpdaterAliasCleanVersion(declaredVersion);
    if (!bundle.length || !declared.length) return nil;
    return [NSString stringWithFormat:@"%@|%@", bundle, declared];
}
static NSString * const LCUpdaterReleaseAliasesDefaultsKey =
    @"LCAppUpdaterInstalledReleaseAliases";
void LCUpdaterRecordInstalledReleaseAlias(NSString *bundleIdentifier,
                                          NSString *declaredVersion,
                                          NSString *actualVersion,
                                          NSString *actualBuild) {
    NSString *key = LCUpdaterReleaseAliasKey(bundleIdentifier, declaredVersion);
    NSString *actual = LCUpdaterAliasCleanVersion(actualVersion);
    NSString *declared = LCUpdaterAliasCleanVersion(declaredVersion);
    if (!key.length || !actual.length ||
        [actual isEqualToString:declared]) {
        return; // only mismatches need an alias
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id stored = [defaults objectForKey:LCUpdaterReleaseAliasesDefaultsKey];
    NSMutableDictionary *aliases =
        [stored isKindOfClass:[NSDictionary class]]
            ? [stored mutableCopy] : [NSMutableDictionary dictionary];
    NSString *build = [actualBuild isKindOfClass:[NSString class]]
        ? [actualBuild stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    aliases[key] = build.length
        ? [NSString stringWithFormat:@"%@ (%@)", actual, build] : actual;
    while (aliases.count > 200) {
        [aliases removeObjectForKey:aliases.allKeys.firstObject];
    }
    [defaults setObject:aliases forKey:LCUpdaterReleaseAliasesDefaultsKey];
}
BOOL LCUpdaterReleaseAliasDictionaryMatches(NSDictionary *aliases,
                                            NSString *bundleIdentifier,
                                            NSString *declaredVersion,
                                            NSString *installedVersion,
                                            NSString *installedBuild) {
    NSString *key = LCUpdaterReleaseAliasKey(bundleIdentifier, declaredVersion);
    if (!key.length || ![aliases isKindOfClass:[NSDictionary class]]) return NO;
    id recorded = aliases[key];
    if (![recorded isKindOfClass:[NSString class]]) return NO;
    NSString *recordedVersion = LCUpdaterAliasCleanVersion(recorded);
    NSString *installed = LCUpdaterAliasCleanVersion(installedVersion);
    if (!recordedVersion.length || !installed.length ||
        ![recordedVersion isEqualToString:installed]) {
        return NO;
    }
    // Build, when recorded, must also match.
    NSRange paren = [(NSString *)recorded rangeOfString:@" ("
                                                options:NSBackwardsSearch];
    if (paren.location != NSNotFound && [(NSString *)recorded hasSuffix:@")"]) {
        NSString *recordedBuild = [(NSString *)recorded substringWithRange:
            NSMakeRange(paren.location + 2,
                        [(NSString *)recorded length] - paren.location - 3)];
        NSString *build = [installedBuild isKindOfClass:[NSString class]]
            ? [installedBuild stringByTrimmingCharactersInSet:
                  [NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
        return build.length && [build isEqualToString:recordedBuild];
    }
    return YES;
}
BOOL LCUpdaterInstalledReleaseAliasMatches(NSString *bundleIdentifier,
                                           NSString *declaredVersion,
                                           NSString *installedVersion,
                                           NSString *installedBuild) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterReleaseAliasesDefaultsKey];
    return LCUpdaterReleaseAliasDictionaryMatches(
        [stored isKindOfClass:[NSDictionary class]] ? stored : nil,
        bundleIdentifier, declaredVersion, installedVersion, installedBuild);
}
