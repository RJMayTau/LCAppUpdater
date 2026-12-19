// LCAppUpdater — Follow / priority-alert policy. See the header.

#import "LCUpdaterFollowPolicy.h"

NSString *LCUpdaterFollowBundleKey(id bundleIdentifier) {
    if (![bundleIdentifier isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [(NSString *)bundleIdentifier
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed.lowercaseString : nil;
}

static NSString *LCUpdaterFollowTrimmedName(id value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [(NSString *)value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

/// Keys of a raw store in a deterministic order (canonical key,
/// then original spelling) so case-variant dedupe never depends
/// on dictionary enumeration order.
static NSArray *LCUpdaterFollowSortedRawKeys(NSDictionary *raw) {
    return [raw.allKeys sortedArrayUsingComparator:
        ^NSComparisonResult(id a, id b) {
            NSString *keyA = LCUpdaterFollowBundleKey(a) ?: @"";
            NSString *keyB = LCUpdaterFollowBundleKey(b) ?: @"";
            NSComparisonResult order = [keyA compare:keyB];
            if (order != NSOrderedSame) {
                return order;
            }
            NSString *textA = [a isKindOfClass:[NSString class]]
                ? (NSString *)a : @"";
            NSString *textB = [b isKindOfClass:[NSString class]]
                ? (NSString *)b : @"";
            return [textA compare:textB];
        }];
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowedApps(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSDictionary *store = (NSDictionary *)raw;
    NSMutableDictionary<NSString *, NSDictionary *> *sanitized =
        [NSMutableDictionary dictionary];
    for (id rawKey in LCUpdaterFollowSortedRawKeys(store)) {
        NSString *key = LCUpdaterFollowBundleKey(rawKey);
        if (!key) {
            continue;
        }
        id entry = store[rawKey];
        NSString *name = nil;
        if ([entry isKindOfClass:[NSDictionary class]]) {
            name = LCUpdaterFollowTrimmedName(
                ((NSDictionary *)entry)[@"appName"]);
        } else if ([entry isKindOfClass:[NSString class]]) {
            name = LCUpdaterFollowTrimmedName(entry);
        } else {
            // Malformed entry (number/array/null): dropped, never
            // resurrected as a nameless follow.
            continue;
        }
        NSDictionary *existing = sanitized[key];
        if (existing && (existing[@"appName"] || !name)) {
            // Case-variant duplicate: the first entry wins, unless
            // it has no name and this one does.
            continue;
        }
        sanitized[key] = name ? @{@"appName": name} : @{};
    }
    return [sanitized copy];
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowBaselines(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSDictionary *store = (NSDictionary *)raw;
    NSMutableDictionary<NSString *, NSDictionary *> *sanitized =
        [NSMutableDictionary dictionary];
    for (id rawKey in LCUpdaterFollowSortedRawKeys(store)) {
        NSString *key = LCUpdaterFollowBundleKey(rawKey);
        id entry = store[rawKey];
        if (!key || sanitized[key] ||
            ![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *version = LCUpdaterFollowTrimmedName(
            ((NSDictionary *)entry)[@"version"]);
        if (!version) {
            continue;
        }
        NSString *build = LCUpdaterFollowTrimmedName(
            ((NSDictionary *)entry)[@"build"]);
        sanitized[key] = build
            ? @{@"version": version, @"build": build}
            : @{@"version": version};
    }
    return [sanitized copy];
}

BOOL LCUpdaterFollowedAppsContain(
    NSDictionary<NSString *, NSDictionary *> *followedApps,
    NSString *bundleIdentifier) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    return key.length && followedApps[key] != nil;
}

@implementation LCUpdaterFollowCandidate
@end

static NSString *LCUpdaterFollowIdentity(NSString *prefix,
                                         NSString *bundleIdentifier,
                                         NSString *version,
                                         NSString *buildVersion) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@:%@|%@|%@",
        prefix, key, version ?: @"", buildVersion ?: @""];
}

NSString *LCUpdaterFollowNotificationIdentifier(
    NSString *bundleIdentifier, NSString *version,
    NSString *buildVersion) {
    return LCUpdaterFollowIdentity(@"follow", bundleIdentifier,
                                   version, buildVersion);
}

NSString *LCUpdaterOrdinaryAppIdentifier(
    NSString *bundleIdentifier, NSString *version,
    NSString *buildVersion) {
    return LCUpdaterFollowIdentity(@"app", bundleIdentifier,
                                   version, buildVersion);
}

NSArray<LCUpdaterFollowCandidate *> *LCUpdaterPriorityFollowCandidates(
    NSArray<LCUpdaterFollowCandidate *> *candidates,
    NSDictionary<NSString *, NSDictionary *> *followedApps,
    NSDictionary<NSString *, NSDictionary *> *baselines,
    NSArray<NSString *> *notifiedIdentifiers) {
    NSSet<NSString *> *notified =
        [NSSet setWithArray:notifiedIdentifiers ?: @[]];
    NSMutableArray<LCUpdaterFollowCandidate *> *priority =
        [NSMutableArray array];
    NSMutableSet<NSString *> *claimed = [NSMutableSet set];
    for (LCUpdaterFollowCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[LCUpdaterFollowCandidate class]] ||
            candidate.selfPlugin) {
            continue;
        }
        NSString *key = LCUpdaterFollowBundleKey(
            candidate.bundleIdentifier);
        if (!key || [claimed containsObject:key] ||
            !LCUpdaterFollowedAppsContain(followedApps, key)) {
            continue;
        }
        // One candidate per followed bundle per wave, claimed even
        // when deduped/baselined so a second spelling of the same
        // app cannot slip a duplicate past the checks below.
        [claimed addObject:key];
        NSString *identifier = LCUpdaterFollowNotificationIdentifier(
            candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        if (!identifier || [notified containsObject:identifier]) {
            continue;
        }
        if (!candidate.installed) {
            // Source-only follow: the version current at follow
            // time is the baseline, not news. Only a later version
            // alerts. (An installed update is news even when it
            // equals the baseline: the user now has the app.)
            NSDictionary *baseline = baselines[key];
            NSString *baselineVersion = baseline[@"version"];
            if (baselineVersion.length &&
                [baselineVersion isEqualToString:
                    candidate.version ?: @""] &&
                [(baseline[@"build"] ?: @"") isEqualToString:
                    candidate.buildVersion ?: @""]) {
                continue;
            }
        }
        // Ignored + followed still alerts: follow is the explicit
        // per-app opt-in and wins over ignore for notifications.
        [priority addObject:candidate];
    }
    return [priority copy];
}

NSArray<NSString *> *LCUpdaterOrdinaryVisibleAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> *candidates,
    NSDictionary<NSString *, NSDictionary *> *followedApps) {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (LCUpdaterFollowCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[LCUpdaterFollowCandidate class]] ||
            !candidate.installed || candidate.ignored ||
            candidate.selfPlugin ||
            LCUpdaterFollowedAppsContain(followedApps,
                                         candidate.bundleIdentifier)) {
            continue;
        }
        NSString *identifier = LCUpdaterOrdinaryAppIdentifier(
            candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        if (identifier && ![identifiers containsObject:identifier]) {
            [identifiers addObject:identifier];
        }
    }
    return [identifiers copy];
}

NSArray<NSString *> *LCUpdaterPendingAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> *candidates) {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (LCUpdaterFollowCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[LCUpdaterFollowCandidate class]] ||
            !candidate.installed || candidate.selfPlugin) {
            continue;
        }
        NSString *identifier = LCUpdaterOrdinaryAppIdentifier(
            candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        if (identifier && ![identifiers containsObject:identifier]) {
            [identifiers addObject:identifier];
        }
    }
    return [identifiers copy];
}

static NSSet<NSString *> *LCUpdaterFollowIdentifierSet(
    NSArray<NSString *> *identifiers) {
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    for (id identifier in identifiers ?: @[]) {
        if ([identifier isKindOfClass:[NSString class]] &&
            [(NSString *)identifier length]) {
            [set addObject:identifier];
        }
    }
    return set;
}

NSArray<NSString *> *LCUpdaterOrdinaryNewIdentifiers(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers) {
    NSSet<NSString *> *seen =
        LCUpdaterFollowIdentifierSet(seenIdentifiers);
    NSMutableArray<NSString *> *fresh = [NSMutableArray array];
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(visibleIdentifiers)) {
        if (![seen containsObject:identifier]) {
            [fresh addObject:identifier];
        }
    }
    return [fresh sortedArrayUsingSelector:@selector(compare:)];
}

BOOL LCUpdaterShouldNotifyOrdinarySet(
    BOOL enabled,
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers) {
    return enabled &&
        LCUpdaterOrdinaryNewIdentifiers(visibleIdentifiers,
                                        seenIdentifiers).count > 0;
}

NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterNotify(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *pendingIdentifiers) {
    NSMutableSet<NSString *> *seen =
        [LCUpdaterFollowIdentifierSet(visibleIdentifiers) mutableCopy];
    NSSet<NSString *> *pending =
        LCUpdaterFollowIdentifierSet(pendingIdentifiers);
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(previousSeenIdentifiers)) {
        if ([pending containsObject:identifier]) {
            [seen addObject:identifier];
        }
    }
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *priorityOrdinaryIdentifiers) {
    NSMutableSet<NSString *> *seen =
        [LCUpdaterFollowIdentifierSet(previousSeenIdentifiers)
            mutableCopy];
    [seen unionSet:
        LCUpdaterFollowIdentifierSet(priorityOrdinaryIdentifiers)];
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}
