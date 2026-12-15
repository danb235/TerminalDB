#import "TerminalPreferences.h"
#include <stdlib.h>

NSUserDefaults *TerminalDBPreferences(void) {
    static NSUserDefaults *preferences;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSProcessInfo *process = NSProcessInfo.processInfo;
        BOOL testing = [process.environment[@"TERMINALDB_PEER_QA"] isEqualToString:@"1"];
        for (NSString *flag in @[@"--self-test", @"--peer-self-test", @"--terminal-qa", @"--visual-qa", @"--background-tab-qa"]) {
            if ([process.arguments containsObject:flag]) testing = YES;
        }
        if (!testing) {
            // The GUI and the separately identified session host share the
            // existing workstation preferences, including provider settings.
            preferences = [[NSUserDefaults alloc] initWithSuiteName:@"com.terminaldb.app"];
            return;
        }
        // Real interactive QA keeps the production app's provider keys,
        // permission settings and appearance preferences untouched. Its
        // preferences live in a file of their own under the temporary
        // directory, named by an absolute path, so a QA or self-test run
        // writes nothing under the home folder. The folder goes at exit.
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"terminaldb-qa-preferences-%d", process.processIdentifier]];
        [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES
                                                 attributes:@{NSFilePosixPermissions: @0700} error:nil];
        NSString *domain = [folder stringByAppendingPathComponent:@"com.terminaldb.qa"];
        preferences = [[NSUserDefaults alloc] initWithSuiteName:domain];
        atexit_b(^{ [NSFileManager.defaultManager removeItemAtPath:folder error:nil]; });
    });
    return preferences;
}
