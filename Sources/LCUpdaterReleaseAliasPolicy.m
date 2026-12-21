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
static BOOL LCUpdaterAliasSourceIsGitHub(NSString *source) {
    return [source hasPrefix:@"gh:"] && source.length > 3;
}
static NSString *LCUpdaterAliasTombstoneKey(NSString *bundle,
                                            NSString *source) {
    if (!bundle.length || !source.length) return nil;
    return [NSString stringWithFormat:@"%lu:%@|%lu:%@",
        (unsigned long)bundle.length, bundle,
        (unsigned long)source.length, source];
}
BOOL LCUpdaterReleaseAliasTombstoneBlocks(
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    NSString *key = LCUpdaterAliasTombstoneKey(bundle, source);
    if (!key.length ||
        ![tombstones isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    return [tombstones[key] isKindOfClass:[NSNumber class]];
}
NSDictionary *LCUpdaterReleaseAliasTombstonesRecording(
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSTimeInterval now) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    NSString *key = LCUpdaterAliasTombstoneKey(bundle, source);
    if (!key.length) {
        return [tombstones isKindOfClass:[NSDictionary class]]
            ? tombstones : @{};
    }
    NSMutableDictionary *result =
        [tombstones isKindOfClass:[NSDictionary class]]
            ? [tombstones mutableCopy]
            : [NSMutableDictionary dictionary];
    result[key] = @(now);
    while (result.count > 200) {
        NSString *oldestKey = nil;
        NSTimeInterval oldestAt = 0;
        for (NSString *existing in result.allKeys) {
            if ([existing isEqualToString:key]) continue;
            id value = result[existing];
            NSTimeInterval at =
                [value isKindOfClass:[NSNumber class]]
                    ? [(NSNumber *)value doubleValue] : 0;
            if (!oldestKey || at < oldestAt) {
                oldestKey = existing;
                oldestAt = at;
            }
        }
        if (!oldestKey) break;
        [result removeObjectForKey:oldestKey];
    }
    return [result copy];
}
NSDictionary *LCUpdaterReleaseAliasTombstonesClearing(
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    if (![tombstones isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    if (!bundle.length) return tombstones;
    NSMutableDictionary *result = [tombstones mutableCopy];
    if (sourceKey.length) {
        NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
        NSString *key = LCUpdaterAliasTombstoneKey(bundle, source);
        if (key.length) [result removeObjectForKey:key];
        return [result copy];
    }
    NSString *prefix = [NSString stringWithFormat:@"%lu:%@|",
        (unsigned long)bundle.length, bundle];
    for (NSString *existing in [result.allKeys copy]) {
        if ([existing hasPrefix:prefix]) {
            [result removeObjectForKey:existing];
        }
    }
    return [result copy];
}
BOOL LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSTimeInterval now) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    // GitHub-only: a JSON source key is shared by every listing
    // in that source; reverse-matching it would claim them all.
    if (!bundle.length || !LCUpdaterAliasSourceIsGitHub(source) ||
        ![aliases isKindOfClass:[NSDictionary class]] ||
        LCUpdaterReleaseAliasTombstoneBlocks(
            tombstones, bundle, source)) {
        return NO;
    }
    // Version-independent: any live alias for bundle+repo
    // proves origin, whatever version is installed now.
    for (NSString *key in aliases) {
        NSArray<NSString *> *fields = LCUpdaterAliasKeyFields(key);
        if (fields.count != 5 ||
            ![fields[0] isEqualToString:bundle] ||
            ![fields[1] isEqualToString:source]) {
            continue;
        }
        if (!LCUpdaterAliasRecordExpired(aliases[key], now)) {
            return YES;
        }
    }
    return NO;
}
BOOL LCUpdaterReleaseAliasDictionaryHasSource(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *installedVersion,
    NSString *installedBuild,
    NSTimeInterval now) {
    (void)installedVersion;
    (void)installedBuild;
    return LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(
        aliases, nil, installedBundleIdentifier, sourceKey, now);
}
NSString *LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSTimeInterval now,
    NSTimeInterval *outRecordedAt) {
    if (outRecordedAt) *outRecordedAt = 0;
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    if (!bundle.length ||
        ![aliases isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *best = nil;
    NSTimeInterval bestAt = -1;
    for (NSString *key in aliases) {
        NSArray<NSString *> *fields = LCUpdaterAliasKeyFields(key);
        if (fields.count != 5 ||
            ![fields[0] isEqualToString:bundle] ||
            !LCUpdaterAliasSourceIsGitHub(fields[1]) ||
            LCUpdaterReleaseAliasTombstoneBlocks(
                tombstones, bundle, fields[1])) {
            continue;
        }
        id record = aliases[key];
        if (LCUpdaterAliasRecordExpired(record, now)) continue;
        id recordedAt = ((NSDictionary *)record)[@"recordedAt"];
        NSTimeInterval at =
            [recordedAt isKindOfClass:[NSNumber class]]
                ? [(NSNumber *)recordedAt doubleValue] : 0;
        if (!best || at > bestAt ||
            (at == bestAt &&
             [fields[1] compare:best] == NSOrderedAscending)) {
            best = fields[1];
            bestAt = at;
        }
    }
    if (best && outRecordedAt) *outRecordedAt = MAX(bestAt, 0);
    return best;
}
NSString *LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSTimeInterval now) {
    return LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(
        aliases, tombstones, installedBundleIdentifier, now, NULL);
}
NSArray<NSString *> *LCUpdaterReleaseAliasDictionarySourceKeys(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSTimeInterval now) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    if (!bundle.length ||
        ![aliases isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSMutableSet<NSString *> *sources = [NSMutableSet set];
    for (NSString *key in aliases) {
        NSArray<NSString *> *fields = LCUpdaterAliasKeyFields(key);
        if (fields.count != 5 ||
            ![fields[0] isEqualToString:bundle] ||
            !fields[1].length ||
            LCUpdaterAliasRecordExpired(aliases[key], now)) {
            continue;
        }
        [sources addObject:fields[1]];
    }
    return [sources.allObjects
        sortedArrayUsingSelector:@selector(compare:)];
}
NSTimeInterval LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSTimeInterval now) {
    NSString *key = LCUpdaterReleaseAliasKey(
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey);
    if (!key.length ||
        ![aliases isKindOfClass:[NSDictionary class]] ||
        LCUpdaterReleaseAliasTombstoneBlocks(
            tombstones, installedBundleIdentifier, sourceKey)) {
        return 0;
    }
    id record = aliases[key];
    if (LCUpdaterAliasRecordExpired(record, now)) return 0;
    id recordedAt = ((NSDictionary *)record)[@"recordedAt"];
    NSTimeInterval at =
        [recordedAt isKindOfClass:[NSNumber class]]
            ? [(NSNumber *)recordedAt doubleValue] : 0;
    // A live record with no usable timestamp still attributes;
    // report a minimal positive time so ranking sees it.
    return at > 0 ? at : 1;
}
BOOL LCUpdaterBindingIsAuto(NSDictionary *binding) {
    if (![binding isKindOfClass:[NSDictionary class]]) return NO;
    id autoValue = binding[@"auto"];
    // Genuine boolean only: @1 / @"YES" from an import is manual.
    return [autoValue isKindOfClass:[NSNumber class]] &&
        CFGetTypeID((__bridge CFTypeRef)autoValue) ==
            CFBooleanGetTypeID() &&
        [(NSNumber *)autoValue boolValue];
}
NSString *LCUpdaterBindingSourceKey(NSDictionary *binding) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    if ([binding[@"kind"] isEqualToString:@"github"]) {
        NSString *repo = LCUpdaterAliasCleanField(binding[@"repo"]);
        return repo.length
            ? LCUpdaterAliasCleanSourceKey(
                  [@"gh:" stringByAppendingString:repo])
            : nil;
    }
    if ([binding[@"kind"] isEqualToString:@"json"]) {
        return LCUpdaterAliasCleanSourceKey(binding[@"url"]);
    }
    return nil;
}
static BOOL LCUpdaterAliasSourceIsBindable(NSString *source) {
    return LCUpdaterAliasSourceIsGitHub(source) ||
        [source hasPrefix:@"https://"] ||
        [source hasPrefix:@"http://"];
}
BOOL LCUpdaterAttributionPrefersAlias(NSDictionary *binding,
                                      NSString *aliasSourceKey,
                                      NSTimeInterval aliasRecordedAt) {
    NSString *aliasSource =
        LCUpdaterAliasCleanSourceKey(aliasSourceKey);
    if (!aliasSource.length) return NO;
    if (![binding isKindOfClass:[NSDictionary class]] ||
        binding.count == 0) {
        return YES;
    }
    if (!LCUpdaterBindingIsAuto(binding)) return NO;
    NSString *boundSource = LCUpdaterBindingSourceKey(binding);
    if ([boundSource isEqualToString:aliasSource]) return NO;
    id boundAt = binding[@"boundAt"];
    NSTimeInterval boundTime =
        [boundAt isKindOfClass:[NSNumber class]]
            ? [(NSNumber *)boundAt doubleValue] : 0;
    return aliasRecordedAt > boundTime;
}
NSArray<NSNumber *> *LCUpdaterSelfHealCandidateIndexes(
    NSArray<NSDictionary *> *candidates) {
    if (![candidates isKindOfClass:[NSArray class]]) return @[];
    NSMutableDictionary<NSString *, NSNumber *> *bestByBundle =
        [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < candidates.count; i++) {
        NSDictionary *candidate = candidates[i];
        if (![candidate isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *bundle = LCUpdaterAliasCleanField(
            candidate[@"bundle"]).lowercaseString;
        if (!bundle.length) continue;
        NSNumber *bestIndex = bestByBundle[bundle];
        if (!bestIndex) {
            bestByBundle[bundle] = @(i);
            continue;
        }
        NSDictionary *best = candidates[bestIndex.unsignedIntegerValue];
        NSTimeInterval at =
            [candidate[@"modifiedAt"] isKindOfClass:[NSNumber class]]
                ? [candidate[@"modifiedAt"] doubleValue] : 0;
        NSTimeInterval bestAt =
            [best[@"modifiedAt"] isKindOfClass:[NSNumber class]]
                ? [best[@"modifiedAt"] doubleValue] : 0;
        BOOL wins = at > bestAt;
        if (at == bestAt) {
            NSString *file = LCUpdaterAliasCleanField(
                candidate[@"fileName"]) ?: @"";
            NSString *bestFile = LCUpdaterAliasCleanField(
                best[@"fileName"]) ?: @"";
            NSComparisonResult order = [file compare:bestFile];
            if (order == NSOrderedSame) {
                NSString *source = LCUpdaterAliasCleanField(
                    candidate[@"sourceKey"]) ?: @"";
                NSString *bestSource = LCUpdaterAliasCleanField(
                    best[@"sourceKey"]) ?: @"";
                order = [source compare:bestSource];
            }
            wins = order == NSOrderedAscending;
        }
        if (wins) bestByBundle[bundle] = @(i);
    }
    return [bestByBundle.allValues
        sortedArrayUsingSelector:@selector(compare:)];
}
LCUpdaterAutoBindingDecision LCUpdaterAutoBindingDecisionFor(
    NSDictionary *existingBinding,
    NSString *declaredBundleIdentifier,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    BOOL tombstoneBlocks) {
    NSString *installed = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    if (!installed.length ||
        !LCUpdaterAliasSourceIsBindable(source) || tombstoneBlocks) {
        return LCUpdaterAutoBindingDecisionNone;
    }
    BOOL hasBinding = [existingBinding isKindOfClass:[NSDictionary class]] &&
        existingBinding.count > 0;
    if (hasBinding && !LCUpdaterBindingIsAuto(existingBinding)) {
        return LCUpdaterAutoBindingDecisionNone;
    }
    if (hasBinding &&
        [LCUpdaterBindingSourceKey(existingBinding)
            isEqualToString:source]) {
        return LCUpdaterAutoBindingDecisionNone;
    }
    NSString *declared = LCUpdaterAliasCleanField(
        declaredBundleIdentifier).lowercaseString;
    if (declared.length && [declared isEqualToString:installed]) {
        // Bundle-ID match already links it; creating a binding
        // would only lock the app to this source (fork first,
        // official later suppressed). But a stale AUTO binding
        // to another source must follow the newest proven
        // origin, or it keeps overriding this source forever.
        return hasBinding ? LCUpdaterAutoBindingDecisionRepoint
                          : LCUpdaterAutoBindingDecisionNone;
    }
    return hasBinding ? LCUpdaterAutoBindingDecisionRepoint
                      : LCUpdaterAutoBindingDecisionCreate;
}
NSString * const LCUpdaterInstalledReleaseAliasDidChangeNotification =
    @"LCAppUpdaterInstalledReleaseAliasDidChange";
static NSString * const LCUpdaterReleaseAliasesDefaultsKey =
    @"LCAppUpdaterInstalledReleaseAliases";
static NSString * const LCUpdaterReleaseAliasUnlinkedDefaultsKey =
    @"LCAppUpdaterReleaseAliasUnlinked";
static NSDictionary *LCUpdaterStoredAliasDictionary(NSString *key) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:key];
    return [stored isKindOfClass:[NSDictionary class]]
        ? stored : nil;
}
void LCUpdaterPostInstalledReleaseAliasDidChange(void) {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:
            LCUpdaterInstalledReleaseAliasDidChangeNotification
                      object:nil];
}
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
    (void)installedVersion;
    (void)installedBuild;
    return LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasesDefaultsKey),
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasUnlinkedDefaultsKey),
        installedBundleIdentifier, sourceKey,
        [NSDate date].timeIntervalSince1970);
}
NSString *LCUpdaterInstalledReleaseAliasMostRecentSourceKey(
    NSString *installedBundleIdentifier) {
    return LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
        installedBundleIdentifier, NULL);
}
NSString *LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
    NSString *installedBundleIdentifier,
    NSTimeInterval *outRecordedAt) {
    return LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasesDefaultsKey),
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasUnlinkedDefaultsKey),
        installedBundleIdentifier,
        [NSDate date].timeIntervalSince1970, outRecordedAt);
}
NSArray<NSString *> *LCUpdaterInstalledReleaseAliasSourceKeys(
    NSString *installedBundleIdentifier) {
    return LCUpdaterReleaseAliasDictionarySourceKeys(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasesDefaultsKey),
        installedBundleIdentifier,
        [NSDate date].timeIntervalSince1970);
}
NSTimeInterval LCUpdaterInstalledReleaseAliasExactAssetRecordedAt(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey) {
    return LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasesDefaultsKey),
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasUnlinkedDefaultsKey),
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey,
        [NSDate date].timeIntervalSince1970);
}
BOOL LCUpdaterInstalledReleaseAliasUnlinkBlocks(
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    return LCUpdaterReleaseAliasTombstoneBlocks(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasUnlinkedDefaultsKey),
        installedBundleIdentifier, sourceKey);
}
static void LCUpdaterStoreAliasTombstones(NSDictionary *updated,
                                          NSDictionary *previous) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (updated.count) {
        [defaults setObject:updated
                     forKey:LCUpdaterReleaseAliasUnlinkedDefaultsKey];
    } else {
        [defaults removeObjectForKey:
            LCUpdaterReleaseAliasUnlinkedDefaultsKey];
    }
    if (![updated isEqualToDictionary:previous ?: @{}]) {
        LCUpdaterPostInstalledReleaseAliasDidChange();
    }
}
void LCUpdaterRecordInstalledReleaseAliasUnlink(
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    NSDictionary *previous = LCUpdaterStoredAliasDictionary(
        LCUpdaterReleaseAliasUnlinkedDefaultsKey);
    LCUpdaterStoreAliasTombstones(
        LCUpdaterReleaseAliasTombstonesRecording(
            previous, installedBundleIdentifier, sourceKey,
            [NSDate date].timeIntervalSince1970),
        previous);
}
void LCUpdaterClearInstalledReleaseAliasUnlink(
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    NSDictionary *previous = LCUpdaterStoredAliasDictionary(
        LCUpdaterReleaseAliasUnlinkedDefaultsKey);
    if (!previous.count) return;
    LCUpdaterStoreAliasTombstones(
        LCUpdaterReleaseAliasTombstonesClearing(
            previous, installedBundleIdentifier, sourceKey),
        previous);
}
