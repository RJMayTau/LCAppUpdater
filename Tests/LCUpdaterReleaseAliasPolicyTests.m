#import <Foundation/Foundation.h>
#import "LCUpdaterReleaseAliasPolicy.h"
static int failures=0;
static void Expect(BOOL c, NSString *m){ if(!c){ failures++; NSLog(@"FAIL %@",m);} }
int main(void){ @autoreleasepool{
  NSTimeInterval now=1000000;
  NSDictionary *aliases=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"Com.Example.App",@"gh:Owner/Repo",@"v1.2.7",@"7",
      @"1.1.5",@"42",now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.5",@"42",now),@"alias matches installed bundle+source+declared");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.other.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.5",@"42",now),@"other bundle not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:other/repo",@"1.2.7",@"7",@"1.1.5",@"42",now),@"other source not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"8",@"1.1.5",@"42",now),@"other declared build not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.8",@"7",@"1.1.5",@"42",now),@"newer tag not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.4",@"42",now),@"different installed not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.5",@"43",now),@"actual build mismatch");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.5",@"42",now+31*24*60*60),@"expired alias not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(nil,@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,@"1.1.5",nil,now),@"nil aliases");
  // Record once: a second recording with different actual keeps first.
  NSDictionary *again=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",
      @"1.1.6",@"43",now+60);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(again,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.5",@"42",now+60),@"record once keeps first");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(again,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.6",@"43",now+60),@"record once ignores overwrite");
  // actual == declared clears the alias.
  NSDictionary *cleared=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",
      @"1.2.7",@"7",now+120);
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(cleared,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",@"1.1.5",@"42",now+120),@"actual==declared clears");
  // Legacy string record never matches.
  NSDictionary *legacy=@{@"com.example.app|1.2.7":@"1.1.5 (42)"};
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(legacy,@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,@"1.1.5",@"42",now),@"legacy record fail-closed");
  // No source: never records.
  NSDictionary *nosrc=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",nil,@"1.2.7",nil,@"1.1.5",nil,now);
  Expect(nosrc.count==0,@"no source no alias");
  if(failures) return 1; NSLog(@"alias tests passed"); return 0;
}}
