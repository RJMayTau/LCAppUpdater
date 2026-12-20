#import <Foundation/Foundation.h>
#import "LCUpdaterReleaseAliasPolicy.h"
static int failures=0;
static void Expect(BOOL c, NSString *m){ if(!c){ failures++; NSLog(@"FAIL %@",m);} }
int main(void){ @autoreleasepool{
  NSTimeInterval now=1000000;
  NSString *assetA=@"https://github.com/owner/repo/releases/download/v1.2.7/App-A.ipa";
  NSString *assetB=@"https://github.com/owner/repo/releases/download/v1.2.7/App-B.ipa";
  NSDictionary *aliases=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"Com.Example.App",@"gh:Owner/Repo",@"v1.2.7",@"7",assetA,
      @"1.1.5",@"42",now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),@"alias matches installed bundle+source+declared+asset");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.other.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),@"other bundle not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:other/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),@"other source not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"8",assetA,@"1.1.5",@"42",now),@"other declared build not suppressed");
  // Multi-asset same tag: variant B is not suppressed by variant A.
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetB,@"1.1.5",@"42",now),@"other asset variant not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.8",@"7",assetA,@"1.1.5",@"42",now),@"newer tag not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.4",@"42",now),@"different installed not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"43",now),@"actual build mismatch");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+365*24*60*60),@"alias does not expire into false update");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(nil,@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA,@"1.1.5",nil,now),@"nil aliases");
  // No asset identity: never records, never matches (legacy
  // records keyed without an asset fail closed).
  NSDictionary *noAsset=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",nil,
      @"1.1.5",@"42",now);
  Expect(noAsset.count==0,@"no asset no alias");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",nil,@"1.1.5",@"42",now),@"no asset no match");
  Expect(LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",nil)==nil,@"no asset no key");
  // Proven repack overwrites and extends expiry: the new actual
  // replaces the first one seen, past the original expiry.
  NSDictionary *repacked=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,
      @"1.1.6",@"43",now+20*24*60*60);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.6",@"43",now+20*24*60*60),@"repack overwrites actual");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+20*24*60*60),@"repack drops stale actual");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.6",@"43",now+31*24*60*60),@"repack extends expiry");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.6",@"43",now+51*24*60*60),@"repack alias persists");
  // Variant B records independently of variant A.
  NSDictionary *both=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetB,
      @"1.1.7",@"44",now+60);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(both,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+60) &&
         LCUpdaterReleaseAliasDictionaryMatches(both,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetB,@"1.1.7",@"44",now+60),@"asset variants record independently");
  // actual == declared (version and build) clears the alias.
  NSDictionary *cleared=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,
      @"1.2.7",@"7",now+120);
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(cleared,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+120),@"actual==declared clears");
  // actual == declared version but a different build updates the
  // record to that build instead of clearing or keeping stale.
  NSDictionary *buildOnly=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,
      @"1.2.7",@"8",now+180);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(buildOnly,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.2.7",@"8",now+180),@"actual==declared different build records build");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(buildOnly,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+180),@"different build drops stale actual");
  // Alias-derived source match: proves origin when the source
  // declares no bundle and no manual binding exists.
  Expect(LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:owner/repo",@"1.1.5",@"42",now),@"alias proves source for installed");
  Expect(LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"COM.EXAMPLE.APP",@"gh:Owner/Repo",@"v1.1.5",@"42",now),@"alias source match case-insensitive");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.other.app",@"gh:owner/repo",@"1.1.5",@"42",now),@"alias source other bundle");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:other/repo",@"1.1.5",@"42",now),@"alias source other repo");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:owner/repo",@"1.1.4",@"42",now),@"alias source other installed version");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:owner/repo",@"1.1.5",@"43",now),@"alias source other installed build");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(nil,@"com.example.app",@"gh:owner/repo",@"1.1.5",@"42",now),@"alias source nil");
  // Legacy string record never matches.
  NSDictionary *legacy=@{@"com.example.app|1.2.7":@"1.1.5 (42)"};
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(legacy,@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA,@"1.1.5",@"42",now),@"legacy record fail-closed");
  // No source: never records.
  NSDictionary *nosrc=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",nil,@"1.2.7",nil,assetA,@"1.1.5",nil,now);
  Expect(nosrc.count==0,@"no source no alias");
  // Declared build suffix: "1.2.7 (7)" with no separate build
  // keys exactly like "1.2.7" + build 7, in both directions
  // (record split / query raw and record raw / query split).
  Expect([LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA)],
      @"declared suffix build keys like split build");
  NSDictionary *suffixRecorded=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,
      @"1.1.5",@"42",now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(suffixRecorded,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),
      @"record suffix, query split matches");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,@"1.1.5",@"42",now),
      @"record split, query suffix matches");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7 (8)",nil,assetA,@"1.1.5",@"42",now),
      @"other suffix build not suppressed");
  // Explicit declared build wins over a conflicting suffix.
  Expect([LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",@"8",assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",@"8",assetA)],
      @"explicit build wins over suffix");
  // Arbitrary parenthesised text is not stripped: a spaced
  // suffix stays part of the version, and a single-token suffix
  // is retained as the build component, never dropped.
  Expect(![LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (beta build)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA)] &&
      ![LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (beta build)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (other build)",nil,assetA)],
      @"spaced parenthesised suffix not stripped");
  Expect(![LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (beta)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA)],
      @"beta suffix retained, not stripped");
  // Suffix-declared actual==declared (incl. build) clears;
  // a different actual build records instead of clearing.
  NSDictionary *suffixCleared=LCUpdaterReleaseAliasDictionaryRecording(
      suffixRecorded,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,
      @"1.2.7",@"7",now+60);
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(suffixCleared,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+60),
      @"suffix actual==declared clears");
  NSDictionary *suffixBuildOnly=LCUpdaterReleaseAliasDictionaryRecording(
      suffixRecorded,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,
      @"1.2.7",@"8",now+120);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(suffixBuildOnly,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,@"1.2.7",@"8",now+120),
      @"suffix different actual build records");
  // Recording posts the change notification observers use to
  // refresh snapshot/badge/detail; a no-op record (no asset
  // identity) posts nothing, and clearing posts again.
  __block int aliasChanges=0;
  id observer=[[NSNotificationCenter defaultCenter]
      addObserverForName:LCUpdaterInstalledReleaseAliasDidChangeNotification
      object:nil queue:nil
      usingBlock:^(__unused NSNotification *note){ aliasChanges++; }];
  NSString *notifyAsset=@"https://github.com/owner/repo/releases/download/v3.0.0/App-notify.ipa";
  LCUpdaterRecordInstalledReleaseAlias(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"2.9.0",@"9");
  Expect(aliasChanges==1,@"alias record posts change notification");
  Expect(LCUpdaterInstalledReleaseAliasMatches(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"2.9.0",@"9"),@"recorded alias matches");
  LCUpdaterRecordInstalledReleaseAlias(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,nil,@"2.9.0",@"9");
  Expect(aliasChanges==1,@"no-op alias record posts nothing");
  LCUpdaterRecordInstalledReleaseAlias(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"3.0.0",nil);
  Expect(aliasChanges==2,@"alias clear posts change notification");
  Expect(!LCUpdaterInstalledReleaseAliasMatches(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"2.9.0",@"9"),@"cleared alias no longer matches");
  [[NSNotificationCenter defaultCenter] removeObserver:observer];
  if(failures) return 1; NSLog(@"alias tests passed"); return 0;
}}
