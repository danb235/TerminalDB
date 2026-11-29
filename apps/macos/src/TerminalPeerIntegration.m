#import "TerminalPreferences.h"
#import "TerminalApplication.h"
#import "TerminalPeerStores.h"
#include <unistd.h>

BOOL TerminalDBRunsSessionHost(void) {
    return [NSProcessInfo.processInfo.arguments containsObject:@"--session-host"] ||
        [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.terminaldb.session-host"] ||
        [NSProcessInfo.processInfo.processName isEqualToString:@"TerminalDBSessionHost"];
}

BOOL TerminalDBUsesPeerSessions(void) {
    NSArray *arguments = NSProcessInfo.processInfo.arguments;
    for (NSString *flag in @[@"--self-test", @"--background-tab-qa", @"--visual-qa", @"--terminal-qa"]) {
        if ([arguments containsObject:flag]) return NO;
    }
    return !TerminalDBRunsSessionHost();
}

static NSString *PeerBoundedText(NSString *text, NSUInteger limit) {
    if (![text isKindOfClass:NSString.class]) return @"";
    return text.length > limit ? [text substringFromIndex:text.length - limit] : text;
}

@implementation AppDelegate (PeerIntegration)

- (NSDictionary *)peerSessionState {
    NSMutableArray *accounts = [NSMutableArray array];
    NSMutableSet *accountIDs = [NSMutableSet set];
    for (ClaudeProfile *profile in self.profileManager.profiles) {
        NSString *identifier = profile.catalogIdentifier;
        if ([accountIDs containsObject:identifier]) continue;
        [accountIDs addObject:identifier];
        [accounts addObject:@{
            @"id" : identifier,
            @"sharedID" : profile.sharedAccountIdentifier ?: @"",
            @"sharedExpires" : @(profile.sharedExpiresAt),
            @"catalogOnly" : @(profile.catalogOnly),
            @"locations" : profile.catalogLocations ?: @[],
            @"organization" : profile.accountOrganization ?: @"",
            @"label" : profile.label,
            @"email" : profile.email ?: @"",
            @"plan" : profile.subscriptionType ?: @"",
            @"signedIn" : @(profile.email.length > 0),
        }];
    }
    NSMutableArray *records = [NSMutableArray array];
    NSArray *allRecords = self.ledgerStore.records;
    for (NSUInteger index = 0; index < MIN((NSUInteger)50, allRecords.count); index++) {
        NSMutableDictionary *record = [allRecords[index] mutableCopy];
        record[@"output"] = PeerBoundedText(record[@"output"], 1000);
        [records addObject:record];
    }
    return @{
        @"sessionId": self.terminalSessionIdentifier ?: @"",
        @"title": self.window.tab.title ?: @"Terminal",
        @"host": NSHost.currentHost.localizedName ?: @"Mac",
        @"directory": [self currentAssistantDirectory],
        @"rows": @(self.terminalRows), @"columns": @(self.terminalColumns),
        @"busy": @(self.tabIsBusy), @"command": self.activeLedgerCommand ?: @"",
        @"private": @(self.privateSession),
        @"canRevertPatch": @(self.lastAIApplyPatchPath.length > 0 &&
            [NSFileManager.defaultManager fileExistsAtPath:self.lastAIApplyPatchPath]),
        @"permissionMode": [TerminalDBPreferences() stringForKey:@"TerminalDBPermissionMode"] ?: @"ask",
        @"accountId": self.selectedProfile.catalogIdentifier ?: @"",
        @"accounts": accounts, @"records": records, @"ledgerCount": @(allRecords.count),
        @"usageState": [self.claudeStatusBar peerUsagePresentation],
        @"record": self.ledgerBar.currentRecord ?: @{},
        @"provider": self.apiConfiguration.chatProvider ?: @"",
        @"model": self.claudeModelName ?: @"",
        @"apiModel": self.apiConfiguration.selectedModelID ?: @"",
        @"subscriptionModel": self.apiConfiguration.subscriptionModelID ?: @"",
        @"models": self.apiConfiguration.models ?: @[],
        @"hasAPIKey": @(self.apiConfiguration.hasAPIKey),
        @"assistant": [self.assistantView peerPresentation],
    };
}

- (void)publishPeerState {
    if (!TerminalDBRunsSessionHost() || self.terminalSessionIdentifier.length == 0) return;
    NSDictionary *state = [self peerSessionState];
    if ([state isEqual:self.peerLastPublishedState]) return;
    self.peerLastPublishedState = state;
    [[self rootController].sessionServer publish:@{
        @"type": @"state", @"sessionId": self.terminalSessionIdentifier,
        @"state": state,
    }];
}

- (void)startSessionHost {
    [self.profileManager refreshSharedAccounts];
    self.sessionServer = [[TDBSessionServer alloc] init];
    self.peerApprovals = [NSMutableDictionary dictionary];
    __weak AppDelegate *weakRoot = self;
    self.sessionServer.localAccountCatalog = ^NSArray * { return [weakRoot.profileManager localAccountCatalog]; };
    self.sessionServer.accountsChanged = ^{
        AppDelegate *root = weakRoot;
        [root.profileManager refreshSharedAccounts];
        for (AppDelegate *controller in root.windowControllers) {
            if (controller.selectedProfile && ![root.profileManager profileWithIdentifier:controller.selectedProfile.identifier]) {
                controller.selectedProfile = nil;
                [controller writeWindowProfileFile];
                [controller.claudeStatusBar selectProfile:nil];
            }
            [controller writeWindowProfileFile];
            [controller publishPeerState];
        }
    };
    self.sessionServer.requestHandler = ^(NSDictionary *request, void (^reply)(NSDictionary *)) {
        @try { [weakRoot handlePeerHostRequest:request reply:reply]; }
        @catch (NSException *exception) { reply(@{@"error": @"The workstation rejected a malformed operation."}); }
    };
    [NSNotificationCenter.defaultCenter addObserverForName:TerminalLedgerDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [weakRoot.sessionServer publish:@{@"type": @"ledger.changed"}];
    }];
    NSError *error = nil;
    if (![self.sessionServer startAndReturnError:&error]) {
        // No request bodies, keys, terminal output, or provider configuration
        // enter helper diagnostics.
        fprintf(stderr, "TerminalDB session service could not start.\n");
        [NSApp terminate:nil];
    }
}

- (void)handlePeerHostRequest:(NSDictionary *)request reply:(void (^)(NSDictionary *))reply {
    NSString *operation = request[@"operation"];
    NSString *identifier = request[@"sessionId"];
    AppDelegate *root = [self rootController];
    AppDelegate *controller = [root terminalControllerForSessionIdentifier:identifier];
    if ([operation isEqualToString:@"session.list"]) {
        NSMutableArray *sessions = [NSMutableArray array];
        for (AppDelegate *item in root.windowControllers) {
            [sessions addObject:@{@"sessionId": item.terminalSessionIdentifier,
                @"title": item.window.tab.title ?: @"Terminal",
                @"directory": [item currentAssistantDirectory], @"busy": @(item.tabIsBusy)}];
        }
        reply(@{@"sessions": sessions}); return;
    }
    if ([operation isEqualToString:@"session.create"]) {
        if (root.windowControllers.count >= 32) { reply(@{@"error": @"This workstation has reached its 32-session limit. End an unused session first."}); return; }
        NSString *directory = request[@"directory"];
        if (![directory isKindOfClass:NSString.class] || directory.length == 0 || [directory isEqualToString:@"~"]) directory = NSHomeDirectory();
        BOOL isDirectory = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:directory isDirectory:&isDirectory] || !isDirectory) {
            reply(@{@"error": @"That directory does not exist on this workstation."}); return;
        }
        root.peerStartDirectory = directory;
        controller = [root createTerminalController];
        if ([request[@"private"] boolValue]) controller.privateSession = YES;
        root.peerStartDirectory = nil;
        reply([controller peerSessionState]); return;
    }
    if (controller == nil) { reply(@{@"error": @"This session has ended or is no longer available.", @"code": @"session-unavailable"}); return; }
    if ([operation isEqualToString:@"session.attach"] || [operation isEqualToString:@"host.state"]) {
        reply([controller peerSessionState]); return;
    }
    if ([operation isEqualToString:@"session.snapshot"]) {
        NSString *recipient = request[@"deliveryClientId"];
        NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 2;
        __block void (^sendSnapshot)(void);
        sendSnapshot = ^{
            if (!controller.terminalView.snapshotReady && NSProcessInfo.processInfo.systemUptime < deadline) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), sendSnapshot); return;
            }
            if (!controller.terminalView.snapshotReady) {
                reply(@{@"error": @"A large terminal control sequence is still arriving. Reconnect after output settles."}); sendSnapshot = nil; return;
            }
            NSData *data = [controller.terminalView ansiSnapshotData];
            NSString *snapshot = NSUUID.UUID.UUIDString;
            [root.sessionServer publishToClient:@{@"type": @"snapshot.begin", @"sessionId": identifier, @"snapshotId": snapshot} clientID:recipient];
            for (NSUInteger offset = 0; offset < data.length; offset += 128 * 1024) {
                NSData *chunk = [data subdataWithRange:NSMakeRange(offset, MIN(128 * 1024, data.length - offset))];
                [root.sessionServer publishToClient:@{@"type": @"snapshot.chunk", @"sessionId": identifier,
                    @"snapshotId": snapshot, @"data": [chunk base64EncodedStringWithOptions:0]} clientID:recipient];
            }
            [root.sessionServer publishToClient:@{@"type": @"snapshot.end", @"sessionId": identifier, @"snapshotId": snapshot} clientID:recipient];
            reply(@{@"accepted": @YES}); sendSnapshot = nil;
        };
        sendSnapshot(); return;
    }
    if ([operation isEqualToString:@"terminal.input"]) {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:request[@"data"] ?: @"" options:0];
        if (data == nil || data.length > 512000 || controller.pty < 0 ||
            ![controller.terminalView enqueueInputData:data]) {
            reply(@{@"error": @"The terminal could not accept the complete input."}); return;
        }
        reply(@{@"accepted": @YES}); return;
    }
    if ([operation isEqualToString:@"terminal.resize"]) {
        controller.controllerGeometryActive = YES;
        BOOL accepted = [controller applyControllerColumns:[request[@"columns"] unsignedIntegerValue]
                                                          rows:[request[@"rows"] unsignedIntegerValue]];
        if (accepted) [controller publishPeerState];
        reply(accepted ? @{@"accepted": @YES} : @{@"error": @"The terminal size is outside supported limits."}); return;
    }
    if ([operation isEqualToString:@"terminal.focus"]) {
        [controller.terminalView setTerminalFocus:[request[@"focused"] boolValue]];
        reply(@{@"accepted": @YES}); return;
    }
    if ([operation isEqualToString:@"session.end"]) {
        [controller.window close]; reply(@{@"accepted": @YES}); return;
    }
    if ([operation isEqualToString:@"workspace.restoreSession"]) {
        NSDictionary *snapshot = request[@"snapshot"];
        if (![snapshot isKindOfClass:NSDictionary.class] || [controller hasForegroundProcessInThisPane]) {
            reply(@{@"error": @"This saved conversation can only be restored at an idle shell prompt."}); return;
        }
        NSString *accountID = [snapshot[@"account_id"] isKindOfClass:NSString.class] ? snapshot[@"account_id"] : @"";
        NSString *accountLabel = [snapshot[@"account_label"] isKindOfClass:NSString.class] ? snapshot[@"account_label"] : @"";
        ClaudeProfile *profile = [root.profileManager profileWithIdentifier:accountID];
        // Stable account references must never fall back to another subscription
        // with the same display name. Only label-only legacy saves may match by
        // name, and then only when that name identifies exactly one account.
        if (accountID.length == 0 && accountLabel.length > 0) {
            NSArray *matches = [root.profileManager.profiles filteredArrayUsingPredicate:
                [NSPredicate predicateWithBlock:^BOOL(ClaudeProfile *candidate, NSDictionary *bindings) {
                    return !candidate.catalogOnly && [candidate.label isEqual:accountLabel];
                }]];
            if (matches.count == 1) profile = matches.firstObject;
        }
        if (accountID.length > 0 || accountLabel.length > 0)
            [controller claudeStatusBar:controller.claudeStatusBar didSelectProfile:profile.catalogOnly ? nil : profile];
        NSMutableArray *messages = [NSMutableArray array];
        for (id message in [snapshot[@"chat_messages"] isKindOfClass:NSArray.class] ? snapshot[@"chat_messages"] : @[]) {
            if ([message isKindOfClass:NSDictionary.class] && [message[@"role"] isKindOfClass:NSString.class] && [message[@"content"] isKindOfClass:NSString.class]) [messages addObject:message];
        }
        controller.assistantMessages = messages; [controller trimAssistantConversationIfNeeded];
        controller.assistantSubscriptionSessionID = [snapshot[@"subscription_session_id"] isKindOfClass:NSString.class] ? snapshot[@"subscription_session_id"] : nil;
        [controller.assistantView beginWithModelName:[controller assistantModelDisplayName] messages:controller.assistantMessages];
        [controller.assistantView finish]; [controller publishPeerState];
        reply(@{@"accepted": @YES}); return;
    }
    if ([operation isEqualToString:@"assistant.send"]) {
        [controller.assistantView setContextItems:request[@"contextItems"] ?: @[]];
        [controller beginAssistantRequestForPrompt:request[@"prompt"] ?: @""];
        reply(@{@"accepted": @YES}); return;
    }
    if ([operation isEqualToString:@"assistant.reset"]) {
        [controller resetAssistantConversation]; reply(@{@"accepted": @YES}); return;
    }
    if ([operation isEqualToString:@"ledger.query"]) {
        NSArray *records = [controller.ledgerStore recordsMatching:request[@"query"] ?: @"" filters:request[@"filters"]];
        NSUInteger offset = MIN(records.count, [request[@"offset"] unsignedIntegerValue]);
        NSMutableArray *page = [NSMutableArray array];
        for (NSUInteger i = offset; i < MIN(records.count, offset + 25); i++) {
            NSMutableDictionary *item = [records[i] mutableCopy];
            if ([item[@"output"] length] > 128000) { item[@"output"] = PeerBoundedText(item[@"output"], 128000); item[@"truncated"] = @YES; }
            [page addObject:item];
            if ([NSJSONSerialization dataWithJSONObject:page options:0 error:nil].length > 512000) { [page removeLastObject]; break; }
        }
        reply(@{@"records": page, @"total": @(records.count)}); return;
    }
    if ([operation isEqualToString:@"project.files"]) {
        TerminalProductWindowController *tools = [[TerminalProductWindowController alloc] initWithTheme:controller.theme store:controller.productStore];
        reply(@{@"items": [tools projectItemsForPeerDirectory:[controller currentAssistantDirectory]]}); return;
    }
    if ([operation isEqualToString:@"product.list"]) {
        NSString *kind = request[@"kind"];
        NSArray *items = [kind isEqual:@"runbooks"] ? controller.productStore.runbooks :
            [kind isEqual:@"workspaces"] ? controller.productStore.workspaces :
            [kind isEqual:@"monitors"] ? controller.productStore.monitors : nil;
        if (!items) { reply(@{@"error": @"Unknown workstation collection."}); return; }
        NSUInteger offset = MIN(items.count, [request[@"offset"] unsignedIntegerValue]);
        NSMutableArray *page = [NSMutableArray array];
        for (NSUInteger i = offset; i < MIN(items.count, offset + 25); i++) {
            [page addObject:items[i]];
            if (page.count > 1 && [NSJSONSerialization dataWithJSONObject:page options:0 error:nil].length > 512000) { [page removeLastObject]; break; }
        }
        reply(@{@"items": page, @"total": @(items.count)}); return;
    }
    if ([operation isEqualToString:@"project.preview"] || [operation isEqualToString:@"project.reveal"]) {
        NSString *path = [request[@"path"] stringByResolvingSymlinksInPath];
        NSString *directory = [[controller currentAssistantDirectory] stringByResolvingSymlinksInPath];
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        if (![path hasPrefix:[directory stringByAppendingString:@"/"]] ||
            ![attributes[NSFileType] isEqual:NSFileTypeRegular] ||
            ([operation isEqualToString:@"project.preview"] && [attributes[NSFileSize] unsignedLongLongValue] > 256 * 1024)) {
            reply(@{@"error": @"This file is outside the project or unavailable for this action."}); return;
        }
        if ([operation isEqualToString:@"project.reveal"]) {
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
            reply(@{@"accepted": @YES}); return;
        }
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        reply(@{@"preview": PeerBoundedText(text ?: @"Binary or non-UTF-8 file", 16000)}); return;
    }
    if ([operation isEqualToString:@"ledger.bookmark"]) {
        [controller.ledgerStore toggleBookmarkForRecord:request[@"recordId"] ?: @""];
    } else if ([operation isEqualToString:@"ledger.clear"]) {
        [controller.ledgerStore clearHistory];
    } else if ([operation isEqualToString:@"private.set"]) {
        controller.privateSession = [request[@"enabled"] boolValue];
    } else if ([operation isEqualToString:@"account.select"]) {
        ClaudeProfile *profile = [root.profileManager profileWithIdentifier:request[@"accountId"] ?: @""];
        if ([request[@"accountId"] length] > 0 && (profile == nil || profile.catalogOnly)) {
            reply(@{@"error": @"Make this account available with a reusable sign-in, or wait for account sync to finish on this Mac.", @"code": @"account-not-available"}); return;
        }
        if ([controller hasForegroundProcessInThisPane]) { reply(@{@"error": @"The current command keeps its account. Open another tab to use a different account now, or wait for the shell prompt.", @"code": @"session-busy"}); return; }
        [controller claudeStatusBar:controller.claudeStatusBar didSelectProfile:profile];
    } else if ([operation isEqualToString:@"account.add"]) {
        BOOL busy = [controller hasForegroundProcessInThisPane];
        NSError *error = nil;
        ClaudeProfile *profile = [root.profileManager createProfileWithLabel:request[@"label"] ?: @"Claude" error:&error];
        if (!profile) { reply(@{@"error": @"The workstation could not create that Claude profile."}); return; }
        if (!busy) {
            controller.selectedProfile = profile; [controller writeWindowProfileFile];
            [controller.claudeStatusBar selectProfile:profile];
        }
        [controller publishPeerState]; reply(@{@"accountId": profile.identifier, @"busy": @(busy)}); return;
    } else if ([operation isEqualToString:@"account.remove"]) {
        ClaudeProfile *profile = [root.profileManager profileWithIdentifier:request[@"accountId"] ?: @""];
        if (profile.sharedAccountIdentifier.length > 0) {
            [root.sessionServer removeSharedAccount:profile.sharedAccountIdentifier completion:reply];
            return;
        }
        for (AppDelegate *view in root.windowControllers) {
            if ([view.selectedProfile.identifier isEqual:profile.identifier] && [view hasForegroundProcessInThisPane]) {
                reply(@{@"error": @"A session using this Claude account is busy. Wait for its shell prompt before removing it."}); return;
            }
        }
        if (!profile || ![root.profileManager removeProfile:profile error:nil]) {
            reply(@{@"error": @"The workstation could not remove that Claude profile."}); return;
        }
        for (AppDelegate *view in root.windowControllers) {
            if ([view.selectedProfile.identifier isEqual:profile.identifier]) {
                view.selectedProfile = root.profileManager.lastSelectedProfile;
                [view.claudeStatusBar selectProfile:view.selectedProfile]; [view writeWindowProfileFile];
                [view resetAssistantConversation]; [view publishPeerState];
            }
        }
    } else if ([operation isEqualToString:@"account.refresh"]) {
        [controller.claudeStatusBar refreshNow];
    } else if ([operation isEqualToString:@"account.login"]) {
        ClaudeProfile *profile = [root.profileManager profileWithIdentifier:request[@"accountId"] ?: @""];
        if ([controller hasForegroundProcessInThisPane] && ![controller canRestartTrackedClaudeLoginForProfile:profile]) {
            reply(@{@"error": @"This session is busy. Open sign-in in another tab.", @"code": @"session-busy"}); return;
        }
        if (!profile || controller.claudeExecutable.length == 0) {
            reply(@{@"error": @"Select a Claude profile, install Claude Code on this workstation, and wait for its shell prompt before signing in."}); return;
        }
        [controller startClaudeLoginForProfile:profile];
        [controller.window orderOut:nil];
    } else if ([operation isEqualToString:@"settings.update"]) {
        if ([@[@"ask", @"read-only", @"paste-only"] containsObject:request[@"permissionMode"]])
            [TerminalDBPreferences() setObject:request[@"permissionMode"] forKey:@"TerminalDBPermissionMode"];
        if (request[@"provider"]) [controller.apiConfiguration selectChatProvider:request[@"provider"]];
        if (request[@"model"]) [controller.apiConfiguration selectModelID:request[@"model"]];
        if (request[@"subscriptionModel"]) [controller.apiConfiguration selectSubscriptionModelID:request[@"subscriptionModel"]];
        if (request[@"apiKey"]) {
            if (![controller.apiConfiguration saveAPIKey:request[@"apiKey"] error:nil]) { reply(@{@"error": @"The workstation could not save the API key."}); return; }
        }
        if ([request[@"removeAPIKey"] boolValue]) [controller.apiConfiguration removeAPIKeyWithError:nil];
        [controller resetAssistantConversation];
    } else if ([operation isEqualToString:@"settings.models"]) {
        [controller.apiConfiguration refreshModelsWithCompletion:^(NSArray *models, NSError *error) {
            reply(error ? @{@"error": @"The workstation could not refresh its model list."} : @{@"models": models ?: @[]});
        }];
        return;
    } else if ([operation isEqualToString:@"assistant.cancel"]) {
        [controller.assistantClient cancel]; controller.assistantClient = nil;
        controller.assistantRequestGeneration++;
        [controller.assistantView showError:@"Response stopped." settingsAvailable:NO];
    } else if ([operation isEqualToString:@"product.invoke"]) {
        NSString *action = request[@"action"];
        NSString *item = request[@"itemId"] ?: @"";
        if ([action isEqualToString:@"runbook.save"]) [controller.productStore saveRunbookNamed:request[@"name"] ?: @"Playbook" command:request[@"command"] ?: @"" directory:[controller currentAssistantDirectory]];
        else if ([action isEqualToString:@"runbook.update"]) [controller.productStore updateRunbookWithIdentifier:item name:request[@"name"] ?: @"" command:request[@"command"] ?: @"" directory:request[@"directory"] ?: [controller currentAssistantDirectory]];
        else if ([action isEqualToString:@"runbook.delete"]) [controller.productStore deleteRunbookWithIdentifier:item];
        else if ([action isEqualToString:@"runbook.executed"]) [controller.productStore markRunbookExecuted:item];
        else if ([action isEqualToString:@"workspace.save"]) [controller.productStore saveWorkspaceNamed:request[@"name"] ?: @"Workspace" snapshot:request[@"snapshot"] ?: @{}];
        else if ([action isEqualToString:@"workspace.rename"]) [controller.productStore renameWorkspaceWithIdentifier:item name:request[@"name"] ?: @""];
        else if ([action isEqualToString:@"workspace.delete"]) [controller.productStore deleteWorkspaceWithIdentifier:item];
        else if ([action isEqualToString:@"monitor.remove"]) [controller.productStore removeMonitorWithIdentifier:item];
        else { reply(@{@"error": @"This workstation action is unsupported."}); return; }
            [root.sessionServer publish:@{@"type": @"product.changed"}];
    } else if ([operation isEqualToString:@"project.inspect"]) {
        [controller.terminalInspector runCommand:request[@"command"] ?: @"pwd" directory:[controller currentAssistantDirectory] completion:^(NSDictionary *result) { reply(@{@"result": result}); }];
        return;
    } else if ([operation isEqualToString:@"patch.stage"]) {
        NSString *patch = request[@"patch"];
        if (![patch isKindOfClass:NSString.class] || patch.length == 0 || patch.length > 512000) {
            reply(@{@"error": @"The patch is empty or too large."}); return;
        }
        if (![patch hasSuffix:@"\n"]) patch = [patch stringByAppendingString:@"\n"];
        NSString *path = [controller.windowRuntimeDirectory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"patch"]];
        if (![patch writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) { reply(@{@"error": @"The workstation could not stage the patch."}); return; }
        [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:path error:nil];
        controller.lastAIApplyPatchPath = path;
        [controller publishPeerState];
        NSString *quoted = [controller shellQuotedString:path];
        reply(@{@"command": [NSString stringWithFormat:@"/usr/bin/git apply --check %@ && /usr/bin/git apply %@", quoted, quoted]}); return;
    } else if ([operation isEqualToString:@"patch.revert"]) {
        NSString *path = controller.lastAIApplyPatchPath;
        if (path.length == 0) { reply(@{@"error": @"This workstation has no patch to revert in this session."}); return; }
        NSString *quoted = [controller shellQuotedString:path];
        reply(@{@"command": [NSString stringWithFormat:@"/usr/bin/git apply --reverse --check %@ && /usr/bin/git apply --reverse %@", quoted, quoted]}); return;
    } else if ([operation isEqualToString:@"execution.prepare"]) {
        NSString *command = request[@"command"];
        if (![command isKindOfClass:NSString.class] || command.length == 0 || command.length > 128000) {
            reply(@{@"error": @"The command is empty or too large."}); return;
        }
        for (NSString *old in root.peerApprovals.allKeys)
            if ([root.peerApprovals[old][@"expires"] doubleValue] < NSProcessInfo.processInfo.systemUptime) [root.peerApprovals removeObjectForKey:old];
        if (root.peerApprovals.count >= 256) { reply(@{@"error": @"Too many pending approvals. Wait for existing reviews to expire."}); return; }
        NSString *token = NSUUID.UUID.UUIDString;
        root.peerApprovals[token] = @{@"command": command, @"sessionId": identifier,
            @"principal": request[@"principal"], @"directory": [controller currentAssistantDirectory],
            @"generation": request[@"generation"],
            @"expires": @(NSProcessInfo.processInfo.systemUptime + 120)};
        reply(@{@"approval": token, @"host": NSHost.currentHost.localizedName ?: @"Mac",
            @"directory": [controller currentAssistantDirectory],
            @"permissionMode": [TerminalDBPreferences() stringForKey:@"TerminalDBPermissionMode"] ?: @"ask"}); return;
    } else if ([operation isEqualToString:@"execution.commit"]) {
        NSString *token = request[@"approval"] ?: @"";
        NSDictionary *approval = root.peerApprovals[token];
        [root.peerApprovals removeObjectForKey:token];
        if (!approval || ![approval[@"principal"] isEqual:request[@"principal"]] ||
            ![approval[@"sessionId"] isEqual:identifier] ||
            ![approval[@"generation"] isEqual:request[@"generation"]] ||
            ![approval[@"directory"] isEqual:[controller currentAssistantDirectory]] ||
            [approval[@"expires"] doubleValue] < NSProcessInfo.processInfo.systemUptime || [controller hasForegroundProcessInThisPane]) {
            reply(@{@"error": @"That approval expired, the directory changed, or the terminal is busy. Review the command again."}); return;
        }
        controller.pendingExecutionApproval = @{@"mode": @"native peer approval", @"directory": approval[@"directory"],
            @"host": NSHost.currentHost.localizedName ?: @"Mac", @"approved_at": @(NSDate.date.timeIntervalSince1970)};
        [controller.terminalView pasteString:approval[@"command"]];
        [controller.terminalView sendUserBytes:"\r" length:1];
    } else {
        reply(@{@"error": @"This session operation is unsupported."}); return;
    }
    [controller publishPeerState]; reply(@{@"accepted": @YES});
}

- (void)connectToWorkstation {
    [self.awsAccountsPanel stop];
    self.awsAccountsPanel = nil;
    self.awsAccountsWorkstationName = nil;
    self.awsStatusSnapshot = nil;
    self.awsStatusGeneration++;
    self.awsStatusRequestInFlight = NO;
    self.sessionClient = [[TDBSessionClient alloc] init];
    self.sessionClient.workstationID = self.peerTarget ?: @"";
    NSString *workstationName = self.peerTarget.length > 0 ? @"Saved Mac" : @"This Mac";
    for (NSDictionary *peer in [self rootController].peerPanel.peerInventory[@"peers"] ?: @[])
        if ([peer[@"id"] isEqual:self.peerTarget]) workstationName = peer[@"name"] ?: workstationName;
    self.sessionClient.workstationName = self.peerWorkstationName.length > 0 ? self.peerWorkstationName : workstationName;
    [self.claudeStatusBar showEnvironment:@"Reconnecting" host:self.sessionClient.workstationName detail:@"Connecting to the session service…"];
    [self updateWindowTitle];
    self.ledgerStore = [[TerminalPeerLedgerStore alloc] initWithClient:self.sessionClient];
    self.productStore = [[TerminalPeerProductStore alloc] initWithClient:self.sessionClient];
    self.apiConfiguration = [[TerminalPeerAPIConfiguration alloc] initWithClient:self.sessionClient];
    __weak AppDelegate *weakSelf = self;
    ((TerminalPeerProductStore *)self.productStore).didChange = ^{ [[weakSelf rootController].productWindowController refresh]; };
    self.sessionClient.eventHandler = ^(NSDictionary *event) { [weakSelf acceptPeerEvent:event]; };
    self.terminalView.inputHandler = ^BOOL(NSData *data) { return [weakSelf.sessionClient sendInput:data]; };
    self.terminalView.focusHandler = ^(BOOL focused) {
        if (weakSelf.sessionClient.connected && weakSelf.sessionClient.controlling)
            [weakSelf.sessionClient request:@"terminal.focus" payload:@{@"focused": @(focused)} completion:^(NSDictionary *result) {}];
    };
    self.terminalView.viewer = YES;
    self.terminalView.inputEnabled = NO;
    TDBSessionClient *client = self.sessionClient;
    [self.sessionClient connectWithCompletion:^(NSDictionary *result) {
        AppDelegate *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.sessionClient != client) return;
        if (result[@"error"]) { [strongSelf showPeerError:result[@"error"]]; return; }
        void (^attached)(NSDictionary *) = ^(NSDictionary *response) {
            if (strongSelf.sessionClient != client) return;
            if (response[@"error"]) [strongSelf showPeerError:response[@"error"]];
            else if (strongSelf.peerRestoreState && strongSelf.peerAttachSession.length == 0) {
                NSDictionary *snapshot = strongSelf.peerRestoreState; strongSelf.peerRestoreState = nil;
                [strongSelf.sessionClient request:@"workspace.restoreSession" payload:@{@"snapshot": snapshot} completion:^(NSDictionary *restored) {}];
            }
        };
        if (strongSelf.peerAttachSession.length > 0) [strongSelf.sessionClient attach:strongSelf.peerAttachSession completion:attached];
        else {
            strongSelf.sessionClient.privateSessionRequested = strongSelf.peerPrivateRequested;
            [strongSelf.sessionClient create:strongSelf.peerStartDirectory ?: @"" completion:attached];
        }
    }];
}

- (void)showPeerError:(NSString *)message {
    if (message.length == 0) return;
    if (self.sessionClient.sessionID.length == 0 && self.sessionClient.snapshotFailed) {
        [self.ledgerBar showMissingSessionMessage]; [self refreshPeerToolbar]; return;
    }
    if (self.sessionClient.connected && self.sessionClient.sessionID.length > 0 && !self.sessionClient.snapshotFailed && !self.sessionClient.synchronizing && !self.sessionClient.inputUncertain && !self.sessionClient.ended) {
        [self.ledgerBar showActionError:message];
        [self refreshPeerToolbar]; return;
    }
    if ([message hasPrefix:@"Reconnecting"]) message = self.peerTarget.length == 0
        ? @"Reconnecting to TerminalDB’s background service on This Mac. Choose Try Now if this does not clear."
        : [NSString stringWithFormat:@"Your session stays on %@. Check the LAN or VPN connection and keep that Mac awake.", [self peerWorkstationLabel]];
    [self.ledgerBar showConnectionMessage:message];
    NSString *path = self.sessionClient.connected ? self.sessionClient.connectionPath :
        ([message.lowercaseString containsString:@"unreachable"] ? @"Unreachable" : @"Reconnecting");
    [self.claudeStatusBar showEnvironment:path host:self.sessionClient.workstationName detail:message];
    [self refreshPeerToolbar];
}

- (void)acceptPeerEvent:(NSDictionary *)event {
    NSString *type = event[@"type"];
    if ([type isEqualToString:@"attached"] || [type isEqualToString:@"state"]) {
        self.peerState = event[@"state"] ?: @{};
        ((TerminalPeerAPIConfiguration *)self.apiConfiguration).hostConfiguration = self.peerState;
        [self.profileManager replacePeerAccounts:self.peerState[@"accounts"] ?: @[] selected:self.peerState[@"accountId"] ?: @""];
        self.selectedProfile = [self.profileManager profileWithIdentifier:self.peerState[@"accountId"] ?: @""];
        [self.claudeStatusBar applyPeerState:self.peerState];
        ((TerminalPeerLedgerStore *)self.ledgerStore).hostRecordCount = [self.peerState[@"ledgerCount"] unsignedIntegerValue];
        [self.ledgerStore replacePeerRecords:self.peerState[@"records"] ?: @[]];
        self.terminalSessionIdentifier = self.peerState[@"sessionId"] ?: self.terminalSessionIdentifier;
        NSString *host = self.peerTarget.length > 0 ? [TDBWorkstationPresentation displayName:self.peerState[@"host"] ?: @"Mac"] : @"This Mac";
        self.sessionClient.workstationName = host;
        if (self.peerTarget.length > 0 && self.peerWorkstationName.length == 0) self.peerWorkstationName = host;
        [self updateWindowTitle];
        [self.claudeStatusBar showEnvironment:self.peerTarget.length > 0 ? self.sessionClient.connectionPath : @"LOCAL" host:host detail:self.peerState[@"directory"]];
        [self.claudeStatusBar showDirectory:self.peerState[@"directory"] ?: @"~" model:self.peerState[@"model"]];
        self.ledgerBar.executionWorkstation = host;
        if (self.sessionClient.controlling && !self.sessionClient.inputUncertain && !self.sessionClient.snapshotFailed && !self.ledgerBar.actionFailureVisible) {
            if ([self.peerState[@"command"] length] > 0) [self.ledgerBar beginCommand:self.peerState[@"command"] directory:self.peerState[@"directory"]];
            else if ([self.peerState[@"record"] count] > 0) [self.ledgerBar displayRecord:self.peerState[@"record"]];
            else [self.ledgerBar showReadyInDirectory:self.peerState[@"directory"] ?: @"~"];
        }
        [self.assistantView applyPeerPresentation:self.peerState[@"assistant"] ?: @{}];
        self.assistantMessages = [self.peerState[@"assistant"][@"messages"] mutableCopy] ?: [NSMutableArray array];
        self.assistantResponse = self.peerState[@"assistant"][@"response"] ?: @"";
        self.privateSession = [self.peerState[@"private"] boolValue];
        if (!self.sessionClient.controlling && [self.peerState[@"columns"] integerValue] >= 20 && [self.peerState[@"rows"] integerValue] >= 5) {
            [self.terminalView resizeGridWithColumns:[self.peerState[@"columns"] integerValue] rows:[self.peerState[@"rows"] integerValue]];
        }
        if ([type isEqualToString:@"attached"]) {
            self.awsStatusGeneration++;
            self.awsStatusRequestInFlight = NO;
            [self refreshAWSStatus];
            AppDelegate *accountsHost = self;
            while (accountsHost.embeddedSplitOwner) accountsHost = accountsHost.embeddedSplitOwner;
            if (accountsHost.accountsExecutionPane == self && !accountsHost.utilityPanelView.hidden &&
                accountsHost.utilityPanelScrollView.documentView == accountsHost.accountsSurface)
                [self showAccountsProvider:accountsHost.accountsProviderIndex];
            [self.sessionClient request:@"session.snapshot" payload:@{} completion:^(NSDictionary *result) {}];
            if (self.sessionClient.controlling) {
                [self.sessionClient request:@"terminal.resize" payload:@{@"rows": @(self.terminalView.terminalRows), @"columns": @(self.terminalView.terminalColumns)} completion:^(NSDictionary *result) {}];
                [self.sessionClient request:@"terminal.focus" payload:@{@"focused": @(self.window.isKeyWindow)} completion:^(NSDictionary *result) {}];
            }
            void (^action)(void) = self.peerAfterAttach; self.peerAfterAttach = nil;
            if (action) action();
        }
    } else if ([type isEqualToString:@"aws.changed"]) {
        [self refreshAWSStatus];
    } else if ([type isEqualToString:@"connection-error"]) {
        [self invalidateAWSStatus];
        [self showPeerError:event[@"detail"] ?: @"The workstation is unreachable."];
    } else if ([type isEqualToString:@"operation-error"]) {
        if (![event[@"operation"] isEqual:@"account.select"]) [self showPeerError:event[@"detail"] ?: @"The workstation could not complete that action."];
    } else if ([type isEqualToString:@"ledger.changed"]) {
        [(TerminalPeerLedgerStore *)self.ledgerStore invalidate];
    } else if ([type isEqualToString:@"product.changed"]) {
        [(TerminalPeerProductStore *)self.productStore invalidate];
    } else if ([type isEqualToString:@"assistant"]) {
        NSMutableDictionary *state = [self.peerState mutableCopy] ?: [NSMutableDictionary dictionary];
        state[@"assistant"] = event[@"state"] ?: @{}; self.peerState = state;
        self.assistantMessages = [state[@"assistant"][@"messages"] mutableCopy] ?: [NSMutableArray array];
        self.assistantResponse = state[@"assistant"][@"response"] ?: @"";
        [self.assistantView applyPeerPresentation:event[@"state"] ?: @{}];
    } else if ([type isEqualToString:@"output"]) {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:event[@"data"] ?: @"" options:0];
        BOOL wasAlternate = self.terminalView.alternateScreenActive;
        if (data) [self consumeTerminalData:data];
        if (self.peerSnapshotNeedsNormalBuffer && wasAlternate && !self.terminalView.alternateScreenActive) {
            self.peerSnapshotNeedsNormalBuffer = NO;
            [self.sessionClient request:@"session.snapshot" payload:@{} completion:^(NSDictionary *result) {}];
        }
    } else if ([type isEqualToString:@"snapshot.begin"]) {
        self.peerSnapshot = [NSMutableData data]; self.peerSnapshotIdentifier = event[@"snapshotId"];
    } else if ([type isEqualToString:@"snapshot.chunk"]) {
        if ([self.peerSnapshotIdentifier isEqual:event[@"snapshotId"]]) {
            NSData *chunk = [[NSData alloc] initWithBase64EncodedString:event[@"data"] ?: @"" options:0];
            if (chunk && self.peerSnapshot.length + chunk.length <= 8 * 1024 * 1024) [self.peerSnapshot appendData:chunk];
            else { self.peerSnapshot = nil; self.peerSnapshotIdentifier = nil; }
        }
    } else if ([type isEqualToString:@"snapshot.end"]) {
        if ([self.peerSnapshotIdentifier isEqual:event[@"snapshotId"]]) {
            [self consumeTerminalData:self.peerSnapshot];
            self.peerSnapshotNeedsNormalBuffer = self.terminalView.alternateScreenActive;
            self.peerSnapshot = nil; self.peerSnapshotIdentifier = nil;
        }
    } else if ([type isEqualToString:@"disconnected"] || [type isEqualToString:@"input-uncertain"]) {
        if ([type isEqualToString:@"disconnected"]) [self invalidateAWSStatus];
        [self showPeerError:[type isEqualToString:@"input-uncertain"]
            ? event[@"detail"] ?: @"Input delivery is uncertain. Review the terminal before reconnecting; input was not repeated."
            : event[@"detail"] ?: @"Reconnecting to the workstation…"];
    } else if ([type isEqualToString:@"control"]) {
        self.awsStatusGeneration++;
        self.awsStatusRequestInFlight = NO;
        [self refreshAWSStatus];
        if (self.sessionClient.controlling && self.sessionClient.sessionID.length > 0 && !self.sessionClient.synchronizing) {
            [self.terminalView useLocalGrid];
            [self updatePTYWindowSize];
            [self.sessionClient request:@"terminal.focus" payload:@{@"focused": @(self.window.isKeyWindow)} completion:^(NSDictionary *result) {}];
            [self.sessionClient request:@"session.snapshot" payload:@{} completion:^(NSDictionary *result) {}];
        }
    } else if ([type isEqualToString:@"ended"]) {
        [self invalidateAWSStatus];
        [self showPeerError:@"This session has ended. Open a new terminal to continue."];
    }
    self.terminalView.inputEnabled = self.sessionClient.connected && self.sessionClient.controlling && !self.sessionClient.synchronizing && !self.sessionClient.snapshotFailed && !self.sessionClient.inputUncertain;
    if (self.sessionClient.ended) [self.ledgerBar showEndedMessageOn:[self peerWorkstationLabel]];
    else if (self.sessionClient.inputUncertain) {
        // Routine state updates must not overwrite a blocked-input warning
        // with "READY" while Return and typing are disabled.
        [self.ledgerBar showInputReviewMessage];
    }
    else if (self.sessionClient.connected && !self.sessionClient.controlling && !self.sessionClient.synchronizing) [self.ledgerBar showViewingMessageOn:[self peerWorkstationLabel]];
    [self refreshPeerToolbar];
}

- (void)openPeerAccountTab:(NSString *)accountID login:(BOOL)login {
    [self.claudeStatusBar dismissUsagePanel:nil];
    AppDelegate *tab = [self openPeerTabOn:self.peerTarget ?: @"" name:[self peerWorkstationLabel] session:nil directory:[self currentAssistantDirectory] private:self.privateSession window:[self peerPresentationWindow]];
    __weak AppDelegate *weakTab = tab;
    tab.peerAfterAttach = ^{
        [weakTab.sessionClient request:@"account.select" payload:@{@"accountId": accountID} completion:^(NSDictionary *result) {
            if (result[@"error"]) { [weakTab showPeerError:result[@"error"]]; return; }
            if (login) [weakTab.sessionClient request:@"account.login" payload:@{@"accountId": accountID} completion:^(NSDictionary *response) {}];
            else { [weakTab.claudeStatusBar accountSelectionDidComplete:YES]; [weakTab.window makeFirstResponder:weakTab.terminalView]; }
        }];
    };
}

- (void)takePeerControl:(id)sender {
    AppDelegate *active = [[self rootController] activeTerminalController];
    if (active && active != self) { [active takePeerControl:sender]; return; }
    if (self.sessionClient.ended) {
        [self openPeerTabOn:self.peerTarget ?: @"" name:[self peerWorkstationLabel] session:nil directory:nil private:NO window:[self peerPresentationWindow]]; return;
    }
    if (self.sessionClient.inputUncertain) {
        NSAlert *alert = [[NSAlert alloc] init]; alert.messageText = @"Check your last input";
        alert.informativeText = [NSString stringWithFormat:@"Your last input may have reached %@ before the connection was interrupted. Check the terminal before continuing. It will not be sent again.", [self peerWorkstationLabel]];
        [alert addButtonWithTitle:@"I’ve Checked — Continue"]; [alert addButtonWithTitle:@"Cancel"];
        if ([alert runModal] == NSAlertFirstButtonReturn) [self.sessionClient acknowledgeUncertainInput];
        return;
    }
    if (!self.sessionClient.connected || self.sessionClient.snapshotFailed) { [self.sessionClient retryNow]; return; }
    [self.sessionClient request:@"control.acquire" payload:@{} completion:^(NSDictionary *result) {}];
}

- (void)requestPeerExecution:(NSString *)command {
    [self.sessionClient request:@"execution.prepare" payload:@{@"command": command ?: @""} completion:^(NSDictionary *result) {
        if (result[@"error"]) { [self showPeerError:result[@"error"]]; return; }
        if ([result[@"permissionMode"] isEqual:@"paste-only"]) { [self.terminalView pasteString:command]; return; }
        void (^commit)(void) = ^{
            [self.sessionClient request:@"execution.commit" payload:@{@"approval": result[@"approval"]} completion:^(NSDictionary *response) {
                if (response[@"error"]) [self showPeerError:response[@"error"]];
            }];
        };
        NSString *environment = [command.lowercaseString containsString:@"production"] || [command.lowercaseString containsString:@"--context prod"] || [command.lowercaseString containsString:@"@prod"] ? @"PRODUCTION" : @"LOCAL";
        TerminalCommandRisk risk = [TerminalPermissionCenter riskForCommand:command environment:environment];
        if ([result[@"permissionMode"] isEqual:@"read-only"] && risk == TerminalCommandRiskReadOnly) { commit(); return; }
        [self.permissionCenter requestPermissionForCommand:command directory:result[@"directory"]
            host:result[@"host"] environment:environment parentWindow:[self peerPresentationWindow]
            completion:^(TerminalCommandPermissionDecision decision) {
                if (decision != TerminalCommandPermissionCancel) commit();
            }];
    }];
}

- (void)endPeerSession:(id)sender {
    (void)sender;
    AppDelegate *active = [[self rootController] activeTerminalController];
    if (!active.sessionClient) return;
    NSAlert *alert = [[NSAlert alloc] init]; alert.messageText = @"End this session?";
    alert.informativeText = [NSString stringWithFormat:@"This stops the shell and its work on %@. Closing a tab instead keeps the work running.", active.sessionClient.workstationName];
    [alert addButtonWithTitle:@"End Session"]; [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    [active.sessionClient request:@"session.end" payload:@{} completion:^(NSDictionary *result) {
        if (result[@"error"]) [active showPeerError:result[@"error"]];
        else [active.window close];
    }];
}

- (NSWindow *)peerPresentationWindow {
    AppDelegate *owner = self;
    while (owner.embeddedSplitOwner) owner = owner.embeddedSplitOwner;
    return owner.window;
}

- (NSString *)peerWorkstationLabel {
    if (self.peerTarget.length == 0) return @"This Mac";
    for (NSDictionary *peer in [self rootController].peerPanel.peerInventory[@"peers"] ?: @[]) {
        if ([peer[@"id"] isEqual:self.peerTarget]) return [TDBWorkstationPresentation displayName:peer[@"name"] ?: @"Mac"];
    }
    NSString *name = self.peerWorkstationName ?: self.peerState[@"host"];
    return name.length > 0 ? [TDBWorkstationPresentation displayName:name] : @"Saved Mac";
}

- (void)refreshPeerToolbar {
    AppDelegate *owner = self;
    while (owner.embeddedSplitOwner) owner = owner.embeddedSplitOwner;
    AppDelegate *shown = owner.peerFocusedPane ?: owner;
    TDBSessionClient *client = shown.sessionClient;
    NSString *host = [shown peerWorkstationLabel];
    shown.claudeStatusBar.accountWorkstationName = host;
    owner.workstationsButton.title = [host stringByAppendingString:@" ▾"];
    [owner.workstationsButton setAccessibilityValue:host];
    owner.workstationsButton.toolTip = [NSString stringWithFormat:@"This session is on %@. Open this menu to start or resume a terminal on a Mac.", host];
    owner.peerControlButton.title = client.ended ? @"Session Ended" : client.synchronizing ? @"Restoring…" : client.inputUncertain ? @"Review Input" : client.snapshotFailed ? @"Try Now" : !client.connected ? @"Try Now" : client.controlling ? @"You Have Control" : @"Take Control";
    owner.peerControlButton.hidden = client && ((client.connected && client.controlling && !client.inputUncertain && !client.snapshotFailed && !client.synchronizing) || shown.ledgerBar.recoveryVisible);
    NSStackView *toolbar = [owner.assistantAccessoryController.view isKindOfClass:NSStackView.class] ? (NSStackView *)owner.assistantAccessoryController.view : nil;
    if (toolbar) { [toolbar layoutSubtreeIfNeeded]; toolbar.frame = NSMakeRect(0, 0, toolbar.fittingSize.width, 28); }
    owner.peerControlButton.enabled = client && !client.ended && !client.synchronizing && (!client.controlling || client.inputUncertain || !client.connected || client.snapshotFailed);
    owner.peerControlButton.toolTip = client.ended ? @"This shell has ended. Start a new terminal from the Workstations menu."
        : client.inputUncertain ? @"Check the terminal before typing again. Unconfirmed input is never repeated automatically."
        : !client.connected && shown.peerTarget.length == 0 ? @"Waiting for TerminalDB’s background service on This Mac. Choose Try Now to restart it."
        : !client.connected ? [NSString stringWithFormat:@"Waiting for %@. Check that it is awake and logged in. When away, connect your VPN. Choose Try Now to reconnect.", host]
        : client.controlling ? @"This view controls typing and terminal size. Other viewers can take control."
        : @"View only. Take Control to type, resize, and change this session.";
}

- (AppDelegate *)openPeerTabOn:(NSString *)target name:(NSString *)name session:(NSString *)session directory:(NSString *)directory private:(BOOL)privateSession window:(NSWindow *)window {
    AppDelegate *root = [self rootController];
    root.peerTarget = target; root.peerWorkstationName = name;
    root.peerAttachSession = session; root.peerStartDirectory = directory;
    root.peerPrivateRequested = privateSession;
    AppDelegate *controller = [root createTerminalController];
    root.peerTarget = nil; root.peerWorkstationName = nil;
    root.peerAttachSession = nil; root.peerStartDirectory = nil; root.peerPrivateRequested = NO;
    if (window) {
        [window addTabbedWindow:controller.window ordered:NSWindowAbove];
        controller.window.tabGroup.selectedWindow = controller.window;
    }
    [root presentTerminalController:controller];
    return controller;
}

- (void)showWorkstationMenu:(id)sender {
    AppDelegate *root = [self rootController];
    NSWindow *clickedWindow = [sender isKindOfClass:NSView.class] ? ((NSView *)sender).window : nil;
    clickedWindow = clickedWindow.tabGroup.selectedWindow ?: clickedWindow;
    id clickedOwner = clickedWindow.delegate;
    AppDelegate *active = [clickedOwner isKindOfClass:AppDelegate.class]
        ? (((AppDelegate *)clickedOwner).peerFocusedPane ?: clickedOwner)
        : [root activeTerminalController];
    if (!active) return;
    AppDelegate *owner = active;
    while (owner.embeddedSplitOwner) owner = owner.embeddedSplitOwner;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Workstations"];
    NSMenuItem *location = [menu addItemWithTitle:[NSString stringWithFormat:@"This session: %@", [active peerWorkstationLabel]] action:nil keyEquivalent:@""];
    location.enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    NSMutableArray *macs = [NSMutableArray arrayWithObject:@{@"id": @"", @"name": @"This Mac"}];
    [macs addObjectsFromArray:root.peerPanel.peerInventory[@"peers"] ?: @[]];
    for (NSDictionary *mac in macs) {
        NSString *name = [TDBWorkstationPresentation displayName:mac[@"name"] ?: @"Mac"];
        NSMenuItem *item = [menu addItemWithTitle:[@"New Terminal on " stringByAppendingString:name] action:@selector(newPeerTerminalFromMenu:) keyEquivalent:@""];
        item.target = root; item.representedObject = @{@"id": mac[@"id"] ?: @"", @"name": name};
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *resume = [menu addItemWithTitle:@"Macs & Sessions…" action:@selector(resumePeerSession:) keyEquivalent:@""]; resume.target = root;
    NSMenuItem *add = [menu addItemWithTitle:@"Add Mac…" action:@selector(addPeerMac:) keyEquivalent:@""]; add.target = root;
    NSMenuItem *manage = [menu addItemWithTitle:@"Manage Macs…" action:@selector(showPairedWorkstations:) keyEquivalent:@""]; manage.target = root;
    NSView *anchor = [sender isKindOfClass:NSView.class] ? sender : owner.workstationsButton;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, 0) inView:anchor];
}

- (void)addPeerMac:(id)sender {
    [self showPairedWorkstations:sender];
    [[self rootController].peerPanel addMac];
}

- (void)newPeerTerminalFromMenu:(NSMenuItem *)item {
    NSDictionary *mac = item.representedObject;
    AppDelegate *active = [[self rootController] activeTerminalController];
    NSString *target = mac[@"id"] ?: @"";
    NSString *directory = [target isEqualToString:active.peerTarget ?: @""] ? [active currentAssistantDirectory] : nil;
    [self openPeerTabOn:target name:mac[@"name"] ?: @"Mac" session:nil directory:directory private:NO window:[active peerPresentationWindow]];
}

- (void)resumePeerSession:(id)sender {
    (void)sender;
    [self showSessionsOnWorkstation:[[self rootController] activeTerminalController].peerTarget ?: @""];
}

- (void)showSessionsOnWorkstation:(NSString *)target {
    AppDelegate *root = [self rootController];
    AppDelegate *active = [root activeTerminalController];
    NSWindow *window = [active peerPresentationWindow];
    if (!window) return;
    [root.sessionBrowser cancel];
    root.sessionBrowser = [[TDBSessionBrowser alloc] init];
    __weak AppDelegate *weakRoot = root;
    __weak TDBSessionBrowser *weakBrowser = root.sessionBrowser;
    [root.sessionBrowser showInWindow:window peers:root.peerPanel.peerInventory[@"peers"] ?: @[] workstation:target completion:^(NSString *workstation, NSString *session, NSString *name) {
        if (weakRoot.sessionBrowser != weakBrowser) return;
        [weakRoot openPeerTabOn:workstation name:name session:session.length ? session : nil directory:nil private:NO window:window];
        weakRoot.sessionBrowser = nil;
    }];
}
@end
