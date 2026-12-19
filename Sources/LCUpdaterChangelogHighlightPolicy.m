// LCAppUpdater — changelog keyword highlight policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterChangelogHighlightPolicy.h"

static BOOL LCIsASCIIWordChar(unichar c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '_';
}

static unichar LCFoldASCII(unichar c) {
    return (c >= 'A' && c <= 'Z') ? (unichar)(c - 'A' + 'a') : c;
}

static BOOL LCIsSpaceChar(unichar c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' ||
           c == 0x00A0 || c == 0x3000;
}

/// Keywords, longest first so the first match at a position is the
/// longest ("breaking changes" before "breaking", "安全修复" before
/// "安全"). English entries are lowercase; matching folds case.
static NSArray<NSString *> *LCChangelogKeywords(void) {
    static NSArray<NSString *> *keywords;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSString *> *all = @[
            // English: phrases first, then single words.
            @"breaking changes", @"breaking change", @"breaking",
            @"deprecated", @"deprecation", @"important", @"security",
            @"critical", @"warning", @"fixed", @"fixes", @"fix",
            // Chinese (simplified + traditional): compounds first.
            @"破坏性变更", @"破壞性變更", @"破坏性", @"破壞性",
            @"安全修复", @"安全修復", @"安全", @"修复", @"修復",
            @"重要", @"注意", @"警告", @"弃用", @"棄用",
        ];
        keywords = [all sortedArrayUsingComparator:
            ^NSComparisonResult(NSString *a, NSString *b) {
                if (a.length != b.length) {
                    return a.length > b.length ? NSOrderedAscending
                                               : NSOrderedDescending;
                }
                return [a compare:b];
            }];
    });
    return keywords;
}

/// End index (exclusive) if `keyword` matches `text` at `start`,
/// else NSNotFound. The space inside a phrase matches one or more
/// spaces/tabs/hyphens ("breaking-change", "breaking  change").
static NSUInteger LCMatchKeywordAt(NSString *text, NSUInteger start,
                                   NSString *keyword) {
    NSUInteger i = start;
    for (NSUInteger k = 0; k < keyword.length; k++) {
        unichar want = [keyword characterAtIndex:k];
        if (want == ' ') {
            NSUInteger sepStart = i;
            while (i < text.length) {
                unichar c = [text characterAtIndex:i];
                if (c != ' ' && c != '\t' && c != '-') { break; }
                i++;
            }
            if (i == sepStart) { return NSNotFound; }
            continue;
        }
        if (i >= text.length ||
            LCFoldASCII([text characterAtIndex:i]) != want) {
            return NSNotFound;
        }
        i++;
    }
    return i;
}

static BOOL LCRangesIntersect(NSRange a, NSRange b) {
    return a.location < NSMaxRange(b) && b.location < NSMaxRange(a);
}

static BOOL LCIndexInRanges(NSUInteger index, NSArray<NSValue *> *ranges) {
    for (NSValue *value in ranges) {
        NSRange range = value.rangeValue;
        if (index >= range.location && index < NSMaxRange(range)) {
            return YES;
        }
    }
    return NO;
}

/// Trim trailing sentence punctuation and unmatched closing
/// brackets from a URL/path span: "(see https://x.test/fix)." keeps
/// the closing paren and period outside the excluded span.
static NSUInteger LCTrimURLTail(NSString *text, NSUInteger start,
                                NSUInteger end) {
    while (end > start) {
        unichar c = [text characterAtIndex:end - 1];
        if (c == '.' || c == ',' || c == ';' || c == ':' ||
            c == '!' || c == '?' || c == '\'' || c == '"') {
            end--;
            continue;
        }
        if (c == ')' || c == ']' || c == '}') {
            unichar open = (c == ')') ? '(' : (c == ']') ? '[' : '{';
            NSInteger depth = 0;
            for (NSUInteger i = start; i < end; i++) {
                unichar t = [text characterAtIndex:i];
                if (t == open) { depth++; }
                else if (t == c) { depth--; }
            }
            if (depth < 0) { end--; continue; }
        }
        break;
    }
    return end;
}

/// End of a URL/path token starting at `start`: runs to whitespace
/// or a delimiter that cannot be part of the address as written in
/// prose/Markdown (<, >, quotes), tail-trimmed as above.
static NSUInteger LCURLTokenEnd(NSString *text, NSUInteger start) {
    NSUInteger i = start;
    while (i < text.length) {
        unichar c = [text characterAtIndex:i];
        if (LCIsSpaceChar(c) || c == '<' || c == '>' || c == '"' ||
            c == '\'' || c == '`' || c == '|' ||
            c == 0xFF0C || c == 0x3002 || c == 0xFF1B || c == 0xFF1A ||
            c == 0xFF01 || c == 0xFF1F || c == 0xFF09 || c == 0x3011 ||
            c == 0x3012) {
            break;
        }
        i++;
    }
    return LCTrimURLTail(text, start, i);
}

static BOOL LCHasFoldedPrefixAt(NSString *text, NSUInteger start,
                                NSString *prefix) {
    if (start + prefix.length > text.length) { return NO; }
    for (NSUInteger k = 0; k < prefix.length; k++) {
        if (LCFoldASCII([text characterAtIndex:start + k]) !=
            [prefix characterAtIndex:k]) {
            return NO;
        }
    }
    return YES;
}

/// YES when the dotted ASCII token text[start..<end] ends in a
/// well-known top-level domain, i.e. it is a bare domain name
/// rather than prose or a file name.
static BOOL LCIsKnownDomainToken(NSString *text, NSUInteger start,
                                 NSUInteger end) {
    static NSSet<NSString *> *tlds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tlds = [NSSet setWithArray:@[
            @"com", @"net", @"org", @"io", @"dev", @"app", @"co",
            @"cn", @"me", @"info", @"xyz", @"site", @"online",
            @"top", @"edu", @"gov", @"mil", @"int", @"biz", @"cc",
            @"tv", @"us", @"uk", @"de", @"jp", @"ai", @"gg",
        ]];
    });
    NSUInteger dot = NSNotFound;
    for (NSUInteger i = start; i < end; i++) {
        if ([text characterAtIndex:i] == '.') { dot = i; }
    }
    if (dot == NSNotFound || dot == start || dot + 1 >= end) {
        return NO;
    }
    NSString *tld = [[text substringWithRange:
        NSMakeRange(dot + 1, end - dot - 1)] lowercaseString];
    return [tlds containsObject:tld];
}

/// Spans that must never be highlighted, found in the text itself:
/// backtick code spans, scheme/www. URLs, email addresses, bare
/// domain/paths ("example.com/security-fix") and raw Markdown
/// links ("[text](url)" — only present when Markdown parsing fell
/// back to raw text; rendered links arrive via excludedRanges).
static NSArray<NSValue *> *LCIntrinsicExcludedRanges(NSString *text) {
    NSMutableArray<NSValue *> *excluded = [NSMutableArray array];
    NSUInteger length = text.length;
    NSUInteger i = 0;
    while (i < length) {
        unichar c = [text characterAtIndex:i];

        // Backtick code span: a run of N backticks closed by a run
        // of the same length. Unmatched runs exclude nothing.
        if (c == '`') {
            NSUInteger runEnd = i;
            while (runEnd < length &&
                   [text characterAtIndex:runEnd] == '`') {
                runEnd++;
            }
            NSUInteger ticks = runEnd - i;
            NSUInteger j = runEnd;
            NSUInteger closeEnd = NSNotFound;
            while (j < length) {
                if ([text characterAtIndex:j] == '`') {
                    NSUInteger closeRunEnd = j;
                    while (closeRunEnd < length &&
                           [text characterAtIndex:closeRunEnd] == '`') {
                        closeRunEnd++;
                    }
                    if (closeRunEnd - j == ticks) {
                        closeEnd = closeRunEnd;
                        break;
                    }
                    j = closeRunEnd;
                } else {
                    j++;
                }
            }
            if (closeEnd != NSNotFound) {
                [excluded addObject:[NSValue valueWithRange:
                    NSMakeRange(i, closeEnd - i)]];
                i = closeEnd;
            } else {
                i = runEnd;
            }
            continue;
        }

        // Raw Markdown link/image: [text](destination). The whole
        // construct is excluded so neither label nor URL matches.
        if (c == '[') {
            NSUInteger close = i + 1;
            while (close < length &&
                   [text characterAtIndex:close] != ']' &&
                   [text characterAtIndex:close] != '\n') {
                close++;
            }
            if (close + 1 < length &&
                [text characterAtIndex:close] == ']' &&
                [text characterAtIndex:close + 1] == '(') {
                NSUInteger end = close + 2;
                NSInteger depth = 1;
                while (end < length && depth > 0) {
                    unichar t = [text characterAtIndex:end];
                    if (t == '(') { depth++; }
                    else if (t == ')') { depth--; }
                    end++;
                }
                if (depth == 0) {
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(i, end - i)]];
                    i = end;
                    continue;
                }
            }
            i++;
            continue;
        }

        // Scheme / www. URL.
        if ((LCHasFoldedPrefixAt(text, i, @"http://") ||
             LCHasFoldedPrefixAt(text, i, @"https://") ||
             LCHasFoldedPrefixAt(text, i, @"www.")) &&
            (i == 0 || !LCIsASCIIWordChar([text characterAtIndex:i - 1]))) {
            NSUInteger end = LCURLTokenEnd(text, i);
            if (end > i) {
                [excluded addObject:[NSValue valueWithRange:
                    NSMakeRange(i, end - i)]];
                i = end;
                continue;
            }
        }

        // Email address or bare domain/path. Scan an ASCII token of
        // address characters; it is excluded only when it really
        // looks like an address (contains '@' with a dotted domain
        // after it, or a dot before a '/' path), so ordinary prose
        // words and version numbers stay matchable.
        if (((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
             (c >= '0' && c <= '9')) &&
            (i == 0 || (!LCIsASCIIWordChar([text characterAtIndex:i - 1]) &&
                        [text characterAtIndex:i - 1] != '.' &&
                        [text characterAtIndex:i - 1] != '@' &&
                        [text characterAtIndex:i - 1] != '-' &&
                        [text characterAtIndex:i - 1] != '/'))) {
            NSUInteger j = i;
            BOOL hasDot = NO;
            while (j < length) {
                unichar t = [text characterAtIndex:j];
                if (LCIsASCIIWordChar(t) || t == '.' || t == '-' ||
                    t == '%' || t == '+') {
                    if (t == '.') { hasDot = YES; }
                    j++;
                } else {
                    break;
                }
            }
            // Sentence-final period is not part of a bare domain.
            NSUInteger tokenEnd = j;
            while (tokenEnd > i &&
                   [text characterAtIndex:tokenEnd - 1] == '.') {
                tokenEnd--;
            }
            if (j < length && [text characterAtIndex:j] == '@') {
                // Email: require a dotted domain after the '@'.
                NSUInteger domainEnd = j + 1;
                BOOL domainDot = NO;
                while (domainEnd < length) {
                    unichar t = [text characterAtIndex:domainEnd];
                    if (LCIsASCIIWordChar(t) || t == '.' || t == '-') {
                        if (t == '.') { domainDot = YES; }
                        domainEnd++;
                    } else {
                        break;
                    }
                }
                if (domainDot && domainEnd > j + 1) {
                    NSUInteger end = LCTrimURLTail(text, i, domainEnd);
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(i, end - i)]];
                    i = end;
                    continue;
                }
            } else if (hasDot && tokenEnd > i &&
                       (j >= length ||
                        [text characterAtIndex:j] != '/') &&
                       LCIsKnownDomainToken(text, i, tokenEnd)) {
                // Bare domain with a known TLD ("security.com"):
                // an address, not prose. Unknown suffixes
                // ("Hello.World", "notes.txt") stay matchable.
                [excluded addObject:[NSValue valueWithRange:
                    NSMakeRange(i, tokenEnd - i)]];
                i = tokenEnd;
                continue;
            } else if (hasDot && j < length &&
                       [text characterAtIndex:j] == '/') {
                NSUInteger end = LCURLTokenEnd(text, i);
                if (end > i) {
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(i, end - i)]];
                    i = end;
                    continue;
                }
            }
            i = j > i ? j : i + 1;
            continue;
        }

        i++;
    }
    return excluded;
}

NSArray<NSValue *> *LCUpdaterChangelogKeywordRanges(
    NSString *text, NSArray<NSValue *> *excludedRanges) {
    if (text.length == 0) {
        return @[];
    }
    NSMutableArray<NSValue *> *excluded =
        [LCIntrinsicExcludedRanges(text) mutableCopy];
    for (NSValue *value in excludedRanges) {
        NSRange range = value.rangeValue;
        // Clamp caller ranges to the text; ignore empty/invalid.
        if (range.location >= text.length || range.length == 0) {
            continue;
        }
        if (NSMaxRange(range) > text.length) {
            range.length = text.length - range.location;
        }
        [excluded addObject:[NSValue valueWithRange:range]];
    }

    NSArray<NSString *> *keywords = LCChangelogKeywords();
    NSMutableArray<NSValue *> *matches = [NSMutableArray array];
    NSUInteger i = 0;
    while (i < text.length) {
        if (LCIndexInRanges(i, excluded)) {
            i++;
            continue;
        }
        BOOL matched = NO;
        for (NSString *keyword in keywords) {
            // English keywords need ASCII word boundaries; Chinese
            // keywords match as substrings. A keyword is English
            // when its first character is an ASCII letter.
            unichar first = [keyword characterAtIndex:0];
            if (LCFoldASCII([text characterAtIndex:i]) != first) {
                continue;
            }
            BOOL english = (first >= 'a' && first <= 'z');
            if (english && i > 0 &&
                LCIsASCIIWordChar([text characterAtIndex:i - 1])) {
                continue;
            }
            NSUInteger end = LCMatchKeywordAt(text, i, keyword);
            if (end == NSNotFound) {
                continue;
            }
            if (english && end < text.length &&
                LCIsASCIIWordChar([text characterAtIndex:end])) {
                continue;
            }
            NSRange range = NSMakeRange(i, end - i);
            BOOL intersects = NO;
            for (NSValue *value in excluded) {
                if (LCRangesIntersect(range, value.rangeValue)) {
                    intersects = YES;
                    break;
                }
            }
            if (intersects) {
                // A shorter keyword at the same position could
                // still fit outside the excluded span; keep trying.
                continue;
            }
            [matches addObject:[NSValue valueWithRange:range]];
            i = end;
            matched = YES;
            break;
        }
        if (!matched) {
            i++;
        }
    }
    return matches;
}
