// LCAppUpdater — streaming file SHA-256 (Foundation only,
// host-testable). Shared by archive reuse checks and
// self-update payload verification so both fail closed the
// same way.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Streaming SHA-256 hex of a regular file; nil on any
/// error (missing, symlink, non-regular, read failure, or
/// the file changing size/mtime while being read).
FOUNDATION_EXPORT NSString * _Nullable
LCSHA256HexOfFileAtPath(NSString * _Nullable path);

NS_ASSUME_NONNULL_END
