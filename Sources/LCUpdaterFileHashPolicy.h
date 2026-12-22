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

/// As above, hashing an already-open descriptor from offset
/// 0 (the descriptor is rewound first and left at EOF; the
/// caller keeps ownership). Lets a commit hash the exact
/// inode it later renames, instead of hashing by path and
/// renaming whatever the path names by then. Same
/// stability rule: size/mtime must not move while reading.
FOUNDATION_EXPORT NSString * _Nullable
LCSHA256HexOfFileDescriptor(int fd);

NS_ASSUME_NONNULL_END
