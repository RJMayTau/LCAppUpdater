// LCAppUpdater — macOS tests for strict Mach-O dylib validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterMachO.h"
#import <string.h>
#import <sys/stat.h>

static const uint32_t kMHMagic64 = 0xfeedfacf;
static const uint32_t kFatMagic = 0xcafebabe;
static const uint32_t kCPUTypeARM64 = 0x0100000c;
static const uint32_t kCPUTypeX8664 = 0x01000007;
static const uint32_t kMHDylib = 6;
static const uint32_t kMHExecutable = 2;
static const uint32_t kLCCodeSignature = 0x1d;

static void LCWriteU32(NSMutableData *data, NSUInteger offset, uint32_t value) {
    [data replaceBytesInRange:NSMakeRange(offset, 4) withBytes:&value length:4];
}

static void LCWriteU32BE(NSMutableData *data, NSUInteger offset, uint32_t value) {
    unsigned char bytes[4] = {
        (unsigned char)((value >> 24) & 0xff),
        (unsigned char)((value >> 16) & 0xff),
        (unsigned char)((value >> 8) & 0xff),
        (unsigned char)(value & 0xff)
    };
    [data replaceBytesInRange:NSMakeRange(offset, 4) withBytes:bytes length:4];
}

static NSMutableData *LCThinMachO(uint32_t cputype, uint32_t filetype) {
    NSMutableData *data = [NSMutableData dataWithLength:512];
    LCWriteU32(data, 0, kMHMagic64);
    LCWriteU32(data, 4, cputype);
    LCWriteU32(data, 12, filetype);
    return data;
}

static NSMutableData *LCFatMachO(uint32_t cputype, uint32_t filetype, BOOL breakBounds) {
    NSUInteger sliceOffset = 4096;
    NSUInteger sliceSize = 512;
    NSUInteger total = sliceOffset + sliceSize + (breakBounds ? 0 : 0);
    NSMutableData *data = [NSMutableData dataWithLength:total];
    LCWriteU32BE(data, 0, kFatMagic);
    LCWriteU32BE(data, 4, 1);
    LCWriteU32BE(data, 8, cputype);
    LCWriteU32BE(data, 12, 0);
    LCWriteU32BE(data, 16, breakBounds ? (uint32_t)(total + 4096) : (uint32_t)sliceOffset);
    LCWriteU32BE(data, 20, (uint32_t)sliceSize);
    NSMutableData *slice = LCThinMachO(cputype, filetype);
    [data replaceBytesInRange:NSMakeRange(sliceOffset, slice.length) withBytes:slice.bytes length:slice.length];
    return data;
}

static NSMutableData *LCSignedMachO(uint32_t cputype,
                                    uint32_t filetype,
                                    uint32_t signatureOffset,
                                    uint32_t signatureSize,
                                    BOOL includeCommand) {
    NSMutableData *data = [NSMutableData dataWithLength:1024];
    LCWriteU32(data, 0, kMHMagic64);
    LCWriteU32(data, 4, cputype);
    LCWriteU32(data, 12, filetype);
    LCWriteU32(data, 16, includeCommand ? 1 : 0);
    LCWriteU32(data, 20, includeCommand ? 16 : 0);
    if (includeCommand) {
        LCWriteU32(data, 32, kLCCodeSignature);
        LCWriteU32(data, 36, 16);
        LCWriteU32(data, 40, signatureOffset);
        LCWriteU32(data, 44, signatureSize);
    }
    return data;
}

static NSMutableData *LCSignedFatMachO(uint32_t cputype, uint32_t filetype) {
    NSUInteger sliceOffset = 4096;
    NSUInteger sliceSize = 1024;
    NSMutableData *data = [NSMutableData dataWithLength:sliceOffset + sliceSize];
    LCWriteU32BE(data, 0, kFatMagic);
    LCWriteU32BE(data, 4, 1);
    LCWriteU32BE(data, 8, cputype);
    LCWriteU32BE(data, 12, 0);
    LCWriteU32BE(data, 16, (uint32_t)sliceOffset);
    LCWriteU32BE(data, 20, (uint32_t)sliceSize);
    NSMutableData *slice = LCSignedMachO(cputype, filetype, 256, 64, YES);
    [data replaceBytesInRange:NSMakeRange(sliceOffset, slice.length)
                      withBytes:slice.bytes
                        length:slice.length];
    return data;
}

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCExpect(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static NSString *LCActiveSignedDylibFixturePath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *developerDirs = [NSMutableArray array];
    NSString *environmentDeveloperDir = [NSProcessInfo processInfo].environment[@"DEVELOPER_DIR"];
    if (environmentDeveloperDir.length) {
        [developerDirs addObject:environmentDeveloperDir];
    }
    NSString *selectedLink = [fm destinationOfSymbolicLinkAtPath:@"/var/db/xcode_select_link"
                                                            error:nil];
    if (selectedLink.length) {
        [developerDirs addObject:selectedLink.stringByStandardizingPath];
    }
    [developerDirs addObject:@"/Applications/Xcode.app/Contents/Developer"];
    for (NSString *developerDir in developerDirs) {
        NSString *dylibPath = [developerDir stringByAppendingPathComponent:@"usr/lib/libxcrun.dylib"];
        if ([fm fileExistsAtPath:dylibPath]) {
            return dylibPath;
        }
    }
    return nil;
}

// Kernel attachment alone does not validate code page hashes (the kernel
// checks them lazily on page fault), so a signed executable with one flipped
// code byte used to be judged valid and could confirm a keep-count-0
// auto-deletion of the only archived IPA. Writes an untouched copy and a
// copy with one covered code byte flipped; only the untouched copy may
// validate.
static BOOL LCTamperedCopyIsRejected(NSString *sourcePath,
                                     NSString *tamperedPath,
                                     NSString *untouchedPath) {
    NSData *original = [NSData dataWithContentsOfFile:sourcePath];
    if (!original.length) {
        return NO;
    }
    LCUpdaterMachOCodeSignature signatures[4];
    NSUInteger count = LCUpdaterFindArm64CodeSignatures(original, signatures, 4);
    if (count == 0) {
        return NO;
    }
    // Halfway to the signature blob: past the header and load commands, well
    // inside the CodeDirectory-covered code region, so rejection must come
    // from page-hash verification rather than parsing.
    uint64_t flipOffset = signatures[0].sliceOffset + signatures[0].signatureOffset / 2;
    if (signatures[0].signatureOffset < 8192 || flipOffset >= original.length) {
        return NO;
    }
    NSMutableData *tampered = [original mutableCopy];
    unsigned char *bytes = tampered.mutableBytes;
    bytes[flipOffset] ^= 0xff;
    if (![tampered writeToFile:tamperedPath atomically:YES] ||
        ![original writeToFile:untouchedPath atomically:YES]) {
        return NO;
    }
    return !LCUpdaterFileHasValidCodeSignature(tamperedPath) &&
           LCUpdaterFileHasValidCodeSignature(untouchedPath);
}

int main(void) {
    int failures = 0;

    if (!LCUpdaterDataIsMachODylib(LCThinMachO(kCPUTypeARM64, kMHDylib))) {
        failures += LCFail(@"thin arm64 dylib");
    } else {
        failures += LCPass(@"thin arm64 dylib");
    }
    if (LCUpdaterDataIsMachODylib(LCThinMachO(kCPUTypeX8664, kMHDylib))) {
        failures += LCFail(@"thin x86_64 rejected");
    } else {
        failures += LCPass(@"thin x86_64 rejected");
    }
    if (LCUpdaterDataIsMachODylib(LCThinMachO(kCPUTypeARM64, kMHExecutable))) {
        failures += LCFail(@"arm64 executable rejected");
    } else {
        failures += LCPass(@"arm64 executable rejected");
    }
    NSMutableData *html = [NSMutableData dataWithLength:512];
    NSData *htmlText = [@"<!doctype html><html></html>" dataUsingEncoding:NSUTF8StringEncoding];
    [html replaceBytesInRange:NSMakeRange(0, htmlText.length) withBytes:htmlText.bytes length:htmlText.length];
    if (LCUpdaterDataIsMachODylib(html)) {
        failures += LCFail(@"html rejected");
    } else {
        failures += LCPass(@"html rejected");
    }
    if (!LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeARM64, kMHDylib, NO))) {
        failures += LCFail(@"fat arm64 dylib");
    } else {
        failures += LCPass(@"fat arm64 dylib");
    }
    if (LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeX8664, kMHDylib, NO))) {
        failures += LCFail(@"fat x86_64 rejected");
    } else {
        failures += LCPass(@"fat x86_64 rejected");
    }
    if (LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeARM64, kMHDylib, YES))) {
        failures += LCFail(@"out-of-bounds fat slice rejected");
    } else {
        failures += LCPass(@"out-of-bounds fat slice rejected");
    }
    if (LCUpdaterDataIsMachODylib(LCFatMachO(kCPUTypeARM64, kMHExecutable, NO))) {
        failures += LCFail(@"fat arm64 executable rejected");
    } else {
        failures += LCPass(@"fat arm64 executable rejected");
    }

    LCUpdaterMachOCodeSignature signatures[2];
    memset(signatures, 0, sizeof(signatures));
    NSUInteger count = LCUpdaterFindArm64CodeSignatures(
        LCSignedMachO(kCPUTypeARM64, kMHExecutable, 256, 64, YES), signatures, 2);
    if (count != 1 || signatures[0].sliceOffset != 0 ||
        signatures[0].signatureOffset != 256 || signatures[0].signatureSize != 64) {
        failures += LCFail(@"thin arm64 code signature located");
    } else {
        failures += LCPass(@"thin arm64 code signature located");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedMachO(kCPUTypeX8664, kMHExecutable, 256, 64, YES), signatures, 2) != 0) {
        failures += LCFail(@"non-arm64 code signature ignored");
    } else {
        failures += LCPass(@"non-arm64 code signature ignored");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedMachO(kCPUTypeARM64, kMHExecutable, 0, 0, NO), signatures, 2) != 0) {
        failures += LCFail(@"unsigned thin executable rejected");
    } else {
        failures += LCPass(@"unsigned thin executable rejected");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedMachO(kCPUTypeARM64, kMHExecutable, 1000, 64, YES), signatures, 2) != 0) {
        failures += LCFail(@"out-of-bounds code signature rejected");
    } else {
        failures += LCPass(@"out-of-bounds code signature rejected");
    }
    memset(signatures, 0, sizeof(signatures));
    count = LCUpdaterFindArm64CodeSignatures(
        LCSignedFatMachO(kCPUTypeARM64, kMHExecutable), signatures, 2);
    if (count != 1 || signatures[0].sliceOffset != 4096 ||
        signatures[0].signatureOffset != 256 || signatures[0].signatureSize != 64) {
        failures += LCFail(@"fat arm64 code signature located");
    } else {
        failures += LCPass(@"fat arm64 code signature located");
    }
    if (LCUpdaterFindArm64CodeSignatures(
            LCSignedFatMachO(kCPUTypeX8664, kMHExecutable), signatures, 2) != 0) {
        failures += LCFail(@"fat non-arm64 executable rejected");
    } else {
        failures += LCPass(@"fat non-arm64 executable rejected");
    }
    if (LCUpdaterFileHasValidCodeSignature(@"/path/that/does/not/exist")) {
        failures += LCFail(@"missing executable has no valid signature");
    } else {
        failures += LCPass(@"missing executable has no valid signature");
    }
#if defined(__arm64__)
    // Real Darwin code-signature check on the macOS test host: /bin/ls is a
    // fat binary whose arm64 slices are signed by Apple and accepted by the
    // kernel. This exercises F_ADDFILESIGS_RETURN / F_CHECK_LV with actual
    // slice and signature offsets, not only the user-space parser.
    if (!LCUpdaterFileHasValidCodeSignature(@"/bin/ls")) {
        failures += LCFail(@"kernel accepts real signed fat arm64 Mach-O");
    } else {
        failures += LCPass(@"kernel accepts real signed fat arm64 Mach-O");
    }
    // The test binary itself is a thin arm64 Mach-O with a linker-signed
    // ad-hoc signature, matching the thin slice path as well.
    NSString *selfExecutable = [NSBundle mainBundle].executablePath;
    if (!selfExecutable.length || !LCUpdaterFileHasValidCodeSignature(selfExecutable)) {
        failures += LCFail(@"kernel accepts thin arm64 ad-hoc signed Mach-O");
    } else {
        failures += LCPass(@"kernel accepts thin arm64 ad-hoc signed Mach-O");
    }

    // A regular signed dylib is a valid Mach-O with a kernel-acceptable
    // signature, but it is not an executable and must never confirm an
    // install. Xcode ships this signed universal dylib for the host.
    NSString *signedDylibPath = LCActiveSignedDylibFixturePath();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (!signedDylibPath.length || ![fm fileExistsAtPath:signedDylibPath]) {
        failures += LCFail(@"signed dylib fixture available");
    } else if (LCUpdaterFileHasValidCodeSignature(signedDylibPath)) {
        failures += LCFail(@"signed non-executable dylib is rejected");
    } else {
        failures += LCPass(@"signed non-executable dylib is rejected");
    }

    NSString *tempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcappupdater-macho-fixtures-%@", NSUUID.UUID.UUIDString]];
    NSString *applicationsRoot = [tempRoot stringByAppendingPathComponent:@"Applications"];
    NSString *goodBundle = [applicationsRoot stringByAppendingPathComponent:@"Good.app"];
    [fm createDirectoryAtPath:goodBundle withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *goodExecutable = [goodBundle stringByAppendingPathComponent:@"Good"];
    BOOL copiedGoodExecutable = selfExecutable.length &&
        [fm copyItemAtPath:selfExecutable toPath:goodExecutable error:nil];

    NSString *tamperDir = [tempRoot stringByAppendingPathComponent:@"Tamper"];
    [fm createDirectoryAtPath:tamperDir withIntermediateDirectories:YES attributes:nil error:nil];
    failures += LCExpect(selfExecutable.length &&
                         LCTamperedCopyIsRejected(selfExecutable,
                                                  [tamperDir stringByAppendingPathComponent:@"thin-tampered"],
                                                  [tamperDir stringByAppendingPathComponent:@"thin-untouched"]),
                         @"tampered thin signed executable is rejected, untouched copy stays valid");
    failures += LCExpect(LCTamperedCopyIsRejected(@"/bin/ls",
                                                  [tamperDir stringByAppendingPathComponent:@"fat-tampered"],
                                                  [tamperDir stringByAppendingPathComponent:@"fat-untouched"]),
                         @"tampered fat signed executable is rejected, untouched copy stays valid");
    failures += LCExpect(copiedGoodExecutable &&
                         LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @"Good") &&
                         !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @"../Good") &&
                         !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @".") &&
                         !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"Good.app", @"/bin/ls"),
                         @"bundle validator accepts a regular signed MH_EXECUTE and rejects escaping names");

    NSString *symlinkExecutable = @"/bin/ls";
    NSString *linkedExecutablePath = [tempRoot stringByAppendingPathComponent:@"linked-executable"];
    [fm createSymbolicLinkAtPath:linkedExecutablePath withDestinationPath:symlinkExecutable error:nil];
    failures += LCExpect(!LCUpdaterFileHasValidCodeSignature(linkedExecutablePath),
                         @"file validator rejects a symlink pointing to a signed executable");
    NSString *symlinkExecBundle = [applicationsRoot stringByAppendingPathComponent:@"SymlinkExec.app"];
    [fm createDirectoryAtPath:symlinkExecBundle withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *symlinkExecInBundle = [symlinkExecBundle stringByAppendingPathComponent:@"Run"];
    [fm createSymbolicLinkAtPath:symlinkExecInBundle withDestinationPath:symlinkExecutable error:nil];
    failures += LCExpect(!LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"SymlinkExec.app", @"Run"),
                         @"bundle validator rejects a symlinked main executable to signed /bin/ls");

    NSString *symlinkBundle = [applicationsRoot stringByAppendingPathComponent:@"SymlinkBundle.app"];
    [fm createSymbolicLinkAtPath:symlinkBundle withDestinationPath:goodBundle error:nil];
    NSString *linkedApplicationsDir = [applicationsRoot stringByAppendingPathComponent:@"LinkedApps"];
    [fm createSymbolicLinkAtPath:linkedApplicationsDir withDestinationPath:applicationsRoot error:nil];
    failures += LCExpect(!LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"SymlinkBundle.app", @"Good") &&
                         !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"LinkedApps/Good.app", @"Good"),
                         @"bundle validator rejects symlinked bundle entries and intermediate paths");

    NSString *fifoExecutable = [tempRoot stringByAppendingPathComponent:@"fifo-executable"];
    BOOL madeFifo = mkfifo(fifoExecutable.fileSystemRepresentation, 0600) == 0;
    failures += LCExpect(madeFifo && !LCUpdaterFileHasValidCodeSignature(fifoExecutable),
                         @"file validator rejects a FIFO without blocking");
    NSString *fifoBundle = [applicationsRoot stringByAppendingPathComponent:@"FifoExec.app"];
    [fm createDirectoryAtPath:fifoBundle withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *fifoInBundle = [fifoBundle stringByAppendingPathComponent:@"Run"];
    BOOL madeBundleFifo = mkfifo(fifoInBundle.fileSystemRepresentation, 0600) == 0;
    failures += LCExpect(madeBundleFifo &&
                         !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"FifoExec.app", @"Run"),
                         @"bundle validator rejects a FIFO main executable without blocking");

    if (!signedDylibPath.length || ![fm fileExistsAtPath:signedDylibPath]) {
        failures += LCFail(@"signed dylib bundle fixture available");
    } else {
        NSString *dylibBundle = [applicationsRoot stringByAppendingPathComponent:@"DylibExec.app"];
        [fm createDirectoryAtPath:dylibBundle withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *dylibAsExecutable = [dylibBundle stringByAppendingPathComponent:@"Run"];
        BOOL copiedDylib = [fm copyItemAtPath:signedDylibPath toPath:dylibAsExecutable error:nil];
        failures += LCExpect(copiedDylib &&
                             !LCUpdaterFileHasValidCodeSignature(dylibAsExecutable) &&
                             !LCUpdaterBundleMainExecutableIsValid(applicationsRoot, @"DylibExec.app", @"Run"),
                             @"signed dylib regular file is rejected as bundle main executable");
    }
    [fm removeItemAtPath:tempRoot error:nil];
#endif
    return failures == 0 ? 0 : 1;
}
