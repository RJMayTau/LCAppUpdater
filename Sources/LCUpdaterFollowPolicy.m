// LCAppUpdater — Follow / priority-alert policy. See the header.

#import "LCUpdaterFollowPolicy.h"
#import "LCUpdaterVersionOrder.h"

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

BOOL LCUpdaterFollowEntryVisible(NSString *bundleIdentifier,
                                 BOOL selfPlugin) {
    return !selfPlugin &&
        LCUpdaterFollowBundleKey(bundleIdentifier).length > 0;
}

@implementation LCUpdaterFollowCandidate
@end

/// Identity components are joined with '|' and the ordinary seen
/// set was stored newline-joined, so a crafted version/build/
/// bundle containing '|' or a newline could collide with another
/// update's identity or split into phantom seen marks that
/// suppress other updates (and re-fire its own every wave). When
/// any component carries '%', '|' or a newline, every component
/// is percent-escaped; ordinary components keep the exact
/// historical shape, so stored identities parse unchanged.
static BOOL LCUpdaterIdentityComponentNeedsEscape(NSString *component) {
    return [component rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"%|\n\r"]]
        .location != NSNotFound;
}

static NSString *LCUpdaterEscapedIdentityComponent(NSString *component) {
    NSString *escaped = [component
        stringByReplacingOccurrencesOfString:@"%" withString:@"%25"];
    escaped = [escaped
        stringByReplacingOccurrencesOfString:@"|" withString:@"%7C"];
    escaped = [escaped
        stringByReplacingOccurrencesOfString:@"\n" withString:@"%0A"];
    escaped = [escaped
        stringByReplacingOccurrencesOfString:@"\r" withString:@"%0D"];
    return escaped;
}

/// Single-pass decode of exactly the escapes above: "%257C" is a
/// literal "%7C", never a '|' — sequential replacement would
/// double-decode it into a separator.
static NSString *LCUpdaterUnescapedIdentityComponent(NSString *component) {
    if (![component containsString:@"%"]) {
        return component;
    }
    NSMutableString *decoded = [NSMutableString string];
    NSUInteger i = 0;
    while (i < component.length) {
        if ([component characterAtIndex:i] == '%' &&
            i + 2 < component.length) {
            NSString *code = [[component substringWithRange:
                NSMakeRange(i + 1, 2)] uppercaseString];
            NSString *replacement = nil;
            if ([code isEqualToString:@"25"]) {
                replacement = @"%";
            } else if ([code isEqualToString:@"7C"]) {
                replacement = @"|";
            } else if ([code isEqualToString:@"0A"]) {
                replacement = @"\n";
            } else if ([code isEqualToString:@"0D"]) {
                replacement = @"\r";
            }
            if (replacement) {
                [decoded appendString:replacement];
                i += 3;
                continue;
            }
        }
        [decoded appendFormat:@"%C", [component characterAtIndex:i]];
        i++;
    }
    return decoded;
}

static NSString *LCUpdaterIdentityFromComponents(
    NSString *prefix, NSArray<NSString *> *components) {
    BOOL escape = NO;
    for (NSString *component in components) {
        if (LCUpdaterIdentityComponentNeedsEscape(component)) {
            escape = YES;
            break;
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *component in components) {
        [parts addObject:escape
            ? LCUpdaterEscapedIdentityComponent(component)
            : component];
    }
    return [NSString stringWithFormat:@"%@:%@", prefix,
        [parts componentsJoinedByString:@"|"]];
}

/// The pre-escaping identity spelling (raw version/build, padded
/// or crafted), still recognized as the same update so a stored
/// mark from before escaping dedupes instead of re-notifying.
static NSString *LCUpdaterLegacyFollowIdentity(
    NSString *prefix, NSString *bundleIdentifier,
    NSString *version, NSString *buildVersion) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@:%@|%@|%@",
        prefix, key, version ?: @"", buildVersion ?: @""];
}

static NSString *LCUpdaterFollowIdentity(NSString *prefix,
                                         NSString *bundleIdentifier,
                                         NSString *version,
                                         NSString *buildVersion) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key) {
        return nil;
    }
    return LCUpdaterIdentityFromComponents(prefix, @[
        key,
        LCUpdaterFollowTrimmedName(version) ?: @"",
        LCUpdaterFollowTrimmedName(buildVersion) ?: @"",
    ]);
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

NSString *LCUpdaterPluginUpdateIdentifier(NSString *version) {
    return LCUpdaterIdentityFromComponents(@"plugin", @[
        LCUpdaterFollowTrimmedName(version) ?: @"",
    ]);
}

/// Legacy (unescaped) spelling of a canonical identity, derived
/// by decoding its components — the form a stored set from
/// before escaping would hold for the same update. Returns the
/// identifier itself when it carries no escapes or does not
/// parse into a known component count.
static NSString *LCUpdaterLegacySpellingOfIdentifier(
    NSString *identifier) {
    NSRange colon = [identifier rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return identifier;
    }
    NSString *prefix = [identifier substringToIndex:colon.location];
    NSArray<NSString *> *components = [[identifier
        substringFromIndex:colon.location + 1]
        componentsSeparatedByString:@"|"];
    BOOL known = ([prefix isEqualToString:@"plugin"] &&
                  components.count == 1) ||
        (([prefix isEqualToString:@"app"] ||
          [prefix isEqualToString:@"follow"] ||
          [prefix isEqualToString:@"tweak"]) &&
         components.count == 3);
    if (!known) {
        return identifier;
    }
    NSMutableArray<NSString *> *decoded = [NSMutableArray array];
    for (NSString *component in components) {
        [decoded addObject:
            LCUpdaterUnescapedIdentityComponent(component)];
    }
    return [NSString stringWithFormat:@"%@:%@", prefix,
        [decoded componentsJoinedByString:@"|"]];
}

NSString *LCUpdaterCanonicalizedNotificationIdentifier(
    NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]] ||
        !identifier.length) {
        return identifier ?: @"";
    }
    NSRange colon = [identifier rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return identifier;
    }
    NSString *prefix = [identifier substringToIndex:colon.location];
    NSArray<NSString *> *raw = [[identifier
        substringFromIndex:colon.location + 1]
        componentsSeparatedByString:@"|"];
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    for (NSString *component in raw) {
        [components addObject:
            LCUpdaterUnescapedIdentityComponent(component)];
    }
    if ([prefix isEqualToString:@"plugin"] && components.count == 1) {
        return LCUpdaterPluginUpdateIdentifier(components[0]);
    }
    if (components.count != 3) {
        // Ambiguous legacy spelling (crafted '|' inside a
        // component): cannot split reliably, keep as stored.
        return identifier;
    }
    if ([prefix isEqualToString:@"app"] ||
        [prefix isEqualToString:@"follow"]) {
        NSString *canonical = LCUpdaterFollowIdentity(
            prefix, components[0], components[1], components[2]);
        return canonical ?: identifier;
    }
    if ([prefix isEqualToString:@"tweak"]) {
        return LCUpdaterIdentityFromComponents(@"tweak", @[
            components[0],
            LCUpdaterFollowTrimmedName(components[1]) ?: @"",
            (LCUpdaterFollowTrimmedName(components[2]) ?: @"")
                .lowercaseString,
        ]);
    }
    return identifier;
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
            candidate.selfPlugin ||
            candidate.sourceDownloadUnavailable) {
            // Unavailable source-only versions are skipped before
            // claiming/dedupe: nothing is burned, so the same
            // version alerts once it becomes downloadable.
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
        NSString *legacyIdentifier = LCUpdaterLegacyFollowIdentity(
            @"follow", candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        if (!identifier || [notified containsObject:identifier] ||
            (legacyIdentifier &&
             [notified containsObject:legacyIdentifier])) {
            continue;
        }
        if (!candidate.installed) {
            // Source-only follow: the version current at follow
            // time is the baseline, not news. Only a strictly
            // newer version/build alerts — exact-inequality also
            // fired on respellings ("v2.0" vs "2.0", a padded
            // build) and on downgrades past the baseline. (An
            // installed update is news even when it equals the
            // baseline: the user now has the app.)
            NSDictionary *baseline = baselines[key];
            NSString *baselineVersion =
                LCUpdaterFollowTrimmedName(baseline[@"version"]);
            if (baselineVersion.length &&
                LCUpdaterVersionCompare(
                    LCUpdaterFollowTrimmedName(candidate.version),
                    LCUpdaterFollowTrimmedName(candidate.buildVersion),
                    baselineVersion,
                    LCUpdaterFollowTrimmedName(baseline[@"build"]))
                    != NSOrderedDescending) {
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

/// YES when `stored` already marks this update, in canonical or
/// legacy (unescaped) spelling.
static BOOL LCUpdaterIdentifierSetContainsUpdate(
    NSSet<NSString *> *stored, NSString *identifier) {
    return [stored containsObject:identifier] ||
        [stored containsObject:
            LCUpdaterLegacySpellingOfIdentifier(identifier)];
}

NSArray<NSString *> *LCUpdaterOrdinaryNewIdentifiers(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers) {
    NSSet<NSString *> *seen =
        LCUpdaterFollowIdentifierSet(seenIdentifiers);
    NSMutableArray<NSString *> *fresh = [NSMutableArray array];
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(visibleIdentifiers)) {
        if (!LCUpdaterIdentifierSetContainsUpdate(seen, identifier)) {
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

/// Previously seen marks that are still pending, kept in
/// canonical (pending) spelling even when the stored mark used
/// the legacy spelling.
static NSMutableSet<NSString *> *LCUpdaterRetainedSeenIdentifiers(
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *pendingIdentifiers) {
    NSSet<NSString *> *previous =
        LCUpdaterFollowIdentifierSet(previousSeenIdentifiers);
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(pendingIdentifiers)) {
        if (LCUpdaterIdentifierSetContainsUpdate(previous,
                                                 identifier)) {
            [seen addObject:identifier];
        }
    }
    return seen;
}

NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterNotify(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *pendingIdentifiers) {
    NSMutableSet<NSString *> *seen = LCUpdaterRetainedSeenIdentifiers(
        previousSeenIdentifiers, pendingIdentifiers);
    [seen unionSet:
        LCUpdaterFollowIdentifierSet(visibleIdentifiers)];
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString *> *
LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *pendingIdentifiers,
    BOOL markVisibleSeen) {
    NSMutableSet<NSString *> *seen = LCUpdaterRetainedSeenIdentifiers(
        previousSeenIdentifiers, pendingIdentifiers);
    if (markVisibleSeen) {
        [seen unionSet:
            LCUpdaterFollowIdentifierSet(visibleIdentifiers)];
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
