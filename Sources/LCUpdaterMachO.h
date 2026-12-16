// LCAppUpdater — strict Mach-O dylib and code-signature validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// YES when `data` is a thin arm64 MH_DYLIB or a fat binary containing an
/// in-bounds arm64 MH_DYLIB slice. HTML/JSON and other Mach-O types return NO.
BOOL LCUpdaterDataIsMachODylib(NSData *data);

typedef struct {
    uint64_t sliceOffset;
    uint32_t signatureOffset;
    uint32_t signatureSize;
} LCUpdaterMachOCodeSignature;

/// Parse code-signature locations from the arm64 slices of a thin or fat
/// Mach-O buffer. Returns the number of arm64 slices written (1 or more), or
/// 0 when the buffer is malformed, has no arm64 slice, has no signature
/// command, or has a signature command whose range is out of bounds.
FOUNDATION_EXPORT NSUInteger LCUpdaterFindArm64CodeSignatures(
    NSData *data,
    LCUpdaterMachOCodeSignature * _Nullable outSignatures,
    NSUInteger maxCount);

/// YES when `path` is a regular, non-symlink signed arm64 Mach-O executable
/// (MH_EXECUTE, thin or fat) whose embedded signature is accepted by the
/// kernel through the same file descriptor AND whose code pages hash-match
/// every CodeDirectory in the signature. Kernel attachment
/// (F_ADDFILESIGS_RETURN + F_CHECK_LV, mirroring LiveContainer's
/// `checkCodeSignature`) alone does not validate page hashes — the kernel
/// checks them lazily on page fault — so a tampered or partially re-signed
/// executable would pass attachment and only be SIGKILLed at launch. The
/// user-space page-hash verification, the requirement that CodeDirectory
/// coverage reach the signature blob, and the kernel coverage write-back
/// consistency check together keep a signing error, a corrupted executable,
/// or a non-executable Mach-O from being mistaken for a successful install.
/// A symlinked final path, directories, non-arm64 files, dylibs, malformed
/// signature commands, and invalid signatures return NO.
BOOL LCUpdaterFileHasValidCodeSignature(NSString *path);

/// Validate the actual main executable of an installed app bundle found
/// directly under `applicationsRoot`. The trusted root is canonicalized; the
/// `.app` entry and executable are opened with O_NOFOLLOW relative to verified
/// directory descriptors, the executable must be a regular file whose
/// canonical path remains inside the canonical bundle root, and its signed
/// arm64 MH_EXECUTE slice must pass the same kernel-attachment and
/// page-hash verification as LCUpdaterFileHasValidCodeSignature.
/// Symlinked bundles or ancestors below the root,
/// symlinked/path-escaping executables, and signed non-executables all
/// return NO. This is independent of LCUpdaterDataIsMachODylib, which
/// remains the validator for downloaded tweak dylibs.
FOUNDATION_EXPORT BOOL LCUpdaterBundleMainExecutableIsValid(
    NSString * _Nullable applicationsRoot,
    NSString * _Nullable bundleName,
    NSString * _Nullable executableName);

/// Same validation using an already-open, no-follow bundle directory
/// descriptor. The caller must have opened the descriptor relative to a
/// validated applications root. The descriptor is not closed.
FOUNDATION_EXPORT BOOL LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(
    int bundleDirectoryFD,
    NSString * _Nullable executableName);

NS_ASSUME_NONNULL_END
