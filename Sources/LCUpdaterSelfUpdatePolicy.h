// LCAppUpdater — pure self-update decision helpers
// (Foundation only, host-testable). Extracted verbatim from
// LCUpdaterSelfUpdate.m; the download/install machinery stays
// there.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Newer-than-installed for the plugin itself, with an explicit
/// same-version guard: equality (any spelling: v-prefix,
/// beta8 vs beta.8) is never newer, whatever path produced
/// the candidate version. An empty installed version means
/// "unknown": any candidate counts as available. An empty
/// candidate is never newer.
BOOL LCUpdaterSelfUpdateVersionIsNewer(NSString * _Nullable installedVersion,
                                       NSString * _Nullable candidateVersion);

/// Release tag to version: one leading v/V dropped, nil and
/// non-string input become @"".
NSString *LCUpdaterSelfUpdateVersionFromTag(id _Nullable tag);

/// YES for exactly 64 hex characters (a GitHub asset digest).
BOOL LCUpdaterIsSHA256HexString(NSString * _Nullable value);

/// Asset SHA-256 from a GitHub release asset `digest` value
/// ("sha256:<hex>"): the hex part, or nil when the digest is
/// absent, non-string, or not sha256-prefixed. Well-formedness
/// of the hex itself is LCUpdaterIsSHA256HexString's job,
/// checked at install time.
NSString * _Nullable LCUpdaterAssetSHA256FromDigest(id _Nullable digest);

NS_ASSUME_NONNULL_END
