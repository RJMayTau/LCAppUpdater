// LCAppUpdater — changelog keyword highlight policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Release notes bury the lines that matter ("breaking change",
// "security fix", "重要：…") in long Markdown. This policy finds the
// ranges worth emphasizing so the UI can style them (semibold on a
// tinted background — never color alone). It is pure text matching:
// the renderer passes the already-rendered line plus the ranges it
// knows are links or code, and gets back sorted, non-overlapping
// keyword ranges to style.
//
// Matching rules:
// - English keywords are case-insensitive and need ASCII word
//   boundaries on both sides, so "prefix"/"suffix"/"fixedly" never
//   match "fix"/"fixed", while "fix:", "(fix)" and "security-related"
//   do. A boundary next to a CJK character counts, so mixed text
//   like "修复fix问题" still matches. The space inside a phrase
//   ("breaking change") also matches hyphens/tabs/repeated spaces.
// - Chinese keywords match as substrings (no word boundaries in
//   CJK text), simplified and traditional spellings alike.
// - Overlapping keywords resolve longest-first at each position:
//   "breaking changes" wins over "breaking", "安全修复" over "安全".
// - Nothing inside a URL (scheme or www.), an email address, a
//   bare domain/path, a backtick code span, or a raw Markdown link
//   "[text](url)" is matched, and neither is anything intersecting
//   a caller-supplied excluded range (link text, code spans and
//   fenced code blocks, which only the renderer can identify after
//   Markdown parsing strips the markup).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXTERN const NSUInteger LCUpdaterChangelogHighlightMaxLength;
/// Cap on applied highlight ranges per scan, so keyword-dense
/// adversarial notes cannot stall styling on the main thread.
FOUNDATION_EXTERN const NSUInteger LCUpdaterChangelogHighlightMaxRanges;

/// Keyword ranges in `text`, sorted by location and non-overlapping.
/// Scanning is linear and bounded: only the first
/// LCUpdaterChangelogHighlightMaxLength characters are examined,
/// so adversarial notes cannot stall the main thread; keywords
/// past the bound are simply not highlighted.
/// `excludedRanges` are NSValue-wrapped NSRanges (link/code runs
/// from the Markdown renderer); a keyword intersecting one is
/// skipped entirely. Empty text yields an empty array.
FOUNDATION_EXPORT NSArray<NSValue *> *LCUpdaterChangelogKeywordRanges(
    NSString * _Nullable text,
    NSArray<NSValue *> * _Nullable excludedRanges);

NS_ASSUME_NONNULL_END
