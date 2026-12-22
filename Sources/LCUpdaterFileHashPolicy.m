// LCAppUpdater — streaming file SHA-256 (Foundation only,
// host-testable).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterFileHashPolicy.h"
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

NSString *LCSHA256HexOfFileAtPath(NSString *path) {
    if (path.length == 0) {
        return nil;
    }
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return nil;
    }
    NSString *hex = LCSHA256HexOfFileDescriptor(fd);
    close(fd);
    return hex;
}

NSString *LCSHA256HexOfFileDescriptor(int fd) {
    if (fd < 0 || lseek(fd, 0, SEEK_SET) != 0) {
        return nil;
    }
    struct stat before;
    if (fstat(fd, &before) != 0 || !S_ISREG(before.st_mode)) {
        return nil;
    }
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint8_t buffer[64 * 1024];
    ssize_t count = 0;
    while ((count = read(fd, buffer, sizeof(buffer))) > 0) {
        CC_SHA256_Update(&ctx, buffer, (CC_LONG)count);
    }
    struct stat after;
    BOOL stable = count == 0 && fstat(fd, &after) == 0 &&
        before.st_dev == after.st_dev &&
        before.st_ino == after.st_ino &&
        before.st_size == after.st_size &&
        before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
        before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec;
    if (!stable) {
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex =
        [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}
