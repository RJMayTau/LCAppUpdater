// LCAppUpdater — strict Mach-O dylib and code-signature validation.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterMachO.h"
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <stdlib.h>
#import <sys/stat.h>
#import <unistd.h>
#import <string.h>

static const uint32_t kMHMagic64 = 0xfeedfacf;
static const uint32_t kMHCigam64 = 0xcffaedfe;
static const uint32_t kFatMagic = 0xcafebabe;
static const uint32_t kFatCigam = 0xbebafeca;
static const uint32_t kFatMagic64 = 0xcafebabf;
static const uint32_t kFatCigam64 = 0xbfbafeca;
static const uint32_t kMHDylib = 6;
static const uint32_t kMHExecutable = 2;
static const uint32_t kCPUTypeARM64 = 0x0100000c;
static const uint32_t kLCCodeSignature = 0x1d;
static const uint32_t kMachHeader64Size = 32;
static const uint32_t kLinkeditDataCommandSize = 16;
static const uint32_t kMaxLoadCommandBytes = 16 * 1024 * 1024;
static const uint32_t kMaxLoadCommands = 65536;
static const uint32_t kMaxFatArchs = 64;

static BOOL LCReadU32(const unsigned char *bytes, NSUInteger length, NSUInteger offset, BOOL swap, uint32_t *out) {
    if (!bytes || !out || offset > length || length - offset < 4) {
        return NO;
    }
    uint32_t value = 0;
    memcpy(&value, bytes + offset, sizeof(value));
    if (swap) {
        value = ((value & 0xff000000) >> 24) |
                ((value & 0x00ff0000) >> 8) |
                ((value & 0x0000ff00) << 8) |
                ((value & 0x000000ff) << 24);
    }
    *out = value;
    return YES;
}

static BOOL LCReadU64(const unsigned char *bytes, NSUInteger length, NSUInteger offset, BOOL swap, uint64_t *out) {
    uint32_t hi = 0;
    uint32_t lo = 0;
    if (!LCReadU32(bytes, length, offset, swap, &hi) ||
        !LCReadU32(bytes, length, offset + 4, swap, &lo)) {
        return NO;
    }
    *out = ((uint64_t)hi << 32) | lo;
    return YES;
}

static BOOL LCDataLooksLikeArm64DylibSlice(const unsigned char *bytes, NSUInteger length) {
    if (!bytes || length < 32) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    BOOL swap = NO;
    if (magic == kMHMagic64) {
        swap = NO;
    } else if (magic == kMHCigam64) {
        swap = YES;
    } else {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t filetype = 0;
    if (!LCReadU32(bytes, length, 4, swap, &cputype) ||
        !LCReadU32(bytes, length, 12, swap, &filetype)) {
        return NO;
    }
    return cputype == kCPUTypeARM64 && filetype == kMHDylib;
}

static BOOL LCDataLooksLikeThinArm64Dylib(NSData *data) {
    return LCDataLooksLikeArm64DylibSlice((const unsigned char *)data.bytes, data.length);
}

static BOOL LCDataLooksLikeFatArm64Dylib(NSData *data, uint32_t magic) {
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSUInteger length = data.length;
    BOOL swap = (magic == kFatCigam || magic == kFatCigam64);
    BOOL isFat64 = (magic == kFatMagic64 || magic == kFatCigam64);
    uint32_t count = 0;
    if (!LCReadU32(bytes, length, 4, swap, &count) || count == 0 || count > 16) {
        return NO;
    }
    NSUInteger archSize = isFat64 ? 32 : 20;
    for (uint32_t i = 0; i < count; i++) {
        NSUInteger offset = 8 + (NSUInteger)i * archSize;
        uint32_t cputype = 0;
        uint64_t sliceOffset = 0;
        uint64_t sliceSize = 0;
        if (!LCReadU32(bytes, length, offset, swap, &cputype)) {
            return NO;
        }
        if (isFat64) {
            if (!LCReadU64(bytes, length, offset + 8, swap, &sliceOffset) ||
                !LCReadU64(bytes, length, offset + 16, swap, &sliceSize)) {
                return NO;
            }
        } else {
            uint32_t offset32 = 0;
            uint32_t size32 = 0;
            if (!LCReadU32(bytes, length, offset + 8, swap, &offset32) ||
                !LCReadU32(bytes, length, offset + 12, swap, &size32)) {
                return NO;
            }
            sliceOffset = offset32;
            sliceSize = size32;
        }
        if (cputype != kCPUTypeARM64 || sliceSize < 32 ||
            sliceOffset > length || sliceSize > (uint64_t)(length - (NSUInteger)sliceOffset)) {
            continue;
        }
        if (LCDataLooksLikeArm64DylibSlice(bytes + (NSUInteger)sliceOffset, (NSUInteger)sliceSize)) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterDataIsMachODylib(NSData *data) {
    if (![data isKindOfClass:[NSData class]] || data.length < 32 || data.length > 32 * 1024 * 1024) {
        return NO;
    }
    const unsigned char *bytes = data.bytes;
    if (bytes[0] == '<' || bytes[0] == '{' || bytes[0] == '[') {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    if (magic == kFatMagic || magic == kFatCigam || magic == kFatMagic64 || magic == kFatCigam64) {
        return LCDataLooksLikeFatArm64Dylib(data, magic);
    }
    if (magic == kMHMagic64 || magic == kMHCigam64) {
        return LCDataLooksLikeThinArm64Dylib(data);
    }
    return NO;
}

static BOOL LCUpdaterSnapshotParsesArm64SliceSignature(const unsigned char *bytes,
                                                       NSUInteger available,
                                                       uint64_t sliceOffset,
                                                       uint64_t sliceSize,
                                                       LCUpdaterMachOCodeSignature *outSignature) {
    if (!bytes || !outSignature || available < kMachHeader64Size || sliceSize < kMachHeader64Size) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    BOOL swap = NO;
    if (magic == kMHMagic64) {
        swap = NO;
    } else if (magic == kMHCigam64) {
        swap = YES;
    } else {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (!LCReadU32(bytes, available, 4, swap, &cputype) ||
        !LCReadU32(bytes, available, 16, swap, &ncmds) ||
        !LCReadU32(bytes, available, 20, swap, &sizeofcmds) ||
        cputype != kCPUTypeARM64) {
        return NO;
    }
    if (ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)sizeofcmds > sliceSize - kMachHeader64Size ||
        available - kMachHeader64Size < sizeofcmds) {
        return NO;
    }

    BOOL found = NO;
    uint32_t cmdOffset = kMachHeader64Size;
    uint32_t commandsEnd = kMachHeader64Size + sizeofcmds;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (cmdOffset > commandsEnd || commandsEnd - cmdOffset < 8) {
            return NO;
        }
        uint32_t cmd = 0;
        uint32_t cmdsize = 0;
        if (!LCReadU32(bytes, available, cmdOffset, swap, &cmd) ||
            !LCReadU32(bytes, available, cmdOffset + 4, swap, &cmdsize)) {
            return NO;
        }
        if (cmdsize < 8 || (cmdsize & 3u) != 0 || cmdsize > commandsEnd - cmdOffset) {
            return NO;
        }
        if (cmd == kLCCodeSignature) {
            if (found || cmdsize < kLinkeditDataCommandSize) {
                return NO;
            }
            uint32_t dataOffset = 0;
            uint32_t dataSize = 0;
            if (!LCReadU32(bytes, available, cmdOffset + 8, swap, &dataOffset) ||
                !LCReadU32(bytes, available, cmdOffset + 12, swap, &dataSize) ||
                dataOffset < kMachHeader64Size || dataSize == 0 ||
                (uint64_t)dataOffset + (uint64_t)dataSize > sliceSize) {
                return NO;
            }
            found = YES;
            outSignature->sliceOffset = sliceOffset;
            outSignature->signatureOffset = dataOffset;
            outSignature->signatureSize = dataSize;
        }
        cmdOffset += cmdsize;
    }
    return found && cmdOffset == commandsEnd;
}

NSUInteger LCUpdaterFindArm64CodeSignatures(NSData *data,
                                            LCUpdaterMachOCodeSignature *outSignatures,
                                            NSUInteger maxCount) {
    if (![data isKindOfClass:[NSData class]] || data.length < 8 ||
        !outSignatures || maxCount == 0) {
        return 0;
    }
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSUInteger length = data.length;
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));

    if (magic == kMHMagic64 || magic == kMHCigam64) {
        LCUpdaterMachOCodeSignature signature;
        memset(&signature, 0, sizeof(signature));
        if (!LCUpdaterSnapshotParsesArm64SliceSignature(bytes, length, 0, length, &signature)) {
            return 0;
        }
        outSignatures[0] = signature;
        return 1;
    }

    if (magic != kFatMagic && magic != kFatCigam &&
        magic != kFatMagic64 && magic != kFatCigam64) {
        return 0;
    }
    BOOL swap = (magic == kFatCigam || magic == kFatCigam64);
    BOOL isFat64 = (magic == kFatMagic64 || magic == kFatCigam64);
    uint32_t count = 0;
    if (!LCReadU32(bytes, length, 4, swap, &count) ||
        count == 0 || count > kMaxFatArchs) {
        return 0;
    }
    NSUInteger archSize = isFat64 ? 32 : 20;
    if (count > (NSUInteger)(length - 8) / archSize) {
        return 0;
    }

    NSUInteger foundCount = 0;
    for (uint32_t i = 0; i < count; i++) {
        NSUInteger offset = 8 + (NSUInteger)i * archSize;
        uint32_t cputype = 0;
        uint64_t sliceOffset = 0;
        uint64_t sliceSize = 0;
        if (!LCReadU32(bytes, length, offset, swap, &cputype)) {
            return 0;
        }
        if (isFat64) {
            if (!LCReadU64(bytes, length, offset + 8, swap, &sliceOffset) ||
                !LCReadU64(bytes, length, offset + 16, swap, &sliceSize)) {
                return 0;
            }
        } else {
            uint32_t offset32 = 0;
            uint32_t size32 = 0;
            if (!LCReadU32(bytes, length, offset + 8, swap, &offset32) ||
                !LCReadU32(bytes, length, offset + 12, swap, &size32)) {
                return 0;
            }
            sliceOffset = offset32;
            sliceSize = size32;
        }
        if (cputype != kCPUTypeARM64) {
            continue;
        }
        if (sliceOffset > length || sliceSize < kMachHeader64Size ||
            sliceSize > (uint64_t)length - sliceOffset) {
            return 0;
        }
        LCUpdaterMachOCodeSignature signature;
        memset(&signature, 0, sizeof(signature));
        if (!LCUpdaterSnapshotParsesArm64SliceSignature(bytes + (NSUInteger)sliceOffset,
                                                        (NSUInteger)sliceSize,
                                                        sliceOffset,
                                                        sliceSize,
                                                        &signature)) {
            return 0;
        }
        if (foundCount >= maxCount) {
            return 0;
        }
        outSignatures[foundCount++] = signature;
    }
    return foundCount;
}

static BOOL LCUpdaterPreadAll(int fd, uint64_t offset, void *buffer, size_t length) {
    unsigned char *bytes = (unsigned char *)buffer;
    size_t done = 0;
    while (done < length) {
        if (offset > (uint64_t)LLONG_MAX ||
            done > (size_t)((uint64_t)LLONG_MAX - offset)) {
            return NO;
        }
        ssize_t readCount = pread(fd, bytes + done, length - done, (off_t)(offset + done));
        if (readCount < 0 && errno == EINTR) {
            continue;
        }
        if (readCount <= 0) {
            return NO;
        }
        done += (size_t)readCount;
    }
    return YES;
}

static BOOL LCUpdaterKernelAcceptsCodeSignature(int fd,
                                                uint64_t sliceOffset,
                                                uint32_t signatureOffset,
                                                uint32_t signatureSize) {
    fsignatures_t signatures;
    memset(&signatures, 0, sizeof(signatures));
    signatures.fs_file_start = (off_t)sliceOffset;
    signatures.fs_blob_start = (void *)(uintptr_t)signatureOffset;
    signatures.fs_blob_size = (size_t)signatureSize;
    if (fcntl(fd, F_ADDFILESIGS_RETURN, &signatures) == -1) {
        return NO;
    }

    char messageBuffer[512];
    memset(messageBuffer, 0, sizeof(messageBuffer));
    fchecklv_t checkInfo;
    memset(&checkInfo, 0, sizeof(checkInfo));
    checkInfo.lv_file_start = (off_t)sliceOffset;
    checkInfo.lv_error_message_size = sizeof(messageBuffer);
    checkInfo.lv_error_message = messageBuffer;
    return fcntl(fd, F_CHECK_LV, &checkInfo) == 0;
}

static BOOL LCUpdaterFileSliceHasValidExecutableCodeSignature(int fd,
                                                              uint64_t sliceOffset,
                                                              uint64_t sliceSize) {
    if (sliceSize < kMachHeader64Size) {
        return NO;
    }
    unsigned char header[32];
    if (!LCUpdaterPreadAll(fd, sliceOffset, header, sizeof(header))) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, header, sizeof(magic));
    BOOL swap = NO;
    if (magic == kMHMagic64) {
        swap = NO;
    } else if (magic == kMHCigam64) {
        swap = YES;
    } else {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t filetype = 0;
    uint32_t ncmds = 0;
    uint32_t sizeofcmds = 0;
    if (!LCReadU32(header, sizeof(header), 4, swap, &cputype) ||
        !LCReadU32(header, sizeof(header), 12, swap, &filetype) ||
        !LCReadU32(header, sizeof(header), 16, swap, &ncmds) ||
        !LCReadU32(header, sizeof(header), 20, swap, &sizeofcmds) ||
        cputype != kCPUTypeARM64 ||
        filetype != kMHExecutable ||
        ncmds == 0 || ncmds > kMaxLoadCommands ||
        sizeofcmds < 8 || sizeofcmds > kMaxLoadCommandBytes ||
        (uint64_t)sizeofcmds > sliceSize - kMachHeader64Size) {
        return NO;
    }
    NSUInteger prefixLength = (NSUInteger)kMachHeader64Size + (NSUInteger)sizeofcmds;
    unsigned char *prefix = malloc(prefixLength);
    if (!prefix) {
        return NO;
    }
    BOOL ok = LCUpdaterPreadAll(fd, sliceOffset, prefix, prefixLength);
    LCUpdaterMachOCodeSignature signature;
    memset(&signature, 0, sizeof(signature));
    if (ok) {
        ok = LCUpdaterSnapshotParsesArm64SliceSignature(prefix,
                                                        prefixLength,
                                                        sliceOffset,
                                                        sliceSize,
                                                        &signature);
    }
    free(prefix);
    return ok && LCUpdaterKernelAcceptsCodeSignature(fd,
                                                     sliceOffset,
                                                     signature.signatureOffset,
                                                     signature.signatureSize);
}

static BOOL LCUpdaterFileDescriptorHasValidExecutableCodeSignature(int fd) {
    struct stat info;
    BOOL result = NO;
    if (fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_size >= (off_t)kMachHeader64Size) {
        uint64_t fileSize = (uint64_t)info.st_size;
        unsigned char prefix[8];
        if (LCUpdaterPreadAll(fd, 0, prefix, sizeof(prefix))) {
            uint32_t magic = 0;
            memcpy(&magic, prefix, sizeof(magic));
            if (magic == kMHMagic64 || magic == kMHCigam64) {
                result = LCUpdaterFileSliceHasValidExecutableCodeSignature(fd, 0, fileSize);
            } else if (magic == kFatMagic || magic == kFatCigam ||
                       magic == kFatMagic64 || magic == kFatCigam64) {
                BOOL swap = (magic == kFatCigam || magic == kFatCigam64);
                BOOL isFat64 = (magic == kFatMagic64 || magic == kFatCigam64);
                uint32_t count = 0;
                if (LCReadU32(prefix, sizeof(prefix), 4, swap, &count) &&
                    count > 0 && count <= kMaxFatArchs) {
                    NSUInteger archSize = isFat64 ? 32 : 20;
                    NSUInteger tableSize = (NSUInteger)count * archSize;
                    unsigned char *table = tableSize <= 4096 ? malloc(tableSize) : NULL;
                    if (table && LCUpdaterPreadAll(fd, 8, table, tableSize)) {
                        NSUInteger checked = 0;
                        BOOL allValid = YES;
                        for (uint32_t i = 0; i < count && allValid; i++) {
                            NSUInteger offset = (NSUInteger)i * archSize;
                            uint32_t cputype = 0;
                            uint64_t sliceOffset = 0;
                            uint64_t sliceSize = 0;
                            BOOL parsed = LCReadU32(table, tableSize, offset, swap, &cputype);
                            if (parsed && isFat64) {
                                parsed = LCReadU64(table, tableSize, offset + 8, swap, &sliceOffset) &&
                                         LCReadU64(table, tableSize, offset + 16, swap, &sliceSize);
                            } else if (parsed) {
                                uint32_t offset32 = 0;
                                uint32_t size32 = 0;
                                parsed = LCReadU32(table, tableSize, offset + 8, swap, &offset32) &&
                                         LCReadU32(table, tableSize, offset + 12, swap, &size32);
                                sliceOffset = offset32;
                                sliceSize = size32;
                            }
                            if (!parsed) {
                                allValid = NO;
                                break;
                            }
                            if (cputype != kCPUTypeARM64) {
                                continue;
                            }
                            checked++;
                            if (sliceOffset > fileSize ||
                                sliceSize < kMachHeader64Size ||
                                sliceSize > fileSize - sliceOffset ||
                                !LCUpdaterFileSliceHasValidExecutableCodeSignature(fd, sliceOffset, sliceSize)) {
                                allValid = NO;
                            }
                        }
                        result = allValid && checked > 0;
                    }
                    free(table);
                }
            }
        }
    }
    return result;
}

BOOL LCUpdaterFileHasValidCodeSignature(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        return NO;
    }
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        return NO;
    }
    BOOL result = LCUpdaterFileDescriptorHasValidExecutableCodeSignature(fd);
    close(fd);
    return result;
}

static BOOL LCUpdaterPathComponentIsSafe(NSString *component) {
    if (![component isKindOfClass:[NSString class]] || component.length == 0 ||
        [component isEqualToString:@"."] || [component isEqualToString:@".."] ||
        [component rangeOfString:@"/"].location != NSNotFound) {
        return NO;
    }
    for (NSUInteger i = 0; i < component.length; i++) {
        if ([component characterAtIndex:i] == 0) {
            return NO;
        }
    }
    const char *name = component.fileSystemRepresentation;
    return name && name[0] != '\0' && strlen(name) <= NAME_MAX;
}

static BOOL LCUpdaterPathIsStrictDescendant(const char *candidate, const char *directory) {
    if (!candidate || !directory || !candidate[0] || !directory[0]) {
        return NO;
    }
    size_t directoryLength = strlen(directory);
    if (strcmp(candidate, directory) == 0) {
        return NO;
    }
    if (strncmp(candidate, directory, directoryLength) != 0) {
        return NO;
    }
    return directory[directoryLength - 1] == '/' || candidate[directoryLength] == '/';
}

BOOL LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(int bundleDirectoryFD,
                                                       NSString *executableName) {
    if (bundleDirectoryFD < 0 || !LCUpdaterPathComponentIsSafe(executableName)) {
        return NO;
    }
    struct stat bundleStat;
    if (fstat(bundleDirectoryFD, &bundleStat) != 0 || !S_ISDIR(bundleStat.st_mode)) {
        return NO;
    }
    char bundlePath[MAXPATHLEN];
    if (fcntl(bundleDirectoryFD, F_GETPATH, bundlePath) != 0) {
        return NO;
    }
    int executableFd = openat(bundleDirectoryFD, executableName.fileSystemRepresentation,
                              O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    BOOL valid = NO;
    if (executableFd >= 0) {
        struct stat executableStat;
        struct stat entryStat;
        char executablePath[MAXPATHLEN];
        memset(&executableStat, 0, sizeof(executableStat));
        memset(&entryStat, 0, sizeof(entryStat));
        BOOL regularAndStable =
            fstat(executableFd, &executableStat) == 0 &&
            S_ISREG(executableStat.st_mode) &&
            fstatat(bundleDirectoryFD, executableName.fileSystemRepresentation,
                    &entryStat, AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISREG(entryStat.st_mode) &&
            entryStat.st_dev == executableStat.st_dev &&
            entryStat.st_ino == executableStat.st_ino &&
            fcntl(executableFd, F_GETPATH, executablePath) == 0 &&
            LCUpdaterPathIsStrictDescendant(executablePath, bundlePath);
        if (regularAndStable) {
            valid = LCUpdaterFileDescriptorHasValidExecutableCodeSignature(executableFd);
        }
        close(executableFd);
    }
    return valid;
}

BOOL LCUpdaterBundleMainExecutableIsValid(NSString *applicationsRoot,
                                          NSString *bundleName,
                                          NSString *executableName) {
    if (![applicationsRoot isKindOfClass:[NSString class]] || applicationsRoot.length == 0 ||
        !LCUpdaterPathComponentIsSafe(bundleName) ||
        !LCUpdaterPathComponentIsSafe(executableName)) {
        return NO;
    }
    const char *rootFileSystemPath = applicationsRoot.fileSystemRepresentation;
    char canonicalRoot[PATH_MAX];
    if (!rootFileSystemPath || !rootFileSystemPath[0] ||
        !realpath(rootFileSystemPath, canonicalRoot)) {
        return NO;
    }
    struct stat rootStat;
    if (lstat(canonicalRoot, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) {
        return NO;
    }

    int rootFd = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootFd < 0) {
        return NO;
    }
    char resolvedRoot[MAXPATHLEN];
    BOOL rootPathOK = fcntl(rootFd, F_GETPATH, resolvedRoot) == 0 &&
        strcmp(resolvedRoot, canonicalRoot) == 0;
    int bundleFd = rootPathOK
        ? openat(rootFd, bundleName.fileSystemRepresentation,
                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        : -1;
    close(rootFd);
    if (bundleFd < 0) {
        return NO;
    }

    char bundlePath[MAXPATHLEN];
    BOOL bundlePathOK = fcntl(bundleFd, F_GETPATH, bundlePath) == 0 &&
        LCUpdaterPathIsStrictDescendant(bundlePath, canonicalRoot);
    BOOL valid = bundlePathOK &&
        LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(bundleFd, executableName);
    close(bundleFd);
    return valid;
}
