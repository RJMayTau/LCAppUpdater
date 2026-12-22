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
    for (NSString *pattern in @[@"Bearer\\s+\\S+",
                                @"sk-[A-Za-z0-9_-]{8,}",
                                @"(?i)(udid|code)=[^&\\s]+",
                                @"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",
                                @"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}"]) {
        NSRegularExpression *re =
            [NSRegularExpression regularExpressionWithPattern:pattern
                                                      options:0
                                                        error:nil];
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
