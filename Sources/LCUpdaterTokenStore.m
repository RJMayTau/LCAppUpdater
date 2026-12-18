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
// of re-entering the migration.
static NSString *gCachedToken;
static BOOL gCacheLoaded;

NSString *LCUpdaterGitHubTokenRead(void) {
    NSString *logLine = nil;
    NSString *resolved = nil;
    @synchronized (LCTokenLock()) {
        if (gCacheLoaded) {
            return gCachedToken;
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *legacy = LCTokenTrimmed(
            [defaults stringForKey:LCUpdaterGitHubTokenDefaultsKey]);
        OSStatus readStatus = errSecSuccess;
        NSString *keychain = LCKeychainReadToken(&readStatus);
        if (legacy && keychain) {
            // Both copies exist (e.g. a downgrade re-saved to
            // defaults): the Keychain copy is authoritative.
            [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
            [defaults synchronize];
            resolved = keychain;
            logLine = @"GitHub token: removed legacy UserDefaults copy (Keychain copy kept)";
        } else if (legacy) {
            OSStatus writeStatus = errSecSuccess;
            if (LCKeychainWriteToken(legacy, &writeStatus)) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                [defaults synchronize];
                logLine = @"GitHub token: migrated UserDefaults -> Keychain";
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
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain read failed (OSStatus %d); no UserDefaults fallback saved",
                    (int)readStatus];
            }
        }
        gCachedToken = [resolved copy];
        gCacheLoaded = YES;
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
        if (!trimmed) {
            OSStatus status = errSecSuccess;
            if (!LCKeychainDeleteToken(&status)) {
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain delete failed (OSStatus %d)",
                    (int)status];
            }
            [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
            [defaults synchronize];
        } else {
            OSStatus status = errSecSuccess;
            if (LCKeychainWriteToken(trimmed, &status)) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                [defaults synchronize];
            } else {
                // Fallback: a token the user just entered must not be
                // lost because the host keychain is unavailable.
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
