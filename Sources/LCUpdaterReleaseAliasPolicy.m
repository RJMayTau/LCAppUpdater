// LCAppUpdater — installed release-tag alias policy (issue #32).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import "LCUpdaterReleaseAliasPolicy.h"

static const NSTimeInterval LCUpdaterReleaseAliasLifetime =
    100 * 365.25 * 24 * 60 * 60; // effectively permanent: expiry reintroduced #32

/// Split a trailing " (build)" suffix with the same rules as
/// LCUpdaterSplitArchiveVersion: only a final parenthesised
/// group with no nested parens/space inside is a build; anything
/// else (e.g. "1.2.7 (beta build)") is part of the version as
/// written and is never stripped away.
static void LCUpdaterAliasSplitVersion(NSString *version,
                                       NSString **outClean,
                                       NSString **outBuild) {
    if (outClean) *outClean = nil;
    if (outBuild) *outBuild = nil;
    if (![version isKindOfClass:[NSString class]]) return;
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *clean = trimmed;
    NSString *build = nil;
    if ([trimmed hasSuffix:@")"]) {
        NSRange open = [trimmed rangeOfString:@" ("
                                      options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *inner = [trimmed substringWithRange:
                NSMakeRange(open.location + 2,
                            trimmed.length - open.location - 3)];
            NSString *innerTrimmed = [inner
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
            if (innerTrimmed.length &&
                [innerTrimmed rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"() \t"]].location == NSNotFound) {
                clean = [trimmed substringToIndex:open.location];
                build = innerTrimmed;
            }
        }
    }
    if (outClean) *outClean = clean.length ? clean : nil;
    if (outBuild) *outBuild = build;
}
static NSString *LCUpdaterAliasCleanVersion(NSString *version) {
    NSString *trimmed = nil;
    LCUpdaterAliasSplitVersion(version, &trimmed, NULL);
    if (!trimmed.length) return nil;
    if (trimmed.length > 1 &&
        ([trimmed hasPrefix:@"v"] || [trimmed hasPrefix:@"V"])) {
        unichar next = [trimmed characterAtIndex:1];
        if (next >= '0' && next <= '9') trimmed = [trimmed substringFromIndex:1];
    }
    return trimmed.length ? trimmed.lowercaseString : nil;
}
static NSString *LCUpdaterAliasCleanField(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}
/// Declared version/build normalized as one identity: a
/// declared "1.2.7 (7)" with no separate build is version 1.2.7
/// build 7, exactly like the record path that split the archive
/// version — so recording and querying agree in both directions
/// instead of the suffix being stripped and the build lost. An
/// explicit declared build wins over the suffix.
static void LCUpdaterAliasDeclaredIdentity(NSString *declaredVersion,
                                           NSString *declaredBuild,
                                           NSString **outDeclared,
                                           NSString **outBuild) {
    NSString *suffixBuild = nil;
    LCUpdaterAliasSplitVersion(declaredVersion, NULL, &suffixBuild);
    if (outDeclared) {
        *outDeclared = LCUpdaterAliasCleanVersion(declaredVersion);
    }
    if (outBuild) {
        *outBuild = LCUpdaterAliasCleanField(declaredBuild) ?:
            suffixBuild;
    }
}
static NSString *LCUpdaterAliasCleanSourceKey(NSString *sourceKey) {
    NSString *trimmed = LCUpdaterAliasCleanField(sourceKey);
    if (!trimmed.length) return nil;
    // Callers pass keys from the shared normalized key space
    // (gh:owner/repo or canonical source URL); only fold the
    // GitHub form's case and a trailing slash here.
    if ([trimmed.lowercaseString hasPrefix:@"gh:"]) {
        trimmed = trimmed.lowercaseString;
    }
    while ([trimmed hasSuffix:@"/"] && trimmed.length > 1) {
        trimmed = [trimmed substringToIndex:trimmed.length - 1];
    }
    return trimmed.length ? trimmed : nil;
}
NSString *LCUpdaterReleaseAliasKey(NSString *installedBundleIdentifier,
                                   NSString *sourceKey,
                                   NSString *declaredVersion,
                                   NSString *declaredBuild,
                                   NSString *assetKey) {
    NSString *bundle = LCUpdaterAliasCleanField(installedBundleIdentifier);
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    NSString *declared = nil;
    NSString *declaredBuildNormalized = nil;
    LCUpdaterAliasDeclaredIdentity(declaredVersion, declaredBuild,
                                   &declared,
                                   &declaredBuildNormalized);
    // Asset identity is required: without it two variants of one
    // release (same tag, different assets) would suppress each
    // other, and a legacy record keyed without it must never
    // match (fail closed).
    NSString *asset = LCUpdaterAliasCleanField(assetKey);
    if (!bundle.length || !source.length || !declared.length ||
        !asset.length) return nil;
    NSString *build = declaredBuildNormalized ?: @"";
    // Length-prefixed fields: no separator collision between parts.
    return [NSString stringWithFormat:
        @"%lu:%@|%lu:%@|%lu:%@|%lu:%@|%lu:%@",
        (unsigned long)bundle.lowercaseString.length,
        bundle.lowercaseString,
        (unsigned long)source.length, source,
        (unsigned long)declared.length, declared,
        (unsigned long)build.length, build,
        (unsigned long)asset.length, asset];
}
static BOOL LCUpdaterAliasRecordExpired(id record, NSTimeInterval now) {
    if (![record isKindOfClass:[NSDictionary class]]) return YES;
    id expires = ((NSDictionary *)record)[@"expiresAt"];
    if (![expires isKindOfClass:[NSNumber class]]) return YES;
    NSTimeInterval expiry = [(NSNumber *)expires doubleValue];
    return !(expiry > 0) || now >= expiry;
}
NSDictionary *LCUpdaterReleaseAliasDictionaryRecording(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *actualVersion,
    NSString *actualBuild,
    NSTimeInterval now) {
    NSString *key = LCUpdaterReleaseAliasKey(
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey);
    NSString *actual = LCUpdaterAliasCleanVersion(actualVersion);
    NSString *declared = nil;
    NSString *declaredBuildNormalized = nil;
    LCUpdaterAliasDeclaredIdentity(declaredVersion, declaredBuild,
                                   &declared,
                                   &declaredBuildNormalized);
    if (!key.length || !actual.length || !declared.length) {
        return aliases ?: @{};
    }
    NSMutableDictionary *result = [aliases isKindOfClass:[NSDictionary class]]
        ? [aliases mutableCopy] : [NSMutableDictionary dictionary];
    // Sweep expired/legacy records on every write.
    for (NSString *existing in [result.allKeys copy]) {
        if (LCUpdaterAliasRecordExpired(result[existing], now)) {
            [result removeObjectForKey:existing];
        }
    }
    NSString *declaredBuildClean = declaredBuildNormalized;
    NSString *actualBuildClean = LCUpdaterAliasCleanField(actualBuild);
    if ([actual isEqualToString:declared] &&
        (!declaredBuildClean.length ||
         [declaredBuildClean isEqualToString:actualBuildClean])) {
        // The source now ships what it declares: any stale alias
        // for this exact key must not hide a real update.
        [result removeObjectForKey:key];
        return [result copy];
    }
    // A proven install overwrites any live record for this exact
    // asset and extends the expiry: a same-tag repack's new
    // actual version/build replaces the first one seen, so the
    // repack does not re-report as an update forever. (Callers
    // only record uniquely attributed proven installs.)
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    record[@"actualVersion"] = actual;
    if (actualBuildClean.length) {
        record[@"actualBuild"] = actualBuildClean;
    }
    record[@"recordedAt"] = @(now);
    record[@"expiresAt"] = @(now + LCUpdaterReleaseAliasLifetime);
    result[key] = [record copy];
    while (result.count > 200) {
        // Evict the oldest other record, never the one just
        // written (allKeys order is arbitrary).
        NSString *oldestKey = nil;
        NSTimeInterval oldestAt = 0;
        for (NSString *existing in result.allKeys) {
            if ([existing isEqualToString:key]) continue;
            id value = ((NSDictionary *)result[existing])[
                @"recordedAt"];
            NSTimeInterval recordedAt =
                [value isKindOfClass:[NSNumber class]]
                    ? [(NSNumber *)value doubleValue] : 0;
            if (!oldestKey || recordedAt < oldestAt) {
                oldestKey = existing;
                oldestAt = recordedAt;
            }
        }
        if (!oldestKey) break;
        [result removeObjectForKey:oldestKey];
    }
    return [result copy];
}
BOOL LCUpdaterReleaseAliasDictionaryMatches(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *installedVersion,
    NSString *installedBuild,
    NSTimeInterval now) {
    NSString *key = LCUpdaterReleaseAliasKey(
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey);
    if (!key.length || ![aliases isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    id record = aliases[key];
    if (LCUpdaterAliasRecordExpired(record, now)) return NO;
    NSString *recorded = LCUpdaterAliasCleanVersion(
        ((NSDictionary *)record)[@"actualVersion"]);
    NSString *installed = LCUpdaterAliasCleanVersion(installedVersion);
    if (!recorded.length || !installed.length ||
        ![recorded isEqualToString:installed]) {
        return NO;
    }
    NSString *recordedBuild = LCUpdaterAliasCleanField(
        ((NSDictionary *)record)[@"actualBuild"]);
    if (!recordedBuild.length) return YES;
    NSString *build = LCUpdaterAliasCleanField(installedBuild);
    return build.length && [build isEqualToString:recordedBuild];
}
/// Parse a length-prefixed alias key back into its fields
/// (bundle, source, declared, declaredBuild, asset). Returns nil
/// for anything not exactly that shape (legacy keys fail closed).
static NSArray<NSString *> *LCUpdaterAliasKeyFields(NSString *key) {
    if (![key isKindOfClass:[NSString class]] || !key.length) {
        return nil;
    }
    NSMutableArray<NSString *> *fields = [NSMutableArray array];
    NSUInteger pos = 0;
    for (NSUInteger i = 0; i < 5; i++) {
        NSRange colon = [key rangeOfString:@":"
                                   options:0
                                     range:NSMakeRange(pos,
                                         key.length - pos)];
        if (colon.location == NSNotFound) return nil;
        NSString *lengthText = [key substringWithRange:
            NSMakeRange(pos, colon.location - pos)];
        if (!lengthText.length) return nil;
        NSUInteger length = 0;
        for (NSUInteger j = 0; j < lengthText.length; j++) {
            unichar c = [lengthText characterAtIndex:j];
            if (c < '0' || c > '9') return nil;
            length = length * 10 + (c - '0');
            if (length > key.length) return nil;
        }
        NSUInteger start = colon.location + 1;
        if (start + length > key.length) return nil;
        [fields addObject:[key substringWithRange:
            NSMakeRange(start, length)]];
        pos = start + length;
        if (i < 4) {
            if (pos >= key.length ||
                [key characterAtIndex:pos] != '|') return nil;
            pos++;
        }
    }
    return pos == key.length ? [fields copy] : nil;
}
BOOL LCUpdaterReleaseAliasDictionaryHasSource(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *installedVersion,
    NSString *installedBuild,
    NSTimeInterval now) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    NSString *installed = LCUpdaterAliasCleanVersion(installedVersion);
    if (!bundle.length || !source.length || !installed.length ||
        ![aliases isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSString *build = LCUpdaterAliasCleanField(installedBuild);
    for (NSString *key in aliases) {
        NSArray<NSString *> *fields = LCUpdaterAliasKeyFields(key);
        if (fields.count != 5 ||
            ![fields[0] isEqualToString:bundle] ||
            ![fields[1] isEqualToString:source]) {
            continue;
        }
        id record = aliases[key];
        if (LCUpdaterAliasRecordExpired(record, now)) continue;
        NSString *recorded = LCUpdaterAliasCleanVersion(
            ((NSDictionary *)record)[@"actualVersion"]);
        if (![recorded isEqualToString:installed]) continue;
        NSString *recordedBuild = LCUpdaterAliasCleanField(
            ((NSDictionary *)record)[@"actualBuild"]);
        if (!recordedBuild.length ||
            (build.length && [build isEqualToString:recordedBuild])) {
            return YES;
        }
    }
    return NO;
}
NSString * const LCUpdaterInstalledReleaseAliasDidChangeNotification =
    @"LCAppUpdaterInstalledReleaseAliasDidChange";
static NSString * const LCUpdaterReleaseAliasesDefaultsKey =
    @"LCAppUpdaterInstalledReleaseAliases";
void LCUpdaterRecordInstalledReleaseAlias(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *actualVersion,
    NSString *actualBuild) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id stored = [defaults objectForKey:LCUpdaterReleaseAliasesDefaultsKey];
    NSDictionary *updated = LCUpdaterReleaseAliasDictionaryRecording(
        [stored isKindOfClass:[NSDictionary class]] ? stored : nil,
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey,
        actualVersion, actualBuild,
        [NSDate date].timeIntervalSince1970);
    if (updated.count) {
        [defaults setObject:updated
                     forKey:LCUpdaterReleaseAliasesDefaultsKey];
    } else {
        [defaults removeObjectForKey:LCUpdaterReleaseAliasesDefaultsKey];
    }
    NSDictionary *previous =
        [stored isKindOfClass:[NSDictionary class]] ? stored : @{};
    if (![updated isEqualToDictionary:previous]) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:
                LCUpdaterInstalledReleaseAliasDidChangeNotification
                          object:nil];
    }
}
BOOL LCUpdaterInstalledReleaseAliasMatches(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *installedVersion,
    NSString *installedBuild) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterReleaseAliasesDefaultsKey];
    return LCUpdaterReleaseAliasDictionaryMatches(
        [stored isKindOfClass:[NSDictionary class]] ? stored : nil,
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey,
        installedVersion, installedBuild,
        [NSDate date].timeIntervalSince1970);
}

BOOL LCUpdaterInstalledReleaseAliasHasSource(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *installedVersion,
    NSString *installedBuild) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterReleaseAliasesDefaultsKey];
    return LCUpdaterReleaseAliasDictionaryHasSource(
        [stored isKindOfClass:[NSDictionary class]] ? stored : nil,
        installedBundleIdentifier, sourceKey,
        installedVersion, installedBuild,
        [NSDate date].timeIntervalSince1970);
}
