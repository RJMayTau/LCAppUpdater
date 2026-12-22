// LCAppUpdater — pure log redaction policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterLogPolicy.h"

NSString *LCUpdaterLogRedactedLine(NSString *line,
                                   NSString *token,
                                   NSString *homePath) {
    NSString *redacted = line ?: @"";
    if (token.length > 5) {
        redacted = [redacted stringByReplacingOccurrencesOfString:token
                                                       withString:@"***"];
    }
    // B-17: compile the five redaction patterns once, not per
    // log line. A pattern that fails to compile is skipped
    // (nil entry filtered out), matching the old per-call
    // behavior where messaging a nil regex was a no-op.
    static NSArray<NSRegularExpression *> *regexes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSRegularExpression *> *compiled =
            [NSMutableArray array];
        for (NSString *pattern in @[@"Bearer\\s+\\S+",
                                    @"sk-[A-Za-z0-9_-]{8,}",
                                    @"gh[pousr]_[A-Za-z0-9]{8,}",
                                    @"github_pat_[A-Za-z0-9_]{8,}",
                                    @"(?i)Basic\\s+[A-Za-z0-9+/=]{8,}",
                                    @"(?i)(token|password|secret|api[_-]?key)=[^&\\s]+",
                                    @"(?i)(udid|code)=[^&\\s]+",
                                    @"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",
                                    @"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}"]) {
            NSRegularExpression *re =
                [NSRegularExpression regularExpressionWithPattern:pattern
                                                          options:0
                                                            error:nil];
            if (re) {
                [compiled addObject:re];
            }
        }
        regexes = [compiled copy];
    });
    for (NSRegularExpression *re in regexes) {
        redacted = [re stringByReplacingMatchesInString:redacted
                                                options:0
                                                  range:NSMakeRange(0, redacted.length)
                                           withTemplate:@"***"];
    }
    if (homePath.length) {
        redacted = [redacted stringByReplacingOccurrencesOfString:homePath
                                                       withString:@"~"];
    }
    return redacted;
}

NSData *LCUpdaterLogDataAfterTrimming(NSData *existing,
                                      NSUInteger incomingBytes,
                                      NSUInteger maxBytes) {
    if (existing.length + incomingBytes <= maxBytes) {
        return existing ?: [NSData data];
    }
    // Drop the oldest half (cut at a line boundary) instead of
    // deleting the whole log.
    NSString *text = [[NSString alloc] initWithData:existing
                                           encoding:NSUTF8StringEncoding] ?: @"";
    NSUInteger half = text.length / 2;
    NSRange newline = [text rangeOfString:@"\n"
                                  options:0
                                    range:NSMakeRange(half, text.length - half)];
    NSString *kept = newline.location != NSNotFound
        ? [text substringFromIndex:newline.location + 1] : @"";
    return [kept dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
}
