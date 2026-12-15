#import <AppKit/AppKit.h>

@class ClaudeProfile;
@class ClaudeProfileManager;
@class ClaudeStatusBar;
@class TerminalTheme;

NS_ASSUME_NONNULL_BEGIN

@protocol ClaudeStatusBarDelegate <NSObject>

- (void)claudeStatusBar:(ClaudeStatusBar *)statusBar
       didSelectProfile:(nullable ClaudeProfile *)profile;
- (void)claudeStatusBarDidRequestAddProfile:(ClaudeStatusBar *)statusBar;
- (void)claudeStatusBar:(ClaudeStatusBar *)statusBar
 didRequestLoginProfile:(ClaudeProfile *)profile;
- (void)claudeStatusBar:(ClaudeStatusBar *)statusBar
 didRequestRemoveProfile:(ClaudeProfile *)profile;
- (void)claudeStatusBarDidRequestUsagePanel:(ClaudeStatusBar *)statusBar;
- (void)claudeStatusBarDidRequestAWSAccounts:(ClaudeStatusBar *)statusBar;
// A sign-in action chosen from the AWS footer popover, the main menu or a
// reminder: aws.signIn.start or aws.signIn.cancel, with the payload to send
// unchanged.
- (void)claudeStatusBar:(ClaudeStatusBar *)statusBar
 didRequestAWSOperation:(NSString *)operation
                payload:(NSDictionary *)payload;
- (void)claudeStatusBar:(ClaudeStatusBar *)statusBar didRequestSharedSignIn:(nullable ClaudeProfile *)profile;
- (void)claudeStatusBarDidRequestAccountSync:(ClaudeStatusBar *)statusBar;

@end

// Tests set this above 1 to stand in for a system whose font is wider, as on
// earlier versions of macOS. Account page buttons draw their text larger by
// that factor, and nothing may truncate.
FOUNDATION_EXPORT CGFloat ClaudeAccountTextScaleForTesting;
// The width of the two button columns in an account row: the widest title a
// column can show, measured in the system's font, and never under 96.
FOUNDATION_EXPORT CGFloat ClaudeAccountActionWidth(void);

@interface ClaudeStatusBar : NSView

@property(nonatomic, weak, nullable) id<ClaudeStatusBarDelegate> delegate;
@property(nonatomic, strong, readonly, nullable) ClaudeProfile *selectedProfile;
@property(nonatomic, readonly) BOOL accountIsLoggedIn;
@property(nonatomic, readonly) BOOL accountStatusKnown;
@property(nonatomic, strong, readonly, nullable) NSView *usagePanelView;
@property(nonatomic, copy, nullable) void (^usagePanelDismissHandler)(void);
@property(nonatomic) BOOL peerMode;
@property(nonatomic, copy) NSString *accountWorkstationName;
@property(nonatomic, copy, nullable) void (^peerRefreshHandler)(void);
// YES when this tab runs on This Mac, so the footer may start a browser
// sign-in. A tab on another Mac shows sign-in state without actions.
@property(nonatomic) BOOL awsSignInLocal;
- (NSDictionary *)peerUsagePresentation;
- (void)applyPeerState:(NSDictionary *)state;
- (void)applyAWSStatus:(NSDictionary *)snapshot;
// Opens the AWS sign-ins popover above the footer item, with the keyboard
// focus on the first sign-in that needs action. Without sign-ins it opens
// the Accounts panel instead.
- (void)showAWSSignIns;
// The same, with the focus on one sign-in when it has a button.
- (void)showAWSSignInsFocusingSignIn:(nullable NSString *)signIn;
// YES when this tab runs on This Mac, at least one sign-in needs a sign-in,
// and no sign-in is running.
- (BOOL)canSignInToAllAWS;
// Signs in to each sign-in that needs it, one after another.
- (void)signInToAllAWS;
// Starts the sign-in or reauthentication for one sign-in, as its popover
// button would. NO when that is not possible now.
- (BOOL)performAWSRenewalForSignIn:(NSString *)signIn;

- (instancetype)initWithFrame:(NSRect)frame
             claudeExecutable:(nullable NSString *)claudeExecutable
               profileManager:(ClaudeProfileManager *)profileManager
               selectedProfile:(nullable ClaudeProfile *)selectedProfile
                         theme:(TerminalTheme *)theme;
- (void)startMonitoring;
- (void)selectProfile:(nullable ClaudeProfile *)profile;
- (void)refreshNow;
- (void)presentUsageWindow;
- (void)presentAccountPicker;
- (void)accountSelectionDidComplete:(BOOL)accepted;
- (NSView *)prepareUsagePanel;
- (NSView *)prepareEmbeddedAccountsView;
/// The page's action row while the page is embedded. The host pins it under
/// the scrolling account list. Nil until the embedded page was prepared.
@property(nonatomic, strong, readonly, nullable) NSView *embeddedAccountsFooter;
- (void)refreshUsageDashboard;
- (void)dismissUsagePanel:(nullable id)sender;
- (void)didDismissUsagePanel;
- (void)showEnvironment:(NSString *)environment
                   host:(nullable NSString *)host
                 detail:(nullable NSString *)detail;
- (void)showDirectory:(NSString *)directory
                model:(nullable NSString *)model;
- (void)showPasteReceiptWithByteCount:(NSUInteger)byteCount
                            lineCount:(NSUInteger)lineCount;
+ (BOOL)runUsageNormalizationSelfTests;
+ (BOOL)runInterfaceSelfTests;

@end

NS_ASSUME_NONNULL_END
