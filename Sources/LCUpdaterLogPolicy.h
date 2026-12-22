// LCAppUpdater — pure log redaction policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Redact one log line: the exact token (when longer than 5
/// chars), generic credential shapes (Bearer, sk- keys,
/// udid=/code=, UUID and UDID shapes), and the home path.
NSString *LCUpdaterLogRedactedLine(NSString * _Nullable line,
                                   NSString * _Nullable token,
                                   NSString * _Nullable homePath);

NS_ASSUME_NONNULL_END
