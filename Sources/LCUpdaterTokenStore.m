// LCAppUpdater — GitHub token storage (Keychain, UserDefaults fallback).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTokenStore.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterModel.h"
#import <Security/Security.h>

static NSString * const kKeychainService = @"LCAppUpdater";
static NSString * const kKeychainAccount = @"GitHubToken";

static NSString *LCTokenTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

static NSMutableDictionary *LCKeychainQuery(void) {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: kKeychainAccount,
    } mutableCopy];
}

/// Keychain token, or nil when absent/unreadable. A non-not-found
/// error is reported via outStatus so the caller can log it (status
/// only — never the token) and fall back to UserDefaults.
static NSString *LCKeychainReadToken(OSStatus *outStatus) {
    NSMutableDictionary *query = LCKeychainQuery();
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query,
                                          &result);
    if (outStatus) {
        *outStatus = status;
    }
    if (status != errSecSuccess || !result) {
        if (result) {
            CFRelease(result);
        }
        return nil;
    }
    NSData *data = CFBridgingRelease(result);
    if (![data isKindOfClass:[NSData class]]) {
        return nil;
    }
    return LCTokenTrimmed([[NSString alloc] initWithData:data
                                                 encoding:NSUTF8StringEncoding]);
}

static BOOL LCKeychainWriteToken(NSString *token, OSStatus *outStatus) {
    NSData *data = [token dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible:
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)LCKeychainQuery(),
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = LCKeychainQuery();
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (outStatus) {
        *outStatus = status;
    }
    return status == errSecSuccess;
}

static BOOL LCKeychainDeleteToken(OSStatus *outStatus) {
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)LCKeychainQuery());
    if (outStatus) {
        *outStatus = status;
    }
    return status == errSecSuccess || status == errSecItemNotFound;
}

static NSObject *LCTokenLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [[NSObject alloc] init];
    });
    return lock;
}

// Guarded by LCTokenLock. The cache is populated before any logging:
// LCUpdaterLog redacts by reading the token back through here, so a
// log line emitted mid-migration must see the resolved value instead
// of re-entering the migration. gCacheRetryable marks a resolution
// that failed transiently (Keychain unreadable, no fallback): the
// cached nil is served only until the next read, which re-resolves
// instead of losing the token for the whole process lifetime.
// gLoggedTransientFailure keeps that retry from logging (and, via
// the log redactor, re-entering) on every log line.
static NSString *gCachedToken;
static BOOL gCacheLoaded;
static BOOL gCacheRetryable;
static BOOL gLoggedTransientFailure;

NSString *LCUpdaterGitHubTokenRead(void) {
    NSString *logLine = nil;
    NSString *resolved = nil;
    @synchronized (LCTokenLock()) {
        if (gCacheLoaded && !gCacheRetryable) {
            return gCachedToken;
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        id legacyRaw = [defaults objectForKey:LCUpdaterGitHubTokenDefaultsKey];
        NSString *legacy = LCTokenTrimmed(
            [legacyRaw isKindOfClass:[NSString class]] ? legacyRaw : nil);
        // An empty/whitespace defaults value is a clear tombstone:
        // the user removed the token but the Keychain delete failed.
        BOOL tombstone = [legacyRaw isKindOfClass:[NSString class]] && !legacy;
        OSStatus readStatus = errSecSuccess;
        NSString *keychain = LCKeychainReadToken(&readStatus);
        BOOL retryable = NO;
        if (tombstone) {
            // Never resurrect a cleared token. Retry the delete;
            // keep the tombstone until it succeeds.
            OSStatus deleteStatus = errSecSuccess;
            if (LCKeychainDeleteToken(&deleteStatus)) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                [defaults synchronize];
                logLine = @"GitHub token: cleared Keychain copy left by an earlier failed delete";
            } else if (!gLoggedTransientFailure) {
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain delete still failing (OSStatus %d); token stays cleared",
                    (int)deleteStatus];
                gLoggedTransientFailure = YES;
            }
            resolved = nil;
        } else if (legacy && [legacy isEqualToString:keychain]) {
            // Identical copies (migration interrupted between the
            // Keychain write and the defaults delete): drop legacy.
            [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
            [defaults synchronize];
            resolved = keychain;
            logLine = @"GitHub token: removed legacy UserDefaults copy (Keychain copy kept)";
        } else if (legacy) {
            // No Keychain copy, or a different one. A differing
            // defaults copy is the newer write — a fallback save
            // after a failed Keychain write, or a downgrade
            // re-saving to defaults — so it wins and is (re)migrated;
            // deleting it here would silently revert the token.
            OSStatus writeStatus = errSecSuccess;
            if (LCKeychainWriteToken(legacy, &writeStatus)) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                [defaults synchronize];
                logLine = keychain
                    ? @"GitHub token: UserDefaults copy was newer; migrated it to Keychain"
                    : @"GitHub token: migrated UserDefaults -> Keychain";
            } else {
                // Fallback: keep the defaults copy so the token is
                // never lost; migration retries next launch.
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain write failed (OSStatus %d); keeping UserDefaults fallback",
                    (int)writeStatus];
            }
            resolved = legacy;
        } else {
            resolved = keychain;
            if (!keychain && readStatus != errSecSuccess &&
                readStatus != errSecItemNotFound) {
                // Transient (locked device, entitlement): do not
                // cache the nil for the process lifetime.
                retryable = YES;
                if (!gLoggedTransientFailure) {
                    logLine = [NSString stringWithFormat:
                        @"GitHub token: Keychain read failed (OSStatus %d); will retry on next read",
                        (int)readStatus];
                    gLoggedTransientFailure = YES;
                }
            }
        }
        if (!retryable) {
            gLoggedTransientFailure = NO;
        }
        gCachedToken = [resolved copy];
        gCacheLoaded = YES;
        gCacheRetryable = retryable;
    }
    if (logLine) {
        LCUpdaterLog(@"%@", logLine);
    }
    return resolved;
}

void LCUpdaterGitHubTokenWrite(NSString *token) {
    NSString *trimmed = LCTokenTrimmed(token);
    NSString *logLine = nil;
    @synchronized (LCTokenLock()) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        gCachedToken = [trimmed copy];
        gCacheLoaded = YES;
        gCacheRetryable = NO;
        gLoggedTransientFailure = NO;
        if (!trimmed) {
            OSStatus status = errSecSuccess;
            if (LCKeychainDeleteToken(&status)) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
            } else {
                // The Keychain copy may still exist: leave an
                // empty-string tombstone so the next launch retries
                // the delete instead of resurrecting the token.
                [defaults setObject:@"" forKey:LCUpdaterGitHubTokenDefaultsKey];
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain delete failed (OSStatus %d); clear tombstone saved",
                    (int)status];
            }
            [defaults synchronize];
        } else {
            OSStatus status = errSecSuccess;
            if (LCKeychainWriteToken(trimmed, &status)) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                [defaults synchronize];
            } else {
                // Fallback: a token the user just entered must not be
                // lost because the host keychain is unavailable. A
                // stale Keychain copy may remain; the differing
                // defaults copy wins on the next read (see above).
                [defaults setObject:trimmed
                             forKey:LCUpdaterGitHubTokenDefaultsKey];
                [defaults synchronize];
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain write failed (OSStatus %d); saved to UserDefaults fallback",
                    (int)status];
            }
        }
    }
    if (logLine) {
        LCUpdaterLog(@"%@", logLine);
    }
}


NSArray<NSString *> *LCUpdaterGitHubTokenAllStoredCopies(void) {
    NSMutableSet<NSString *> *copies = [NSMutableSet set];
    NSString *keychain = LCKeychainReadToken(NULL);
    if (keychain.length) {
        [copies addObject:keychain];
    }
    id legacyRaw = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterGitHubTokenDefaultsKey];
    NSString *legacy = LCTokenTrimmed(
        [legacyRaw isKindOfClass:[NSString class]] ? legacyRaw : nil);
    if (legacy.length) {
        [copies addObject:legacy];
    }
    NSString *resolved = LCUpdaterGitHubTokenRead();
    if (resolved.length) {
        [copies addObject:resolved];
    }
    return [copies allObjects];
}

BOOL LCUpdaterGitHubTokenStoredInFallback(void) {
    // Trigger migration first: a legacy copy that can move to the
    // Keychain is removed by the read, so only a copy that truly
    // could not migrate (or a fallback save) remains plaintext.
    (void)LCUpdaterGitHubTokenRead();
    id raw = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterGitHubTokenDefaultsKey];
    return LCTokenTrimmed(
        [raw isKindOfClass:[NSString class]] ? raw : nil) != nil;
}
