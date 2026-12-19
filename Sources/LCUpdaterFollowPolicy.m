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

NSArray<NSString *> *LCUpdaterFollowEquivalentBundleKeys(
    NSString *bundleIdentifier,
    NSArray<NSArray<NSString *> *> *bindingPairs) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key) {
        return @[];
    }
    NSMutableSet<NSString *> *equivalents =
        [NSMutableSet setWithObject:key];
    // Transitive closure: X bound to Y and Y bound to Z makes
    // all three one app. Pairs are few (manual bindings), so
    // rescanning until stable is fine.
    BOOL grew = YES;
    while (grew) {
        grew = NO;
        for (id pair in bindingPairs ?: @[]) {
            if (![pair isKindOfClass:[NSArray class]] ||
                [(NSArray *)pair count] != 2) {
                continue;
            }
            NSString *a = LCUpdaterFollowBundleKey(pair[0]);
            NSString *b = LCUpdaterFollowBundleKey(pair[1]);
            if (!a || !b || [a isEqualToString:b]) {
                continue;
            }
            if ([equivalents containsObject:a] &&
                ![equivalents containsObject:b]) {
                [equivalents addObject:b];
                grew = YES;
            } else if ([equivalents containsObject:b] &&
                       ![equivalents containsObject:a]) {
                [equivalents addObject:a];
                grew = YES;
            }
        }
    }
    return [equivalents.allObjects
        sortedArrayUsingSelector:@selector(compare:)];
}

BOOL LCUpdaterNotificationSettingsPresentable(
    BOOL authorized, BOOL provisional, BOOL alertEnabled,
    BOOL notificationCenterEnabled, BOOL lockScreenEnabled) {
    return authorized && (provisional || alertEnabled ||
                          notificationCenterEnabled ||
                          lockScreenEnabled);
}

@implementation LCUpdaterFollowSourceVersion
@end

@implementation LCUpdaterFollowSourceSelection
@end

LCUpdaterFollowSourceSelection *LCUpdaterSelectFollowSourceVersions(
    NSArray<LCUpdaterFollowSourceVersion *> *versions) {
    LCUpdaterFollowSourceSelection *selection =
        [[LCUpdaterFollowSourceSelection alloc] init];
    for (id entry in versions ?: @[]) {
        if (![entry isKindOfClass:
                [LCUpdaterFollowSourceVersion class]]) {
            continue;
        }
        LCUpdaterFollowSourceVersion *candidate =
            (LCUpdaterFollowSourceVersion *)entry;
        if (!LCUpdaterFollowTrimmedName(candidate.version)) {
            continue;
        }
        // Strictly-descending replacement: ties keep the first
        // source's spelling, matching the previous selection.
        if (!selection.newestOverall ||
            LCUpdaterVersionCompare(
                candidate.version, candidate.buildVersion,
                selection.newestOverall.version,
                selection.newestOverall.buildVersion)
                == NSOrderedDescending) {
            selection.newestOverall = candidate;
        }
        if (candidate.downloadable &&
            (!selection.newestDownloadable ||
             LCUpdaterVersionCompare(
                 candidate.version, candidate.buildVersion,
                 selection.newestDownloadable.version,
                 selection.newestDownloadable.buildVersion)
                 == NSOrderedDescending)) {
            selection.newestDownloadable = candidate;
        }
    }
    return selection;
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

/// Normalized version/build component for dedupe identity.
/// Clean numeric spellings collapse the way the shared version
/// comparator equates them: a leading "v" before a digit is
/// dropped, numeric components lose leading zeros, trailing
/// zero components drop (a version keeps at least two
/// components, a build at least one, so "v2.0" / "2" / "2.0.0"
/// are all "2.0" and build "020.0" is "20"), and a clean
/// suffix is lowercased behind "-" with its numeric runs
/// de-zeroed ("2.0-Beta" and "v2.0:beta" are "2.0-beta",
/// "2.0-beta01" is "2.0-beta1") — the comparator equates
/// those respellings, so dedupe must too. Non-numeric text
/// lowercases ("Beta" is "beta"). Anything else (a suffix
/// carrying identity separators or other punctuation) keeps
/// its exact trimmed spelling, so crafted components neither
/// collide with a different update nor change shape under
/// normalization.
static NSString *LCUpdaterNormalizedVersionComponent(
    NSString *value, BOOL isBuild) {
    NSString *text = LCUpdaterFollowTrimmedName(value) ?: @"";
    if (text.length > 1 &&
        ([text characterAtIndex:0] == 'v' ||
         [text characterAtIndex:0] == 'V')) {
        unichar next = [text characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            text = [text substringFromIndex:1];
        }
    }
    NSUInteger length = text.length;
    if (!length) {
        return @"";
    }
    unichar first = [text characterAtIndex:0];
    if (first < '0' || first > '9') {
        // Non-numeric version/build ("Beta"): case is not
        // identity, matching the comparator's lowercased
        // suffix comparison.
        return text.lowercaseString;
    }
    NSMutableArray<NSString *> *components =
        [NSMutableArray array];
    NSUInteger i = 0;
    while (i < length) {
        unichar ch = [text characterAtIndex:i];
        if (ch < '0' || ch > '9') {
            break;
        }
        NSUInteger start = i;
        while (i < length) {
            unichar digit = [text characterAtIndex:i];
            if (digit < '0' || digit > '9') {
                break;
            }
            i++;
        }
        NSString *component =
            [text substringWithRange:NSMakeRange(start, i - start)];
        while (component.length > 1 &&
               [component characterAtIndex:0] == '0') {
            component = [component substringFromIndex:1];
        }
        [components addObject:component];
        if (i < length && [text characterAtIndex:i] == '.') {
            // A dot only separates when a digit follows; "2..1"
            // and "2." leave the rest to the suffix check below.
            if (i + 1 < length) {
                unichar after = [text characterAtIndex:i + 1];
                if (after >= '0' && after <= '9') {
                    i++;
                    continue;
                }
            }
            break;
        }
        break;
    }
    NSString *suffix = @"";
    if (i < length) {
        NSString *rest = [text substringFromIndex:i];
        // Only a clean suffix normalizes; anything carrying
        // separators/punctuation outside the comparator's own
        // suffix shape keeps the exact spelling.
        NSCharacterSet *clean = [NSCharacterSet
            characterSetWithCharactersInString:
                @"abcdefghijklmnopqrstuvwxyz"
                @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                @"0123456789.-+_: "];
        if ([rest rangeOfCharacterFromSet:
                [clean invertedSet]].location != NSNotFound) {
            return LCUpdaterFollowTrimmedName(value) ?: @"";
        }
        NSString *lowered = [[rest stringByTrimmingCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:
                @".-+_: "]] lowercaseString];
        // De-zero numeric runs in the suffix: the comparator's
        // numeric suffix search equates "beta01" and "beta1",
        // so the identity must too.
        NSMutableString *dezeroed = [NSMutableString string];
        NSUInteger j = 0;
        while (j < lowered.length) {
            unichar ch = [lowered characterAtIndex:j];
            if (ch < '0' || ch > '9') {
                [dezeroed appendFormat:@"%C", ch];
                j++;
                continue;
            }
            NSUInteger start = j;
            while (j < lowered.length) {
                unichar digit = [lowered characterAtIndex:j];
                if (digit < '0' || digit > '9') {
                    break;
                }
                j++;
            }
            NSString *run = [lowered substringWithRange:
                NSMakeRange(start, j - start)];
            while (run.length > 1 &&
                   [run characterAtIndex:0] == '0') {
                run = [run substringFromIndex:1];
            }
            [dezeroed appendString:run];
        }
        suffix = dezeroed;
    }
    NSUInteger minimum = isBuild ? 1 : 2;
    while (components.count > minimum &&
           [components.lastObject isEqualToString:@"0"]) {
        [components removeLastObject];
    }
    while (components.count < minimum) {
        [components addObject:@"0"];
    }
    NSString *normalized =
        [components componentsJoinedByString:@"."];
    return suffix.length
        ? [NSString stringWithFormat:@"%@-%@", normalized, suffix]
        : normalized;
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
        LCUpdaterNormalizedVersionComponent(version, NO),
        LCUpdaterNormalizedVersionComponent(buildVersion, YES),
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
        LCUpdaterNormalizedVersionComponent(version, NO),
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
            LCUpdaterNormalizedVersionComponent(components[1], NO),
            (LCUpdaterFollowTrimmedName(components[2]) ?: @"")
                .lowercaseString,
        ]);
    }
    return identifier;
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

/// Canonical spellings of a stored identifier list, for writing
/// a seen set back: legacy respellings ("v2.0", "2.0.0", padded)
/// are rewritten once instead of accumulating beside the
/// current spelling.
static NSMutableSet<NSString *> *LCUpdaterCanonicalIdentifierSet(
    NSArray<NSString *> *identifiers) {
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(identifiers)) {
        NSString *canonical =
            LCUpdaterCanonicalizedNotificationIdentifier(identifier);
        if (canonical.length) {
            [set addObject:canonical];
        }
    }
    return set;
}

/// Split an identifier into prefix + decoded components. NO for
/// an unknown prefix or an ambiguous component count (a legacy
/// crafted '|' inside a component), where only the legacy
/// spelling comparison below can match.
static BOOL LCUpdaterParseNotificationIdentifier(
    NSString *identifier, NSString **outPrefix,
    NSArray<NSString *> **outComponents) {
    NSRange colon = [identifier rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return NO;
    }
    NSString *prefix = [identifier substringToIndex:colon.location];
    NSArray<NSString *> *raw = [[identifier
        substringFromIndex:colon.location + 1]
        componentsSeparatedByString:@"|"];
    BOOL known = ([prefix isEqualToString:@"plugin"] &&
                  raw.count == 1) ||
        (([prefix isEqualToString:@"app"] ||
          [prefix isEqualToString:@"follow"] ||
          [prefix isEqualToString:@"tweak"]) && raw.count == 3);
    if (!known) {
        return NO;
    }
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    for (NSString *component in raw) {
        [components addObject:
            LCUpdaterUnescapedIdentityComponent(component)];
    }
    if (outPrefix) {
        *outPrefix = prefix;
    }
    if (outComponents) {
        *outComponents = components;
    }
    return YES;
}

/// YES when two identifiers name the same update: same prefix
/// and bundle/path, normalized version equal, and build equal
/// or unknown on either side (build unknown -> known is the
/// same update learning its build, not a new one; two known
/// different builds are different updates). Legacy spellings
/// (unescaped, padded, "v2.0" / "2.0.0" respellings) match the
/// current identity, so a stored mark from before
/// normalization dedupes instead of re-notifying.
static BOOL LCUpdaterNotificationIdentifiersEquivalent(
    NSString *a, NSString *b) {
    if ([a isEqualToString:b]) {
        return YES;
    }
    NSString *prefixA = nil, *prefixB = nil;
    NSArray<NSString *> *componentsA = nil, *componentsB = nil;
    if (!LCUpdaterParseNotificationIdentifier(a, &prefixA,
                                              &componentsA) ||
        !LCUpdaterParseNotificationIdentifier(b, &prefixB,
                                              &componentsB)) {
        return [a isEqualToString:
                    LCUpdaterLegacySpellingOfIdentifier(b)] ||
            [b isEqualToString:
                    LCUpdaterLegacySpellingOfIdentifier(a)];
    }
    if (![prefixA isEqualToString:prefixB]) {
        return NO;
    }
    if ([prefixA isEqualToString:@"plugin"]) {
        return [LCUpdaterNormalizedVersionComponent(
                    componentsA[0], NO)
            isEqualToString:LCUpdaterNormalizedVersionComponent(
                                componentsB[0], NO)];
    }
    if ([prefixA isEqualToString:@"tweak"]) {
        return [componentsA[0] isEqualToString:componentsB[0]] &&
            [LCUpdaterNormalizedVersionComponent(componentsA[1], NO)
                isEqualToString:
                    LCUpdaterNormalizedVersionComponent(
                        componentsB[1], NO)] &&
            [(LCUpdaterFollowTrimmedName(componentsA[2]) ?: @"")
                    .lowercaseString
                isEqualToString:
                    (LCUpdaterFollowTrimmedName(componentsB[2]) ?: @"")
                        .lowercaseString];
    }
    NSString *buildA =
        LCUpdaterNormalizedVersionComponent(componentsA[2], YES);
    NSString *buildB =
        LCUpdaterNormalizedVersionComponent(componentsB[2], YES);
    return [LCUpdaterFollowBundleKey(componentsA[0])
               isEqualToString:
                   LCUpdaterFollowBundleKey(componentsB[0]) ?: @""] &&
        [LCUpdaterNormalizedVersionComponent(componentsA[1], NO)
            isEqualToString:LCUpdaterNormalizedVersionComponent(
                                componentsB[1], NO)] &&
        (!buildA.length || !buildB.length ||
         [buildA isEqualToString:buildB]);
}

/// YES when `stored` already marks this update, in canonical,
/// legacy or respelled form, with an unknown build either side
/// counting as the same update.
static BOOL LCUpdaterIdentifierSetContainsUpdate(
    NSSet<NSString *> *stored, NSString *identifier) {
    if ([stored containsObject:identifier] ||
        [stored containsObject:
            LCUpdaterLegacySpellingOfIdentifier(identifier)]) {
        return YES;
    }
    for (NSString *mark in stored) {
        if (LCUpdaterNotificationIdentifiersEquivalent(mark,
                                                       identifier)) {
            return YES;
        }
    }
    return NO;
}

/// Every bundle key naming a candidate's app: its own plus
/// binding aliases, canonicalized and deduped.
static NSArray<NSString *> *LCUpdaterCandidateBundleKeys(
    LCUpdaterFollowCandidate *candidate) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSString *key = LCUpdaterFollowBundleKey(
        candidate.bundleIdentifier);
    if (key) {
        [keys addObject:key];
    }
    for (id alias in candidate.aliasBundleIdentifiers ?: @[]) {
        NSString *aliasKey = LCUpdaterFollowBundleKey(alias);
        if (aliasKey && ![keys containsObject:aliasKey]) {
            [keys addObject:aliasKey];
        }
    }
    return keys;
}

static BOOL LCUpdaterCandidateIsFollowed(
    LCUpdaterFollowCandidate *candidate,
    NSDictionary<NSString *, NSDictionary *> *followedApps) {
    for (NSString *key in LCUpdaterCandidateBundleKeys(candidate)) {
        if (LCUpdaterFollowedAppsContain(followedApps, key)) {
            return YES;
        }
    }
    return NO;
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
        NSArray<NSString *> *bundleKeys =
            LCUpdaterCandidateBundleKeys(candidate);
        BOOL alreadyClaimed = NO;
        for (NSString *bundleKey in bundleKeys) {
            if ([claimed containsObject:bundleKey]) {
                alreadyClaimed = YES;
                break;
            }
        }
        if (!key || alreadyClaimed ||
            !LCUpdaterCandidateIsFollowed(candidate, followedApps)) {
            continue;
        }
        // One candidate per followed app per wave, claimed under
        // every identity (own + binding aliases) even when
        // deduped/baselined so a second identity of the same
        // app cannot slip a duplicate past the checks below.
        [claimed addObjectsFromArray:bundleKeys];
        NSString *identifier = LCUpdaterFollowNotificationIdentifier(
            candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        // Dedupe by equivalence, not exact string: a stored mark
        // spelled "v2.0" / "2.0.0", with the build unknown when
        // first announced, or recorded under a binding alias of
        // this app, is this same update.
        BOOL alreadyNotified = !identifier;
        for (NSString *bundleKey in bundleKeys) {
            NSString *aliasIdentifier =
                LCUpdaterFollowNotificationIdentifier(
                    bundleKey, candidate.version,
                    candidate.buildVersion);
            NSString *legacyIdentifier =
                LCUpdaterLegacyFollowIdentity(
                    @"follow", bundleKey, candidate.version,
                    candidate.buildVersion);
            if ((aliasIdentifier &&
                 LCUpdaterIdentifierSetContainsUpdate(
                     notified, aliasIdentifier)) ||
                (legacyIdentifier &&
                 [notified containsObject:legacyIdentifier])) {
                alreadyNotified = YES;
                break;
            }
        }
        if (alreadyNotified) {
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
            if (!baseline) {
                for (NSString *bundleKey in bundleKeys) {
                    baseline = baselines[bundleKey];
                    if (baseline) {
                        break;
                    }
                }
            }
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
            LCUpdaterCandidateIsFollowed(candidate, followedApps)) {
            continue;
        }
        NSString *identifier = LCUpdaterOrdinaryAppIdentifier(
            candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        if (identifier &&
            !LCUpdaterIdentifierSetContainsUpdate(
                [NSSet setWithArray:identifiers], identifier)) {
            [identifiers addObject:identifier];
        }
    }
    return [identifiers copy];
}

NSArray<NSString *> *LCUpdaterPendingAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> *candidates) {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (LCUpdaterFollowCandidate *candidate in candidates ?: @[]) {
        // Source-only candidates are pending too, unavailable
        // (locked) ones included: their priority post marks the
        // ordinary seen set, and pruning must keep that mark
        // while the source version is current or merely locked
        // (else installing + unfollowing, or unlocking after an
        // unfollow, renotifies the same version ordinarily).
        // They are never ordinary-visible.
        if (![candidate isKindOfClass:[LCUpdaterFollowCandidate class]] ||
            candidate.selfPlugin) {
            continue;
        }
        // Pending under every identity (own + binding aliases),
        // so a seen mark recorded under either survives pruning.
        for (NSString *bundleKey in
             LCUpdaterCandidateBundleKeys(candidate)) {
            NSString *identifier = LCUpdaterOrdinaryAppIdentifier(
                bundleKey, candidate.version,
                candidate.buildVersion);
            if (identifier &&
                !LCUpdaterIdentifierSetContainsUpdate(
                    [NSSet setWithArray:identifiers], identifier)) {
                [identifiers addObject:identifier];
            }
        }
    }
    return [identifiers copy];
}

NSArray<NSString *> *
LCUpdaterOrdinaryNewIdentifiersWithFollowNotified(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers,
    NSArray<NSString *> *followNotifiedIdentifiers) {
    NSMutableSet<NSString *> *seen =
        [LCUpdaterFollowIdentifierSet(seenIdentifiers) mutableCopy];
    // A priority-announced version is never new ordinarily:
    // its follow-store mark counts as seen even when the
    // ordinary mark was pruned while the version had
    // disappeared/locked and the app was unfollowed meanwhile.
    // The follow store is never pruned, so this cannot go
    // stale the way the ordinary mark did.
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(followNotifiedIdentifiers)) {
        if ([identifier hasPrefix:@"follow:"]) {
            [seen addObject:[@"app:" stringByAppendingString:
                [identifier substringFromIndex:
                    @"follow:".length]]];
        }
    }
    NSMutableArray<NSString *> *fresh = [NSMutableArray array];
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(visibleIdentifiers)) {
        if (!LCUpdaterIdentifierSetContainsUpdate(seen, identifier) &&
            !LCUpdaterIdentifierSetContainsUpdate(
                [NSSet setWithArray:fresh], identifier)) {
            [fresh addObject:
                LCUpdaterCanonicalizedNotificationIdentifier(
                    identifier)];
        }
    }
    return [fresh sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString *> *LCUpdaterOrdinaryNewIdentifiers(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers) {
    return LCUpdaterOrdinaryNewIdentifiersWithFollowNotified(
        visibleIdentifiers, seenIdentifiers, nil);
}

BOOL LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
    BOOL enabled,
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers,
    NSArray<NSString *> *followNotifiedIdentifiers) {
    return enabled &&
        LCUpdaterOrdinaryNewIdentifiersWithFollowNotified(
            visibleIdentifiers, seenIdentifiers,
            followNotifiedIdentifiers).count > 0;
}

BOOL LCUpdaterShouldNotifyOrdinarySet(
    BOOL enabled,
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers) {
    return LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
        enabled, visibleIdentifiers, seenIdentifiers, nil);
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
            [seen addObject:
                LCUpdaterCanonicalizedNotificationIdentifier(
                    identifier)];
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
        LCUpdaterCanonicalIdentifierSet(visibleIdentifiers)];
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
            LCUpdaterCanonicalIdentifierSet(visibleIdentifiers)];
    }
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *priorityOrdinaryIdentifiers) {
    NSMutableSet<NSString *> *seen =
        LCUpdaterCanonicalIdentifierSet(previousSeenIdentifiers);
    [seen unionSet:
        LCUpdaterCanonicalIdentifierSet(
            priorityOrdinaryIdentifiers)];
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}
