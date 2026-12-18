// LCAppUpdater — locked (paid) JSON source unlock protocol.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Protocol (verified against a live esign-ecosystem source):
//   manifest:  { unlockURL: "https://host/unlock.php?udid=",
//                payURL: "https://…", apps: [{lock: "1", downloadURL: ""}] }
//   redeem:    GET <unlockURL><UDID>&code=<unlock code>
//              -> {"code":1,"msg":"…成功…"} / {"code":0,"msg":"解锁码不存在"}
//   after redeeming, re-fetching the source with ?udid=<UDID> returns
//   the same apps with downloadURL filled in.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// lock/locked/islock values arrive as "1"/"0", 1/0 or true/false.
BOOL LCUpdaterSourceAppIsLocked(NSDictionary *appDictionary);

/// Build the redeem URL: unlockURL may already end in "udid=" (the
/// common shape), carry other query items, or have no query at all.
/// Returns nil when unlockURL/udid/code is unusable.
NSURL * _Nullable LCUpdaterUnlockRedeemURL(NSURL * _Nullable unlockURL,
                                          NSString * _Nullable udid,
                                          NSString * _Nullable code);

/// Append udid=<UDID> to a source URL (no-op when already present).
NSURL * _Nullable LCUpdaterURLByAppendingUDID(NSURL * _Nullable url,
                                             NSString * _Nullable udid);

/// Parse a redeem response. Returns YES on success; message receives
/// the server msg (or a fallback) either way.
BOOL LCUpdaterParseUnlockResponse(NSData * _Nullable data,
                                  NSString * _Nullable * _Nullable message);

NS_ASSUME_NONNULL_END
