// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUI.h"
#import "LCUpdaterBrowsePolicy.h"
#import "LCUpdaterCollapsePolicy.h"
#import "LCUpdaterHitPolicy.h"
#import "LCUpdaterEntry.h"
#import "LCUpdaterAppDownloads.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterDownloadSpeedPolicy.h"
#import "LCUpdaterIPAInfo.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterPresentationPolicy.h"
#import "LCUpdaterPreferenceStorage.h"
#import "LCUpdaterService.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterTargetAdapter.h"
#import "LCUpdaterTranslation.h"
#import "LCUpdaterUnlockPolicy.h"
#import "LCUpdaterTweaks.h"
#import "LCUpdaterUserDefaultsStorage.h"
#import "LCUpdaterVersionOrder.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const CGFloat kFloatingButtonMargin = 10.0;
static const CGFloat kFloatingButtonBottomClearance = 72.0;
static const CGFloat kFloatingButtonSize = 36.0;
static NSString * const kPillSideKey = @"LCAppUpdater.pillSnapRight";
static NSString * const kPillYKey = @"LCAppUpdater.pillY";

// Forward declarations: both helpers are called from pages defined
// earlier in this file than their definitions (LCUpdaterPushChoice
// needs LCUpdaterChoiceViewController, declared further down).
static void LCUpdaterPushChoice(UIViewController *host, NSString *title,
                                NSArray<NSString *> *options,
                                void (^onSelect)(NSInteger index));
static void LCUpdaterArmWaitingAlert(UIViewController *alert);
static UIViewController *LCUpdaterMakeWaitingCard(NSString *title, NSString *message);
static BOOL LCUpdaterBeginWaitingOperation(NSString *key, id alert);
static void LCUpdaterEndWaitingOperation(id alert);
static BOOL LCUpdaterOperationGuardBusy(NSString *key);
static void LCUpdaterPresentWaitingAlert(UIViewController *host,
                                         UIViewController *alert,
                                         void (^start)(void),
                                         void (^onFailure)(void));
static UIViewController *LCUpdaterPresentableHost(UIViewController *host);
static void LCUpdaterPresentResult(UIViewController *host,
                                   UIViewController *result);
static void LCUpdaterPresentResultWithHandlers(UIViewController *host,
                                               UIViewController *result,
                                               void (^onPresented)(void),
                                               void (^onDrop)(void));
static void LCUpdaterPushChoiceWhenFree(UIViewController *host,
                                        NSString *title,
                                        NSArray<NSString *> *options,
                                        void (^onSelect)(NSInteger index));

/// Keep the compact card sheets opaque. On iOS 26.1+, a small
/// page-sheet detent otherwise gets the system's Liquid Glass
/// material, which washes the card out in Dark Mode and lets the
/// page behind show through even though the card view itself has
/// an opaque grouped-background color. Replace that material with
/// a solid UIColorEffect in the same color. Resolved dynamically:
/// older systems keep the existing opaque view background, and the
/// dylib still builds against older SDKs. Call after the sheet's
/// detents are assigned so per-detent effects are covered too.
static void LCUpdaterApplySolidSheetBackground(UIViewController *controller) {
    if (!controller) {
        return;
    }
    UIColor *background = [UIColor systemGroupedBackgroundColor];
    if (controller.isViewLoaded) {
        controller.view.backgroundColor = background;
        controller.view.opaque = YES;
    }
    UISheetPresentationController *sheet =
        controller.sheetPresentationController;
    if (!sheet) {
        return;
    }
    Class colorEffectClass = NSClassFromString(@"UIColorEffect");
    SEL factory = NSSelectorFromString(@"effectWithColor:");
    SEL setter = NSSelectorFromString(@"setBackgroundEffect:");
    if (!colorEffectClass ||
        ![colorEffectClass respondsToSelector:factory]) {
        return;
    }
    id (^makeEffect)(void) = ^id {
        return ((id (*)(id, SEL, id))objc_msgSend)(
            (id)colorEffectClass, factory, background);
    };
    if ([sheet respondsToSelector:setter]) {
        id effect = makeEffect();
        if (effect) {
            ((void (*)(id, SEL, id))objc_msgSend)(sheet, setter, effect);
        }
    }
    for (id detent in sheet.detents) {
        if ([detent respondsToSelector:setter]) {
            id effect = makeEffect();
            if (effect) {
                ((void (*)(id, SEL, id))objc_msgSend)(detent, setter, effect);
            }
        }
    }
}


/// Card-sheet replacement for every remaining system alert
/// (Restart Required, errors, confirms, text input): same call-site
/// API as UIAlertController/UIAlertAction via the macros below, so
/// all 64 alert sites render in the unified card style (solid
/// background, radius 28, small side-by-side buttons) instead of
/// the system alert's giant stacked rows. Semantics preserved:
/// modal-in-presentation (no swipe bypass), handler runs after
/// dismissal, cancel/destructive/preferred styling, text fields.
@interface LCUpdaterCardAction : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) UIAlertActionStyle style;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, copy, nullable) void (^handler)(LCUpdaterCardAction *action);
+ (instancetype)actionWithTitle:(NSString *)title
                          style:(UIAlertActionStyle)style
                        handler:(void (^ _Nullable)(LCUpdaterCardAction *action))handler;
@end
@implementation LCUpdaterCardAction
+ (instancetype)actionWithTitle:(NSString *)title
                          style:(UIAlertActionStyle)style
                        handler:(void (^)(LCUpdaterCardAction *))handler {
    LCUpdaterCardAction *action = [[self alloc] init];
    action.title = title;
    action.style = style;
    action.enabled = YES;
    action.handler = handler;
    return action;
}
@end

@interface LCUpdaterCardAlertController : UIViewController
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, strong, readonly) NSArray<LCUpdaterCardAction *> *actions;
@property (nonatomic, strong, readonly, nullable) NSArray<UITextField *> *textFields;
@property (nonatomic, strong, nullable) LCUpdaterCardAction *preferredAction;
+ (instancetype)alertControllerWithTitle:(NSString *)title
                                 message:(NSString *)message
                          preferredStyle:(UIAlertControllerStyle)style;
- (void)addAction:(LCUpdaterCardAction *)action;
- (void)addTextFieldWithConfigurationHandler:(void (^)(UITextField *textField))handler;
@end
@implementation LCUpdaterCardAlertController {
    NSMutableArray<LCUpdaterCardAction *> *_actions;
    NSMutableArray<UITextField *> *_textFields;
    NSMutableArray<UIButton *> *_buttons;
    UIStackView *_contentStack;
    BOOL _resolved;
    NSLayoutConstraint *_buttonsBottom;
}
+ (instancetype)alertControllerWithTitle:(NSString *)title
                                 message:(NSString *)message
                          preferredStyle:(UIAlertControllerStyle)style {
    LCUpdaterCardAlertController *alert = [[self alloc] init];
    alert.title = title;
    alert.message = message;
    alert.modalPresentationStyle = UIModalPresentationPageSheet;
    alert.modalInPresentation = YES;
    return alert;
}
- (NSArray<LCUpdaterCardAction *> *)actions { return _actions ?: @[]; }
- (NSArray<UITextField *> *)textFields { return _textFields; }
- (void)addAction:(LCUpdaterCardAction *)action {
    if (!_actions) { _actions = [NSMutableArray array]; }
    if (action) { [_actions addObject:action]; }
}
- (void)addTextFieldWithConfigurationHandler:(void (^)(UITextField *))handler {
    if (!_textFields) { _textFields = [NSMutableArray array]; }
    UITextField *field = [[UITextField alloc] init];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.backgroundColor = [UIColor secondarySystemBackgroundColor];
    field.layer.cornerRadius = 12;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    field.leftViewMode = UITextFieldViewModeAlways;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory = YES;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    if (handler) { handler(field); }
    [_textFields addObject:field];
}
- (UIButton *)buttonForAction:(LCUpdaterCardAction *)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    BOOL primary = action == self.preferredAction ||
        (self.actions.count <= 2 &&
         action.style != UIAlertActionStyleCancel);
    UIButtonConfiguration *config;
    if (action.style == UIAlertActionStyleDestructive) {
        config = [UIButtonConfiguration filledButtonConfiguration];
        config.baseBackgroundColor = [UIColor systemRedColor];
        config.baseForegroundColor = [UIColor whiteColor];
    } else if (primary) {
        config = [UIButtonConfiguration filledButtonConfiguration];
    } else {
        config = [UIButtonConfiguration grayButtonConfiguration];
    }
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 14;
    config.title = action.title;
    button.configuration = config;
    button.titleLabel.font = [UIFont systemFontOfSize:16
                                               weight:UIFontWeightSemibold];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.enabled = action.enabled;
    button.accessibilityLabel = action.title;
    [button addTarget:self action:@selector(actionTapped:)
     forControlEvents:UIControlEventTouchUpInside];
    button.tag = [self.actions indexOfObject:action];
    return button;
}
- (void)actionTapped:(UIButton *)button {
    if (_resolved || button.tag >= (NSInteger)self.actions.count) {
        return;
    }
    _resolved = YES;
    LCUpdaterCardAction *action = self.actions[button.tag];
    void (^handler)(LCUpdaterCardAction *) = action.handler;
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:^{
        if (handler) { handler(action); }
    }];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    if (self.title.length) {
        UILabel *title = [[UILabel alloc] init];
        title.translatesAutoresizingMaskIntoConstraints = NO;
        title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        title.textColor = [UIColor labelColor];
        title.numberOfLines = 0;
        title.adjustsFontForContentSizeCategory = YES;
        title.text = self.title;
        title.accessibilityTraits = UIAccessibilityTraitHeader;
        [rows addObject:title];
    }
    if (self.message.length) {
        UILabel *message = [[UILabel alloc] init];
        message.translatesAutoresizingMaskIntoConstraints = NO;
        message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        message.textColor = [UIColor secondaryLabelColor];
        message.numberOfLines = 0;
        message.adjustsFontForContentSizeCategory = YES;
        message.text = self.message;
        [rows addObject:message];
    }
    for (UITextField *field in _textFields ?: @[]) {
        [field.heightAnchor constraintEqualToConstant:44].active = YES;
        [rows addObject:field];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    _contentStack = stack;
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [self.view addSubview:scroll];

    _buttons = [NSMutableArray array];
    for (LCUpdaterCardAction *action in self.actions) {
        [_buttons addObject:[self buttonForAction:action]];
    }
    if (_buttons.count == 0) {
        LCUpdaterCardAction *ok = [LCUpdaterCardAction
            actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil];
        [self addAction:ok];
        [_buttons addObject:[self buttonForAction:ok]];
    }
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:_buttons];
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    buttons.spacing = 12;
    if (_buttons.count <= 2) {
        buttons.axis = UILayoutConstraintAxisHorizontal;
        buttons.distribution = UIStackViewDistributionFillEqually;
    } else {
        buttons.axis = UILayoutConstraintAxisVertical;
    }
    [self.view addSubview:buttons];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    _buttonsBottom = [buttons.bottomAnchor
        constraintEqualToAnchor:safe.bottomAnchor constant:-16];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:20],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [scroll.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-14],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        _buttonsBottom,
    ]];
    for (UIButton *button in _buttons) {
        [button.heightAnchor constraintEqualToConstant:50].active = YES;
    }
    if (self.sheetPresentationController) {
        __weak typeof(self) weakSelf = self;
        if (@available(iOS 16.0, *)) {
            self.sheetPresentationController.detents = @[
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterCardAlertFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height = weakSelf.preferredContentSize.height;
                        return height > 0
                            ? MIN(height, context.maximumDetentValue)
                            : context.maximumDetentValue * 0.5;
                    }]];
        } else {
            self.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        self.sheetPresentationController.prefersGrabberVisible = YES;
        self.sheetPresentationController.preferredCornerRadius = 28;
        LCUpdaterApplySolidSheetBackground(self);
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(keyboardFrameChanged:)
            name:UIKeyboardWillChangeFrameNotification object:nil];
}
- (void)keyboardFrameChanged:(NSNotification *)note {
    CGRect frame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGFloat overlap = MAX(0, CGRectGetMaxY(self.view.bounds) -
        [self.view convertRect:frame fromView:nil].origin.y);
    _buttonsBottom.constant = -16 - overlap;
    [UIView animateWithDuration:0.25 animations:^{
        [self.view layoutIfNeeded];
    }];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    for (NSUInteger i = 0; i < _buttons.count && i < self.actions.count; i++) {
        _buttons[i].enabled = self.actions[i].enabled;
    }
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) { return; }
    // Scroll view has no intrinsic height: measure the content
    // stack directly so long messages size the card (and scroll
    // only when the detent caps it).
    CGSize fitting = [_contentStack systemLayoutSizeFittingSize:
        CGSizeMake(width - 40, UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat buttonsHeight = _buttons.count <= 2 ? 50
        : _buttons.count * 50 + (_buttons.count - 1) * 12;
    CGFloat total = 20 + ceil(fitting.height) + 14 + buttonsHeight + 16 + 12;
    if (fabs(self.preferredContentSize.height - total) > 1) {
        self.preferredContentSize = CGSizeMake(width, total);
        if (@available(iOS 16.0, *)) {
            [self.sheetPresentationController invalidateDetents];
        }
    }
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_textFields.count) {
        [_textFields.firstObject becomeFirstResponder];
    }
}
@end
// Every alert call site below renders as the card sheet above.
#define UIAlertController LCUpdaterCardAlertController
#define UIAlertAction LCUpdaterCardAction

/// Resolve a caller-supplied host to the controller that can actually
/// present right now: descend tab/navigation containers to their
/// visible page and follow the presented chain. Presenting from a
/// covered page (its view is out of the window hierarchy) silently
/// fails in UIKit, which used to drop confirm sheets / progress
/// alerts and leak the work chained to their presentation. Returns
/// nil when nothing in the chain is in a window.
static UIViewController *LCUpdaterPresentableHost(UIViewController *host) {
    UIViewController *controller = host ?: LCUpdaterHostTopViewController();
    for (NSUInteger depth = 0; controller && depth < 16; depth++) {
        if (controller.presentedViewController &&
            !controller.presentedViewController.isBeingDismissed) {
            controller = controller.presentedViewController;
            continue;
        }
        if ([controller isKindOfClass:[UITabBarController class]]) {
            UIViewController *selected =
                ((UITabBarController *)controller).selectedViewController;
            if (!selected || selected == controller) { break; }
            controller = selected;
            continue;
        }
        if ([controller isKindOfClass:[UINavigationController class]]) {
            UIViewController *top =
                ((UINavigationController *)controller).topViewController;
            if (!top || top == controller) { break; }
            controller = top;
            continue;
        }
        if (!controller.isViewLoaded || !controller.view.window) {
            // Covered page: its container's visible page presents.
            UIViewController *parent = controller.tabBarController ?:
                controller.navigationController ?:
                controller.presentingViewController;
            if (parent && parent != controller) {
                controller = parent;
                continue;
            }
        }
        break;
    }
    if (!controller.isViewLoaded || !controller.view.window ||
        controller.isBeingDismissed) {
        return nil;
    }
    return controller;
}

/// In-flight registry for waiting-alert operations. The waiting alert
/// is dismissible (Cancel / 120s timeout) while its work keeps
/// running, so the alert itself cannot be the re-entry guard: without
/// this, cancelling the alert and tapping again started a second
/// install/import/sign over the first. Guards are unified per
/// destination (LCUpdaterFileGuardKey / LCUpdaterFolderGuardKey):
/// install, prepare, rollback, folder signing, folder import and
/// plugin self-update (root-folder guard — its file may live in any
/// subfolder under any name) all conflict with each other when they
/// can touch the same file. Destination guards never expire (see
/// LCUpdaterGuardEntryExpired): a hung file-replace serializes
/// retries until it completes or the process restarts, rather than
/// letting a retry replace the file under the original operation.
/// Only non-destination operations (repo asset listing) expire
/// after 180s so a hung fetch cannot block retries forever.
// Values are [token, startDate]: End only removes the entry when
// its token still matches the holder's token, so a late completion
// can never release a newer operation's guard.
static NSMutableDictionary<NSString *, NSArray *> *LCUpdaterWaitingOperations(void) {
    static NSMutableDictionary<NSString *, NSArray *> *operations;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        operations = [NSMutableDictionary dictionary];
    });
    return operations;
}
static char kLCUpdaterWaitingKeyAssociation;
static char kLCUpdaterWaitingTokenAssociation;
/// Prune expired non-destination entries; return a conflicting
/// in-flight key for `key`, or nil when the destination is free.
static NSString *LCUpdaterConflictingOperationKey(NSString *key) {
    NSMutableDictionary<NSString *, NSArray *> *operations =
        LCUpdaterWaitingOperations();
    NSDate *now = [NSDate date];
    for (NSString *existingKey in [operations.allKeys copy]) {
        NSArray *existing = operations[existingKey];
        NSDate *started = existing.count > 1 ? existing[1] : nil;
        if (LCUpdaterGuardEntryExpired(existingKey, started, now)) {
            [operations removeObjectForKey:existingKey];
        }
    }
    for (NSString *existingKey in operations) {
        if (LCUpdaterGuardKeysConflict(key, existingKey)) {
            return existingKey;
        }
    }
    return nil;
}
static BOOL LCUpdaterOperationGuardBusy(NSString *key) {
    return key.length && LCUpdaterConflictingOperationKey(key) != nil;
}
static BOOL LCUpdaterBeginWaitingOperation(NSString *key, id alert) {
    if (!key.length || !alert) {
        return NO;
    }
    NSString *conflict = LCUpdaterConflictingOperationKey(key);
    if (conflict) {
        LCUpdaterLog(@"Operation already in flight (%@), ignoring re-entry: %@",
                     conflict, key);
        return NO;
    }
    NSString *token = [NSUUID UUID].UUIDString;
    LCUpdaterWaitingOperations()[key] = @[token, [NSDate date]];
    objc_setAssociatedObject(alert, &kLCUpdaterWaitingKeyAssociation,
                             key, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(alert, &kLCUpdaterWaitingTokenAssociation,
                             token, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return YES;
}
static void LCUpdaterEndWaitingOperation(id alert) {
    NSString *key = objc_getAssociatedObject(alert,
                                             &kLCUpdaterWaitingKeyAssociation);
    NSString *token = objc_getAssociatedObject(alert,
                                               &kLCUpdaterWaitingTokenAssociation);
    if (key.length) {
        NSArray *existing = LCUpdaterWaitingOperations()[key];
        if (existing.count && [existing[0] isEqual:token]) {
            [LCUpdaterWaitingOperations() removeObjectForKey:key];
        }
        objc_setAssociatedObject(alert, &kLCUpdaterWaitingKeyAssociation,
                                 nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(alert, &kLCUpdaterWaitingTokenAssociation,
                                 nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
}

/// Present a result (alert / sheet) without dropping it when the
/// page already shows something. Waiting cards are cancellable
/// while work continues, so by completion time the user may have
/// opened another modal or alert: presenting from the covered page
/// silently fails and the result is lost. Resolve the topmost
/// presentable host (descends the presented chain, so the result
/// lands on top of a sheet) — but NEVER on a waiting/download/
/// confirm card: those are transient, and presenting on one means
/// the result is killed when the card is cancelled, times out, or
/// is dismissed by its own completion. Queue until a non-transient
/// host frees up (up to ~10 minutes; a card the user left up or an
/// alert they are reading must not silently eat the result after
/// 30s). onDrop fires only if that whole window passes, so callers
/// holding dedupe state (restart prompt) can clear it instead of
/// being poisoned forever.
static void LCUpdaterPresentResultAttempt(UIViewController *host,
                                          UIViewController *result,
                                          NSUInteger attempt,
                                          void (^onPresented)(void),
                                          void (^onDrop)(void)) {
    if (!result || result.presentingViewController) {
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host) ?:
        LCUpdaterPresentableHost(nil);
    // NSClassFromString: these card classes are only forward
    // declared here, and a class message to a forward declaration
    // is a compile error.
    BOOL transientCard =
        [presenter isKindOfClass:NSClassFromString(@"LCUpdaterWaitingViewController")] ||
        [presenter isKindOfClass:NSClassFromString(@"LCUpdaterDownloadProgressViewController")] ||
        [presenter isKindOfClass:NSClassFromString(@"LCUpdaterConfirmInstallViewController")];
    BOOL busy = !presenter || transientCard ||
        [presenter isKindOfClass:[UIAlertController class]] ||
        presenter.presentedViewController != nil ||
        presenter.isBeingPresented || presenter.isBeingDismissed ||
        !presenter.view.window;
    if (busy) {
        if (attempt < 2000) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentResultAttempt(host, result, attempt + 1,
                                              onPresented, onDrop);
            });
        } else {
            LCUpdaterLog(@"Result not presented (host busy for 10m): %@",
                         result.title ?: NSStringFromClass([result class]));
            if (onDrop) { onDrop(); }
        }
        return;
    }
    __weak UIViewController *weakPresenter = presenter;
    [presenter presentViewController:result animated:YES completion:^{
        if (result.presentingViewController) {
            if (onPresented) { onPresented(); }
        } else if (weakPresenter.presentedViewController != result &&
                   attempt < 2000) {
            LCUpdaterPresentResultAttempt(host, result, attempt + 1,
                                          onPresented, onDrop);
        } else if (onDrop) {
            onDrop();
        }
    }];
}
static void LCUpdaterPresentResultWithHandlers(UIViewController *host,
                                               UIViewController *result,
                                               void (^onPresented)(void),
                                               void (^onDrop)(void)) {
    LCUpdaterPresentResultAttempt(host, result, 0, onPresented, onDrop);
}
static void LCUpdaterPresentResult(UIViewController *host,
                                   UIViewController *result) {
    LCUpdaterPresentResultAttempt(host, result, 0, nil, nil);
}

/// Present a waiting alert and only then start its work. If the host
/// cannot present (covered page, another modal), retry for up to
/// ~10s — a mid-dismissal confirm alert, an alert the user is about
/// to dismiss, or a card finishing up all free the host within that
/// window — then run onFailure instead of handing UIKit a
/// presentation that silently fails. The work used to never start
/// while its pin / guard stayed held, and several callers passed a
/// nil onFailure, so e.g. a rollback simply never happened with no
/// error shown. Every caller now presents an error from onFailure.
static void LCUpdaterPresentWaitingAlertAttempt(UIViewController *host,
                                                UIViewController *alert,
                                                void (^start)(void),
                                                void (^onFailure)(void),
                                                NSUInteger attempt) {
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    BOOL busy = !presenter ||
        [presenter isKindOfClass:[UIAlertController class]] ||
        presenter.presentedViewController != nil;
    if (busy) {
        if (attempt < 50) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentWaitingAlertAttempt(host, alert, start,
                                                    onFailure, attempt + 1);
            });
            return;
        }
        LCUpdaterLog(@"Waiting card not presented (host busy)");
        LCUpdaterEndWaitingOperation(alert);
        if (onFailure) { onFailure(); }
        return;
    }
    LCUpdaterArmWaitingAlert(alert);
    alert.modalPresentationStyle = UIModalPresentationPageSheet;
    if (alert.sheetPresentationController) {
        if (@available(iOS 16.0, *)) {
            alert.sheetPresentationController.detents = @[
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterWaitingFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        return MIN(240, context.maximumDetentValue);
                    }]];
        } else {
            alert.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        alert.sheetPresentationController.prefersGrabberVisible = NO;
        alert.sheetPresentationController.preferredCornerRadius = 28;
        LCUpdaterApplySolidSheetBackground(alert);
    }
    [presenter presentViewController:alert animated:YES completion:^{
        if (alert.presentingViewController) {
            if (start) { start(); }
        } else {
            LCUpdaterEndWaitingOperation(alert);
            if (onFailure) { onFailure(); }
        }
    }];
}
static void LCUpdaterPresentWaitingAlert(UIViewController *host,
                                         UIViewController *alert,
                                         void (^start)(void),
                                         void (^onFailure)(void)) {
    LCUpdaterPresentWaitingAlertAttempt(host, alert, start, onFailure, 0);
}

/// Waiting alerts used to have no button at all: a hung download or
/// signing step trapped the user on a static alert. Give every such
/// alert a Cancel button that dismisses it (the underlying work keeps
/// running and its completion still reports the result), plus a
/// two-minute timeout that dismisses a still-presented alert so a
/// stuck operation can never block the UI indefinitely.
static void LCUpdaterArmWaitingAlert(UIViewController *alert) {
    if (!alert) {
        return;
    }
    // The card carries its own small Cancel button; this is only
    // the two-minute timeout so a stuck operation cannot trap the UI.
    __weak UIViewController *weakAlert = alert;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(120 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *strongAlert = weakAlert;
        if (strongAlert.presentingViewController) {
            [strongAlert dismissViewControllerAnimated:YES completion:nil];
        }
    });
}

/// Dismiss a waiting alert and then run the chained completion. When
/// the user already cancelled the alert (or the 120s timeout dismissed
/// it), UIKit never calls a dismiss completion for a controller that
/// is not presented — the result alert / next step would silently
/// never happen. Run the completion immediately in that case.
static void LCUpdaterDismissWaitingAlert(UIViewController *alert,
                                         void (^completion)(void)) {
    // The operation finished (this is its completion path): release
    // the in-flight guard even if the user already cancelled the
    // alert, so the action becomes available again exactly now.
    LCUpdaterEndWaitingOperation(alert);
    if (!alert || !alert.presentingViewController) {
        if (completion) {
            completion();
        }
        return;
    }
    if (alert.isBeingDismissed) {
        // Cancel/timeout dismissal is already animating; a second
        // dismiss may never call its completion, and presenting the
        // next step mid-dismissal can be dropped. Run it just after.
        if (completion) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.45 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), completion);
        }
        return;
    }
    [alert dismissViewControllerAnimated:YES completion:completion];
}

@interface LCUpdaterFloatingButton : UIButton
@end

@implementation LCUpdaterFloatingButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraY = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    return CGRectContainsPoint(CGRectInset(self.bounds, -6.0, -extraY), point);
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.78 : 1.0;
}
@end

/// Compact 32pt-high controls (source pills, Sort/Layout menus,
/// download actions) keep their visual size but accept touches in a
/// 44pt-tall region, matching the floating button's hit expansion.
@interface LCUpdaterExpandedHitButton : UIButton
@end

@implementation LCUpdaterExpandedHitButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(LCUpdaterExpandedHitFrame(self.bounds), point);
}
@end

/// Ancestor bounds clip hit testing before a button's expanded
/// pointInside ever runs (toolbar container is exactly one row tall,
/// pill scroll view 36pt). The browse page's root view re-checks its
/// expanded buttons when the touch landed on a non-interactive area,
/// so the 44pt region is real with zero layout change.
static void LCUpdaterCollectExpandedButtons(UIView *root, UIView *space,
                                            NSMutableArray<UIView *> *buttons,
                                            NSMutableArray<NSValue *> *frames) {
    for (UIView *subview in root.subviews) {
        if (subview.hidden || subview.alpha < 0.01 || !subview.userInteractionEnabled) {
            continue;
        }
        if ([subview isKindOfClass:[LCUpdaterExpandedHitButton class]]) {
            [buttons addObject:subview];
            [frames addObject:LCUpdaterHitValueWithFrame(
                [subview convertRect:subview.bounds toView:space])];
        }
        LCUpdaterCollectExpandedButtons(subview, space, buttons, frames);
    }
}

static UIView *LCUpdaterExpandedButtonHit(UIView *root, CGPoint point) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    NSMutableArray<NSValue *> *frames = [NSMutableArray array];
    LCUpdaterCollectExpandedButtons(root, root, buttons, frames);
    NSInteger index = LCUpdaterExpandedHitTargetIndex(frames, point);
    return index == NSNotFound ? nil : buttons[(NSUInteger)index];
}

@interface LCUpdaterExpandedHitRootView : UIView
@end

@implementation LCUpdaterExpandedHitRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    // Never steal a touch that landed on a real control, cell, or
    // scrollable content; only plain container/label areas reroute.
    LCUpdaterHitKind kind = LCUpdaterHitKindPlainArea;
    for (UIView *view = hit; view && view != self; view = view.superview) {
        if ([view isKindOfClass:[UIControl class]]) {
            kind = LCUpdaterHitKindControl;
            break;
        }
        if ([view isKindOfClass:[UITableView class]] ||
            [view isKindOfClass:[UICollectionView class]]) {
            kind = LCUpdaterHitKindScrollableList;
            break;
        }
    }
    if (!LCUpdaterHitShouldReroute(kind)) {
        return hit;
    }
    return LCUpdaterExpandedButtonHit(self, point) ?: hit;
}
@end


/// Compact capsule segmented control for Sort | Layout, shared by the
/// Update / Installed / Sources toolbars (Hui 2026-12-17): icon-only
/// segments (sort glyph, current-layout glyph), each opening its
/// existing UIMenu. No text, so the toolbar row is just count + this
/// control; accessibility still announces the current values.
@interface LCUpdaterSortLayoutControl : UIView
@property (nonatomic, strong, readonly) UIButton *sortButton;
@property (nonatomic, strong, readonly) UIButton *layoutButton;
- (void)setSortSymbol:(NSString *)symbol value:(NSString *)value;
- (void)setLayoutSymbol:(NSString *)symbol value:(NSString *)value;
@end

@implementation LCUpdaterSortLayoutControl {
    UIButton *_sortButton;
    UIButton *_layoutButton;
}
- (UIButton *)segmentButton {
    UIButton *button = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.showsMenuAsPrimaryAction = YES;
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.background.backgroundColor = [UIColor clearColor];
    config.baseForegroundColor = [UIColor labelColor];
    config.contentInsets = NSDirectionalEdgeInsetsMake(0, 0, 0, 0);
    config.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:14
                                                         weight:UIImageSymbolWeightSemibold];
    button.configuration = config;
    button.accessibilityTraits = UIAccessibilityTraitButton;
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintEqualToConstant:36],
        [button.heightAnchor constraintEqualToConstant:32]
    ]];
    return button;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.backgroundColor = [UIColor tertiarySystemFillColor];
        self.layer.cornerRadius = 16;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _sortButton = [self segmentButton];
        _layoutButton = [self segmentButton];
        UIView *divider = [[UIView alloc] init];
        divider.translatesAutoresizingMaskIntoConstraints = NO;
        divider.backgroundColor = [UIColor separatorColor];
        divider.userInteractionEnabled = NO;
        [self addSubview:_sortButton];
        [self addSubview:divider];
        [self addSubview:_layoutButton];
        [NSLayoutConstraint activateConstraints:@[
            [_sortButton.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_sortButton.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_sortButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [divider.leadingAnchor constraintEqualToAnchor:_sortButton.trailingAnchor],
            [divider.widthAnchor constraintEqualToConstant:0.5],
            [divider.topAnchor constraintEqualToAnchor:self.topAnchor constant:7],
            [divider.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-7],
            [_layoutButton.leadingAnchor constraintEqualToAnchor:divider.trailingAnchor],
            [_layoutButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_layoutButton.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_layoutButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [self.heightAnchor constraintEqualToConstant:32]
        ]];
    }
    return self;
}
- (void)applySymbol:(NSString *)symbol
              value:(NSString *)value
           toButton:(UIButton *)button
              label:(NSString *)label
               hint:(NSString *)hint {
    UIButtonConfiguration *config = button.configuration;
    config.title = nil;
    config.image = [UIImage systemImageNamed:symbol];
    button.configuration = config;
    button.accessibilityLabel = label;
    button.accessibilityValue = LCLocalizedFormat(@"Current: %@", value ?: @"");
    button.accessibilityHint = hint;
}
- (void)setSortSymbol:(NSString *)symbol value:(NSString *)value {
    [self applySymbol:symbol value:value toButton:_sortButton
                label:LCLocalized(@"Sort") hint:LCLocalized(@"Opens sort options")];
}
- (void)setLayoutSymbol:(NSString *)symbol value:(NSString *)value {
    [self applySymbol:symbol value:value toButton:_layoutButton
                label:LCLocalized(@"Layout") hint:LCLocalized(@"Opens layout options")];
}
@end

/// Pill row with the sort/layout control pinned at the trailing end
/// (fixed, outside the scrolling pills) — replaces the separate
/// count + toolbar row on Installed/Sources (Hui 2026-12-17).
static UIView *LCUpdaterPillRowWithControl(UIScrollView *pillScrollView,
                                           LCUpdaterSortLayoutControl *control) {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:pillScrollView];
    [row addSubview:control];
    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintEqualToConstant:36],
        [pillScrollView.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [pillScrollView.topAnchor constraintEqualToAnchor:row.topAnchor],
        [pillScrollView.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [pillScrollView.trailingAnchor constraintEqualToAnchor:control.leadingAnchor constant:-8],
        [control.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14],
        [control.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]
    ]];
    return row;
}


/// Scroll-linked collapsing top stack, overlay design (Hui
/// 2026-12-17, replacing the height-constraint design whose
/// contentOffset compensation ghosted on pull-down). The stack
/// floats above the content: content scroll views extend under it
/// with contentInset.top = expanded header height + padding, and
/// collapse is purely a transform translation + alpha tied to the
/// scroll delta. Scroll handling NEVER modifies contentOffset and
/// NEVER changes layout height, so pull-to-refresh, rubber-banding
/// and deceleration cannot fight it. Scrolling up slides the stack
/// up 1:1; scrolling down anywhere slides it back; on release it
/// snaps to the nearest state with a spring. The search bar and
/// inline title stay fixed (native large-title/search collapse
/// ghosted a double header on pull-down refresh).
@interface LCUpdaterTopBarCollapser : NSObject
- (instancetype)initWithStack:(UIView *)stack hostView:(UIView *)hostView;
/// Content scroll views (table + collection): both get the top
/// content inset so content rests below the expanded header and
/// scrolls under it when collapsed.
- (void)registerScrollView:(UIScrollView *)scrollView;
/// Re-measure the expanded height after layout (header rows appear
/// and disappear) and refresh content insets if it changed.
- (void)refreshMetrics;
- (void)handleScrollView:(UIScrollView *)scrollView;
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                    willDecelerate:(BOOL)decelerate
                         velocity:(CGPoint)velocity;
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView;
- (void)expandAnimated:(BOOL)animated;
@end

@implementation LCUpdaterTopBarCollapser {
    __weak UIView *_stack;
    __weak UIView *_hostView;
    NSHashTable<UIScrollView *> *_scrollViews;
    __weak UIScrollView *_trackedScrollView;
    CGFloat _lastOffset;
    CGFloat _expandedHeight;
    CGFloat _amount; // 0 = expanded, _expandedHeight = fully hidden
    BOOL _snapping;
    BOOL _snapTargetExpanded;
    BOOL _restoreOnRelease;
}
- (instancetype)initWithStack:(UIView *)stack hostView:(UIView *)hostView {
    self = [super init];
    if (self) {
        _stack = stack;
        _hostView = hostView;
        _scrollViews = [NSHashTable weakObjectsHashTable];
        // Transparent: pills/control are opaque capsules, and an
        // opaque header would cover the pull-to-refresh spinner,
        // which renders inside the top content-inset region.
        stack.backgroundColor = [UIColor clearColor];
    }
    return self;
}
- (CGFloat)progress {
    return LCUpdaterCollapseProgress(_amount, _expandedHeight);
}
- (void)registerScrollView:(UIScrollView *)scrollView {
    // We own contentInset.top; automatic adjustment adds the safe
    // area again on first layout, then drops it after refresh,
    // making content jump between entry and refreshed states.
    scrollView.contentInsetAdjustmentBehavior =
        UIScrollViewContentInsetAdjustmentNever;
    [_scrollViews addObject:scrollView];
    [self refreshMetrics];
    // Rest at the top under the expanded header from first display.
    if (scrollView.contentOffset.y > -scrollView.adjustedContentInset.top) {
        scrollView.contentOffset =
            CGPointMake(scrollView.contentOffset.x,
                        -scrollView.adjustedContentInset.top);
    }
}
/// Header top padding (2) + gap below header (2); must match the
/// topStack top constraint in the owning view controllers.
- (CGFloat)topInset {
    return LCUpdaterCollapseTopInset(_expandedHeight);
}
- (void)applyInsets {
    CGFloat inset = [self topInset];
    if (inset <= 0) {
        return;
    }
    BOOL insetChanged = NO;
    for (UIScrollView *scrollView in _scrollViews) {
        // UIRefreshControl temporarily inflates contentInset.top
        // while refreshing; never clobber it mid-refresh. The next
        // layout pass re-applies.
        if (scrollView.refreshControl.isRefreshing) {
            continue;
        }
        if (fabs(scrollView.contentInset.top - inset) > 0.5) {
            UIEdgeInsets contentInset = scrollView.contentInset;
            contentInset.top = inset;
            scrollView.contentInset = contentInset;
            insetChanged = YES;
        }
        if (fabs(scrollView.scrollIndicatorInsets.top - inset) > 0.5) {
            UIEdgeInsets indicatorInsets = scrollView.scrollIndicatorInsets;
            indicatorInsets.top = inset;
            scrollView.scrollIndicatorInsets = indicatorInsets;
        }
    }
    if (insetChanged && _trackedScrollView) {
        // Changing contentInset.top shifts offsetOf: (contentOffset
        // is invariant, adjustedContentInset is not). Resync the
        // baseline so the inset delta is not read as a scroll delta
        // on the next handleScrollView:.
        _lastOffset = [self offsetOf:_trackedScrollView];
    }
}
- (void)refreshMetrics {
    CGFloat height = _stack.bounds.size.height;
    if (height < 1) {
        // Pre-layout (registration in viewDidLoad): fit at host width
        // so the content inset is set before first display.
        CGFloat width = _hostView.bounds.size.width;
        if (width < 1) {
            return;
        }
        height = [_stack systemLayoutSizeFittingSize:CGSizeMake(width, 0)
            withHorizontalFittingPriority:UILayoutPriorityRequired
            verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
        if (height < 1) {
            return;
        }
    }
    if (fabs(height - _expandedHeight) > 0.5) {
        // Scale by the old progress, not clamp: a header that grows
        // (warning row appears) while fully collapsed must stay
        // fully collapsed (amount pinned to the new height), and a
        // half-collapsed header keeps its proportion. Clamping left
        // the grown portion peeking over the content.
        _amount = LCUpdaterCollapseRescaledAmount(_amount,
                                                  _expandedHeight, height);
        _expandedHeight = height;
        [self applyAmount];
    }
    [self applyInsets];
}
/// Applies the current collapse amount as transform + alpha only.
- (void)applyAmount {
    CGFloat progress = [self progress];
    _stack.transform = CGAffineTransformMakeTranslation(0, -_amount);
    _stack.alpha = 1 - progress;
    _stack.hidden = progress >= 0.999;
    _stack.userInteractionEnabled = progress < 0.5;
    _stack.accessibilityElementsHidden = progress > 0.5;
}
- (void)setAmount:(CGFloat)amount {
    amount = LCUpdaterCollapseClampedAmount(amount, _expandedHeight);
    if (fabs(amount - _amount) < 0.01) {
        return;
    }
    _amount = amount;
    [self applyAmount];
}
- (void)snapToAmount:(CGFloat)target {
    if (_expandedHeight <= 0 || fabs(_amount - target) < 0.01) {
        return;
    }
    if (_snapping && _snapTargetExpanded == (target <= 0.01)) {
        return;
    }
    _snapping = YES;
    _snapTargetExpanded = target <= 0.01;
    _amount = target;
    _stack.hidden = NO;
    void (^animations)(void) = ^{
        // Transform/alpha only: hidden is not animatable and would
        // apply instantly, killing the collapse animation. The
        // completion applies the final state incl. hidden.
        self->_stack.transform =
            CGAffineTransformMakeTranslation(0, -target);
        self->_stack.alpha = 1 - [self progress];
        self->_stack.userInteractionEnabled = [self progress] < 0.5;
        self->_stack.accessibilityElementsHidden = [self progress] > 0.5;
    };
    void (^completion)(BOOL) = ^(BOOL finished) {
        if (finished) {
            self->_snapping = NO;
        }
        [self applyAmount];
        if (self->_trackedScrollView) {
            self->_lastOffset = [self offsetOf:self->_trackedScrollView];
        }
    };
    if (@available(iOS 15.0, *)) {
        [UIView animateWithDuration:0.35 delay:0
            usingSpringWithDamping:0.9 initialSpringVelocity:0
            options:UIViewAnimationOptionCurveEaseOut |
                    UIViewAnimationOptionBeginFromCurrentState
            animations:animations completion:completion];
    } else {
        [UIView animateWithDuration:0.35 delay:0
            options:UIViewAnimationOptionCurveEaseOut |
                    UIViewAnimationOptionBeginFromCurrentState
            animations:animations completion:completion];
    }
}
- (void)expandAnimated:(BOOL)animated {
    // A programmatic expand supersedes an armed pull-down restore;
    // leaving it armed would force-expand on the next release even
    // after the user scrolled the header away again.
    _restoreOnRelease = NO;
    if (_trackedScrollView) {
        _lastOffset = [self offsetOf:_trackedScrollView];
    }
    if (animated) {
        [self snapToAmount:0];
    } else {
        [_stack.layer removeAllAnimations];
        _snapping = NO;
        [self setAmount:0];
        [self applyAmount];
    }
}
/// Scroll offset relative to the resting top (0 at top, negative
/// while pulling down). Invariant under contentInset changes.
- (CGFloat)offsetOf:(UIScrollView *)scrollView {
    return scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
}
- (void)handleScrollView:(UIScrollView *)scrollView {
    if (scrollView.hidden) {
        // The off-layout scroll view (table vs collection) still
        // fires scroll events on reload/content-size changes; it
        // must not drive the header. Keep its baseline current so
        // unhiding does not read as a delta.
        if (scrollView == _trackedScrollView) {
            _lastOffset = [self offsetOf:scrollView];
        }
        return;
    }
    CGFloat offset = [self offsetOf:scrollView];
    if (_snapping) {
        if (scrollView.isDragging) {
            // User grabbed mid-snap: cancel and resume from the
            // on-screen (presentation) position.
            CALayer *presentation = _stack.layer.presentationLayer;
            CGFloat shown = presentation
                ? -presentation.affineTransform.ty : _amount;
            [_stack.layer removeAllAnimations];
            _snapping = NO;
            // Grabbing the header mid-snap takes manual control; an
            // armed restore must not override where this drag ends.
            _restoreOnRelease = NO;
            _amount = LCUpdaterCollapseClampedAmount(shown, _expandedHeight);
            [self applyAmount];
        } else {
            _lastOffset = offset;
            return;
        }
    }
    if (scrollView != _trackedScrollView) {
        // Layout switch (table <-> collection): resync baseline so
        // the other scroll view's offset is not read as a delta.
        _trackedScrollView = scrollView;
        _lastOffset = offset;
        if (LCUpdaterCollapseShouldExpandOnLayoutSwitch(offset)) {
            _restoreOnRelease = NO;
            [self snapToAmount:0];
        }
        return;
    }
    if (_expandedHeight <= 0) {
        _lastOffset = offset;
        return;
    }
    // Relative max offset must include the top inset (the header
    // height): contentSize + both insets - bounds. The old formula
    // omitted the top inset, and the maxOffset<=8 guard below it
    // force-expanded on every scroll event whenever content was
    // shorter than the viewport (e.g. Installed with 11 apps) —
    // the pill row could never collapse there. The native
    // search/large-title collapse masked this until it was removed
    // for ghosting. Short content still collapses via overscroll
    // delta; bounce-back must not reverse it (see below).
    CGFloat maxOffset = LCUpdaterCollapseMaxOffset(
        scrollView.contentSize.height, scrollView.adjustedContentInset.top,
        scrollView.adjustedContentInset.bottom, scrollView.bounds.size.height);
    // Only the portion of travel above the resting top counts, so
    // pull-to-refresh overscroll and its bounce-back never move
    // the header.
    CGFloat delta = LCUpdaterCollapseDelta(offset, _lastOffset);
    _lastOffset = offset;
    if (scrollView.isDragging &&
        offset >= LCUpdaterCollapsePullDownRestoreOffset) {
        // Dragged back from the pull-down that armed restore: the
        // gesture was taken back, so release must settle by the
        // normal progress/velocity rules, not force-expand.
        _restoreOnRelease = NO;
    }
    switch (LCUpdaterCollapseScrollActionForOffset(
                offset, delta, maxOffset, scrollView.isDragging)) {
        case LCUpdaterCollapseScrollActionArmRestore:
            // Deliberate pull-down past the top restores the header
            // (the way back when short content left it collapsed).
            // While the finger is down, do not start (and on every
            // scroll event restart) the snap animation — it fights
            // the drag and the header crawls. Arm restore-on-release
            // once; snapScrollView: settles it when the drag ends.
            _restoreOnRelease = YES;
            return;
        case LCUpdaterCollapseScrollActionRestoreNow:
            _restoreOnRelease = NO;
            [self snapToAmount:0];
            return;
        case LCUpdaterCollapseScrollActionIgnoreRebound:
            // Bounce-back from bottom overscroll on short content:
            // not a user scroll-down, do not re-expand.
            return;
        case LCUpdaterCollapseScrollActionApplyDelta:
            [self setAmount:_amount + delta];
            return;
        case LCUpdaterCollapseScrollActionNone:
            return;
    }
}
- (void)snapScrollView:(UIScrollView *)scrollView velocity:(CGPoint)velocity {
    CGFloat offset = [self offsetOf:scrollView];
    CGFloat maxOffset = LCUpdaterCollapseMaxOffset(
        scrollView.contentSize.height, scrollView.adjustedContentInset.top,
        scrollView.adjustedContentInset.bottom, scrollView.bounds.size.height);
    // Resting at the top settles expanded, unless short content
    // was flicked mostly-collapsed (stays collapsed; pull-down
    // past the restore offset brings it back) — the full
    // precedence lives in LCUpdaterCollapsePolicy.
    switch (LCUpdaterCollapseSnapDecisionForState(
                _expandedHeight, [self progress], offset, maxOffset,
                velocity.y, _restoreOnRelease)) {
        case LCUpdaterCollapseSnapDecisionRestoreExpand:
            _restoreOnRelease = NO;
            [self snapToAmount:0];
            return;
        case LCUpdaterCollapseSnapDecisionExpand:
            _restoreOnRelease = NO;
            [self snapToAmount:0];
            return;
        case LCUpdaterCollapseSnapDecisionCollapse:
            _restoreOnRelease = NO;
            [self snapToAmount:_expandedHeight];
            return;
        case LCUpdaterCollapseSnapDecisionNone:
            return;
    }
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                    willDecelerate:(BOOL)decelerate
                         velocity:(CGPoint)velocity {
    if (!decelerate) {
        [self snapScrollView:scrollView velocity:velocity];
    }
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self snapScrollView:scrollView velocity:CGPointZero];
}
@end

static NSString *LCUpdaterHostLocalizedString(NSString *key, NSString *fallback) {
    Class defaults = [NSUserDefaults class];
    SEL selector = NSSelectorFromString(@"lcMainBundle");
    if (![defaults respondsToSelector:selector]) {
        return fallback;
    }
    NSBundle *bundle = ((id (*)(id, SEL))objc_msgSend)(defaults, selector);
    if (![bundle isKindOfClass:[NSBundle class]]) {
        return fallback;
    }
    NSString *title = [bundle localizedStringForKey:key value:fallback table:nil];
    return title.length ? title : fallback;
}

static BOOL LCUpdaterHostTitleMatches(NSString *title, NSString *key, NSString *fallback) {
    if (!title.length) {
        return NO;
    }
    if ([title caseInsensitiveCompare:key] == NSOrderedSame ||
        [title caseInsensitiveCompare:fallback] == NSOrderedSame) {
        return YES;
    }
    NSString *localized = LCUpdaterHostLocalizedString(key, fallback);
    return localized.length > 0 && [title caseInsensitiveCompare:localized] == NSOrderedSame;
}

static BOOL LCUpdaterHostTitleIsAppList(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.appList.myApps", @"My Apps") ||
           LCUpdaterHostTitleMatches(title, @"lc.tabView.apps", @"Apps");
}

static BOOL LCUpdaterHostTitleIsSources(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.tabView.sources", @"Sources");
}

static NSString *LCUpdaterFirstNonEmptyString(NSString *first, NSString *second) {
    return first.length > 0 ? first : second;
}

static UITabBarController *LCUpdaterFindHostTabBarController(UIViewController *controller) {
    if (!controller) {
        return nil;
    }
    if ([controller isKindOfClass:[UITabBarController class]]) {
        return (UITabBarController *)controller;
    }
    for (UIViewController *child in controller.childViewControllers) {
        UITabBarController *found = LCUpdaterFindHostTabBarController(child);
        if (found) {
            return found;
        }
    }
    return nil;
}

static UIViewController *LCUpdaterFindSelectedHostingController(UIViewController *controller,
                                                                 BOOL *outPushedDetail) {
    if (!controller) {
        return nil;
    }
    if ([controller isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)controller).selectedViewController;
        return selected && selected != controller
            ? LCUpdaterFindSelectedHostingController(selected, outPushedDetail)
            : nil;
    }
    if ([controller isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)controller;
        if (nav.viewControllers.count > 1) {
            if (outPushedDetail) {
                *outPushedDetail = YES;
            }
            return nav.topViewController;
        }
        if (nav.viewControllers.count == 0) {
            return nil;
        }
        UIViewController *top = nav.topViewController;
        if (!top || top == controller) {
            return nil;
        }
        return LCUpdaterFindSelectedHostingController(top, outPushedDetail);
    }
    // SwiftUI may host its NavigationView inside a hosting controller rather
    // than making the navigation controller the tab's direct child. Descend
    // into an embedded navigation/tab controller before accepting a hosting
    // controller, so a pushed detail page cannot be mistaken for a root tab.
    for (UIViewController *child in controller.childViewControllers) {
        if ([child isKindOfClass:[UINavigationController class]] ||
            [child isKindOfClass:[UITabBarController class]]) {
            UIViewController *found = LCUpdaterFindSelectedHostingController(child, outPushedDetail);
            if (found) {
                return found;
            }
        }
    }
    if ([NSStringFromClass(controller.class) containsString:@"HostingController"]) {
        return controller;
    }
    for (UIViewController *child in controller.childViewControllers) {
        UIViewController *found = LCUpdaterFindSelectedHostingController(child, outPushedDetail);
        if (found) {
            return found;
        }
    }
    return nil;
}

static BOOL LCUpdaterControllerHasPresentedModal(UIViewController *controller) {
    for (UIViewController *current = controller; current; current = current.parentViewController) {
        if (current.presentedViewController) {
            return YES;
        }
    }
    return NO;
}

static LCUpdaterHostPageKind LCUpdaterClassifyHostPage(UIViewController *hosting,
                                                       UITabBarController *tabs) {
    if (!hosting) {
        return LCUpdaterHostPageKindOther;
    }
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    if (hosting.navigationItem.title.length) {
        [titles addObject:hosting.navigationItem.title];
    }
    for (UIViewController *current = hosting; current; current = current.parentViewController) {
        if ([current isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)current;
            NSString *topTitle = LCUpdaterFirstNonEmptyString(
                nav.navigationBar.topItem.title, nav.topViewController.navigationItem.title);
            if (topTitle.length) {
                [titles addObject:topTitle];
            }
        } else if ([current isKindOfClass:[UITabBarController class]]) {
            break;
        }
    }
    if (hosting.title.length) {
        [titles addObject:hosting.title];
    }
    for (NSString *title in titles) {
        if (LCUpdaterHostTitleIsSources(title)) {
            return LCUpdaterHostPageKindSources;
        }
        if (LCUpdaterHostTitleIsAppList(title)) {
            return LCUpdaterHostPageKindApps;
        }
    }
    if (tabs) {
        // Secondary identification: LiveContainer's SwiftUI TabView tag items.
        NSString *selectedTitle = LCUpdaterFirstNonEmptyString(
            tabs.tabBar.selectedItem.title, tabs.selectedViewController.tabBarItem.title);
        if (LCUpdaterHostTitleIsSources(selectedTitle)) {
            return LCUpdaterHostPageKindSources;
        }
        if (LCUpdaterHostTitleIsAppList(selectedTitle)) {
            return LCUpdaterHostPageKindApps;
        }
    }
    // Compatibility fallback: older LiveContainer builds did not always set
    // a navigation title on the Apps root, and pre-1.5.18 detection treated
    // an untitled hosting root as the Apps page. Only fall back when neither
    // the controller nor the selected tab exposes any title we could use, so
    // titled Sources/Settings/Tweaks pages never land here.
    BOOL hasControllerTitle = NO;
    for (NSString *title in titles) {
        if (title.length > 0) {
            hasControllerTitle = YES;
            break;
        }
    }
    NSString *selectedTabTitle = tabs
        ? LCUpdaterFirstNonEmptyString(
            tabs.tabBar.selectedItem.title, tabs.selectedViewController.tabBarItem.title)
        : nil;
    BOOL canUseUntitledAppsFallback = !tabs || tabs.selectedIndex == 0;
    if (!hasControllerTitle && selectedTabTitle.length == 0 && canUseUntitledAppsFallback) {
        return LCUpdaterHostPageKindApps;
    }
    return LCUpdaterHostPageKindOther;
}

static BOOL LCUpdaterHostHasSourcesTab(UITabBarController *tabs) {
    if (!tabs) {
        return NO;
    }
    for (UITabBarItem *item in tabs.tabBar.items) {
        if (LCUpdaterHostTitleIsSources(item.title)) {
            return YES;
        }
    }
    for (UIViewController *controller in tabs.viewControllers) {
        if (LCUpdaterHostTitleIsSources(controller.tabBarItem.title) ||
            LCUpdaterHostTitleIsSources(controller.navigationItem.title) ||
            LCUpdaterHostTitleIsSources(controller.title)) {
            return YES;
        }
        if ([controller isKindOfClass:[UINavigationController class]]) {
            for (UIViewController *item in ((UINavigationController *)controller).viewControllers) {
                if (LCUpdaterHostTitleIsSources(item.navigationItem.title) ||
                    LCUpdaterHostTitleIsSources(item.title)) {
                    return YES;
                }
            }
        }
        for (UIViewController *child in controller.childViewControllers) {
            if (LCUpdaterHostTitleIsSources(child.navigationItem.title) ||
                LCUpdaterHostTitleIsSources(child.tabBarItem.title)) {
                return YES;
            }
        }
    }
    return NO;
}

static LCUpdaterHostPageKind LCUpdaterCurrentHostPage(UIViewController * _Nullable * _Nullable outHosting,
                                                      UITabBarController * _Nullable * _Nullable outTabs) {
    if (outHosting) { *outHosting = nil; }
    if (outTabs) { *outTabs = nil; }
    if (!LCUpdaterIsHostUI()) {
        return LCUpdaterHostPageKindOther;
    }
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        return LCUpdaterHostPageKindOther;
    }
    UIWindow *host = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController || window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        host = window;
        if (window.isKeyWindow) {
            break;
        }
    }
    if (!host || host.rootViewController.presentedViewController) {
        return LCUpdaterHostPageKindOther;
    }
    UITabBarController *tabs = LCUpdaterFindHostTabBarController(host.rootViewController);
    BOOL pushedDetail = NO;
    UIViewController *hosting = LCUpdaterFindSelectedHostingController(
        tabs ?: host.rootViewController, &pushedDetail);
    if (!tabs && hosting.tabBarController) {
        tabs = hosting.tabBarController;
    }
    if (pushedDetail || !hosting || !hosting.isViewLoaded || !hosting.view.window || hosting.view.hidden ||
        LCUpdaterControllerHasPresentedModal(hosting)) {
        return LCUpdaterHostPageKindOther;
    }
    LCUpdaterHostPageKind kind = LCUpdaterClassifyHostPage(hosting, tabs);
    if (kind != LCUpdaterHostPageKindOther) {
        if (outHosting) { *outHosting = hosting; }
        if (outTabs) { *outTabs = tabs; }
    }
    return kind;
}

static BOOL LCUpdaterFloatingPageAllows(LCUpdaterHostPageKind page, BOOL sourcesAvailable) {
    if (!LCUpdaterFloatingButtonEnabled()) {
        return NO;
    }
    return LCUpdaterFloatingPageShouldShow(LCUpdaterFloatingPageModeGet(), page, sourcesAvailable);
}

static NSString *LCUpdaterFloatingPageModeLabel(LCUpdaterFloatingPageMode mode) {
    if (mode == LCUpdaterFloatingPageModeSourcesOnly) {
        return LCLocalized(@"Sources Only");
    }
    if (mode == LCUpdaterFloatingPageModeBoth) {
        return LCLocalized(@"Apps & Sources");
    }
    return LCLocalized(@"Apps Only");
}

#pragma mark - Helpers

static const void *kLCVersionAssocKey = &kLCVersionAssocKey;

static NSString *LCFormatDate(NSDate *date) {
    if (!date) {
        return nil;
    }
    // Per-call formatter: a cached one would keep the locale from
    // before a language-picker change and mix languages.
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = LCUpdaterUILocale();
    fmt.dateStyle = NSDateFormatterMediumStyle;
    fmt.timeStyle = NSDateFormatterNoStyle;
    return [fmt stringFromDate:date];
}

static NSString *LCFormatSize(NSNumber *size) {
    if (!size) {
        return nil;
    }
    // Manual formatting in the UI language: NSByteCountFormatter has no
    // locale property on this SDK and follows the system locale
    // ("126 字节" in the English UI). Decimal (1000-based) units, as in
    // NSByteCountFormatterCountStyleFile; unit symbols are shared, only
    // the byte word differs ("126 bytes" / "126 字节").
    long long bytes = MAX(size.longLongValue, 0LL);
    if (bytes < 1000) {
        if (LCUpdaterUsesEnglish()) {
            return [NSString stringWithFormat:@"%lld %@", bytes,
                    bytes == 1 ? @"byte" : @"bytes"];
        }
        return [NSString stringWithFormat:@"%lld 字节", bytes];
    }
    static NSString * const units[] = {@"KB", @"MB", @"GB", @"TB", @"PB"};
    double value = (double)bytes;
    NSUInteger unit = 0;
    while (value >= 1000.0 && unit < sizeof(units) / sizeof(units[0])) {
        value /= 1000.0;
        unit++;
    }
    // One decimal below 100 (trimmed when whole: "1.6 MB", "46 KB"),
    // integer at/above 100 ("460 KB"). Promote on rounding overflow
    // (999950 bytes -> "1 MB", not "1000 KB").
    double rounded = value >= 100.0 ? round(value) : round(value * 10.0) / 10.0;
    if (rounded >= 1000.0 && unit < sizeof(units) / sizeof(units[0])) {
        value /= 1000.0;
        unit++;
        rounded = round(value * 10.0) / 10.0;
    }
    if (rounded == floor(rounded)) {
        return [NSString stringWithFormat:@"%.0f %@", rounded, units[unit - 1]];
    }
    return [NSString stringWithFormat:@"%.1f %@", rounded, units[unit - 1]];
}

static NSString *LCFormatSpeed(double bps) {
    if (!(bps > 0)) return nil;
    NSString *size = LCFormatSize(@((long long)llround(bps)));
    return size.length ? [size stringByAppendingString:@"/s"] : nil;
}
static NSString *LCFormatETA(double seconds) {
    if (!(seconds >= 0)) return nil;
    long long s = llround(seconds);
    if (s < 60) return LCLocalizedFormat(@"%lld sec left", s);
    if (s < 3600) return LCLocalizedFormat(@"%lld min left", (s + 59) / 60);
    return LCLocalizedFormat(@"%lld hr %lld min left", s / 3600, (s % 3600 + 59) / 60);
}
static NSString *LCUpdaterSpeedETAText(double bps, double eta) {
    NSString *speed = LCFormatSpeed(bps);
    if (!speed) return nil;
    NSString *etaText = LCFormatETA(eta);
    return etaText.length ? [NSString stringWithFormat:@"%@ · %@", speed, etaText] : speed;
}
static NSString *LCFormatDateTime(NSDate *date) {
    if (!date) { return nil; }
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = LCUpdaterUILocale();
    fmt.dateStyle = NSDateFormatterMediumStyle;
    fmt.timeStyle = NSDateFormatterShortStyle;
    return [fmt stringFromDate:date];
}

/// 1.5.1: exact refresh time with seconds — "11月30日 11:02:33" /
/// "Nov 30, 11:02:33 AM". LCFormatDate (date only) and LCFormatDateTime
/// (hours:minutes, no seconds) stay untouched for release dates.
static NSString *LCFormatRefreshDateTime(NSDate *date) {
    if (!date) { return nil; }
    NSLocale *locale = LCUpdaterUILocale();
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = locale;
    fmt.dateFormat = [NSDateFormatter dateFormatFromTemplate:@"MMM d HH:mm:ss" options:0 locale:locale];
    return [fmt stringFromDate:date];
}

/// 1.5.1: relative elapsed time with minutes and seconds — "25秒前",
/// "3分12秒前", "2小时15分前", "3天前" / "25s ago", "3m 12s ago", ...
static NSString *LCFormatRelativeAgo(NSDate *date) {
    if (!date) { return nil; }
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:date];
    if (elapsed < 0) { elapsed = 0; }
    if (elapsed < 60) {
        return LCLocalizedFormat(@"%lus ago", (unsigned long)elapsed);
    }
    if (elapsed < 3600) {
        NSUInteger minutes = (NSUInteger)(elapsed / 60);
        NSUInteger seconds = (NSUInteger)elapsed % 60;
        return LCLocalizedFormat(@"%lum %lus ago", (unsigned long)minutes, (unsigned long)seconds);
    }
    if (elapsed < 86400) {
        NSUInteger hours = (NSUInteger)(elapsed / 3600);
        NSUInteger minutes = ((NSUInteger)elapsed % 3600) / 60;
        return LCLocalizedFormat(@"%luh %lum ago", (unsigned long)hours, (unsigned long)minutes);
    }
    NSUInteger days = (NSUInteger)(elapsed / 86400);
    return LCLocalizedFormat(@"%lud ago", (unsigned long)days);
}

/// 1.5.1: "11月30日 11:02:33（3分12秒前）" — exact time first, relative second.
static NSString *LCFormatRefreshText(NSDate *date) {
    if (!date) { return nil; }
    NSString *exact = LCFormatRefreshDateTime(date);
    NSString *ago = LCFormatRelativeAgo(date);
    if (exact.length && ago.length) {
        return LCLocalizedFormat(@"%@ (%@)", exact, ago);
    }
    return exact ?: ago;
}

// Haptics: light impact for taps/drag-snaps, notification for completed work.
static void LCUpdaterLightHaptic(void) {
    if (@available(iOS 10.0, *)) {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [gen prepare];
        [gen impactOccurred];
    }
}
static void LCUpdaterNotifyHaptic(BOOL success) {
    if (@available(iOS 10.0, *)) {
        UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
        [gen prepare];
        [gen notificationOccurred:success ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
    }
}

// Release notes often open with a bare language/section label
// ("简体中文", "English", "## Changelog") that says nothing in an
// excerpt or at the top of a preview cell. Skip such leading lines.
static BOOL LCUpdaterNotesLineIsBareLabel(NSString *trimmed) {
    if (trimmed.length == 0) {
        return YES;
    }
    static NSSet<NSString *> *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels = [NSSet setWithArray:@[
            @"简体中文", @"繁體中文", @"繁体中文", @"中文", @"English",
            @"更新日志", @"更新日誌", @"Changelog", @"Change Log",
            @"Release Notes", @"What's New", @"Whats New", @"更新内容"
        ]];
    });
    NSString *bare = trimmed;
    while ([bare hasPrefix:@"#"]) {
        bare = [bare substringFromIndex:1];
    }
    bare = [bare stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    bare = [bare stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@":："]];
    return [labels containsObject:bare];
}

// First line of release notes, for list rows: no newlines, truncated.
static NSString *LCUpdaterFirstLineOfNotes(NSString *notes) {
    BOOL truncated = NO;
    NSString *text = LCUpdaterBoundedTextPrefix(notes, 1024, 80, @"…", &truncated);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) { return nil; }
    for (NSString *line in [text componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if (LCUpdaterNotesLineIsBareLabel(trimmed)) { continue; }
        return trimmed.length ? trimmed : nil;
    }
    return nil;
}

typedef NS_ENUM(NSInteger, LCPillStyle) {
    LCPillStylePrimary = 0,
    LCPillStyleSecondary,
    LCPillStyleNeutral
};

// Fixed sizes (v1.2.1, restored in 1.3.1): action pills are 68x30,
// type badges 54x20, "current" badges 40x20. Do not make these adaptive:
// the fixed column keeps rows aligned and matches the settled design.
static const CGFloat kActionPillWidth = 68.0;
static const CGFloat kActionPillHeight = 30.0;
static const CGFloat kActionPillRadius = 15.0;
static const CGFloat kTypeBadgeWidth = 54.0;
static const CGFloat kTypeBadgeHeight = 20.0;
static const CGFloat kCurrentBadgeWidth = 40.0;
static const CGFloat kCurrentBadgeHeight = 20.0;
static const CGFloat kAppIconSize = 48.0;
static const CGFloat kCellMargin = 16.0;
static const CGFloat kCellPaddingY = 12.0;
// 1.5.0: tighter vertical padding for app rows (LCUpdaterAppCell only);
// other cells keep kCellPaddingY.
static const CGFloat kAppCellPaddingY = 10.0;
static const CGFloat kIconTextGap = 12.0;
static const CGFloat kTextButtonGap = 10.0;
static NSString * const LCUpdaterSnapshotDidRefreshNotification = @"LCUpdaterSnapshotDidRefresh";
static NSString * const LCUpdaterSourcesDidChangeNotification = @"LCUpdaterSourcesDidChange";

// Tweaks tab view controllers (defined below the tab-wiring function;
// declared up here so presentManager can reference them).
@interface LCUpdaterTweakSourceViewController : UITableViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item
                  presetKind:(nullable NSString *)kind
                   presetURL:(nullable NSString *)url
                  presetRepo:(nullable NSString *)repo;
/// Version of the tweak just imported from this source (1.5.14): recorded
/// on save so the first update check compares against it instead of
/// treating the unknown version as an update.
@property (nonatomic, copy, nullable) NSString *presetInstalledVersion;
@property (nonatomic, copy, nullable) void (^onSaved)(void);
/// Called when the editor is dismissed either way (1.5.15): the import
/// flow chains its restart prompt behind this, so cancelling the editor
/// does not swallow the prompt. 1.5.16: also fires when the sheet is
/// dismissed interactively (swipe down), via the presentation controller
/// delegate — that path used to skip every callback.
@property (nonatomic, copy, nullable) void (^onDismissed)(void);
@end

@interface LCUpdaterTweakManageViewController : UITableViewController
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item onChange:(void (^)(void))onChange;
- (void)refreshFromDisk;
@end

static NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source);
static UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item);
@interface LCUpdaterTweaksViewController : UITableViewController <UIDocumentPickerDelegate>
- (instancetype)initWithFolder:(nullable NSString *)relativeFolderPath;
@end

@interface LCUpdaterIgnoredAppsViewController : UITableViewController
@end

@interface LCUpdaterInstalledManageViewController : UITableViewController
- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch * _Nullable)match;
@end

@class LCUpdaterAddSourceViewController;
@class LCUpdaterSourceDetailViewController;

static void LCUpdaterPresentAddSource(UIViewController *host);
static void LCUpdaterCopySourceListToClipboard(UIViewController *host);
static void LCUpdaterImportSourcesFromClipboard(UIViewController *host);
static void LCUpdaterOpenSourceManagement(UITabBarController *tabs);
static void LCUpdaterOpenSourceDetail(UITabBarController *tabs, LCSourceStatus *status);
static LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status);
static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query);
static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query);
static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot *snapshot);
static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot *snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets);
static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus *status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map,
    NSString *key,
    NSString *fallbackName,
    NSURL *sourceURL,
    BOOL isGitHub,
    NSString *gitHubFullName);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForVersion(
    LCSourceVersion *version,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp *app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource *source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForVersionWithCurrentSources(LCSourceVersion *version);
static NSString *LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity *identity);

static UIFont *LCScaledFont(CGFloat size, UIFontWeight weight) {
    UIFont *font = [UIFont systemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:font];
}

static UIFont *LCScaledMono(CGFloat size, UIFontWeight weight) {
    UIFont *font = [UIFont monospacedDigitSystemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:font];
}

static NSAttributedString *LCVersionTransitionText(NSString *from, NSString *to, BOOL emphasizeNew) {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
    UIFont *font = LCScaledMono(13, UIFontWeightMedium);
    if (from.length) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:from attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor secondaryLabelColor]
        }]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  →  " attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor tertiaryLabelColor]
        }]];
    }
    if (to.length) {
        UIColor *color = emphasizeNew ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:to attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: color
        }]];
    }
    return text;
}

// 1.5.3: render Markdown release notes line by line. The 1.5.2 attempt
// fed the whole text to NSAttributedString -initWithMarkdownString:,
// but Apple's parser stores block structure (headings, lists,
// paragraph breaks) as presentationIntent attributes, which UITextView
// and UILabel do NOT render — headings came out at body size, lists
// lost their bullets, and blocks ran together. So block structure is
// handled here (## headings, -/* lists, 1. lists, blank lines) and
// only inline formatting (bold, italic, code, links) goes through the
// parser, with .inlineOnlyPreservingWhitespace so nothing is consumed.
// Returns nil for empty text, so callers fall back to plain text.
// maxFontSize caps heading sizes (the cell preview is 13pt; pass 0
// for no cap on the full page). textColor may be nil.
static NSAttributedString *LCMarkdownAttributedString(NSString *notes, CGFloat maxFontSize, UIColor *textColor) {
    NSString *text = [notes stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedStringMarkdownParsingOptions *options = [[NSAttributedStringMarkdownParsingOptions alloc] init];
    options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    BOOL firstLine = YES;
    BOOL previousBlank = NO;
    NSMutableArray<NSValue *> *headingRanges = [NSMutableArray array];
    for (NSString *rawLine in lines) {
        NSString *line = rawLine;
        NSString *trimmedLine = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        // Preview cells: drop a leading bare language/section label
        // ("简体中文") and collapse runs of blank lines (1.5.21).
        if (firstLine && maxFontSize > 0 &&
            LCUpdaterNotesLineIsBareLabel(trimmedLine)) {
            continue;
        }
        if (trimmedLine.length == 0) {
            // Blank lines never render as empty paragraphs (they caused
            // the huge gaps in expanded notes); paragraphSpacing and
            // heading spacingBefore below provide the separation.
            previousBlank = YES;
            continue;
        }
        BOOL afterBlank = previousBlank;
        previousBlank = NO;
        CGFloat headingSize = 0;
        UIFontTextStyle headingStyle = UIFontTextStyleHeadline;
        BOOL isListItem = NO;
        // Heading: ^#{1,6} + space. Strip the markers, keep the text.
        NSUInteger hashes = 0;
        while (hashes < line.length && [line characterAtIndex:hashes] == '#') { hashes++; }
        if (hashes >= 1 && hashes <= 6 && hashes < line.length && [line characterAtIndex:hashes] == ' ') {
            if (hashes == 1) { headingSize = 17; headingStyle = UIFontTextStyleHeadline; }
            else if (hashes == 2) { headingSize = 16; headingStyle = UIFontTextStyleHeadline; }
            else { headingSize = 15; headingStyle = UIFontTextStyleHeadline; }
            line = [line substringFromIndex:hashes + 1];
        } else if ([line hasPrefix:@"- "] || [line hasPrefix:@"* "]) {
            // Unordered list: literal bullet; wrapped lines align under
            // the text via the paragraph indent below.
            isListItem = YES;
            line = [@"• " stringByAppendingString:[line substringFromIndex:2]];
        } else {
            // Ordered list: ^digits + ". " — keep the number as-is.
            NSUInteger i = 0;
            while (i < line.length && [line characterAtIndex:i] >= '0' && [line characterAtIndex:i] <= '9') { i++; }
            if (i > 0 && i + 1 < line.length && [line characterAtIndex:i] == '.' && [line characterAtIndex:i + 1] == ' ') {
                isListItem = YES;
            }
        }
        // Inline formatting only (bold, italic, code, links).
        NSError *error = nil;
        NSAttributedString *parsed = [[NSAttributedString alloc] initWithMarkdownString:line options:options baseURL:nil error:&error];
        NSMutableAttributedString *lineAttr;
        if (parsed && parsed.length > 0) {
            lineAttr = [parsed mutableCopy];
        } else {
            lineAttr = [[NSMutableAttributedString alloc] initWithString:line];
        }
        if (!firstLine) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
        }
        firstLine = NO;
        NSUInteger lineStart = out.length;
        [out appendAttributedString:lineAttr];
        NSRange lineRange = NSMakeRange(lineStart, out.length - lineStart);
        if (lineRange.length == 0) {
            continue;
        }
        if (headingSize > 0) {
            // Preview: headings one step above body and bold, instead
            // of being capped down to body size (1.5.21).
            CGFloat size = maxFontSize > 0 ? maxFontSize + 1 : headingSize;
            UIFont *headingFont = [[UIFontMetrics metricsForTextStyle:headingStyle] scaledFontForFont:[UIFont systemFontOfSize:size weight:UIFontWeightSemibold]];
            [out addAttribute:NSFontAttributeName value:headingFont range:lineRange];
            [headingRanges addObject:[NSValue valueWithRange:lineRange]];
        } else {
            // Resize each inline run to the preview size, preserving
            // bold/italic/code traits from the Markdown parser; runs
            // without a font get the regular preview font.
            CGFloat bodySize = maxFontSize > 0 ? maxFontSize : 14.0;
            CGFloat target = LCScaledFont(bodySize, UIFontWeightRegular).pointSize;
            NSMutableArray<NSDictionary *> *runs = [NSMutableArray array];
            [out enumerateAttribute:NSFontAttributeName inRange:lineRange options:0
                         usingBlock:^(id value, NSRange range, BOOL *stop) {
                [runs addObject:@{ @"range": [NSValue valueWithRange:range],
                                   @"font": value ?: [NSNull null] }];
            }];
            for (NSDictionary *run in runs) {
                NSRange range = [run[@"range"] rangeValue];
                id value = run[@"font"];
                UIFont *font = nil;
                if ([value isKindOfClass:[UIFont class]]) {
                    font = [UIFont fontWithDescriptor:
                        [((UIFont *)value).fontDescriptor fontDescriptorWithSize:target]
                                                 size:target];
                }
                [out addAttribute:NSFontAttributeName
                            value:font ?: LCScaledFont(bodySize, UIFontWeightRegular)
                            range:range];
            }
        }
        NSMutableParagraphStyle *paragraphStyle = [[NSMutableParagraphStyle alloc] init];
        paragraphStyle.lineSpacing = 3.0;
        paragraphStyle.paragraphSpacing = headingSize > 0 ? 4.0 : 6.0;
        if (headingSize > 0 && afterBlank) {
            paragraphStyle.paragraphSpacingBefore = 12.0;
        }
        if (isListItem) {
            paragraphStyle.firstLineHeadIndent = 0;
            paragraphStyle.headIndent = 16;
        }
        [out addAttribute:NSParagraphStyleAttributeName value:paragraphStyle range:lineRange];
    }
    NSRange full = NSMakeRange(0, out.length);
    if (full.length == 0) {
        return nil;
    }
    // No post-hoc size cap: preview body/heading sizes are set
    // explicitly above (scaled, so Dynamic Type still applies).
    if (textColor) {
        [out addAttribute:NSForegroundColorAttributeName value:textColor range:full];
    }
    for (NSValue *value in headingRanges) {
        [out addAttribute:NSForegroundColorAttributeName
                    value:[UIColor labelColor] range:value.rangeValue];
    }
    return out;
}

static NSAttributedString *LCNotesAttributedString(NSString *notes) {
    // Full notes: the row collapses to 3 lines with Expand, so
    // the text itself must not be pre-truncated (a 480-char cap
    // made expanded/translated notes incomplete). Generous cap
    // only as a safety valve, same as the description section.
    NSString *text = LCUpdaterBoundedTextPrefix(notes, 30000, 20000, @"…", NULL);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedString *parsed = LCMarkdownAttributedString(text, 14.0, [UIColor labelColor]);
    if (parsed) {
        return parsed;
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.lineBreakMode = NSLineBreakByWordWrapping;
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: LCScaledFont(14, UIFontWeightRegular),
        NSForegroundColorAttributeName: [UIColor labelColor],
        NSParagraphStyleAttributeName: style
    }];
}

// 1.5.20: full app description for the version page's 简介 section. Unlike
// release notes (a 480-char preview in 13pt secondary), the description is
// where users read the whole introduction, so it renders untruncated at
// the cell's own 14pt primary styling. The generous cap is only a safety
// valve against pathological source metadata.
static NSAttributedString *LCDescriptionAttributedString(NSString *description) {
    NSString *text = LCUpdaterBoundedTextPrefix(description, 30000, 20000, @"…", NULL);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedString *parsed = LCMarkdownAttributedString(text, 14.0, [UIColor labelColor]);
    if (parsed) {
        return parsed;
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.lineBreakMode = NSLineBreakByWordWrapping;
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: LCScaledFont(14, UIFontWeightRegular),
        NSForegroundColorAttributeName: [UIColor labelColor],
        NSParagraphStyleAttributeName: style
    }];
}

@interface LCUpdaterActionButton : UIButton
@end
@implementation LCUpdaterActionButton
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.alpha = highlighted ? 0.72 : 1.0;
        self.transform = highlighted ? CGAffineTransformMakeScale(0.96, 0.96) : CGAffineTransformIdentity;
    } completion:nil];
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraY = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    CGRect area = CGRectInset(self.bounds, -6.0, -extraY);
    return CGRectContainsPoint(area, point);
}
@end

static void LCStylePillButton(UIButton *button, NSString *title, LCPillStyle style) {
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitle:title forState:UIControlStateHighlighted];
    button.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    // Fixed 68x30 pills (Hui's settled design): one line, shrink-to-fit.
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.layer.cornerRadius = kActionPillRadius;
    button.clipsToBounds = YES;
    if (style == LCPillStylePrimary) {
        button.backgroundColor = [UIColor systemBlueColor];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
    } else if (style == LCPillStyleSecondary) {
        button.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.14];
        [button setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor systemBlueColor] forState:UIControlStateHighlighted];
    } else {
        button.backgroundColor = [UIColor tertiarySystemFillColor];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateHighlighted];
    }
}

static void LCActivateFixedSize(UIView *view, CGFloat width, CGFloat height) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [view.widthAnchor constraintEqualToConstant:width],
        [view.heightAnchor constraintEqualToConstant:height]
    ]];
}

static UIButton *LCMakeSizedPill(NSString *title, LCPillStyle style, CGFloat width, CGFloat height, CGFloat radius) {
    UIButton *button = [LCUpdaterActionButton buttonWithType:UIButtonTypeCustom];
    LCStylePillButton(button, title, style);
    button.layer.cornerRadius = radius;
    // Fixed size; contentEdgeInsets is not used (deprecated in iOS 15).
    LCActivateFixedSize(button, width, height);
    return button;
}

static UIButton *LCMakePillButton(NSString *title, LCPillStyle style) {
    return LCMakeSizedPill(title, style, kActionPillWidth, kActionPillHeight, kActionPillRadius);
}

static UIButton *LCMakeCTAButton(NSString *title) {
    return LCMakeSizedPill(title, LCPillStylePrimary, 132.0, 36.0, 18.0);
}

static UIColor *LCTypeBadgeTint(BOOL github) {
    if (github) {
        return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
                return [UIColor colorWithRed:0.55 green:0.76 blue:0.74 alpha:1.0];
            }
            return [UIColor colorWithRed:0.16 green:0.47 blue:0.50 alpha:1.0];
        }];
    }
    return [UIColor systemIndigoColor];
}

static void LCStyleTypeBadge(UILabel *badge, BOOL github) {
    badge.text = github ? @"GitHub" : @"JSON";
    badge.font = LCScaledFont(11, UIFontWeightSemibold);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontForContentSizeCategory = YES;
    badge.layer.cornerRadius = 6.0;
    badge.clipsToBounds = YES;
    UIColor *tint = LCTypeBadgeTint(github);
    badge.textColor = tint;
    badge.backgroundColor = [tint colorWithAlphaComponent:0.14];
}

static void LCStyleCurrentBadge(UILabel *badge) {
    badge.text = LCLocalized(@"Current");
    badge.font = LCScaledFont(11, UIFontWeightSemibold);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontForContentSizeCategory = YES;
    // Fixed 40x20 badge (settled dimension, do not widen): English
    // "Current"/"Ignored"/"Target"/"Latest" overflow 40pt at 11pt,
    // so shrink the text to fit instead of truncating it.
    badge.numberOfLines = 1;
    badge.adjustsFontSizeToFitWidth = YES;
    badge.minimumScaleFactor = 0.5;
    badge.baselineAdjustment = UIBaselineAdjustmentAlignCenters;
    badge.textColor = [UIColor systemGreenColor];
    badge.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.14];
    badge.layer.cornerRadius = 10.0;
    badge.clipsToBounds = YES;
}

static UIBarButtonItem *LCSymbolBarItem(NSString *symbol, NSString *fallbackTitle, id target, SEL action) {
    UIImage *image = [UIImage systemImageNamed:symbol];
    UIBarButtonItem *item = image
        ? [[UIBarButtonItem alloc] initWithImage:image style:UIBarButtonItemStylePlain target:target action:action]
        : [[UIBarButtonItem alloc] initWithTitle:fallbackTitle style:UIBarButtonItemStylePlain target:target action:action];
    item.accessibilityLabel = fallbackTitle;
    return item;
}

// Alert name lists: cap at 5 lines so a long failure list cannot push
// the buttons off screen under iOS 26's oversized alert buttons.
static NSString *LCUpdaterTruncatedNameList(NSArray<NSString *> *names) {
    if (names.count <= 5) {
        return [names componentsJoinedByString:@"\n"];
    }
    NSMutableArray<NSString *> *lines =
        [[names subarrayWithRange:NSMakeRange(0, 5)] mutableCopy];
    [lines addObject:LCLocalizedFormat(@"More: %lu…", (unsigned long)(names.count - 5))];
    return [lines componentsJoinedByString:@"\n"];
}

static UIImage *LCFallbackAppIcon(void) {
    UIImage *image = [UIImage systemImageNamed:@"app.fill"];
    if (!image) {
        image = [UIImage systemImageNamed:@"square.dashed"];
    }
    return image;
}

static void LCApplyIconBorder(UIImageView *view) {
    view.layer.borderWidth = 0.5;
    view.layer.borderColor = [UIColor separatorColor].CGColor;
}

static UIImageView *LCMakeAppIconView(void) {
    UIImageView *view = [[UIImageView alloc] init];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.layer.cornerRadius = 11.0;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.clipsToBounds = YES;
    view.contentMode = UIViewContentModeScaleAspectFill;
    view.backgroundColor = [UIColor tertiarySystemFillColor];
    LCApplyIconBorder(view);
    return view;
}

static void LCApplyIcon(UIImageView *view, UIImage *icon) {
    if (icon) {
        view.image = icon;
        view.tintColor = nil;
        view.contentMode = UIViewContentModeScaleAspectFill;
        view.backgroundColor = [UIColor tertiarySystemFillColor];
    } else {
        view.image = LCFallbackAppIcon();
        view.tintColor = [UIColor tertiaryLabelColor];
        view.contentMode = UIViewContentModeScaleAspectFit;
        view.backgroundColor = [UIColor tertiarySystemFillColor];
    }
    LCApplyIconBorder(view);
}

#pragma mark - Remote icon cache

@interface LCUpdaterIconLoader : NSObject
+ (instancetype)sharedLoader;
- (void)loadIconURL:(NSURL *)url completion:(void (^)(UIImage * _Nullable image))completion;
@end

@implementation LCUpdaterIconLoader {
    NSCache<NSString *, UIImage *> *_memory;
    NSURLSession *_session;
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, NSMutableArray *> *_pending;
    NSString *_diskDirectory;
}

+ (instancetype)sharedLoader {
    static LCUpdaterIconLoader *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterIconLoader alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _memory = [[NSCache alloc] init];
        _memory.countLimit = 200;
        _pending = [NSMutableDictionary dictionary];
        _queue = dispatch_queue_create("com.lcappupdater.icons", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 15;
        config.timeoutIntervalForResource = 30;
        _session = [NSURLSession sessionWithConfiguration:config];
        NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        NSString *directory = [[caches URLByAppendingPathComponent:@"LCAppUpdater" isDirectory:YES] URLByAppendingPathComponent:@"icons" isDirectory:YES].path;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        _diskDirectory = directory;
    }
    return self;
}

- (NSString *)diskPathForKey:(NSString *)key {
    return [_diskDirectory stringByAppendingPathComponent:[LCSHA256Hex(key) stringByAppendingString:@".img"]];
}

- (void)deliverImage:(UIImage *)image toBlocks:(NSArray *)blocks {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^block)(UIImage *) in blocks) {
            block(image);
        }
    });
}

- (void)resolveURL:(NSURL *)url key:(NSString *)key data:(NSData *)data error:(NSError *)error {
    UIImage *image = nil;
    if (!error && data.length > 0 && data.length <= 5 * 1024 * 1024) {
        image = [UIImage imageWithData:data];
        if (image) {
            [_memory setObject:image forKey:key];
            [data writeToFile:[self diskPathForKey:key] atomically:YES];
        }
    }
    dispatch_async(_queue, ^{
        NSArray *blocks = [self->_pending[key] copy];
        [self->_pending removeObjectForKey:key];
        [self deliverImage:image toBlocks:blocks ?: @[]];
    });
}

- (void)loadIconURL:(NSURL *)url completion:(void (^)(UIImage *))completion {
    if (![url isKindOfClass:[NSURL class]] || url.absoluteString.length == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil);
            });
        }
        return;
    }
    NSString *key = url.absoluteString;
    dispatch_async(_queue, ^{
        UIImage *cached = [self->_memory objectForKey:key];
        if (cached) {
            [self deliverImage:cached toBlocks:completion ? @[completion] : @[]];
            return;
        }
        NSData *diskData = [NSData dataWithContentsOfFile:[self diskPathForKey:key]];
        if (diskData.length) {
            UIImage *diskImage = [UIImage imageWithData:diskData];
            if (diskImage) {
                [self->_memory setObject:diskImage forKey:key];
                [self deliverImage:diskImage toBlocks:completion ? @[completion] : @[]];
                return;
            }
        }
        NSMutableArray *waiters = self->_pending[key];
        if (waiters) {
            if (completion) {
                [waiters addObject:[completion copy]];
            }
            return;
        }
        waiters = [NSMutableArray array];
        if (completion) {
            [waiters addObject:[completion copy]];
        }
        self->_pending[key] = waiters;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.timeoutInterval = 15;
        [request setValue:@"LCAppUpdater/1.0 (LiveContainer; iOS)" forHTTPHeaderField:@"User-Agent"];
        NSURLSessionDataTask *task = [self->_session dataTaskWithRequest:request completionHandler:^(NSData *data, __unused NSURLResponse *response, NSError *error) {
            [self resolveURL:url key:key data:data error:error];
        }];
        [task resume];
    });
}

@end

static void LCDismissAndInstall(UIViewController *from, NSURL *url,
                                NSString *bundleIdentifier,
                                NSString *targetVersion,
                                NSString *targetBuildVersion) {
    if (!url) {
        return;
    }
    UIViewController *modal = from;
    while (modal.presentingViewController) {
        UIViewController *presenter = modal.presentingViewController;
        if (!presenter.presentingViewController) {
            break;
        }
        modal = presenter;
    }
    UIViewController *toDismiss = modal.presentingViewController ? modal : from;
    [[LCUpdaterUI sharedUI] noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                                    targetVersion:targetVersion
                                               targetBuildVersion:targetBuildVersion];
    [toDismiss dismissViewControllerAnimated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LCUpdaterService sharedService] triggerInstallOfURL:url preferURLScheme:YES];
        });
    }];
}

/// Redesigned install-confirmation sheet shared by app installs,
/// tweak updates and plugin self-update: icon + name/source header,
/// old -> new version chips,
/// meta line, notes card, footnote, Cancel/Confirm buttons. Medium
/// detent with grabber. onCancel fires on Cancel tap and on swipe-down
/// dismissal (tweak pin release depends on it); onConfirm fires after
/// dismissal so callers can present progress / hand off.
#pragma mark - First-use onboarding

static NSString * const kOnboardingSeenKey = @"LCAppUpdaterOnboardingSeen";

/// Three steps (add source / link apps / update), skippable, shown
/// once on the first manager presentation. Existing users (bindings,
/// GitHub repos, search history, or a saved layout from a previous
/// version) are marked seen silently instead of being onboarded.
@interface LCUpdaterOnboardingViewController : UIViewController
@property (nonatomic, copy, nullable) void (^onFinish)(BOOL goToSources);
@end

@implementation LCUpdaterOnboardingViewController {
    NSInteger _step;
    UIImageView *_iconView;
    UILabel *_titleLabel;
    UILabel *_bodyLabel;
    UIPageControl *_dots;
    UIButton *_nextButton;
    UIButton *_skipButton;
}

- (NSArray<NSDictionary *> *)steps {
    return @[
        @{@"symbol": @"tray.full.fill",
          @"title": LCLocalized(@"Add Source"),
          @"body": LCLocalized(@"In Sources, add a JSON source or GitHub repository, or pick a recommended source.")},
        @{@"symbol": @"link",
          @"title": LCLocalized(@"Link Your Apps"),
          @"body": LCLocalized(@"Apps that don't match automatically can be linked in Installed, or with Auto-Link.")},
        @{@"symbol": @"arrow.down.circle.fill",
          @"title": LCLocalized(@"Update in One Tap"),
          @"body": LCLocalized(@"Tap Update to download first, then confirm before installing.")},
    ];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.modalInPresentation = NO;

    _skipButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _skipButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_skipButton setTitle:LCLocalized(@"Skip") forState:UIControlStateNormal];
    _skipButton.titleLabel.font = LCScaledFont(16, UIFontWeightRegular);
    _skipButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [_skipButton addTarget:self action:@selector(skipTapped)
          forControlEvents:UIControlEventTouchUpInside];

    UIView *iconCircle = [[UIView alloc] init];
    iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
    iconCircle.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    iconCircle.layer.cornerRadius = 44;
    iconCircle.layer.cornerCurve = kCACornerCurveContinuous;
    _iconView = [[UIImageView alloc] init];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.tintColor = [UIColor systemBlueColor];
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    [iconCircle addSubview:_iconView];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = LCScaledFont(24, UIFontWeightBold);
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.numberOfLines = 0;

    _bodyLabel = [[UILabel alloc] init];
    _bodyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _bodyLabel.font = LCScaledFont(16, UIFontWeightRegular);
    _bodyLabel.adjustsFontForContentSizeCategory = YES;
    _bodyLabel.textColor = [UIColor secondaryLabelColor];
    _bodyLabel.textAlignment = NSTextAlignmentCenter;
    _bodyLabel.numberOfLines = 0;

    _dots = [[UIPageControl alloc] init];
    _dots.translatesAutoresizingMaskIntoConstraints = NO;
    _dots.numberOfPages = (NSInteger)[self steps].count;
    _dots.currentPageIndicatorTintColor = [UIColor systemBlueColor];
    _dots.pageIndicatorTintColor = [UIColor tertiaryLabelColor];
    _dots.userInteractionEnabled = NO;

    _nextButton = [LCUpdaterActionButton buttonWithType:UIButtonTypeCustom];
    _nextButton.translatesAutoresizingMaskIntoConstraints = NO;
    _nextButton.backgroundColor = [UIColor systemBlueColor];
    [_nextButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _nextButton.titleLabel.font = LCScaledFont(17, UIFontWeightSemibold);
    _nextButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    _nextButton.layer.cornerRadius = 14;
    _nextButton.layer.cornerCurve = kCACornerCurveContinuous;
    [_nextButton addTarget:self action:@selector(nextTapped)
          forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:
        @[iconCircle, _titleLabel, _bodyLabel]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 18;

    [self.view addSubview:_skipButton];
    [self.view addSubview:stack];
    [self.view addSubview:_dots];
    [self.view addSubview:_nextButton];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_skipButton.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_skipButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [_skipButton.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [iconCircle.widthAnchor constraintEqualToConstant:88],
        [iconCircle.heightAnchor constraintEqualToConstant:88],
        [_iconView.centerXAnchor constraintEqualToAnchor:iconCircle.centerXAnchor],
        [_iconView.centerYAnchor constraintEqualToAnchor:iconCircle.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:44],
        [_iconView.heightAnchor constraintEqualToConstant:44],
        [_bodyLabel.widthAnchor constraintLessThanOrEqualToConstant:320],
        [stack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-40],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:32],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-32],
        [stack.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_dots.bottomAnchor constraintEqualToAnchor:_nextButton.topAnchor constant:-20],
        [_dots.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_nextButton.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [_nextButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [_nextButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-24],
        [_nextButton.heightAnchor constraintGreaterThanOrEqualToConstant:50],
    ]];

    UISwipeGestureRecognizer *left = [[UISwipeGestureRecognizer alloc]
        initWithTarget:self action:@selector(nextTapped)];
    left.direction = UISwipeGestureRecognizerDirectionLeft;
    [self.view addGestureRecognizer:left];
    UISwipeGestureRecognizer *right = [[UISwipeGestureRecognizer alloc]
        initWithTarget:self action:@selector(backTapped)];
    right.direction = UISwipeGestureRecognizerDirectionRight;
    [self.view addGestureRecognizer:right];

    [self showStep:0 animated:NO];
}

- (void)showStep:(NSInteger)step animated:(BOOL)animated {
    _step = step;
    NSDictionary *info = [self steps][(NSUInteger)step];
    void (^apply)(void) = ^{
        self->_iconView.image = [UIImage systemImageNamed:info[@"symbol"]];
        self->_titleLabel.text = info[@"title"];
        self->_bodyLabel.text = info[@"body"];
        self->_dots.currentPage = step;
        BOOL last = step == (NSInteger)[self steps].count - 1;
        [self->_nextButton setTitle:LCLocalized(last ? @"Get Started" : @"Next")
                           forState:UIControlStateNormal];
        self->_skipButton.hidden = last;
        self.view.accessibilityLabel = LCLocalizedFormat(@"Step %lu of %lu",
            (unsigned long)(step + 1), (unsigned long)[self steps].count);
    };
    if (animated) {
        [UIView transitionWithView:self.view duration:0.25
                           options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:apply completion:nil];
    } else {
        apply();
    }
}

- (void)nextTapped {
    if (_step >= (NSInteger)[self steps].count - 1) {
        void (^finish)(BOOL) = self.onFinish;
        [self dismissViewControllerAnimated:YES completion:^{
            if (finish) { finish(YES); }
        }];
        return;
    }
    [self showStep:_step + 1 animated:YES];
}

- (void)backTapped {
    if (_step > 0) {
        [self showStep:_step - 1 animated:YES];
    }
}

- (void)skipTapped {
    void (^finish)(BOOL) = self.onFinish;
    [self dismissViewControllerAnimated:YES completion:^{
        if (finish) { finish(NO); }
    }];
}
@end

static NSAttributedString *LCUpdaterConfirmNotesText(NSString *rawNotes);
@interface LCUpdaterConfirmInstallViewController : UIViewController <UIAdaptivePresentationControllerDelegate>
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *fromVersion;
@property (nonatomic, copy, nullable) NSString *toVersion;
@property (nonatomic, copy, nullable) NSString *metaLine;
@property (nonatomic, copy, nullable) NSString *ipaInfoLine;
@property (nonatomic, assign) BOOL ipaInfoWarning;
@property (nonatomic, strong, nullable) NSAttributedString *notesText;
/// Raw (untranslated) notes behind notesText; when set, the sheet
/// auto-translates them like detail/full-notes do (key configured +
/// language differs), replacing the excerpt in place.
@property (nonatomic, copy, nullable) NSString *notesRawText;
@property (nonatomic, copy, nullable) NSString *footnote;
@property (nonatomic, copy) NSString *confirmTitle;
@property (nonatomic, strong, nullable) UIImage *iconImage;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, copy, nullable) NSString *placeholderSymbol;
@property (nonatomic, copy, nullable) void (^onConfirm)(void);
@property (nonatomic, copy, nullable) void (^onCancel)(void);
/// Presentation never happened (host busy / failed): resolve as a
/// cancel exactly once, clearing the handlers before onCancel runs so
/// a re-entrant presentation attempt cannot fire it a second time.
- (void)resolveAsCancelledWithoutPresentation;
@end

@implementation LCUpdaterConfirmInstallViewController {
    BOOL _resolved;
    UITextView *_notesView;
    NSLayoutConstraint *_notesHeight;
}
- (void)autoTranslateNotesIfNeeded {
    NSString *raw = self.notesRawText;
    NSString *language = LCUpdaterUsesEnglish()
        ? @"English" : @"Simplified Chinese";
    if (!raw.length || !LCUpdaterTranslationAPIKeyRead() ||
        !LCUpdaterTextNeedsTranslation(raw, language)) {
        return;
    }
    // Translate the full raw notes: the translation layer caches by
    // text, so notes already auto-translated on the detail page hit
    // the cache instantly; the excerpt renderer caps display anyway.
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslateText(raw, language,
        ^(NSString *result, NSString *error) {
        LCUpdaterConfirmInstallViewController *sheet = weakSelf;
        if (!sheet || !result.length || sheet->_resolved) {
            return; // failure keeps the original excerpt, silently
        }
        NSAttributedString *rendered = LCUpdaterConfirmNotesText(result);
        if (rendered.length) {
            sheet->_notesView.attributedText = rendered;
            [sheet.view setNeedsLayout];
        }
    });
}
- (UIView *)versionChip:(NSString *)text highlighted:(BOOL)highlighted {
    UIView *chip = [[UIView alloc] init];
    chip.translatesAutoresizingMaskIntoConstraints = NO;
    chip.backgroundColor = highlighted
        ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.14]
        : [UIColor tertiarySystemFillColor];
    chip.layer.cornerRadius = 14;
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = LCScaledMono(13, UIFontWeightSemibold);
    label.textColor = highlighted ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.8;
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                           forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentHuggingPriority:UILayoutPriorityDefaultLow
                             forAxis:UILayoutConstraintAxisHorizontal];
    label.adjustsFontForContentSizeCategory = YES;
    label.text = text;
    [chip addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:12],
        [label.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-12],
        [label.topAnchor constraintEqualToAnchor:chip.topAnchor constant:6],
        [label.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-6],
        [chip.heightAnchor constraintGreaterThanOrEqualToConstant:28]
    ]];
    chip.isAccessibilityElement = YES;
    chip.accessibilityLabel = text;
    return chip;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.presentationController.delegate = self;

    UIImageView *icon = LCMakeAppIconView();
    icon.layer.cornerRadius = 12;
    if (self.iconImage) {
        // Real icon (e.g. tweak symbol image) wins over placeholder.
        LCApplyIcon(icon, self.iconImage);
    } else if (self.placeholderSymbol.length) {
        icon.image = [UIImage systemImageNamed:self.placeholderSymbol
                             withConfiguration:[UIImageSymbolConfiguration
                                 configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
        icon.tintColor = [UIColor systemBlueColor];
        icon.contentMode = UIViewContentModeCenter;
        icon.backgroundColor = [UIColor tertiarySystemFillColor];
        LCApplyIconBorder(icon);
    } else {
        LCApplyIcon(icon, nil);
        if (self.iconURL.absoluteString.length) {
            __weak UIImageView *weakIcon = icon;
            [[LCUpdaterIconLoader sharedLoader] loadIconURL:self.iconURL
                                                 completion:^(UIImage *image) {
                if (image) {
                    LCApplyIcon(weakIcon, image);
                }
            }];
        }
    }
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(17, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = self.appName;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *subtitle = [[UILabel alloc] init];
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    subtitle.font = LCScaledFont(13, UIFontWeightRegular);
    subtitle.textColor = [UIColor secondaryLabelColor];
    subtitle.numberOfLines = 1;
    subtitle.lineBreakMode = NSLineBreakByTruncatingTail;
    subtitle.adjustsFontForContentSizeCategory = YES;
    subtitle.text = self.subtitle;
    subtitle.hidden = self.subtitle.length == 0;
    UIStackView *titleStack = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle]];
    titleStack.axis = UILayoutConstraintAxisVertical;
    titleStack.spacing = 2;
    titleStack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:icon];
    [header addSubview:titleStack];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:header.topAnchor],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:header.bottomAnchor],
        [titleStack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [titleStack.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [titleStack.topAnchor constraintEqualToAnchor:header.topAnchor],
        [titleStack.bottomAnchor constraintEqualToAnchor:header.bottomAnchor],
        [header.heightAnchor constraintGreaterThanOrEqualToConstant:48]
    ]];

    NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObject:header];
    if (self.toVersion.length || self.fromVersion.length) {
        NSMutableArray<UIView *> *chipViews = [NSMutableArray array];
        if (self.fromVersion.length) {
            [chipViews addObject:[self versionChip:self.fromVersion highlighted:NO]];
            UIImageView *arrow = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"arrow.right"
                        withConfiguration:[UIImageSymbolConfiguration
                            configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
            arrow.tintColor = [UIColor tertiaryLabelColor];
            arrow.contentMode = UIViewContentModeScaleAspectFit;
            arrow.translatesAutoresizingMaskIntoConstraints = NO;
            [arrow.widthAnchor constraintEqualToConstant:16].active = YES;
            [chipViews addObject:arrow];
        }
        if (self.toVersion.length) {
            [chipViews addObject:[self versionChip:self.toVersion highlighted:YES]];
        }
        UIStackView *chips = [[UIStackView alloc] initWithArrangedSubviews:chipViews];
        chips.axis = UILayoutConstraintAxisHorizontal;
        chips.spacing = 8;
        chips.alignment = UIStackViewAlignmentCenter;
        chips.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *chipRow = [[UIView alloc] init];
        chipRow.translatesAutoresizingMaskIntoConstraints = NO;
        [chipRow addSubview:chips];
        NSMutableArray<NSLayoutConstraint *> *chipConstraints = [NSMutableArray arrayWithArray:@[
            [chips.leadingAnchor constraintEqualToAnchor:chipRow.leadingAnchor],
            [chips.topAnchor constraintEqualToAnchor:chipRow.topAnchor],
            [chips.bottomAnchor constraintEqualToAnchor:chipRow.bottomAnchor]
        ]];
        if (self.metaLine.length) {
            UILabel *meta = [[UILabel alloc] init];
            meta.translatesAutoresizingMaskIntoConstraints = NO;
            meta.font = LCScaledFont(13, UIFontWeightRegular);
            meta.textColor = [UIColor secondaryLabelColor];
            meta.numberOfLines = 1;
            meta.lineBreakMode = NSLineBreakByTruncatingTail;
            meta.adjustsFontForContentSizeCategory = YES;
            meta.text = self.metaLine;
            [meta setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
            [meta setContentHuggingPriority:UILayoutPriorityRequired
                                    forAxis:UILayoutConstraintAxisHorizontal];
            [chipRow addSubview:meta];
            [chipConstraints addObjectsFromArray:@[
                [meta.leadingAnchor constraintGreaterThanOrEqualToAnchor:chips.trailingAnchor constant:12],
                [meta.trailingAnchor constraintEqualToAnchor:chipRow.trailingAnchor],
                [meta.centerYAnchor constraintEqualToAnchor:chipRow.centerYAnchor]
            ]];
        } else {
            [chipConstraints addObject:
                [chips.trailingAnchor constraintLessThanOrEqualToAnchor:chipRow.trailingAnchor]];
        }
        for (UIView *chipView in chipViews) {
            if (!self.metaLine.length) break;
            if ([chipView isKindOfClass:[UIImageView class]]) continue;
            [chipConstraints addObject:
                [chipView.widthAnchor constraintLessThanOrEqualToAnchor:chipRow.widthAnchor
                                                              multiplier:0.38]];
        }
        [chips setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                               forAxis:UILayoutConstraintAxisHorizontal];
        [NSLayoutConstraint activateConstraints:chipConstraints];
        [rows addObject:chipRow];
    } else if (self.metaLine.length) {
        UILabel *meta = [[UILabel alloc] init];
        meta.translatesAutoresizingMaskIntoConstraints = NO;
        meta.font = LCScaledFont(13, UIFontWeightRegular);
        meta.textColor = [UIColor secondaryLabelColor];
        meta.numberOfLines = 0;
        meta.adjustsFontForContentSizeCategory = YES;
        meta.text = self.metaLine;
        [rows addObject:meta];
    }
    if (self.ipaInfoLine.length) {
        UILabel *info = [[UILabel alloc] init];
        info.translatesAutoresizingMaskIntoConstraints = NO;
        info.font = LCScaledFont(12, UIFontWeightRegular);
        info.textColor = self.ipaInfoWarning ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
        info.numberOfLines = 0;
        info.adjustsFontForContentSizeCategory = YES;
        info.text = self.ipaInfoLine;
        [rows addObject:info];
    }
    UITextView *notes = nil;
    if (self.notesText.length) {
        notes = [[UITextView alloc] init];
        notes.translatesAutoresizingMaskIntoConstraints = NO;
        notes.editable = NO;
        notes.selectable = YES;
        notes.backgroundColor = [UIColor secondarySystemBackgroundColor];
        notes.layer.cornerRadius = 14;
        notes.layer.cornerCurve = kCACornerCurveContinuous;
        notes.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
        notes.attributedText = self.notesText;
        notes.accessibilityLabel = LCLocalized(@"Release Notes");
        _notesView = notes;
        [rows addObject:notes];
        [self autoTranslateNotesIfNeeded];
    }
    if (self.footnote.length) {
        UILabel *footnote = [[UILabel alloc] init];
        footnote.translatesAutoresizingMaskIntoConstraints = NO;
        footnote.font = LCScaledFont(12, UIFontWeightRegular);
        footnote.textColor = [UIColor secondaryLabelColor];
        footnote.numberOfLines = 0;
        footnote.adjustsFontForContentSizeCategory = YES;
        footnote.text = self.footnote;
        [rows addObject:footnote];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    // Only the notes card may stretch if the detent is taller than the
    // content; every other row hugs its intrinsic height (the header
    // stretching was the huge empty gap in beta.6).
    for (UIView *row in rows) {
        [row setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisVertical];
    }
    if (_notesView) {
        [_notesView setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisVertical];
        [_notesView setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisVertical];
    }
    [self.view addSubview:stack];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *cancelConfig = [UIButtonConfiguration grayButtonConfiguration];
    cancelConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cancelConfig.background.cornerRadius = 14;
    cancelConfig.title = LCLocalized(@"Cancel");
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(@"Cancel");
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *confirm = [UIButton buttonWithType:UIButtonTypeSystem];
    confirm.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *confirmConfig = [UIButtonConfiguration filledButtonConfiguration];
    confirmConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    confirmConfig.background.cornerRadius = 14;
    confirmConfig.title = self.confirmTitle;
    confirm.configuration = confirmConfig;
    confirm.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    confirm.accessibilityLabel = self.confirmTitle;
    [confirm addTarget:self action:@selector(confirmTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[cancel, confirm]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 12;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:buttons];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [buttons.heightAnchor constraintEqualToConstant:50],
        [stack.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-14]
    ]];
    if (notes) {
        _notesHeight = [notes.heightAnchor constraintEqualToConstant:64];
        // Yield when the detent is capped below the content height
        // (large Dynamic Type / short screen): the notes card shrinks
        // and scrolls instead of pushing the buttons off-sheet or
        // breaking the stack constraints.
        _notesHeight.priority = UILayoutPriorityRequired - 1;
        [constraints addObject:_notesHeight];
    }
    [NSLayoutConstraint activateConstraints:constraints];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) {
        return;
    }
    if (_notesView && _notesHeight) {
        CGFloat fitting = [_notesView sizeThatFits:
            CGSizeMake(width - 40, CGFLOAT_MAX)].height;
        CGFloat height = MIN(MAX(ceil(fitting), 44), 180);
        _notesView.scrollEnabled = fitting > height + 1 ||
            CGRectGetHeight(_notesView.bounds) < height - 1;
        if (fabs(_notesHeight.constant - height) > 0.5) {
            _notesHeight.constant = height;
            [self.view layoutIfNeeded];
        }
    }
    CGSize fitting = [self.view systemLayoutSizeFittingSize:
        CGSizeMake(width, UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    // +12 for the grabber/safe-area the unpresented view doesn't have.
    CGFloat total = ceil(fitting.height) + 12;
    if (fabs(self.preferredContentSize.height - total) > 1) {
        self.preferredContentSize = CGSizeMake(width, total);
        // Rotation / Dynamic Type while presented: the custom detent
        // resolver reads preferredContentSize, but UIKit only
        // re-resolves when told the detents changed.
        if (@available(iOS 16.0, *)) {
            [self.sheetPresentationController invalidateDetents];
        }
    }
}
- (void)resolveWithConfirm:(BOOL)confirm {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = confirm ? self.onConfirm : self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (confirm) {
        LCUpdaterLightHaptic();
    }
    // Dismiss first: callers present download progress / hand off to
    // LiveContainer from the host once confirmation returns.
    [self dismissViewControllerAnimated:YES completion:^{
        if (block) { block(); }
    }];
}
- (void)cancelTapped {
    [self resolveWithConfirm:NO];
}
- (void)confirmTapped {
    [self resolveWithConfirm:YES];
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    // Swipe-down counts as cancel (e.g. tweak pin release).
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (block) { block(); }
}
- (void)resolveAsCancelledWithoutPresentation {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (block) { block(); }
}
@end

/// Notes excerpt for the confirm sheet: drop leading bare labels
/// ("简体中文" heading), cap at 14pt. Nil when nothing meaningful.
static NSAttributedString *LCUpdaterConfirmNotesText(NSString *rawNotes) {
    NSString *notes = LCUpdaterBoundedTextPrefix(rawNotes, 8192, 2000, @"…", NULL);
    if (notes.length == 0) {
        return nil;
    }
    NSMutableArray<NSString *> *keptLines = [NSMutableArray array];
    for (NSString *line in [notes componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if (keptLines.count == 0 && LCUpdaterNotesLineIsBareLabel(trimmed)) {
            continue;
        }
        [keptLines addObject:line];
    }
    notes = [keptLines componentsJoinedByString:@"\n"];
    NSAttributedString *rendered =
        LCMarkdownAttributedString(notes, 14.0, [UIColor labelColor]);
    return rendered.length > 3 ? rendered : nil;
}

static void LCUpdaterPresentConfirmSheetAttempt(UIViewController *host,
                                                LCUpdaterConfirmInstallViewController *sheet,
                                                NSUInteger attempt) {
    if (!sheet) {
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    // A confirm sheet is already up (double-tap): never stack a
    // second one; resolve this one as cancelled so its pin releases.
    if ([presenter isKindOfClass:[LCUpdaterConfirmInstallViewController class]]) {
        [sheet resolveAsCancelledWithoutPresentation];
        return;
    }
    if (!presenter || [presenter isKindOfClass:[UIAlertController class]] ||
        presenter.presentedViewController) {
        // Another modal is up. If it is already dismissing (waiting
        // alert / previous sheet), retry briefly instead of silently
        // cancelling a confirmation the user asked for; a modal that
        // is staying up resolves as cancel (pin release depends on it).
        BOOL dismissing = host.presentedViewController.isBeingDismissed ||
            presenter.presentedViewController.isBeingDismissed ||
            presenter.isBeingDismissed;
        // An alert on top (user opened one after cancelling the
        // download/waiting card) is not dismissing yet: wait for it
        // instead of resolving the confirmation as cancelled and
        // losing the install step. ~10s cap, then cancel as before.
        if ((dismissing ||
             [presenter isKindOfClass:[UIAlertController class]]) &&
            attempt < 100) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentConfirmSheetAttempt(host, sheet, attempt + 1);
            });
            return;
        }
        LCUpdaterLog(@"Confirm sheet not presented (host busy): %@", sheet.appName);
        [sheet resolveAsCancelledWithoutPresentation];
        return;
    }
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    // Content-sized sheet: measure at presenter width, then a custom
    // detent of exactly that height (capped by the system maximum).
    // The resolver reads the live preferredContentSize so rotation /
    // Dynamic Type re-measurement (invalidateDetents in
    // viewDidLayoutSubviews) actually moves the sheet.
    CGFloat width = CGRectGetWidth(presenter.view.bounds);
    if (width > 0) {
        sheet.view.frame = CGRectMake(0, 0, width, 600);
        [sheet.view layoutIfNeeded];
    }
    if (sheet.sheetPresentationController) {
        __weak LCUpdaterConfirmInstallViewController *weakSheet = sheet;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationControllerDetent *detent =
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterConfirmFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height = weakSheet.preferredContentSize.height;
                        if (height <= 0) {
                            return context.maximumDetentValue * 0.5;
                        }
                        return MIN(height, context.maximumDetentValue);
                    }];
            sheet.sheetPresentationController.detents = @[detent];
        } else {
            sheet.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        sheet.sheetPresentationController.prefersGrabberVisible = YES;
        sheet.sheetPresentationController.preferredCornerRadius = 28;
        LCUpdaterApplySolidSheetBackground(sheet);
    }
    __weak UIViewController *weakPresenter = presenter;
    [presenter presentViewController:sheet animated:YES completion:^{
        if (weakPresenter.presentedViewController != sheet) {
            [sheet resolveAsCancelledWithoutPresentation];
        }
    }];
}
static void LCUpdaterPresentConfirmSheet(UIViewController *host,
                                         LCUpdaterConfirmInstallViewController *sheet) {
    LCUpdaterPresentConfirmSheetAttempt(host, sheet, 0);
}

// Pre-install confirmation for apps: name/source header, version
// chips, size/date meta, notes excerpt. Nothing installs without
// this tap; the handoff itself is unchanged.
static void LCUpdaterConfirmInstall(UIViewController *host,
                                    NSString *appName,
                                    NSString *fromVersion,
                                    NSString *toVersion,
                                    LCSourceVersion *version,
                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
                                    NSString *confirmTitle,
                                    NSURL * _Nullable iconURL,
                                    UIImage * _Nullable iconImage,
                                    NSString * _Nullable ipaPath,
                                    NSString * _Nullable expectedBundleIdentifier,
                                    void (^onConfirm)(void)) {
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(version.size);
    if (size.length) { [meta addObject:size]; }
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) { [meta addObject:date]; }
    LCUpdaterConfirmInstallViewController *sheet =
        [[LCUpdaterConfirmInstallViewController alloc] init];
    sheet.appName = appName.length ? appName : LCLocalized(@"Install App");
    sheet.subtitle = sourceIdentity.wideDisplayName.length
        ? LCUpdaterWideSourceLabel(sourceIdentity) : nil;
    sheet.fromVersion = fromVersion.length ? fromVersion : nil;
    sheet.toVersion = toVersion.length ? toVersion : @"?";
    sheet.metaLine = meta.count ? [meta componentsJoinedByString:@" · "] : nil;
    sheet.notesText = version ? LCUpdaterConfirmNotesText(version.localizedDescription) : nil;
    sheet.notesRawText = version.localizedDescription;
    sheet.footnote = LCLocalized(@"Download complete. Confirm to hand off to LiveContainer; the result is up to LiveContainer. Cancel to keep it in Settings > Download Manager.");
    sheet.confirmTitle = confirmTitle.length ? confirmTitle : LCLocalized(@"Update");
    sheet.iconURL = iconURL;
    sheet.iconImage = iconImage;
    sheet.onConfirm = onConfirm;
    if (!ipaPath.length) {
        LCUpdaterPresentConfirmSheet(host, sheet);
        return;
    }
    // Pre-install IPA info: parse the actual package (bounded, off
    // main) so bundle/version/size shown are the file's, not only
    // what the source declared; flag mismatches.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterIPAInfo *info = LCUpdaterReadIPAInfo(ipaPath);
        dispatch_async(dispatch_get_main_queue(), ^{
            {
                NSMutableArray<NSString *> *lines = [NSMutableArray array];
                BOOL warning = NO;
                if (!info || (expectedBundleIdentifier.length && !info.bundleIdentifier.length) ||
                    (toVersion.length && !info.version.length)) {
                    warning = YES;
                    [lines addObject:LCLocalized(@"Warning: could not verify this IPA against the source listing.")];
                }
                if (info) {
                if (info.bundleIdentifier.length) {
                    [lines addObject:LCLocalizedFormat(@"Bundle ID: %@", info.bundleIdentifier)];
                }
                NSMutableArray<NSString *> *ver = [NSMutableArray array];
                if (info.version.length) { [ver addObject:info.version]; }
                if (info.buildVersion.length && ![info.buildVersion isEqualToString:info.version]) {
                    [ver addObject:[NSString stringWithFormat:@"(%@)", info.buildVersion]];
                }
                NSString *size = LCFormatSize(@(info.fileSize));
                if (size.length) { [ver addObject:size]; }
                if (info.minimumOSVersion.length) {
                    [ver addObject:LCLocalizedFormat(@"iOS %@+", info.minimumOSVersion)];
                }
                if (ver.count) {
                    [lines addObject:LCLocalizedFormat(@"IPA: %@", [ver componentsJoinedByString:@" · "])];
                }
                if (expectedBundleIdentifier.length && info.bundleIdentifier.length &&
                    ![info.bundleIdentifier.lowercaseString isEqualToString:expectedBundleIdentifier.lowercaseString]) {
                    warning = YES;
                    [lines addObject:LCLocalized(@"Warning: bundle ID differs from the source listing.")];
                }
                NSString *declared = toVersion;
                if ([declared hasPrefix:@"v"] || [declared hasPrefix:@"V"]) declared = [declared substringFromIndex:1];
                if (declared.length && info.version.length &&
                    ![info.version isEqualToString:declared] &&
                    ![info.buildVersion isEqualToString:declared]) {
                    warning = YES;
                    [lines addObject:LCLocalizedFormat(@"Warning: IPA version %@ differs from the source listing %@.", info.version, toVersion)];
                }
                }
                sheet.ipaInfoLine = [lines componentsJoinedByString:@"\n"];
                sheet.ipaInfoWarning = warning;
            }
            LCUpdaterPresentConfirmSheet(host, sheet);
        });
    });
}

static void LCUpdaterDownloadThenInstall(UIViewController *host,
                                         NSString *appName,
                                         NSString *fromVersion,
                                         NSString *toVersion,
                                         LCSourceVersion *version,
                                         NSString *bundleIdentifier,
                                         NSString *confirmTitle);
static void LCUpdaterDownloadThenInstallWithOptions(
    UIViewController *host, NSString *appName, NSString *fromVersion,
    NSString *toVersion, LCSourceVersion *version,
    NSString *bundleIdentifier, NSString *confirmTitle,
    LCUpdaterSourceDisplayIdentity *sourceIdentity,
    NSURL * _Nullable iconURL, UIImage * _Nullable iconImage,
    BOOL requiresConfirmation);
static void LCUpdaterDownloadThenInstallWithSourceIdentity(
    UIViewController *host,
    NSString *appName,
    NSString *fromVersion,
    NSString *toVersion,
    LCSourceVersion *version,
    NSString *bundleIdentifier,
    NSString *confirmTitle,
    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
    NSURL * _Nullable iconURL, UIImage * _Nullable iconImage);

// 1.5.17: download-then-install. Every install entry point (Updates row,
// Versions page, Installed Manage) goes through here instead of handing
// the remote URL straight to LiveContainer:
// - the exact version is already archived -> confirm as before, install
//   from the archive file (no network, no re-download);
// - otherwise -> confirm as before, then download with a progress alert
//   (percent, pause, cancel) and hand the local file to the same
//   LCDismissAndInstall handoff once it lands. The file URL is built by
//   NSURLComponents queryItems in triggerInstallOfURL:, which
//   percent-encodes the path (spaces, &, #) and LiveContainer decodes it
//   — a hand-built query string would not survive the round-trip.
/// Archive version string for a source version: "version" plus the
/// build number when present ("8.0.60 (123)"). displayVersion also
/// appends the asset name, which would leak into file names
/// ("WeChat_8.0.60_WeChat_8.0.60.ipa.ipa", N4) — never use it for
/// archive names or lookups.
static NSString *LCUpdaterArchiveVersionForSourceVersion(LCSourceVersion *version) {
    if (!version) {
        return @"";
    }
    if (version.buildVersion.length) {
        return [NSString stringWithFormat:@"%@ (%@)", version.version ?: @"", version.buildVersion];
    }
    return version.version ?: @"";
}

static LCUpdaterAppDownloadRequest *LCUpdaterDownloadRequestForVersion(NSString *appName,
                                                                       NSString *bundleIdentifier,
                                                                       LCSourceVersion *version) {
    if (!version.downloadURL) { return nil; }
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL, version.sourceURL, version.isGitHub);
    if (!policy.allowed) { return nil; }
    LCUpdaterAppDownloadRequest *request =
        [LCUpdaterAppDownloadRequest requestWithAppName:appName
                                       bundleIdentifier:bundleIdentifier
                                                version:LCUpdaterArchiveVersionForSourceVersion(version)
                                              remoteURL:policy.resolvedURL
                                              sourceURL:version.sourceURL
                                         sourceIsGitHub:version.isGitHub
                                           expectedSize:version.size
                                         expectedSHA256:version.assetSHA256];
    request.sourceName = version.sourceName;
    request.sourceKey = LCUpdaterNormalizedSourceKey(version.sourceKey);
    return request;
}


/// Compact download card: ring progress only, small Pause/Cancel
/// side by side. Replaces the old alert whose two actions stacked
/// into giant full-width rows.
#pragma mark - Waiting card

/// Card-style replacement for waiting alerts: spinner, title,
/// message, one small Cancel button (dismisses the card only; the
/// work keeps running and its completion still reports).
@interface LCUpdaterWaitingViewController : UIViewController
@property (nonatomic, copy) NSString *cardTitle;
@property (nonatomic, copy) NSString *cardMessage;
@end

@implementation LCUpdaterWaitingViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.modalInPresentation = YES;
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    spinner.color = [UIColor systemBlueColor];
    [spinner startAnimating];
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = self.cardTitle;
    UILabel *message = [[UILabel alloc] init];
    message.translatesAutoresizingMaskIntoConstraints = NO;
    message.font = LCScaledFont(13, UIFontWeightRegular);
    message.textColor = [UIColor secondaryLabelColor];
    message.textAlignment = NSTextAlignmentCenter;
    message.numberOfLines = 3;
    message.adjustsFontForContentSizeCategory = YES;
    message.text = self.cardMessage;
    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *config = [UIButtonConfiguration grayButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 12;
    config.title = LCLocalized(@"Cancel");
    cancel.configuration = config;
    cancel.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
    [cancel addTarget:self action:@selector(cancelTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[spinner, title, message, cancel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:24],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-24],
        [cancel.heightAnchor constraintEqualToConstant:44],
        [cancel.widthAnchor constraintGreaterThanOrEqualToConstant:160],
    ]];
}
- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

static UIViewController *LCUpdaterMakeWaitingCard(NSString *title, NSString *message) {
    LCUpdaterWaitingViewController *card =
        [[LCUpdaterWaitingViewController alloc] init];
    card.cardTitle = title;
    card.cardMessage = message;
    return card;
}

@interface LCUpdaterDownloadProgressViewController : UIViewController
@property (nonatomic, strong, nullable) LCUpdaterAppDownload *download;
/// Manual mode (plugin self-update): no download object, progress
/// pushed in via updateManualReceived:expected:status:.
@property (nonatomic, copy, nullable) NSString *manualTitle;
@property (nonatomic, copy, nullable) NSString *manualVersion;
@property (nonatomic, assign) BOOL showsPause;
@property (nonatomic, copy) void (^onPause)(void);
@property (nonatomic, copy) void (^onCancel)(void);
@property (nonatomic, assign, readonly) BOOL userDismissed;
/// Set the moment the download completes, before any dismissal:
/// a host-busy presentation retry must never present a stale
/// card after the download already finished.
@property (nonatomic, assign, readonly) BOOL finished;
- (void)markFinished;
- (void)refreshProgress;
- (void)updateManualReceived:(int64_t)received
                    expected:(int64_t)expected
                      status:(nullable NSString *)status;
@end

@implementation LCUpdaterDownloadProgressViewController {
    CAShapeLayer *_ringLayer;
    CAShapeLayer *_ringTrackLayer;
    UILabel *_percentLabel;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    NSTimer *_timer;
    BOOL _userDismissed;
    BOOL _finished;
    BOOL _indeterminate;
    int64_t _manualReceived;
    double _manualSpeed; NSTimeInterval _manualSampleTime; int64_t _manualSampleBytes;
    int64_t _manualExpected;
    NSString *_manualStatus;
    UIButton *_pauseButton;
}
- (BOOL)userDismissed { return _userDismissed; }
- (BOOL)finished { return _finished; }
- (void)markFinished {
    _finished = YES;
    [_timer invalidate];
    _timer = nil;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.modalInPresentation = YES;

    UIView *ring = [[UIView alloc] init];
    ring.translatesAutoresizingMaskIntoConstraints = NO;
    ring.isAccessibilityElement = YES;
    ring.accessibilityLabel = LCLocalized(@"Downloading…");
    _ringTrackLayer = [CAShapeLayer layer];
    _ringTrackLayer.fillColor = [UIColor clearColor].CGColor;
    _ringTrackLayer.strokeColor =
        [[UIColor systemBlueColor] colorWithAlphaComponent:0.15].CGColor;
    _ringTrackLayer.lineWidth = 6;
    _ringTrackLayer.lineCap = kCALineCapRound;
    [ring.layer addSublayer:_ringTrackLayer];
    _ringLayer = [CAShapeLayer layer];
    _ringLayer.fillColor = [UIColor clearColor].CGColor;
    _ringLayer.strokeColor = [UIColor systemBlueColor].CGColor;
    _ringLayer.lineWidth = 6;
    _ringLayer.lineCap = kCALineCapRound;
    _ringLayer.strokeEnd = 0;
    [ring.layer addSublayer:_ringLayer];
    _percentLabel = [[UILabel alloc] init];
    _percentLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _percentLabel.font = LCScaledFont(17, UIFontWeightSemibold);
    _percentLabel.textColor = [UIColor labelColor];
    _percentLabel.textAlignment = NSTextAlignmentCenter;
    _percentLabel.adjustsFontSizeToFitWidth = YES;
    _percentLabel.minimumScaleFactor = 0.7;
    [ring addSubview:_percentLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_percentLabel.centerXAnchor constraintEqualToAnchor:ring.centerXAnchor],
        [_percentLabel.centerYAnchor constraintEqualToAnchor:ring.centerYAnchor],
        [_percentLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:ring.leadingAnchor constant:8],
        [_percentLabel.trailingAnchor constraintLessThanOrEqualToAnchor:ring.trailingAnchor constant:-8],
        [ring.widthAnchor constraintEqualToConstant:88],
        [ring.heightAnchor constraintEqualToConstant:88],
    ]];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    _titleLabel.textColor = [UIColor labelColor];
    _titleLabel.numberOfLines = 2;
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    _titleLabel.text = self.manualTitle.length ? self.manualTitle
        : (self.download.appName.length
            ? self.download.appName : LCLocalized(@"Download App"));
    _detailLabel = [[UILabel alloc] init];
    _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _detailLabel.font = LCScaledFont(13, UIFontWeightRegular);
    _detailLabel.textColor = [UIColor secondaryLabelColor];
    _detailLabel.numberOfLines = 2;
    _detailLabel.textAlignment = NSTextAlignmentCenter;
    _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _detailLabel.adjustsFontForContentSizeCategory = YES;
    UIStackView *textStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 4;
    textStack.alignment = UIStackViewAlignmentCenter;
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *header = [[UIStackView alloc]
        initWithArrangedSubviews:@[ring, textStack]];
    header.axis = UILayoutConstraintAxisVertical;
    header.spacing = 12;
    header.alignment = UIStackViewAlignmentCenter;
    header.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *pause = [UIButton buttonWithType:UIButtonTypeSystem];
    _pauseButton = pause;
    pause.hidden = !self.showsPause && !self.download;
    pause.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *pauseConfig = [UIButtonConfiguration grayButtonConfiguration];
    pauseConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    pauseConfig.background.cornerRadius = 12;
    pauseConfig.title = LCLocalized(@"Pause");
    pauseConfig.image = [UIImage systemImageNamed:@"pause.fill"];
    pauseConfig.imagePadding = 6;
    pause.configuration = pauseConfig;
    pause.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
    pause.accessibilityLabel = LCLocalized(@"Pause");
    [pause addTarget:self action:@selector(pauseTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *cancelConfig = [UIButtonConfiguration grayButtonConfiguration];
    cancelConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cancelConfig.background.cornerRadius = 12;
    cancelConfig.title = LCLocalized(@"Cancel");
    cancelConfig.baseForegroundColor = [UIColor systemRedColor];
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(@"Cancel Download");
    [cancel addTarget:self action:@selector(cancelTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc]
        initWithArrangedSubviews:@[pause, cancel]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 10;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [buttons.heightAnchor constraintEqualToConstant:44].active = YES;

    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[header, buttons]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 18;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [stack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-20],
    ]];
    [self refreshProgress];
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES
        block:^(__unused NSTimer *timer) {
            LCUpdaterDownloadProgressViewController *controller = weakSelf;
            if (!controller || controller.userDismissed ||
                controller.finished) {
                [timer invalidate];
                return;
            }
            [controller refreshProgress];
        }];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *ring = _percentLabel.superview;
    if (!ring) {
        return;
    }
    CGFloat radius = (MIN(CGRectGetWidth(ring.bounds),
                          CGRectGetHeight(ring.bounds)) -
                      _ringLayer.lineWidth) / 2.0;
    if (radius <= 0) {
        return;
    }
    UIBezierPath *path = [UIBezierPath
        bezierPathWithArcCenter:CGPointMake(CGRectGetMidX(ring.bounds),
                                            CGRectGetMidY(ring.bounds))
                         radius:radius
                     startAngle:-M_PI_2
                       endAngle:3 * M_PI_2
                      clockwise:YES];
    _ringTrackLayer.frame = ring.bounds;
    _ringTrackLayer.path = path.CGPath;
    _ringLayer.frame = ring.bounds;
    _ringLayer.path = path.CGPath;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width > 0) {
        CGSize fitting = [self.view systemLayoutSizeFittingSize:
            CGSizeMake(width, UILayoutFittingCompressedSize.height)
            withHorizontalFittingPriority:UILayoutPriorityRequired
            verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        CGFloat total = ceil(fitting.height) + 12;
        if (fabs(self.preferredContentSize.height - total) > 1) {
            self.preferredContentSize = CGSizeMake(width, total);
            if (@available(iOS 16.0, *)) {
                [self.sheetPresentationController invalidateDetents];
            }
        }
    }
}
- (void)updateManualReceived:(int64_t)received
                    expected:(int64_t)expected
                      status:(NSString *)status {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (_manualSampleTime > 0 && now - _manualSampleTime >= 0.25 && received >= _manualSampleBytes) {
        _manualSpeed = LCUpdaterSmoothedSpeed(_manualSpeed, (double)(received - _manualSampleBytes) / (now - _manualSampleTime));
        _manualSampleTime = now; _manualSampleBytes = received;
    } else if (_manualSampleTime == 0) { _manualSampleTime = now; _manualSampleBytes = received; }
    _manualReceived = received;
    _manualExpected = expected;
    _manualStatus = [status copy];
    if (self.isViewLoaded) {
        [self refreshProgress];
    }
}
- (void)refreshProgress {
    if (_finished) {
        return;
    }
    LCUpdaterAppDownload *download = self.download;
    double progress;
    NSString *received;
    NSString *expected;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (download) {
        progress = download.progress;
        received = LCFormatSize(@(download.receivedBytes));
        expected = LCFormatSize(@(download.expectedBytes));
        if (download.version.length) {
            [parts addObject:download.version];
        }
    } else {
        progress = _manualExpected > 0
            ? MIN(1.0, (double)_manualReceived / (double)_manualExpected) : -1;
        received = LCFormatSize(@(_manualReceived));
        expected = LCFormatSize(@(_manualExpected));
        if (self.manualVersion.length) {
            [parts addObject:self.manualVersion];
        }
        if (_manualStatus.length) {
            [parts addObject:_manualStatus];
        }
    }
    if (progress >= 0 && received.length && expected.length) {
        [parts addObject:[NSString stringWithFormat:@"%@ / %@", received, expected]];
    } else if (received.length) {
        [parts addObject:received];
    }
    NSString *speedText = download
        ? LCUpdaterSpeedETAText(download.speedBytesPerSecond, download.etaSeconds)
        : LCUpdaterSpeedETAText(_manualSpeed, LCUpdaterDownloadETASeconds(_manualReceived, _manualExpected, _manualSpeed));
    if (speedText.length) { [parts addObject:speedText]; }
    _detailLabel.text = parts.count
        ? [parts componentsJoinedByString:@" · "]
        : LCLocalized(@"Downloading…");
    if (progress >= 0) {
        if (_indeterminate) {
            _indeterminate = NO;
            [_ringLayer removeAnimationForKey:@"spin"];
        }
        CGFloat value = (CGFloat)MIN(MAX(progress, 0), 1);
        [CATransaction begin];
        [CATransaction setAnimationDuration:0.3];
        [CATransaction setAnimationTimingFunction:
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        _ringLayer.strokeEnd = value;
        [CATransaction commit];
        _percentLabel.text = [NSString stringWithFormat:@"%ld%%",
            (long)lround(progress * 100)];
        _percentLabel.superview.accessibilityValue = _percentLabel.text;
    } else {
        _percentLabel.text = @"…";
        _percentLabel.superview.accessibilityValue = received;
        if (!_indeterminate) {
            _indeterminate = YES;
            _ringLayer.strokeEnd = 0.25;
            CABasicAnimation *spin =
                [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
            spin.fromValue = @0;
            spin.toValue = @(2 * M_PI);
            spin.duration = 1.0;
            spin.repeatCount = HUGE_VALF;
            [_ringLayer addAnimation:spin forKey:@"spin"];
        }
    }
}
- (void)dismissAsUserWithBlock:(void (^)(void))block {
    if (_userDismissed) {
        return;
    }
    _userDismissed = YES;
    _finished = YES;
    [_timer invalidate];
    [self dismissViewControllerAnimated:YES completion:block];
}
- (void)pauseTapped {
    void (^block)(void) = self.onPause;
    [self dismissAsUserWithBlock:block];
}
- (void)cancelTapped {
    void (^block)(void) = self.onCancel;
    [self dismissAsUserWithBlock:block];
}
- (void)dealloc {
    [_timer invalidate];
}
@end

/// One-line progress text for the download alert ("正在下载… 42% ·
// 120 MB / 300 MB"). Unknown totals show no percent.
static NSString *LCUpdaterDownloadProgressText(LCUpdaterAppDownload *download) {
    if (download.progress >= 0) {
        NSString *received = LCFormatSize(@(download.receivedBytes));
        NSString *expected = LCFormatSize(@(download.expectedBytes));
        NSString *fraction = (received.length && expected.length)
            ? [NSString stringWithFormat:@" · %@ / %@", received, expected] : @"";
        NSString *speed = LCUpdaterSpeedETAText(download.speedBytesPerSecond, download.etaSeconds);
        return LCLocalizedFormat(@"Downloading… %ld%%%@%@", (long)lround(download.progress * 100), fraction,
            speed.length ? [@" · " stringByAppendingString:speed] : @"");
    }
    NSString *received = LCFormatSize(@(download.receivedBytes));
    return received.length
        ? LCLocalizedFormat(@"Downloading… %@", received)
        : LCLocalized(@"Downloading…");
}

/// The progress card shown while an install's IPA downloads. It
/// stays up until the download finishes, fails, or the user
/// pauses/cancels. Pause leaves the download paused on the
/// Downloads page, where it can be resumed — the install then
/// happens from the archive there. Returns the card so the
/// download completion can dismiss it first.
static BOOL LCUpdaterDownloadProgressAlertUserDismissed(UIViewController *card) {
    return [card isKindOfClass:[LCUpdaterDownloadProgressViewController class]] &&
        [(LCUpdaterDownloadProgressViewController *)card userDismissed];
}
static void LCUpdaterPresentDownloadProgressAttempt(UIViewController *host,
                                                    LCUpdaterDownloadProgressViewController *card,
                                                    NSUInteger attempt) {
    if (card.userDismissed || card.finished ||
        card.presentingViewController) {
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    if (!presenter || [presenter isKindOfClass:[UIAlertController class]] ||
        [presenter isKindOfClass:
            [LCUpdaterDownloadProgressViewController class]] ||
        presenter.presentedViewController) {
        // Host busy/covered right now (e.g. confirm sheet still
        // dismissing, or another download card already up — cards
        // never stack): retry for a few seconds, checking the
        // finished flag each time. If it never presents,
        // the download still completes into the confirm step — the
        // Downloads page shows progress meanwhile.
        if (attempt < 30) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentDownloadProgressAttempt(host, card,
                                                        attempt + 1);
            });
        } else {
            LCUpdaterLog(@"Download progress card not presented (host busy): %@",
                         card.manualTitle ?: card.download.appName);
        }
        return;
    }
    card.modalPresentationStyle = UIModalPresentationPageSheet;
    CGFloat width = CGRectGetWidth(presenter.view.bounds);
    if (width > 0) {
        card.view.frame = CGRectMake(0, 0, width, 220);
        [card.view layoutIfNeeded];
    }
    if (card.sheetPresentationController) {
        __weak LCUpdaterDownloadProgressViewController *weakCard = card;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationControllerDetent *detent =
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterDownloadFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height = weakCard.preferredContentSize.height;
                        if (height <= 0) {
                            return 200;
                        }
                        return MIN(height, context.maximumDetentValue);
                    }];
            card.sheetPresentationController.detents = @[detent];
        } else {
            card.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        card.sheetPresentationController.prefersGrabberVisible = NO;
        card.sheetPresentationController.preferredCornerRadius = 28;
        LCUpdaterApplySolidSheetBackground(card);
    }
    [presenter presentViewController:card animated:YES completion:nil];
}
static LCUpdaterDownloadProgressViewController *
LCUpdaterPresentDownloadProgressAlert(UIViewController *host,
                                      LCUpdaterAppDownload *download) {
    LCUpdaterDownloadProgressViewController *card =
        [[LCUpdaterDownloadProgressViewController alloc] init];
    card.download = download;
    card.onPause = ^{
        [[LCUpdaterAppDownloadManager sharedManager] pauseDownload:download];
    };
    card.onCancel = ^{
        [[LCUpdaterAppDownloadManager sharedManager] cancelDownload:download];
    };
    LCUpdaterPresentDownloadProgressAttempt(host, card, 0);
    return card;
}

/// Confirm, then download (unless archived), then install from the local
/// file. `version` carries the download URL, size, date and notes for
/// the confirm dialog; `bundleIdentifier` keys the archive index.
/// `toVersion` is display text only — archive names and lookups use the
/// clean version (N4), never displayVersion.
static void LCUpdaterDownloadThenInstall(UIViewController *host,
                                         NSString *appName,
                                         NSString *fromVersion,
                                         NSString *toVersion,
                                         LCSourceVersion *version,
                                         NSString *bundleIdentifier,
                                         NSString *confirmTitle) {
    LCUpdaterSourceDisplayIdentity *sourceIdentity =
        LCUpdaterDisplayIdentityForVersionWithCurrentSources(version);
    LCUpdaterDownloadThenInstallWithSourceIdentity(host, appName, fromVersion, toVersion,
                                                   version, bundleIdentifier, confirmTitle,
                                                   sourceIdentity, nil, nil);
}

static void LCUpdaterDownloadThenInstallWithSourceIdentity(
    UIViewController *host,
    NSString *appName,
    NSString *fromVersion,
    NSString *toVersion,
    LCSourceVersion *version,
    NSString *bundleIdentifier,
    NSString *confirmTitle,
    LCUpdaterSourceDisplayIdentity *sourceIdentity,
    NSURL *iconURL, UIImage *iconImage) {
    LCUpdaterDownloadThenInstallWithOptions(host, appName, fromVersion, toVersion,
                                            version, bundleIdentifier, confirmTitle,
                                            sourceIdentity, iconURL, iconImage, YES);
}

/// In-flight download-then-install flows, key -> flow token
/// (main thread only). A duplicate tap for the same request must
/// not start a second lookup/download/card over the first; the
/// token keeps a late completion of an abandoned (paused) flow
/// from releasing a newer flow's guard.
static NSMutableDictionary<NSString *, NSString *> *
LCUpdaterDownloadInstallInFlight(void) {
    static NSMutableDictionary<NSString *, NSString *> *inFlight;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inFlight = [NSMutableDictionary dictionary];
    });
    return inFlight;
}

static void LCUpdaterDownloadThenInstallWithOptions(UIViewController *host,
                                                    NSString *appName,
                                                    NSString *fromVersion,
                                                    NSString *toVersion,
                                                    LCSourceVersion *version,
                                                    NSString *bundleIdentifier,
                                                    NSString *confirmTitle,
                                                    LCUpdaterSourceDisplayIdentity *sourceIdentity,
                                                    NSURL *iconURL,
                                                    UIImage *iconImage,
                                                    BOOL requiresConfirmation) {
    LCUpdaterDownloadURLPolicyResult *policy = version.downloadURL
        ? LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL, version.sourceURL, version.isGitHub)
        : nil;
    LCUpdaterAppDownloadRequest *request = policy.allowed
        ? LCUpdaterDownloadRequestForVersion(appName, bundleIdentifier, version)
        : nil;
    if (!host || !policy.allowed || !request) {
        LCUpdaterLog(@"Install rejected by download policy: %@ %@ (%@, %@)",
                     appName ?: @"", toVersion ?: @"",
                     policy.reason ?: @"missing",
                     LCUpdaterDiagnosticSourceOrigin(version.downloadURL));
        if (!host) {
            return;
        }
        UIAlertController *rejected = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Download unavailable")
                             message:LCLocalized(@"This download link is not supported, so the download did not start. Check the source and try again.")
                      preferredStyle:UIAlertControllerStyleAlert];
        [rejected addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                     style:UIAlertActionStyleDefault
                                                   handler:nil]];
        [host presentViewController:rejected animated:YES completion:nil];
        return;
    }
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    __weak typeof(host) weakHost = host;
    // Re-entry guard BEFORE the async archive lookup: a second tap
    // while the first flow is looking up / downloading / verifying
    // is ignored instead of stacking a duplicate progress card
    // (cancelling the top card used to strand the one beneath).
    NSString *flowKey = [NSString stringWithFormat:@"%@\n%@\n%@\n%@",
        LCTrimmedBundleIdentifier(request.bundleIdentifier).lowercaseString
            ?: @"",
        request.version ?: @"",
        request.canonicalSourceURL ?: request.sourceKey ?: @"",
        request.canonicalDownloadURL
            ?: request.remoteURL.absoluteString ?: @""];
    NSString *flowToken = [NSUUID UUID].UUIDString;
    NSMutableDictionary<NSString *, NSString *> *inFlight =
        LCUpdaterDownloadInstallInFlight();
    if (inFlight[flowKey]) {
        LCUpdaterLog(@"Download install already in flight, ignoring "
                     @"duplicate: %@ %@", appName ?: @"", toVersion ?: @"");
        return;
    }
    inFlight[flowKey] = flowToken;
    void (^endFlow)(void) = ^{
        NSMutableDictionary<NSString *, NSString *> *flows =
            LCUpdaterDownloadInstallInFlight();
        if ([flows[flowKey] isEqualToString:flowToken]) {
            [flows removeObjectForKey:flowKey];
        }
    };
    // The download-then-install flow, shared by the fresh-download path
    // and the archived-verify-failure path (S1: a corrupt archive is
    // deleted and re-downloaded instead of installed).
    void (^startDownload)(void) = ^{
        UIViewController *controller = weakHost;
        if (!controller) {
            endFlow();
            return;
        }
        __block LCUpdaterDownloadProgressViewController *progressAlert = nil;
        LCUpdaterAppDownload *download = [manager downloadApp:request completion:^(LCUpdaterAppDownload *finished, NSURL *fileURL, NSError *error) {
            // The completion fires exactly once. Only a user Pause/
            // Cancel abandons the install step (the archive stays on
            // the Downloads page); an alert that never presented
            // (host was busy) must still reach the confirm below.
            LCUpdaterDownloadProgressViewController *alert = progressAlert;
            // Invalidate first: a pending host-busy retry must not
            // present this card now that the download is done.
            [alert markFinished];
            if (LCUpdaterDownloadProgressAlertUserDismissed(alert)) {
                endFlow();
                return;
            }
            if (error) {
                if (error.code == -999 && [error.domain isEqualToString:@"LCAppUpdater.AppDownloads"]) {
                    // Cancelled (e.g. from Downloads): dismiss the
                    // card instead of stranding it, say nothing
                    // (N7: domain-checked).
                    endFlow();
                    LCUpdaterDismissWaitingAlert(alert, nil);
                    return;
                }
                endFlow();
                LCUpdaterDismissWaitingAlert(alert, ^{
                    UIAlertController *failed = [UIAlertController alertControllerWithTitle:LCLocalized(@"Download Failed")
                                                                                    message:LCUpdaterLocalizedErrorMessage(error)
                                                                             preferredStyle:UIAlertControllerStyleAlert];
                    [failed addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                    LCUpdaterPresentResult(weakHost, failed);
                });
                return;
            }
            if (!fileURL) {
                endFlow();
                LCUpdaterDismissWaitingAlert(alert, nil);
                return;
            }
            [manager verifyArchiveForRequest:request filePath:fileURL.path completion:^(BOOL valid, __unused BOOL provenanceMiss) {
                endFlow();
                if (!valid) {
                    LCUpdaterDismissWaitingAlert(alert, ^{
                        UIAlertController *failed = [UIAlertController alertControllerWithTitle:LCLocalized(@"Download Failed")
                                                                                        message:LCLocalized(@"The downloaded content does not match its source. It was not handed to LiveContainer.")
                                                                                 preferredStyle:UIAlertControllerStyleAlert];
                        [failed addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                        LCUpdaterPresentResult(weakHost, failed);
                    });
                    return;
                }
                // Hui 2026-12-17: confirm after the download, right
                // before the jump to LiveContainer's install flow.
                // Cancel keeps the downloaded archive (Downloads page)
                // and does not jump. This replaces the old
                // pre-download confirm, so there is exactly one.
                void (^handoff)(void) = ^{
                    [manager beginInstallHandoffForPath:fileURL.path
                                       bundleIdentifier:LCSafeString(finished.bundleIdentifier) ?: bundleIdentifier];
                    LCUpdaterLog(@"Install handoff (downloaded): %@ %@ -> %@", finished.appName, finished.version, fileURL.lastPathComponent);
                    UIViewController *strongHost = weakHost;
                    if (strongHost) {
                        LCDismissAndInstall(strongHost, fileURL,
                                            LCSafeString(finished.bundleIdentifier) ?: bundleIdentifier,
                                            version.version, version.buildVersion);
                    }
                };
                LCUpdaterDismissWaitingAlert(alert, ^{
                    if (!requiresConfirmation) {
                        handoff();
                        return;
                    }
                    UIViewController *presenter = weakHost ?: LCUpdaterHostTopViewController();
                    if (!presenter) {
                        return;
                    }
                    LCUpdaterConfirmInstall(presenter, appName, fromVersion,
                                            toVersion, version, sourceIdentity,
                                            confirmTitle, iconURL, iconImage, fileURL.path, bundleIdentifier, handoff);
                });
            }];
        }];
        progressAlert = LCUpdaterPresentDownloadProgressAlert(controller, download);
        // Pause/Cancel abandons this flow now (a paused download's
        // completion may not fire until a later resume): release
        // the guard so the app can be tapped again.
        void (^originalPause)(void) = progressAlert.onPause;
        progressAlert.onPause = ^{
            endFlow();
            if (originalPause) { originalPause(); }
        };
        void (^originalCancel)(void) = progressAlert.onCancel;
        progressAlert.onCancel = ^{
            endFlow();
            if (originalCancel) { originalCancel(); }
        };
    };
    [manager lookupReusableArchiveForRequest:request completion:^(NSURL *archived, __unused BOOL contentConflict, __unused NSError *lookupError) {
        void (^installArchived)(void) = ^{
            [manager beginInstallHandoffForPath:archived.path bundleIdentifier:bundleIdentifier];
            LCUpdaterLog(@"Install handoff (archived): %@ %@ -> %@", appName, toVersion, archived.lastPathComponent);
            UIViewController *controller = weakHost;
            if (controller) {
                LCDismissAndInstall(controller, archived, bundleIdentifier,
                                    version.version, version.buildVersion);
            }
        };
        void (^proceed)(void) = ^{
            if (!archived) {
                startDownload();
                return;
            }
            [manager verifyArchiveForRequest:request filePath:archived.path completion:^(BOOL valid, BOOL provenanceMiss) {
                if (valid) {
                    endFlow();
                    // Already downloaded: this confirm is the
                    // post-download one; cancel keeps the archive.
                    if (requiresConfirmation) {
                        UIViewController *presenter = weakHost ?: LCUpdaterHostTopViewController();
                        if (presenter) {
                            LCUpdaterConfirmInstall(presenter, appName, fromVersion,
                                                    toVersion, version, sourceIdentity,
                                                    confirmTitle, iconURL, iconImage, archived.path, bundleIdentifier, installArchived);
                        }
                    } else {
                        installArchived();
                    }
                    return;
                }
                if (provenanceMiss) {
                    // Provenance never turns into deletion: leave the old
                    // tuple/provenance file untouched and fetch the exact
                    // request into its own origin-bound slot.
                    startDownload();
                    return;
                }
                LCUpdaterLog(@"Provenance-matched archive failed content verification, deleting and re-downloading: %@", archived.lastPathComponent);
                [manager deleteArchivedFileAtPath:archived.path completion:^(__unused NSError *deleteError) {
                    startDownload();
                }];
            }];
        };
        // No pre-download confirm anymore: fresh downloads start
        // immediately and confirm once downloaded (above); an
        // existing archive confirms in proceed. One confirm total.
        proceed();
    }];
}




#pragma mark - Locked source unlock

/// Unlock prompt as a card sheet in the same style as the
/// download / waiting / confirm cards (solid background, small
/// side-by-side buttons), replacing the UIAlertController whose
/// Cancel / Buy / Unlock actions stacked into giant rows. Also
/// used message-only when the source gave no usable unlock
/// address (fields hidden, primary button is OK).
@interface LCUpdaterUnlockViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *cardMessage;
@property (nonatomic, copy, nullable) NSString *storedUDID;
@property (nonatomic, strong, nullable) NSURL *payURL;
@property (nonatomic, assign) BOOL showsFields;
@property (nonatomic, copy) void (^onUnlock)(NSString *udid, NSString *code);
@end

@implementation LCUpdaterUnlockViewController {
    UITextField *_udidField;
    UITextField *_codeField;
    UIButton *_unlockButton;
    UIStackView *_stack;
    BOOL _resolved;
    BOOL _didFocus;
}
- (UITextField *)makeFieldWithPlaceholder:(NSString *)placeholder
                                     text:(NSString *)text
                       autocapitalization:(UITextAutocapitalizationType)capitalization {
    UITextField *field = [[UITextField alloc] init];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.placeholder = placeholder;
    field.text = text;
    field.font = LCScaledFont(15, UIFontWeightRegular);
    field.adjustsFontForContentSizeCategory = YES;
    field.textColor = [UIColor labelColor];
    field.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    field.layer.cornerRadius = 12;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.autocapitalizationType = capitalization;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.returnKeyType = UIReturnKeyNext;
    field.delegate = self;
    field.accessibilityLabel = placeholder;
    UIView *padding = [[UIView alloc]
        initWithFrame:CGRectMake(0, 0, 12, 1)];
    field.leftView = padding;
    field.leftViewMode = UITextFieldViewModeAlways;
    [field.heightAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    [field addTarget:self action:@selector(fieldChanged)
        forControlEvents:UIControlEventEditingChanged];
    return field;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    UIView *iconCircle = [[UIView alloc] init];
    iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
    iconCircle.backgroundColor =
        [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    iconCircle.layer.cornerRadius = 28;
    iconCircle.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *lock = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"lock.fill"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:24
                                        weight:UIImageSymbolWeightSemibold]]];
    lock.tintColor = [UIColor systemBlueColor];
    lock.contentMode = UIViewContentModeCenter;
    lock.translatesAutoresizingMaskIntoConstraints = NO;
    [iconCircle addSubview:lock];
    UIView *iconRow = [[UIView alloc] init];
    iconRow.translatesAutoresizingMaskIntoConstraints = NO;
    [iconRow addSubview:iconCircle];
    [NSLayoutConstraint activateConstraints:@[
        [iconCircle.widthAnchor constraintEqualToConstant:56],
        [iconCircle.heightAnchor constraintEqualToConstant:56],
        [iconCircle.centerXAnchor constraintEqualToAnchor:iconRow.centerXAnchor],
        [iconCircle.topAnchor constraintEqualToAnchor:iconRow.topAnchor],
        [iconCircle.bottomAnchor constraintEqualToAnchor:iconRow.bottomAnchor],
        [lock.centerXAnchor constraintEqualToAnchor:iconCircle.centerXAnchor],
        [lock.centerYAnchor constraintEqualToAnchor:iconCircle.centerYAnchor],
    ]];

    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(17, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = LCLocalized(@"Unlock");
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *appLabel = [[UILabel alloc] init];
    appLabel.translatesAutoresizingMaskIntoConstraints = NO;
    appLabel.font = LCScaledFont(15, UIFontWeightRegular);
    appLabel.textColor = [UIColor labelColor];
    appLabel.textAlignment = NSTextAlignmentCenter;
    appLabel.numberOfLines = 2;
    appLabel.adjustsFontForContentSizeCategory = YES;
    appLabel.text = self.appName;
    appLabel.hidden = self.appName.length == 0;
    UILabel *message = [[UILabel alloc] init];
    message.translatesAutoresizingMaskIntoConstraints = NO;
    message.font = LCScaledFont(13, UIFontWeightRegular);
    message.textColor = [UIColor secondaryLabelColor];
    message.textAlignment = NSTextAlignmentCenter;
    message.numberOfLines = 0;
    message.adjustsFontForContentSizeCategory = YES;
    message.text = self.cardMessage;

    NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObjects:
        iconRow, title, appLabel, message, nil];
    if (self.showsFields) {
        _udidField = [self makeFieldWithPlaceholder:@"UDID"
                                               text:self.storedUDID
                                 autocapitalization:UITextAutocapitalizationTypeAllCharacters];
        _codeField = [self makeFieldWithPlaceholder:LCLocalized(@"Unlock Code")
                                               text:nil
                                 autocapitalization:UITextAutocapitalizationTypeNone];
        _codeField.returnKeyType = UIReturnKeyDone;
        [rows addObject:_udidField];
        [rows addObject:_codeField];
    }
    if (self.payURL) {
        UIButton *buy = [UIButton buttonWithType:UIButtonTypeSystem];
        buy.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *buyConfig =
            [UIButtonConfiguration plainButtonConfiguration];
        buyConfig.title = LCLocalized(@"Buy Unlock Code");
        buy.configuration = buyConfig;
        buy.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
        buy.accessibilityLabel = LCLocalized(@"Buy Unlock Code");
        [buy addTarget:self action:@selector(buyTapped)
            forControlEvents:UIControlEventTouchUpInside];
        [buy.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [rows addObject:buy];
    }
    _stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.alignment = UIStackViewAlignmentFill;
    _stack.spacing = 12;
    [_stack setCustomSpacing:6 afterView:title];
    [_stack setCustomSpacing:16 afterView:message];
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:scroll];
    [scroll addSubview:_stack];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *cancelConfig =
        [UIButtonConfiguration grayButtonConfiguration];
    cancelConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cancelConfig.background.cornerRadius = 14;
    cancelConfig.title = LCLocalized(@"Cancel");
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(@"Cancel");
    cancel.hidden = !self.showsFields;
    [cancel addTarget:self action:@selector(cancelTapped)
        forControlEvents:UIControlEventTouchUpInside];
    _unlockButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _unlockButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *unlockConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    unlockConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    unlockConfig.background.cornerRadius = 14;
    unlockConfig.title = self.showsFields ? LCLocalized(@"Unlock")
                                           : LCLocalized(@"OK");
    _unlockButton.configuration = unlockConfig;
    _unlockButton.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    _unlockButton.accessibilityLabel = unlockConfig.title;
    [_unlockButton addTarget:self action:@selector(unlockTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc]
        initWithArrangedSubviews:@[cancel, _unlockButton]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 12;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:buttons];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-14],
        [_stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [_stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [_stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20],
        [_stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [_stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40],
        [buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [buttons.heightAnchor constraintEqualToConstant:50],
    ]];
    // Buttons ride above the keyboard; hidden, the guide rests at
    // the safe-area bottom, so this is also the resting position.
    if (@available(iOS 15.0, *)) {
        [buttons.bottomAnchor
            constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor
                           constant:-16].active = YES;
    } else {
        [buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor
                                             constant:-16].active = YES;
    }
    [self fieldChanged];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_didFocus || !self.showsFields) {
        return;
    }
    _didFocus = YES;
    // UDID usually prefilled: go straight to the code.
    if (_udidField.text.length) {
        [_codeField becomeFirstResponder];
    } else {
        [_udidField becomeFirstResponder];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0 || !_stack) {
        return;
    }
    CGSize fitting = [_stack systemLayoutSizeFittingSize:
        CGSizeMake(width - 40, UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    // 20 top + stack + 14 gap + 50 buttons + 16 bottom + 12 grabber.
    CGFloat total = ceil(fitting.height) + 112;
    if (fabs(self.preferredContentSize.height - total) > 1) {
        self.preferredContentSize = CGSizeMake(width, total);
        if (@available(iOS 16.0, *)) {
            [self.sheetPresentationController invalidateDetents];
        }
    }
}
- (void)fieldChanged {
    if (!self.showsFields) {
        _unlockButton.enabled = YES;
        return;
    }
    NSCharacterSet *space =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    _unlockButton.enabled =
        [_udidField.text stringByTrimmingCharactersInSet:space].length > 0 &&
        [_codeField.text stringByTrimmingCharactersInSet:space].length > 0;
}
- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == _udidField) {
        [_codeField becomeFirstResponder];
    } else if (_unlockButton.enabled) {
        [self unlockTapped];
    }
    return YES;
}
- (void)buyTapped {
    // Keep the sheet up behind the purchase page so the code can
    // be pasted straight in on return.
    [self.view endEditing:YES];
    if (self.payURL) {
        [[UIApplication sharedApplication] openURL:self.payURL
                                           options:@{}
                                 completionHandler:nil];
    }
}
- (void)cancelTapped {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)unlockTapped {
    if (_resolved || !_unlockButton.enabled) {
        return;
    }
    _resolved = YES;
    NSCharacterSet *space =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *udid = [_udidField.text
        stringByTrimmingCharactersInSet:space] ?: @"";
    NSString *code = [_codeField.text
        stringByTrimmingCharactersInSet:space] ?: @"";
    void (^block)(NSString *, NSString *) = self.onUnlock;
    self.onUnlock = nil;
    [self.view endEditing:YES];
    // Dismiss first: the caller presents the waiting card from the
    // host once redemption starts.
    [self dismissViewControllerAnimated:YES completion:^{
        if (block) { block(udid, code); }
    }];
}
@end

static __weak LCUpdaterUnlockViewController *LCUpdaterActiveUnlockCard;
static void LCUpdaterPresentUnlockCardAttempt(UIViewController *host,
                                              LCUpdaterUnlockViewController *card,
                                              NSUInteger attempt) {
    // Double-tap guard: a second Unlock tap while a card is up (or
    // still presenting) must not stack another card on top.
    if (LCUpdaterActiveUnlockCard && LCUpdaterActiveUnlockCard != card) {
        return;
    }
    LCUpdaterActiveUnlockCard = card;
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    if (!presenter || [presenter isKindOfClass:[UIAlertController class]] ||
        [presenter isKindOfClass:[LCUpdaterUnlockViewController class]] ||
        presenter.presentedViewController) {
        if (attempt < 50) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentUnlockCardAttempt(host, card, attempt + 1);
            });
        } else {
            if (LCUpdaterActiveUnlockCard == card) {
                LCUpdaterActiveUnlockCard = nil;
            }
            LCUpdaterLog(@"Unlock card not presented (host busy)");
        }
        return;
    }
    card.modalPresentationStyle = UIModalPresentationPageSheet;
    CGFloat width = CGRectGetWidth(presenter.view.bounds);
    if (width > 0) {
        card.view.frame = CGRectMake(0, 0, width, 520);
        [card.view layoutIfNeeded];
    }
    if (card.sheetPresentationController) {
        __weak LCUpdaterUnlockViewController *weakCard = card;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationControllerDetent *detent =
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterUnlockFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height = weakCard.preferredContentSize.height;
                        if (height <= 0) {
                            return MIN(480, context.maximumDetentValue);
                        }
                        return MIN(height, context.maximumDetentValue);
                    }];
            card.sheetPresentationController.detents = @[detent];
        } else {
            card.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        card.sheetPresentationController.prefersGrabberVisible = YES;
        card.sheetPresentationController.preferredCornerRadius = 28;
        LCUpdaterApplySolidSheetBackground(card);
    }
    [presenter presentViewController:card animated:YES completion:nil];
}

/// Locked (paid) source app: no downloadURL until the source is
/// unlocked for this device. Prompt UDID + unlock code, redeem via
/// unlockURL, refresh that source (now carrying ?udid=, which makes
/// downloadURLs appear), then continue into the normal download.
static void LCUpdaterPresentUnlock(UIViewController *host,
                                   LCSourceApp *app,
                                   NSString *installedVersion,
                                   NSString *bundleIdentifier,
                                   NSURL *iconURL, UIImage *iconImage,
                                   LCSourceVersion *preferredVersion) {
    if (!host || !app) { return; }
    __weak UIViewController *weakHost = host;
    // payURL is opened as-is: https only, any other scheme refused.
    NSURL *payURL = LCUpdaterPayURLIsAllowed(app.payURL) ? app.payURL : nil;
    if (!LCUpdaterURLIsHTTPS(app.unlockURL)) {
        LCUpdaterUnlockViewController *card =
            [[LCUpdaterUnlockViewController alloc] init];
        card.appName = app.name;
        card.cardMessage = app.unlockURL
            ? LCLocalized(@"Unlock requires an HTTPS address.")
            : LCLocalized(@"This source did not provide an unlock address.");
        card.payURL = payURL;
        card.showsFields = NO;
        LCUpdaterPresentUnlockCardAttempt(host, card, 0);
        return;
    }
    // Disclose exactly which host receives the UDID and code; the
    // unlock host need not be the source host.
    LCSourceApp *capturedApp = app;
    LCSourceVersion *capturedPreferred = preferredVersion;
    LCUpdaterUnlockViewController *card =
        [[LCUpdaterUnlockViewController alloc] init];
    card.appName = app.name;
    card.cardMessage = LCLocalizedFormat(
        @"Your UDID and unlock code will be sent to %@.",
        app.unlockURL.host ?: @"");
    card.storedUDID = [[LCUpdaterService sharedService] deviceUDID];
    card.payURL = payURL;
    card.showsFields = YES;
    card.onUnlock = ^(NSString *udid, NSString *code) {
        UIViewController *controller = weakHost;
        if (!controller) { return; }
        UIViewController *wait = LCUpdaterMakeWaitingCard(
            LCLocalized(@"Unlocking"), LCLocalized(@"Checking unlock code…"));
        LCUpdaterPresentWaitingAlert(controller, wait, ^{
            [[LCUpdaterService sharedService]
                redeemUnlockCode:code udid:udid
                       unlockURL:capturedApp.unlockURL
                       sourceURL:capturedApp.sourceURL
                      completion:^(BOOL success, NSString *message) {
                UIViewController *host2 = weakHost;
                if (!success) {
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        UIAlertController *failed = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                             message:message.length ? message
                                                 : LCLocalized(@"Unlock failed. Check the code and try again.")
                                      preferredStyle:UIAlertControllerStyleAlert];
                        [failed addAction:[UIAlertAction
                            actionWithTitle:LCLocalized(@"OK")
                                      style:UIAlertActionStyleDefault handler:nil]];
                        LCUpdaterPresentResult(host2, failed);
                    });
                    return;
                }
                // Redeemed: refresh only this source; the fetch now
                // carries ?udid= so downloadURLs are filled in.
                // Match the status by exact configured URL first —
                // the authorization is exact, a canonical variant
                // status would refresh without the UDID.
                LCSourceStatus *status = nil;
                NSString *key = LCUpdaterCanonicalJSONSourceKey(
                    capturedApp.sourceURL.absoluteString);
                for (LCSourceStatus *item in
                     [LCUpdaterService sharedService].latestSnapshot.jsonStatuses) {
                    if ([item.url.absoluteString
                            isEqualToString:capturedApp.sourceURL.absoluteString ?: @""]) {
                        status = item;
                        break;
                    }
                }
                if (!status) {
                    for (LCSourceStatus *item in
                         [LCUpdaterService sharedService].latestSnapshot.jsonStatuses) {
                        NSString *itemKey = LCUpdaterCanonicalJSONSourceKey(
                            item.url.absoluteString);
                        if (key.length && [key isEqualToString:itemKey ?: @""]) {
                            status = item;
                            break;
                        }
                    }
                }
                if (!status) {
                    status = [[LCSourceStatus alloc] init];
                    status.url = capturedApp.sourceURL;
                }
                [[LCUpdaterService sharedService]
                    refreshSingleSourceWithStatus:status
                                       completion:^(LCUpdaterSnapshot *snapshot) {
                    [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
                    [[NSNotificationCenter defaultCenter]
                        postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                                      object:snapshot];
                    // Rebind to the refreshed app by exact source +
                    // bundle identity (canonical source as fallback).
                    NSMutableArray<LCSourceApp *> *candidates =
                        [NSMutableArray array];
                    for (LCSourceApp *candidate in snapshot.library) {
                        BOOL exactSource =
                            [candidate.sourceURL.absoluteString
                                isEqualToString:capturedApp.sourceURL.absoluteString ?: @""];
                        BOOL sameSource = exactSource || (key.length &&
                            [key isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                                candidate.sourceURL.absoluteString) ?: @""]);
                        BOOL sameApp = bundleIdentifier.length
                            ? [candidate.bundleIdentifier
                                  caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame
                            : [candidate.name isEqualToString:capturedApp.name];
                        if (sameSource && sameApp) {
                            if (exactSource) {
                                [candidates insertObject:candidate atIndex:0];
                            } else {
                                [candidates addObject:candidate];
                            }
                        }
                    }
                    // Continue with the version the user tapped (or
                    // the aggregate target the caller resolved), not
                    // merely the first URL-bearing row: match its
                    // identity in the refreshed app and require the
                    // download policy to allow it. Only with no
                    // preferred version does the first policy-allowed
                    // candidate win.
                    LCSourceApp *unlocked = nil;
                    LCSourceVersion *version = nil;
                    for (LCSourceApp *candidate in candidates) {
                        for (LCSourceVersion *item in candidate.versions) {
                            BOOL allowed = item.downloadURL &&
                                LCUpdaterEvaluateArchiveDownloadURL(
                                    item.downloadURL,
                                    item.sourceURL ?: candidate.sourceURL,
                                    candidate.isGitHub).allowed;
                            if (!allowed) {
                                continue;
                            }
                            if (capturedPreferred) {
                                BOOL sameVersion =
                                    [item.version isEqualToString:capturedPreferred.version ?: @""] &&
                                    [(item.buildVersion ?: @"")
                                        isEqualToString:capturedPreferred.buildVersion ?: @""] &&
                                    [(item.absoluteVersion ?: @"")
                                        isEqualToString:capturedPreferred.absoluteVersion ?: @""];
                                if (!sameVersion) {
                                    continue;
                                }
                            }
                            unlocked = candidate;
                            version = item;
                            break;
                        }
                        if (version) {
                            break;
                        }
                    }
                    if (!unlocked) {
                        unlocked = candidates.firstObject;
                    }
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        UIViewController *host3 = weakHost;
                        if (!host3) { return; }
                        if (!version) {
                            UIAlertController *done = [UIAlertController
                                alertControllerWithTitle:LCLocalized(@"Unlocked")
                                                 message:message.length ? message
                                                     : LCLocalized(@"Unlocked. Refresh the source to download.")
                                          preferredStyle:UIAlertControllerStyleAlert];
                            [done addAction:[UIAlertAction
                                actionWithTitle:LCLocalized(@"OK")
                                          style:UIAlertActionStyleDefault handler:nil]];
                            LCUpdaterPresentResult(host3, done);
                            return;
                        }
                        LCUpdaterDownloadThenInstall(
                            host3, unlocked.name, installedVersion,
                            version.displayVersion, version,
                            bundleIdentifier.length ? bundleIdentifier
                                : unlocked.bundleIdentifier,
                            LCLocalized(@"Install"));
                        (void)iconURL; (void)iconImage;
                    });
                }];
            }];
        }, ^{
            // Waiting card could not be presented: the unlock never
            // started. Say so, with a way to retry, instead of
            // silently dropping it.
            UIViewController *host2 = weakHost;
            if (!host2) { return; }
            UIAlertController *failed = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                 message:LCLocalized(@"Unlock could not start. Try again.")
                          preferredStyle:UIAlertControllerStyleAlert];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                          style:UIAlertActionStyleCancel handler:nil]];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Retry")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                UIViewController *retryHost = weakHost;
                if (retryHost) {
                    LCUpdaterPresentUnlock(retryHost, capturedApp,
                        installedVersion, bundleIdentifier,
                        iconURL, iconImage, capturedPreferred);
                }
            }]];
            LCUpdaterPresentResult(host2, failed);
        });
    };
    LCUpdaterPresentUnlockCardAttempt(host, card, 0);
}

/// YES when the app is locked and still has no downloadable version:
/// the action pill is Unlock, not Install/Update.
static BOOL LCUpdaterAppNeedsUnlock(LCSourceApp *app) {
    if (!app.locked) { return NO; }
    for (LCSourceVersion *version in app.versions) {
        if (version.downloadURL) { return NO; }
    }
    return YES;
}

/// Translation target follows the UI language: Chinese UI gets
/// Simplified Chinese, English UI gets English.
static NSString *LCUpdaterTranslationTargetLanguage(void) {
    return LCUpdaterUsesEnglish() ? @"English" : @"Simplified Chinese";
}
@interface LCUpdaterTranslationSettingsViewController : UITableViewController
@end

/// Auto/manual translation state for an app's description + subtitle
/// (tagline), shared by the detail page and the Manage page. Same
/// rules as release-notes translation: with an API key configured
/// and the text's language differing from the UI, it translates on
/// its own; the toggle row switches Original/Translate; with no key
/// the toggle opens translation settings; same-language text shows
/// no toggle at all. Description and subtitle translate together so
/// the header tagline and the Description section never disagree.
@interface LCUpdaterDescriptionTranslator : NSObject
/// Point at the current originals; a change (source switch, refresh,
/// UI language change) drops any translation of the old text.
- (void)setDescription:(NSString * _Nullable)description
              subtitle:(NSString * _Nullable)subtitle;
@property (nonatomic, readonly) NSString * _Nullable displayDescription;
@property (nonatomic, readonly) NSString * _Nullable displaySubtitle;
/// Toggle row visibility: needs translation, showing it, or busy.
@property (nonatomic, readonly) BOOL showsToggle;
@property (nonatomic, readonly) NSString *toggleTitle;
/// Translate once on its own when eligible; failure is silent and
/// leaves the manual toggle for retry.
- (void)autoTranslateWithReload:(void (^)(void))reload;
- (void)toggleFromHost:(UIViewController *)host
                reload:(void (^)(void))reload;
@end

@implementation LCUpdaterDescriptionTranslator {
    NSString *_description;
    NSString *_subtitle;
    NSString *_translatedDescription;
    NSString *_translatedSubtitle;
    NSString *_language;
    BOOL _needsDescription;
    BOOL _needsSubtitle;
    BOOL _showing;
    BOOL _translating;
    BOOL _autoAttempted;
    BOOL _incomplete;
    NSUInteger _generation;
}
- (void)setDescription:(NSString *)description
              subtitle:(NSString *)subtitle {
    NSString *language = LCUpdaterTranslationTargetLanguage();
    BOOL same = (_description == description ||
                 [_description isEqualToString:description ?: @""]) &&
                (_subtitle == subtitle ||
                 [_subtitle isEqualToString:subtitle ?: @""]) &&
                [_language isEqualToString:language];
    if (same && _language) {
        return;
    }
    _description = [description copy];
    _subtitle = [subtitle copy];
    _language = language;
    _translatedDescription = nil;
    _translatedSubtitle = nil;
    _showing = NO;
    _translating = NO;
    _autoAttempted = NO;
    _incomplete = NO;
    _generation++;
    _needsDescription = _description.length &&
        LCUpdaterTextNeedsTranslation(_description, language);
    _needsSubtitle = _subtitle.length &&
        LCUpdaterTextNeedsTranslation(_subtitle, language);
}
- (NSString *)displayDescription {
    return _showing && _translatedDescription.length
        ? _translatedDescription : _description;
}
- (NSString *)displaySubtitle {
    return _showing && _translatedSubtitle.length
        ? _translatedSubtitle : _subtitle;
}
- (BOOL)hasTranslation {
    return _translatedDescription.length || _translatedSubtitle.length;
}
- (BOOL)showsToggle {
    return _needsDescription || _needsSubtitle ||
        _showing || _translating;
}
- (NSString *)toggleTitle {
    if (_translating) {
        return LCLocalized(@"Translating…");
    }
    return _showing ? LCLocalized(@"Original")
                    : LCLocalized(@"Translate");
}
- (void)startFromHost:(UIViewController * _Nullable)host
               manual:(BOOL)manual
               reload:(void (^)(void))reload {
    if (_translating || (!_needsDescription && !_needsSubtitle)) {
        return;
    }
    _translating = YES;
    if (reload) {
        reload();
    }
    NSUInteger generation = _generation;
    NSString *language = _language;
    __block NSUInteger pending =
        (_needsDescription ? 1 : 0) + (_needsSubtitle ? 1 : 0);
    __block NSString *descriptionResult = nil;
    __block NSString *subtitleResult = nil;
    __block NSString *firstError = nil;
    __weak typeof(self) weakSelf = self;
    void (^finishOne)(void) = ^{
        LCUpdaterDescriptionTranslator *translator = weakSelf;
        if (!translator || translator->_generation != generation) {
            return;
        }
        if (--pending > 0) {
            return;
        }
        translator->_translating = NO;
        if (firstError.length && !descriptionResult.length &&
            !subtitleResult.length) {
            if (reload) {
                reload();
            }
            if (manual && host) {
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:LCLocalized(@"Translation Failed")
                                     message:firstError
                              preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction
                    actionWithTitle:LCLocalized(@"OK")
                              style:UIAlertActionStyleDefault handler:nil]];
                [host presentViewController:alert animated:YES
                                 completion:nil];
            }
            return;
        }
        // Partial success still shows what translated; the field
        // that failed keeps its original text.
        translator->_translatedDescription = descriptionResult;
        translator->_translatedSubtitle = subtitleResult;
        translator->_incomplete = firstError.length > 0;
        translator->_showing = YES;
        if (reload) {
            reload();
        }
    };
    if (_needsDescription) {
        LCUpdaterTranslateText(_description, language,
            ^(NSString *result, NSString *error) {
            if (result.length) {
                descriptionResult = result;
            } else if (!firstError.length) {
                firstError = error;
            }
            finishOne();
        });
    }
    if (_needsSubtitle) {
        LCUpdaterTranslateText(_subtitle, language,
            ^(NSString *result, NSString *error) {
            if (result.length) {
                subtitleResult = result;
            } else if (!firstError.length) {
                firstError = error;
            }
            finishOne();
        });
    }
}
- (void)autoTranslateWithReload:(void (^)(void))reload {
    if (_autoAttempted || _translating || _showing ||
        [self hasTranslation] ||
        (!_needsDescription && !_needsSubtitle) ||
        !LCUpdaterTranslationAPIKeyRead()) {
        return;
    }
    _autoAttempted = YES;
    [self startFromHost:nil manual:NO reload:reload];
}
- (void)toggleFromHost:(UIViewController *)host
                reload:(void (^)(void))reload {
    if (_translating) {
        return;
    }
    if (_showing) {
        _showing = NO;
        if (reload) {
            reload();
        }
        return;
    }
    if ([self hasTranslation] && !_incomplete) {
        _showing = YES;
        if (reload) {
            reload();
        }
        return;
    }
    if (!LCUpdaterTranslationAPIKeyRead()) {
        LCUpdaterTranslationSettingsViewController *settings =
            [[LCUpdaterTranslationSettingsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [host.navigationController pushViewController:settings
                                             animated:YES];
        return;
    }
    [self startFromHost:host manual:YES reload:reload];
}
@end

// Full release notes in a scrollable view — never truncated to a footer.
// markdown=YES renders GitHub release bodies as Markdown (headings,
// bold, lists, links); NO keeps plain prose (e.g. the Token help).
static void LCUpdaterPresentFullNotes(UIViewController *host, NSString *title, NSString *notes, BOOL markdown) {
    UIViewController *presenter = host ?: LCUpdaterHostTopViewController();
    if (!presenter) { return; }
    UIViewController *page = [[UIViewController alloc] init];
    page.title = title.length ? title : LCLocalized(@"Release Notes");
    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectZero];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.selectable = YES;
    textView.font = LCScaledFont(15, UIFontWeightRegular);
    textView.textColor = [UIColor labelColor];
    textView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    textView.textContainerInset = UIEdgeInsetsMake(16, 16, 16, 16);
    NSString *plain = notes.length ? notes : LCLocalized(@"This release did not include update notes.");
    if (markdown) {
        NSAttributedString *parsed = LCMarkdownAttributedString(plain, 0, [UIColor labelColor]);
        if (parsed) {
            textView.attributedText = parsed;
        } else {
            textView.text = plain;
        }
    } else {
        textView.text = plain;
    }
    [page.view addSubview:textView];
    [NSLayoutConstraint activateConstraints:@[
        [textView.leadingAnchor constraintEqualToAnchor:page.view.leadingAnchor],
        [textView.trailingAnchor constraintEqualToAnchor:page.view.trailingAnchor],
        [textView.topAnchor constraintEqualToAnchor:page.view.topAnchor],
        [textView.bottomAnchor constraintEqualToAnchor:page.view.bottomAnchor]
    ]];
    __weak UIViewController *weakPage = page;
    UIBarButtonItem *doneItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Done")
                style:UIBarButtonItemStyleDone
               target:nil action:nil];
    doneItem.primaryAction = [UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakPage dismissViewControllerAnimated:YES completion:nil];
    }];
    page.navigationItem.rightBarButtonItem = doneItem;
    if (markdown && notes.length) {
        __block BOOL showingTranslation = NO;
        __block NSString *translated = nil;
        __weak UITextView *weakText = textView;
        void (^applyText)(NSString *) = ^(NSString *text) {
            NSAttributedString *parsed =
                LCMarkdownAttributedString(text, 0, [UIColor labelColor]);
            if (parsed) {
                weakText.attributedText = parsed;
            } else {
                weakText.text = text;
            }
        };
        UIBarButtonItem *translateItem = [[UIBarButtonItem alloc]
            initWithTitle:LCLocalized(@"Translate")
                    style:UIBarButtonItemStylePlain
                   target:nil action:nil];
        __weak UIBarButtonItem *weakItem = translateItem;
        void (^toggleTranslation)(void) = ^{
            if (showingTranslation) {
                showingTranslation = NO;
                weakItem.title = LCLocalized(@"Translate");
                applyText(plain);
                return;
            }
            if (translated.length) {
                showingTranslation = YES;
                weakItem.title = LCLocalized(@"Original");
                applyText(translated);
                return;
            }
            if (!LCUpdaterTranslationAPIKeyRead()) {
                UIViewController *settings =
                    [[LCUpdaterTranslationSettingsViewController alloc]
                        initWithStyle:UITableViewStyleInsetGrouped];
                [weakPage.navigationController pushViewController:settings
                                                         animated:YES];
                return;
            }
            weakItem.enabled = NO;
            weakItem.title = LCLocalized(@"Translating…");
            LCUpdaterTranslateText(plain, LCUpdaterTranslationTargetLanguage(),
                ^(NSString *result, NSString *error) {
                weakItem.enabled = YES;
                if (result.length) {
                    translated = result;
                    showingTranslation = YES;
                    weakItem.title = LCLocalized(@"Original");
                    applyText(result);
                } else {
                    weakItem.title = LCLocalized(@"Translate");
                    UIAlertController *alert = [UIAlertController
                        alertControllerWithTitle:LCLocalized(@"Translation Failed")
                                         message:error
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [alert addAction:[UIAlertAction
                        actionWithTitle:LCLocalized(@"OK")
                                  style:UIAlertActionStyleDefault handler:nil]];
                    [weakPage presentViewController:alert animated:YES
                                         completion:nil];
                }
            });
        };
        translateItem.primaryAction = [UIAction actionWithHandler:
            ^(__unused UIAction *action) { toggleTranslation(); }];
        if (LCUpdaterTextNeedsTranslation(
                plain, LCUpdaterTranslationTargetLanguage())) {
            page.navigationItem.leftBarButtonItem = translateItem;
        }
        if (LCUpdaterTextNeedsTranslation(
                plain, LCUpdaterTranslationTargetLanguage()) &&
            LCUpdaterTranslationAPIKeyRead()) {
            // Auto-translate on open; the button then toggles
            // Original/Translate like a manual tap would.
            dispatch_async(dispatch_get_main_queue(), ^{
                toggleTranslation();
            });
        }
    }
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [presenter presentViewController:nav animated:YES completion:nil];
}

static char kLCUpdaterTableHeaderHostAssociation;
static char kLCUpdaterTableHeaderSignatureAssociation;

static UIView *LCUpdaterTableHeaderHost(UITableView *tableView) {
    UIView *host = objc_getAssociatedObject(tableView, &kLCUpdaterTableHeaderHostAssociation);
    if (!host) {
        host = [[UIView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(tableView, &kLCUpdaterTableHeaderHostAssociation,
                                 host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return host;
}

static NSString *LCTableHeaderMetricsSignature(UITableView *tableView) {
    CGFloat width = tableView.bounds.size.width;
    NSString *category = tableView.traitCollection.preferredContentSizeCategory ?:
        UIApplication.sharedApplication.preferredContentSizeCategory;
    BOOL bold = UIAccessibilityIsBoldTextEnabled();
    return [NSString stringWithFormat:@"%.2f|%@|%d", width, category ?: @"", bold ? 1 : 0];
}

static BOOL LCTableHeaderNeedsRefresh(UITableView *tableView, CGFloat width) {
    if (width < 1.0) {
        return NO;
    }
    UIView *header = tableView.tableHeaderView;
    if (!header) {
        return YES;
    }
    NSString *stored = objc_getAssociatedObject(tableView,
                                                &kLCUpdaterTableHeaderSignatureAssociation);
    NSString *current = LCTableHeaderMetricsSignature(tableView);
    return fabs(header.frame.size.width - width) > 0.5 ||
        header.frame.size.height < 1.0 ||
        ![stored ?: @"" isEqualToString:current];
}

static void LCSizeTableHeader(UITableView *tableView, UIView *header) {
    if (!header) {
        tableView.tableHeaderView = nil;
        return;
    }
    CGFloat width = tableView.bounds.size.width;
    if (width < 1.0) {
        return;
    }
    UIView *host = LCUpdaterTableHeaderHost(tableView);
    CGFloat previousHeight = (tableView.tableHeaderView == host) ? host.frame.size.height : 0;
    for (UIView *subview in [host.subviews copy]) {
        [subview removeFromSuperview];
    }
    host.translatesAutoresizingMaskIntoConstraints = YES;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:host.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:host.bottomAnchor]
    ]];
    host.frame = CGRectMake(0, 0, width, 1);
    CGSize size = [host systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = MAX(ceil(size.height), 1.0);
    host.frame = CGRectMake(0, 0, width, height);
    tableView.tableHeaderView = host;
    objc_setAssociatedObject(tableView, &kLCUpdaterTableHeaderSignatureAssociation,
                             LCTableHeaderMetricsSignature(tableView),
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (previousHeight > 1.0 && fabs(height - previousHeight) > 0.5 &&
        tableView.contentOffset.y > -tableView.adjustedContentInset.top) {
        CGFloat minimumY = -tableView.adjustedContentInset.top;
        CGFloat maximumY = MAX(minimumY,
            tableView.contentSize.height - tableView.bounds.size.height +
            tableView.adjustedContentInset.bottom);
        CGPoint offset = tableView.contentOffset;
        offset.y = MIN(MAX(offset.y + height - previousHeight, minimumY), maximumY);
        tableView.contentOffset = offset;
    }
}

#pragma mark - Shared snapshot helpers

static NSUInteger LCUpdaterSourceWarningCount(LCUpdaterSnapshot *snapshot) {
    NSUInteger count = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    return count;
}

static void LCUpdaterRefreshAfterSourceChange(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
}

/// Ignore/restore only changes match classification, so a cache-only
/// rebuild (no network) is enough to update badge and filters.
static void LCUpdaterRefreshAfterIgnoreChange(void) {
    [[LCUpdaterService sharedService] refreshCacheOnlyWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
}

static BOOL LCUpdaterIgnoreApp(NSString *appName, NSString *bundleIdentifier) {
    if (!bundleIdentifier.length) {
        return NO;
    }
    [[LCUpdaterService sharedService] ignoreAppName:appName
                                  forBundleIdentifier:bundleIdentifier];
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterRefreshAfterIgnoreChange();
    return YES;
}

static BOOL LCUpdaterIgnoreMatch(LCAppUpdateMatch *match) {
    return LCUpdaterIgnoreApp(match.installed.displayName,
                              match.installed.bundleIdentifier);
}

static void LCUpdaterRestoreIgnoredBundle(NSString *bundleIdentifier) {
    [[LCUpdaterService sharedService]
        removeIgnoredAppForBundleIdentifier:bundleIdentifier];
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterRefreshAfterIgnoreChange();
}

static LCAppUpdateMatch *LCUpdaterMatchForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier);
    if (bundle.length == 0) {
        return nil;
    }
    NSArray *matches = [(snapshot.updates ?: @[]) arrayByAddingObjectsFromArray:snapshot.upToDate ?: @[]];
    for (LCAppUpdateMatch *match in matches) {
        if ([LCTrimmedBundleIdentifier(match.installed.bundleIdentifier)
                caseInsensitiveCompare:bundle] == NSOrderedSame) {
            return match;
        }
    }
    return nil;
}

static LCInstalledApp *LCUpdaterInstalledAppForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier);
    if (bundle.length == 0) {
        return nil;
    }
    for (LCInstalledApp *app in snapshot.installedApps) {
        if ([LCTrimmedBundleIdentifier(app.bundleIdentifier)
                caseInsensitiveCompare:bundle] == NSOrderedSame) {
            return app;
        }
    }
    return nil;
}

static LCSourceStatus *LCUpdaterFirstWarningStatus(LCUpdaterSnapshot *snapshot) {
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    return nil;
}

static NSString * const kReopenHintShownKey = @"LCAppUpdaterReopenHintShown";

// Combined table header for the main tabs: a warning button naming the failing/cached sources when there is one
// (tapping it opens THAT source's detail page, not just the list); and,
// the first time the
// plugin is ever opened, a one-line hint that long-pressing LC's bottom tab
// bar reopens it (shown once, then the flag is set).
static UIView *LCMakeTabHeader(CGFloat width,
                               LCUpdaterSnapshot *snapshot,
                               NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable displayMap,
                               void (^warningHandler)(LCSourceStatus *status),
                               BOOL showReopenHint) {
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    NSUInteger warningCount = LCUpdaterSourceWarningCount(snapshot);
    if (warningCount > 0) {
        LCSourceStatus *first = LCUpdaterFirstWarningStatus(snapshot);
        NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
            displayMap ?: LCUpdaterSourceDisplayMap(snapshot);
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForStatus(first, map);
        NSString *firstName = identity.wideDisplayName;
        NSString *firstAccessible = identity.accessibleLabel ?: firstName;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
        NSString *title = nil;
        NSString *accessibleTitle = nil;
        if (warningCount == 1 && firstName.length) {
            title = LCLocalizedFormat(@"%@ failed to load or is using cache; results may be stale", firstName);
            accessibleTitle =
                LCLocalizedFormat(@"%@ failed to load or is using cache; results may be stale", firstAccessible);
        } else if (firstName.length) {
            title = LCLocalizedFormat(@"Sources failed or cached: %lu (%@ and others); results may be stale",
                                      (unsigned long)warningCount, firstName);
            accessibleTitle =
                LCLocalizedFormat(@"Sources failed or cached: %lu (%@ and others); results may be stale",
                                  (unsigned long)warningCount, firstAccessible);
        } else {
            title = LCLocalizedFormat(@"Sources failed or cached: %lu; results may be stale", (unsigned long)warningCount);
            accessibleTitle = title;
        }
        config.title = title;
        config.titleLineBreakMode = NSLineBreakByWordWrapping;
        config.imagePadding = 8;
        config.contentInsets = NSDirectionalEdgeInsetsMake(10, 12, 10, 12);
        config.baseForegroundColor = [UIColor labelColor];
        button.configuration = config;
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        button.titleLabel.font = LCScaledFont(13, UIFontWeightMedium);
        button.titleLabel.numberOfLines = 0;
        button.titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisVertical];
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
        button.backgroundColor = [[UIColor systemOrangeColor] colorWithAlphaComponent:0.14];
        button.layer.cornerRadius = 10;
        button.layer.cornerCurve = kCACornerCurveContinuous;
        button.accessibilityLabel = accessibleTitle;
        button.accessibilityHint = LCLocalized(@"Tap to open this source's details");
        [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            if (warningHandler) { warningHandler(LCUpdaterFirstWarningStatus(snapshot)); }
        }] forControlEvents:UIControlEventTouchUpInside];
        [rows addObject:button];
    }
    if (showReopenHint && ![[NSUserDefaults standardUserDefaults] boolForKey:kReopenHintShownKey]) {
        UILabel *hint = [[UILabel alloc] init];
        hint.translatesAutoresizingMaskIntoConstraints = NO;
        hint.font = LCScaledFont(12, UIFontWeightRegular);
        hint.textColor = [UIColor secondaryLabelColor];
        hint.numberOfLines = 0;
        hint.textAlignment = NSTextAlignmentCenter;
        hint.adjustsFontForContentSizeCategory = YES;
        hint.text = LCLocalized(@"Tip: you can also long-press LiveContainer's bottom tab bar to open the plugin.");
        [rows addObject:hint];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kReopenHintShownKey];
    }
    if (rows.count == 0) { return nil; }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-2]
    ]];
    return wrap;
}

#pragma mark - App row cell

@interface LCUpdaterAppCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *sourceLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) NSString *iconToken;
@property (nonatomic, strong) UILabel *metaLabel; // size · date · notes first line
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToAction;
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToEdge;
- (void)applyIcon:(UIImage *)icon;
- (void)applyIconURL:(NSURL *)iconURL;
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style;
- (void)setActionEnabled:(BOOL)enabled;
- (void)setMetaText:(NSString *)text;
- (void)setActionAccessibilityLabel:(NSString *)label;
- (void)configureTitle:(NSString *)title
           versionFrom:(NSString *)from
             versionTo:(NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(NSString *)secondary
               source:(NSString *)source
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style;
@end

@implementation LCUpdaterAppCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _iconView = LCMakeAppIconView();
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledMono(13, UIFontWeightMedium);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.numberOfLines = 1;
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 2;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sourceLabel = [[UILabel alloc] init];
        _sourceLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _sourceLabel.textColor = [UIColor secondaryLabelColor];
        _sourceLabel.numberOfLines = 1;
        _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sourceLabel.adjustsFontForContentSizeCategory = YES;
        _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"Update"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        // VoiceOver: the button is a separate element from the row itself.
        // Row tap opens version history; button tap installs/updates.
        _actionButton.accessibilityHint = LCLocalized(@"Downloads first, then confirms before handing off to LiveContainer");
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _metaLabel.hidden = YES;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _versionLabel, _subtitleLabel, _sourceLabel, _metaLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 3.0; // 1.5.0: was 5.0
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:text];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:kAppIconSize],
            [_iconView.heightAnchor constraintEqualToConstant:kAppIconSize],
            [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY],
            [text.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:kIconTextGap],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
        _textTrailingToAction = [text.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap];
        _textTrailingToEdge = [text.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin];
        _textTrailingToAction.active = YES;
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(self.iconView);
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)setMetaText:(NSString *)text {
    self.metaLabel.text = text.length ? text : nil;
    self.metaLabel.hidden = text.length == 0;
}
- (void)setActionAccessibilityLabel:(NSString *)label {
    // e.g. "更新 WeChat 到 3.8.0" — distinct from the row, which opens history.
    self.actionButton.accessibilityLabel = label.length ? label : nil;
}
- (void)applyIcon:(UIImage *)icon {
    self.iconToken = nil;
    LCApplyIcon(self.iconView, icon);
}
- (void)applyIconURL:(NSURL *)iconURL {
    NSString *token = iconURL.absoluteString;
    self.iconToken = token;
    LCApplyIcon(self.iconView, nil);
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterAppCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell.iconView, image);
    }];
}
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style {
    LCStylePillButton(self.actionButton, title, style);
    self.actionButton.layer.cornerRadius = kActionPillRadius;
}
- (void)setActionEnabled:(BOOL)enabled {
    self.actionButton.enabled = enabled;
    self.actionButton.alpha = enabled ? 1.0 : 0.5;
}
- (void)configureTitle:(NSString *)title
           versionFrom:(NSString *)from
             versionTo:(NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(NSString *)secondary
               source:(NSString *)source
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style {
    self.titleLabel.text = title;
    self.versionLabel.attributedText = LCVersionTransitionText(from, to, emphasizeNew);
    self.versionLabel.hidden = (from.length + to.length) == 0;
    self.subtitleLabel.text = secondary.length ? secondary : nil;
    self.subtitleLabel.hidden = secondary.length == 0;
    self.sourceLabel.text = source.length ? source : nil;
    self.sourceLabel.hidden = source.length == 0;
    BOOL hasAction = actionTitle.length > 0;
    if (hasAction) {
        [self setActionTitle:actionTitle style:style];
        self.actionButton.alpha = 1.0;
        self.actionButton.enabled = YES;
    } else {
        self.actionButton.alpha = 0.0;
        self.actionButton.enabled = NO;
    }
    self.actionButton.hidden = !hasAction;
    _textTrailingToAction.active = hasAction;
    _textTrailingToEdge.active = !hasAction;
    [self setMetaText:nil];
    self.actionButton.accessibilityLabel = nil;
    self.actionButton.accessibilityHint = hasAction
        ? LCLocalized(@"Downloads first, then confirms before handing off to LiveContainer") : nil;
    self.actionButton.accessibilityElementsHidden = !hasAction;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.iconToken = nil;
    self.iconView.image = nil;
    self.iconView.tintColor = nil;
    self.actionButton.hidden = YES;
    self.actionButton.alpha = 1.0;
    self.actionButton.enabled = NO;
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.accessibilityLabel = nil;
    self.actionButton.accessibilityHint = nil;
    self.actionButton.accessibilityElementsHidden = YES;
    self.accessibilityLabel = nil;
    self.accessibilityHint = nil;
    [self setMetaText:nil];
    self.accessoryType = UITableViewCellAccessoryNone;
}
@end

#pragma mark - Version history cell

@interface LCUpdaterVersionCell : UITableViewCell
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *notesLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UIButton *expandButton;
@property (nonatomic, strong) UIButton *translateButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) void (^expandHandler)(void);
@property (nonatomic, copy) void (^translateHandler)(void);
- (void)setNotesExpanded:(BOOL)expanded hasMore:(BOOL)hasMore;
- (void)setTranslateTitle:(nullable NSString *)title;
@end

@implementation LCUpdaterVersionCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _versionLabel.textColor = [UIColor labelColor];
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        LCStyleCurrentBadge(_badgeLabel);
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        LCActivateFixedSize(_badgeLabel, kCurrentBadgeWidth, kCurrentBadgeHeight);
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _notesLabel = [[UILabel alloc] init];
        _notesLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _notesLabel.textColor = [UIColor secondaryLabelColor];
        _notesLabel.numberOfLines = 3;
        _notesLabel.adjustsFontForContentSizeCategory = YES;
        _notesLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"Install"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _expandButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _expandButton.translatesAutoresizingMaskIntoConstraints = NO;
        _expandButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        UIButtonConfiguration *expandConfig = [UIButtonConfiguration plainButtonConfiguration];
        expandConfig.contentInsets = NSDirectionalEdgeInsetsMake(4, 0, 4, 8);
        expandConfig.baseForegroundColor = [UIColor systemBlueColor];
        expandConfig.title = LCLocalized(@"Expand");
        _expandButton.configuration = expandConfig;
        _expandButton.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
        _expandButton.hidden = YES;
        [_expandButton addTarget:self action:@selector(handleExpand) forControlEvents:UIControlEventTouchUpInside];
        _translateButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _translateButton.translatesAutoresizingMaskIntoConstraints = NO;
        _translateButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        UIButtonConfiguration *translateConfig = [UIButtonConfiguration plainButtonConfiguration];
        translateConfig.contentInsets = NSDirectionalEdgeInsetsMake(4, 0, 4, 8);
        translateConfig.baseForegroundColor = [UIColor systemBlueColor];
        translateConfig.title = LCLocalized(@"Translate");
        _translateButton.configuration = translateConfig;
        _translateButton.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
        _translateButton.hidden = YES;
        [_translateButton addTarget:self action:@selector(handleTranslate) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *notesActions = [[UIStackView alloc] initWithArrangedSubviews:@[_expandButton, _translateButton]];
        notesActions.axis = UILayoutConstraintAxisHorizontal;
        notesActions.spacing = 16;
        notesActions.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[_versionLabel, _badgeLabel]];
        header.axis = UILayoutConstraintAxisHorizontal;
        header.alignment = UIStackViewAlignmentCenter;
        header.spacing = 8;
        header.translatesAutoresizingMaskIntoConstraints = NO;
        [_versionLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_versionLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:header];
        UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[_metaLabel, _notesLabel, notesActions]];
        body.axis = UILayoutConstraintAxisVertical;
        body.alignment = UIStackViewAlignmentLeading;
        body.spacing = 6;
        body.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:body];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [header.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [header.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [header.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap],
            [header.heightAnchor constraintGreaterThanOrEqualToConstant:kActionPillHeight],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
            [body.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [body.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [body.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:6],
            [body.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY],
            [_metaLabel.widthAnchor constraintEqualToAnchor:body.widthAnchor],
            [_notesLabel.widthAnchor constraintEqualToAnchor:body.widthAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleExpand {
    if (self.expandHandler) {
        self.expandHandler();
    }
}
- (void)handleTranslate {
    if (self.translateHandler) {
        self.translateHandler();
    }
}
- (void)setTranslateTitle:(NSString *)title {
    _translateButton.hidden = !title.length;
    if (title.length) {
        UIButtonConfiguration *config = _translateButton.configuration;
        config.title = title;
        _translateButton.configuration = config;
        _translateButton.accessibilityLabel = title;
        _translateButton.enabled = ![title isEqualToString:LCLocalized(@"Translating…")];
    }
}
- (void)setNotesExpanded:(BOOL)expanded hasMore:(BOOL)hasMore {
    _notesLabel.numberOfLines = expanded ? 0 : 3;
    _expandButton.hidden = !hasMore;
    UIButtonConfiguration *config = _expandButton.configuration;
    config.title = expanded ? LCLocalized(@"Collapse") : LCLocalized(@"Expand");
    _expandButton.configuration = config;
    _expandButton.accessibilityLabel = config.title;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.expandHandler = nil;
    self.translateHandler = nil;
    [self setTranslateTitle:nil];
    [self setNotesExpanded:NO hasMore:NO];
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
    self.actionButton.accessibilityLabel = nil;
}
@end

#pragma mark - Source row cell

typedef NS_ENUM(NSInteger, LCUpdaterSourceHealth) {
    LCUpdaterSourceHealthHealthy = 0,
    LCUpdaterSourceHealthCached,
    LCUpdaterSourceHealthFailed
};

@interface LCUpdaterSourceCell : UITableViewCell
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;
- (void)setGitHubBadge:(BOOL)github;
- (void)setHealth:(LCUpdaterSourceHealth)health;
- (void)setTypeBadge:(NSString *)text color:(UIColor *)color;
@end

@implementation LCUpdaterSourceCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _statusDot = [[UIView alloc] init];
        _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
        _statusDot.layer.cornerRadius = 4.0;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        LCStyleTypeBadge(_badgeLabel, NO);
        LCActivateFixedSize(_badgeLabel, kTypeBadgeWidth, kTypeBadgeHeight);
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 2; // 1.5.0: was 3 (URL line dropped)
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_statusDot];
        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_badgeLabel];
        [self.contentView addSubview:_detailLabel];
        [NSLayoutConstraint activateConstraints:@[
            [_statusDot.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_statusDot.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_statusDot.widthAnchor constraintEqualToConstant:8],
            [_statusDot.heightAnchor constraintEqualToConstant:8],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:10],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.leadingAnchor constant:-8],
            [_badgeLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-4],
            [_badgeLabel.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_detailLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_detailLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.trailingAnchor],
            [_detailLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:5],
            [_detailLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY]
        ]];
    }
    return self;
}
- (void)setGitHubBadge:(BOOL)github {
    LCStyleTypeBadge(self.badgeLabel, github);
}
- (void)setTypeBadge:(NSString *)text color:(UIColor *)color {
    BOOL github = [text.lowercaseString containsString:@"github"];
    (void)color;
    [self setGitHubBadge:github];
}
- (void)setHealth:(LCUpdaterSourceHealth)health {
    UIColor *color = [UIColor systemGreenColor];
    if (health == LCUpdaterSourceHealthCached) {
        color = [UIColor systemOrangeColor];
    } else if (health == LCUpdaterSourceHealthFailed) {
        color = [UIColor systemRedColor];
    }
    self.statusDot.backgroundColor = color;
}
@end

#pragma mark - Recommended sources

/// Built-in recommended JSON sources (LCUpdaterRecommendedSources):
/// header + Add All, one row per source (name, URL, Add/Added pill).
/// Tapping a row or its pill adds that source; already-configured
/// sources show Added and are inert. Dedupe uses LCUpdaterExistingJSONSourceKeys /
/// LCUpdaterJSONSourceIsConfigured (canonical identity), so host-case / trailing-slash / default-port
/// variants of a recommended URL also count as added. Adding goes
/// through the usual source-change refresh; a host that also shows
/// manual entry (the Add Source sheet) gets onSourcesChanged so its
/// preview dedupe stays current.
@interface LCUpdaterRecommendedSourcesView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy, nullable) void (^onSourcesChanged)(void);
- (void)refreshState;
@end

@implementation LCUpdaterRecommendedSourcesView {
    NSArray<NSDictionary<NSString *, NSString *> *> *_sources;
    NSMutableArray<UIButton *> *_addButtons;
    UIButton *_addAllButton;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _sources = LCUpdaterRecommendedSources();
        _addButtons = [NSMutableArray array];

        UILabel *header = [[UILabel alloc] init];
        header.text = LCLocalized(@"Recommended Sources");
        header.font = LCScaledFont(14, UIFontWeightSemibold);
        header.textColor = [UIColor labelColor];
        header.adjustsFontForContentSizeCategory = YES;
        header.accessibilityTraits = UIAccessibilityTraitHeader;
        [header setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
        _addAllButton = LCMakePillButton(LCLocalized(@"Add All"),
                                         LCPillStylePrimary);
        [_addAllButton addTarget:self action:@selector(addAllSources)
                forControlEvents:UIControlEventTouchUpInside];
        UIStackView *headerRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[header, _addAllButton]];
        headerRow.axis = UILayoutConstraintAxisHorizontal;
        headerRow.alignment = UIStackViewAlignmentCenter;
        headerRow.spacing = 10;

        NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObject:headerRow];
        for (NSUInteger i = 0; i < _sources.count; i++) {
            NSDictionary<NSString *, NSString *> *source = _sources[i];
            UILabel *name = [[UILabel alloc] init];
            name.text = source[LCUpdaterRecommendedSourceNameKey];
            name.font = LCScaledFont(14, UIFontWeightSemibold);
            name.textColor = [UIColor labelColor];
            name.adjustsFontForContentSizeCategory = YES;
            name.lineBreakMode = NSLineBreakByTruncatingTail;
            UILabel *url = [[UILabel alloc] init];
            url.text = source[LCUpdaterRecommendedSourceURLKey];
            url.font = LCScaledFont(11, UIFontWeightRegular);
            url.textColor = [UIColor secondaryLabelColor];
            url.adjustsFontForContentSizeCategory = YES;
            url.lineBreakMode = NSLineBreakByTruncatingMiddle;
            for (UILabel *label in @[name, url]) {
                // The pill carries the row for VoiceOver (label +
                // URL value); the visible labels would only repeat it.
                label.accessibilityElementsHidden = YES;
                [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                       forAxis:UILayoutConstraintAxisHorizontal];
            }
            UIStackView *labels = [[UIStackView alloc]
                initWithArrangedSubviews:@[name, url]];
            labels.axis = UILayoutConstraintAxisVertical;
            labels.spacing = 1;
            UIButton *addButton = LCMakePillButton(LCLocalized(@"Add"),
                                                   LCPillStyleSecondary);
            addButton.tag = (NSInteger)i;
            [addButton addTarget:self action:@selector(addSourceFromButton:)
                forControlEvents:UIControlEventTouchUpInside];
            [_addButtons addObject:addButton];
            UIStackView *row = [[UIStackView alloc]
                initWithArrangedSubviews:@[labels, addButton]];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.alignment = UIStackViewAlignmentCenter;
            row.spacing = 10;
            row.layoutMargins = UIEdgeInsetsMake(6, 12, 6, 12);
            row.layoutMarginsRelativeArrangement = YES;
            row.backgroundColor = [UIColor tertiarySystemFillColor];
            row.layer.cornerRadius = 12;
            row.layer.cornerCurve = kCACornerCurveContinuous;
            row.tag = (NSInteger)i;
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                initWithTarget:self action:@selector(addSourceFromRow:)];
            tap.delegate = self;
            [row addGestureRecognizer:tap];
            [rows addObject:row];
        }

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 6;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(refreshState)
                name:LCUpdaterSourcesDidChangeNotification object:nil];
        [self refreshState];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
/// Canonical dedupe keys of the configured JSON sources.
- (NSSet<NSString *> *)existingSourceKeys {
    NSMutableArray<NSString *> *strings = [NSMutableArray array];
    for (NSURL *url in [[LCUpdaterService sharedService] jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [strings addObject:url.absoluteString];
        }
    }
    return LCUpdaterExistingJSONSourceKeys(strings);
}
- (BOOL)sourceIsAdded:(NSDictionary<NSString *, NSString *> *)source
        existingKeys:(NSSet<NSString *> *)existingKeys {
    return LCUpdaterJSONSourceIsConfigured(
        source[LCUpdaterRecommendedSourceURLKey], existingKeys);
}
- (void)refreshState {
    NSSet<NSString *> *existingKeys = [self existingSourceKeys];
    BOOL allAdded = _sources.count > 0;
    for (NSUInteger i = 0; i < _sources.count; i++) {
        NSDictionary<NSString *, NSString *> *source = _sources[i];
        NSString *name = source[LCUpdaterRecommendedSourceNameKey];
        BOOL added = [self sourceIsAdded:source existingKeys:existingKeys];
        allAdded = allAdded && added;
        UIButton *button = _addButtons[i];
        LCStylePillButton(button,
            added ? LCLocalized(@"Added") : LCLocalized(@"Add"),
            added ? LCPillStyleNeutral : LCPillStyleSecondary);
        button.enabled = !added;
        button.accessibilityLabel = added
            ? LCLocalizedFormat(@"%@, %@", name, LCLocalized(@"Added"))
            : LCLocalizedFormat(@"Add %@", name);
        button.accessibilityValue =
            source[LCUpdaterRecommendedSourceURLKey];
        button.accessibilityHint = added ? nil
            : LCLocalized(@"Adds this source");
        button.accessibilityTraits = UIAccessibilityTraitButton |
            (added ? UIAccessibilityTraitNotEnabled : 0);
    }
    LCStylePillButton(_addAllButton,
        allAdded ? LCLocalized(@"Added") : LCLocalized(@"Add All"),
        allAdded ? LCPillStyleNeutral : LCPillStylePrimary);
    _addAllButton.enabled = !allAdded;
    _addAllButton.accessibilityLabel = allAdded
        ? LCLocalizedFormat(@"%@, %@",
              LCLocalized(@"Recommended Sources"), LCLocalized(@"Added"))
        : LCLocalized(@"Add all recommended sources");
    _addAllButton.accessibilityTraits = UIAccessibilityTraitButton |
        (allAdded ? UIAccessibilityTraitNotEnabled : 0);
}
/// Adds every not-yet-configured source in `indexes`; returns how
/// many were actually added. Already-added entries are skipped, so
/// a double tap (row gesture + pill) can never duplicate a source.
- (NSUInteger)addSourcesAtIndexes:(NSArray<NSNumber *> *)indexes {
    NSUInteger added = 0;
    for (NSNumber *index in indexes) {
        NSDictionary<NSString *, NSString *> *source =
            _sources[index.unsignedIntegerValue];
        if ([self sourceIsAdded:source
                   existingKeys:[self existingSourceKeys]]) {
            continue;
        }
        NSError *error = [[LCUpdaterService sharedService]
            addJSONSourceURLString:source[LCUpdaterRecommendedSourceURLKey]];
        if (!error) {
            added++;
        }
    }
    return added;
}
- (void)finishAdding:(NSUInteger)added {
    // Retain across the refresh: it reloads the hosting table, which
    // can release this view (empty-state cell) mid-handler.
    LCUpdaterRecommendedSourcesView *strongSelf = self;
    [strongSelf refreshState];
    if (added == 0) {
        LCUpdaterNotifyHaptic(NO);
        return;
    }
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterRefreshAfterSourceChange();
    if (strongSelf.onSourcesChanged) {
        strongSelf.onSourcesChanged();
    }
}
- (void)addSourceAtIndex:(NSUInteger)index {
    if (index >= _sources.count) {
        return;
    }
    // Tapping an Added row is inert, not an error.
    if ([self sourceIsAdded:_sources[index]
               existingKeys:[self existingSourceKeys]]) {
        [self refreshState];
        return;
    }
    [self finishAdding:[self addSourcesAtIndexes:@[@(index)]]];
}
- (void)addSourceFromButton:(UIButton *)button {
    [self addSourceAtIndex:(NSUInteger)button.tag];
}
- (void)addSourceFromRow:(UITapGestureRecognizer *)tap {
    [self addSourceAtIndex:(NSUInteger)tap.view.tag];
}
- (void)addAllSources {
    NSMutableArray<NSNumber *> *indexes = [NSMutableArray array];
    for (NSUInteger i = 0; i < _sources.count; i++) {
        [indexes addObject:@(i)];
    }
    [self finishAdding:[self addSourcesAtIndexes:indexes]];
}
/// Row taps add the source; touches on the pill itself go to the
/// pill only, so one tap never fires both paths.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    for (UIView *view = touch.view; view && view != gestureRecognizer.view;
         view = view.superview) {
        if ([view isKindOfClass:[UIButton class]]) {
            return NO;
        }
    }
    return YES;
}
@end

#pragma mark - Empty state cell

@interface LCUpdaterEmptyCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, strong) UIButton *secondaryActionButton;
@property (nonatomic, copy) void (^secondaryActionHandler)(void);
- (void)setSecondaryActionTitle:(NSString * _Nullable)title
                        handler:(void (^ _Nullable)(void))handler;
/// Opt-in per configuration, like the secondary action: configure
/// hides it again so a reused cell never leaks the list (or its
/// callback) into an unrelated empty state.
- (void)setRecommendedSourcesVisible:(BOOL)visible
                    onSourcesChanged:(void (^ _Nullable)(void))handler;
@end

@implementation LCUpdaterEmptyCell {
    UIStackView *_stack;
    LCUpdaterRecommendedSourcesView *_recommendedSourcesView;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _iconView = [[UIImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.tintColor = [UIColor tertiaryLabelColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.numberOfLines = 0;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.textAlignment = NSTextAlignmentCenter;
        _detailLabel.numberOfLines = 0;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakeCTAButton(LCLocalized(@"Add Source"));
        _actionButton.hidden = YES;
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _secondaryActionButton = LCMakeSizedPill(LCLocalized(@"Import Sources"),
                                                 LCPillStyleNeutral, 168.0, 36.0, 18.0);
        _secondaryActionButton.hidden = YES;
        [_secondaryActionButton addTarget:self action:@selector(handleSecondaryAction) forControlEvents:UIControlEventTouchUpInside];
        _stack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLabel, _detailLabel, _actionButton, _secondaryActionButton]];
        _stack.axis = UILayoutConstraintAxisVertical;
        _stack.alignment = UIStackViewAlignmentCenter;
        _stack.spacing = 10;
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_stack];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:40],
            [_iconView.heightAnchor constraintEqualToConstant:40],
            [_stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:24],
            [_stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-24],
            [_stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:28],
            [_stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-28]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        self.actionHandler();
    }
}
- (void)handleSecondaryAction {
    if (self.secondaryActionHandler) {
        self.secondaryActionHandler();
    }
}
- (void)setSecondaryActionTitle:(NSString *)title
                        handler:(void (^)(void))handler {
    self.secondaryActionHandler = handler;
    self.secondaryActionButton.hidden = title.length == 0;
    self.secondaryActionButton.accessibilityLabel = title;
    if (title.length) {
        LCStylePillButton(self.secondaryActionButton, title, LCPillStyleNeutral);
        self.secondaryActionButton.layer.cornerRadius = 18.0;
    }
}
- (void)configureSymbol:(NSString *)symbol title:(NSString *)title detail:(NSString *)detail actionTitle:(NSString *)actionTitle {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightRegular];
    self.iconView.image = symbol.length ? [UIImage systemImageNamed:symbol withConfiguration:config] : nil;
    self.iconView.tintColor = [UIColor tertiaryLabelColor];
    self.titleLabel.text = title;
    self.detailLabel.text = detail;
    self.actionButton.hidden = actionTitle.length == 0;
    if (actionTitle.length) {
        LCStylePillButton(self.actionButton, actionTitle, LCPillStylePrimary);
        self.actionButton.layer.cornerRadius = 18.0;
    }
    // Secondary action is opt-in per configuration; never leak the
    // previous row's button/handler into a reused cell.
    [self setSecondaryActionTitle:nil handler:nil];
    [self setRecommendedSourcesVisible:NO onSourcesChanged:nil];
}
- (void)setRecommendedSourcesVisible:(BOOL)visible
                    onSourcesChanged:(void (^)(void))handler {
    if (visible && !_recommendedSourcesView) {
        _recommendedSourcesView =
            [[LCUpdaterRecommendedSourcesView alloc] init];
        [_stack addArrangedSubview:_recommendedSourcesView];
        [_recommendedSourcesView.widthAnchor
            constraintEqualToAnchor:_stack.widthAnchor].active = YES;
    }
    _recommendedSourcesView.hidden = !visible;
    _recommendedSourcesView.onSourcesChanged = visible ? handler : nil;
    // Extra air above the list only while it is shown; the plain
    // empty states keep their settled 10pt stack spacing.
    // Both call sites show the secondary action above the list, so
    // this is exactly the gap above the list.
    [_stack setCustomSpacing:visible ? 18 : 10
                   afterView:_secondaryActionButton];
    if (visible) {
        [_recommendedSourcesView refreshState];
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.secondaryActionHandler = nil;
    self.secondaryActionButton.hidden = YES;
    [self setRecommendedSourcesVisible:NO onSourcesChanged:nil];
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
}
@end

#pragma mark - Browse grid cells (1.5.20)

/// Explicit Details region. Both touch and accessibility activation call the
/// same idempotent handler; the surrounding collection cell stays a container.
@interface LCUpdaterDetailsControl : UIControl
@property (nonatomic, copy, nullable) void (^detailsHandler)(void);
- (void)installContentView:(UIView *)content;
- (void)setDetailsAccessibilityLabel:(nullable NSString *)label;
@end

@implementation LCUpdaterDetailsControl {
    UIView *_installedContent;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityHint = LCLocalized(@"Shows version history and app details");
        [self addTarget:self action:@selector(handlePrimary) forControlEvents:UIControlEventTouchUpInside];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintGreaterThanOrEqualToConstant:44.0],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:44.0]
        ]];
    }
    return self;
}
- (void)installContentView:(UIView *)content {
    [_installedContent removeFromSuperview];
    _installedContent = content;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    // The content covers the whole control; without this it swallows
    // every touch and TouchUpInside never fires (grid tap dead,
    // only the Install pill worked).
    content.userInteractionEnabled = NO;
    content.accessibilityElementsHidden = YES;
    [self addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:self.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:self.bottomAnchor]
    ]];
}
- (void)setDetailsAccessibilityLabel:(NSString *)label {
    self.accessibilityLabel = label.length ? label : nil;
}
- (void)handlePrimary {
    void (^handler)(void) = self.detailsHandler;
    if (handler) {
        handler();
    }
}
- (BOOL)accessibilityActivate {
    if (!self.detailsHandler) {
        return NO;
    }
    LCUpdaterLightHaptic();
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}
- (void)prepareForReuse {
    self.detailsHandler = nil;
    self.accessibilityLabel = nil;
    self.accessibilityHint = LCLocalized(@"Shows version history and app details");
    self.highlighted = NO;
}
@end

/// Fixed grid cell height (Hui 2026-12-17): every cell reserves name
/// 2 lines + version/status 1 line each (no source line — it made
/// cells look stretched), so rows align instead of varying with text
/// length. Scales with Dynamic Type fonts.
static CGFloat LCUpdaterGridCellHeight(void) {
    CGFloat height = 8 + 48 + 4 + 8;
    height += ceil(LCScaledFont(13, UIFontWeightSemibold).lineHeight);
    height += 2 + ceil(LCScaledMono(12, UIFontWeightMedium).lineHeight);
    height += 2 + ceil(LCScaledFont(11, UIFontWeightSemibold).lineHeight);
    return height;
}

/// Grid cell for the browse page: icon, name, version, status. No
/// source line and no install pill — 68x30 does not fit a grid cell;
/// tapping opens the version-history page like a list row does.
@interface LCUpdaterBrowseGridCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *iconToken;
@property (nonatomic, copy, nullable) void (^detailsHandler)(void);
- (void)configureName:(NSString *)name
              version:(NSString *)version
               status:(NSString * _Nullable)status
              iconURL:(NSURL * _Nullable)iconURL
                 icon:(UIImage * _Nullable)icon;
- (void)setDetailsAccessibilityLabel:(nullable NSString *)label;
- (UIView *)detailsControl;
@end

@implementation LCUpdaterBrowseGridCell {
    UIImageView *_iconView;
    UILabel *_nameLabel;
    UILabel *_versionLabel;
    UILabel *_statusLabel;
    LCUpdaterDetailsControl *_detailsControl;
    void (^_detailsHandler)(void);
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 12;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _iconView = LCMakeAppIconView();
        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = LCScaledFont(13, UIFontWeightSemibold);
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.numberOfLines = 1;
        _nameLabel.adjustsFontSizeToFitWidth = YES;
        _nameLabel.minimumScaleFactor = 0.72;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledMono(12, UIFontWeightMedium);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.textAlignment = NSTextAlignmentCenter;
        _versionLabel.numberOfLines = 1;
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = LCScaledFont(11, UIFontWeightSemibold);
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.textAlignment = NSTextAlignmentCenter;
        _statusLabel.numberOfLines = 1;
        _statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _statusLabel.adjustsFontForContentSizeCategory = YES;
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _versionLabel, _statusLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 2;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *content = [[UIView alloc] init];
        [content addSubview:_iconView];
        [content addSubview:text];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.topAnchor constraintEqualToAnchor:content.topAnchor constant:8],
            [_iconView.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:48],
            [_iconView.heightAnchor constraintEqualToConstant:48],
            [text.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:4],
            [text.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:4],
            [text.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-4],
            [text.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-8]
        ]];
        _detailsControl = [[LCUpdaterDetailsControl alloc] initWithFrame:CGRectZero];
        [_detailsControl installContentView:content];
        [self.contentView addSubview:_detailsControl];
        [NSLayoutConstraint activateConstraints:@[
            [_detailsControl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_detailsControl.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_detailsControl.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_detailsControl.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor]
        ]];
        self.isAccessibilityElement = NO;
        self.accessibilityElements = @[_detailsControl];
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(_iconView);
}
- (void)configureName:(NSString *)name
              version:(NSString *)version
               status:(NSString *)status
              iconURL:(NSURL *)iconURL
                 icon:(UIImage *)icon {
    _nameLabel.text = name;
    _versionLabel.text = version;
    _versionLabel.hidden = version.length == 0;
    _statusLabel.text = status.length ? status : nil;
    _statusLabel.hidden = status.length == 0;
    if (icon) {
        self.iconToken = nil;
        LCApplyIcon(_iconView, icon);
        return;
    }
    NSString *token = iconURL.absoluteString;
    self.iconToken = token;
    LCApplyIcon(_iconView, nil);
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterBrowseGridCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell->_iconView, image);
    }];
}
- (void)setDetailsAccessibilityLabel:(NSString *)label {
    [_detailsControl setDetailsAccessibilityLabel:label];
}
- (void (^)(void))detailsHandler {
    return _detailsHandler;
}
- (void)setDetailsHandler:(void (^)(void))detailsHandler {
    _detailsHandler = [detailsHandler copy];
    _detailsControl.detailsHandler = _detailsHandler;
}
- (UIView *)detailsControl {
    return _detailsControl;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.iconToken = nil;
    self.detailsHandler = nil;
    _iconView.image = nil;
    _iconView.tintColor = nil;
    _nameLabel.text = nil;
    _versionLabel.text = nil;
    _statusLabel.text = nil;
    [_detailsControl prepareForReuse];
}
@end

#pragma mark - Forward declarations

static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status);

static NSArray<LCSourceStatus *> *LCUpdaterAllSourceStatuses(LCUpdaterSnapshot *snapshot) {
    NSMutableArray<LCSourceStatus *> *statuses = [NSMutableArray array];
    [statuses addObjectsFromArray:snapshot.jsonStatuses ?: @[]];
    [statuses addObjectsFromArray:snapshot.gitHubStatuses ?: @[]];
    return statuses;
}

static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot *snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets) {
    NSMutableArray<LCUpdaterSourceIdentityInput *> *inputs = [NSMutableArray array];
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length == 0) {
            continue;
        }
        [inputs addObject:[LCUpdaterSourceIdentityInput inputWithStableKey:key
                                                                 humanName:status.name
                                                                 sourceURL:status.url
                                                                  isGitHub:status.isGitHub
                                                            gitHubFullName:status.gitHubFullName]];
    }
    NSArray<LCUpdaterSourceDisplayIdentity *> *identities =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(
            inputs, measuredHeadsBySurface, gridMarkerBudgets,
            LCLocalized(@"Unnamed Source"), LCLocalized(@"Source"));
    NSMutableDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
        [NSMutableDictionary dictionaryWithCapacity:identities.count];
    for (LCUpdaterSourceDisplayIdentity *identity in identities) {
        map[identity.stableKey] = identity;
    }
    return map;
}

static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot *snapshot) {
    return LCUpdaterSourceDisplayMapWithMeasuredSurfaces(snapshot, nil, nil);
}

/// Display signature for snapshot dedupe: everything the Installed/
/// Sources pages render or act on, excluding refreshedAt/lastRefresh
/// (badge polling broadcasts a fresh snapshot every 4s; unchanged
/// ticks must not rebuild pills or reloadData). Every field is
/// length-prefixed, so values containing separators/newlines cannot
/// alias a different field split, and each section (JSON vs GitHub
/// statuses, library, installed, updates, up-to-date, unmatched)
/// carries its own marker + count, so an entry moving between
/// updates and upToDate changes the signature even when the
/// concatenated match list is identical. URLs are hashed: a signed
/// download URL must not sit in a retained signature string, but a
/// changed URL still changes the signature. The installed icon
/// image itself is excluded (a rescan reloads it; identity would
/// churn every tick) — bundlePath/folder, which determine it, are in.
static void LCUpdaterSigField(NSMutableString *sig, NSString *value) {
    if (!value) {
        [sig appendString:@"-1:;"];
        return;
    }
    if (value.length > 256) {
        // Release notes/descriptions repeat across library, matches
        // and target sources; hash keeps the signature bounded.
        [sig appendFormat:@"%lu#%@;", (unsigned long)value.length,
            LCSHA256Hex(value)];
        return;
    }
    [sig appendFormat:@"%lu:%@;", (unsigned long)value.length, value];
}
static void LCUpdaterSigURL(NSMutableString *sig, NSURL *url) {
    LCUpdaterSigField(sig, url.absoluteString.length
        ? LCSHA256Hex(url.absoluteString) : nil);
}
static void LCUpdaterSigNumber(NSMutableString *sig, NSNumber *value) {
    LCUpdaterSigField(sig, value ? value.stringValue : nil);
}
static void LCUpdaterSigDate(NSMutableString *sig, NSDate *value) {
    LCUpdaterSigField(sig, value
        ? [NSString stringWithFormat:@"%.3f", value.timeIntervalSince1970]
        : nil);
}
static void LCUpdaterSigBool(NSMutableString *sig, BOOL value) {
    [sig appendString:value ? @"1;" : @"0;"];
}
static void LCUpdaterSigCount(NSMutableString *sig, NSString *section,
                              NSUInteger count) {
    [sig appendFormat:@"\n[%@ %lu]\n", section, (unsigned long)count];
}
static void LCUpdaterSigVersion(NSMutableString *sig,
                                LCSourceVersion *version) {
    if (!version) {
        [sig appendString:@"<nil>;"];
        return;
    }
    LCUpdaterSigField(sig, version.version);
    LCUpdaterSigField(sig, version.absoluteVersion);
    LCUpdaterSigField(sig, version.buildVersion);
    LCUpdaterSigDate(sig, version.releaseDate);
    LCUpdaterSigField(sig, version.localizedDescription);
    LCUpdaterSigURL(sig, version.downloadURL);
    LCUpdaterSigBool(sig, version.downloadRejected);
    LCUpdaterSigNumber(sig, version.size);
    LCUpdaterSigField(sig, version.assetSHA256);
    LCUpdaterSigField(sig, version.sourceName);
    LCUpdaterSigField(sig, version.sourceKey);
    LCUpdaterSigURL(sig, version.sourceURL);
    LCUpdaterSigField(sig, version.assetName);
    LCUpdaterSigBool(sig, version.prerelease);
    LCUpdaterSigBool(sig, version.isGitHub);
    LCUpdaterSigField(sig, version.displayVersion);
}
static void LCUpdaterSigSourceApp(NSMutableString *sig, LCSourceApp *app) {
    if (!app) {
        [sig appendString:@"<nil>;"];
        return;
    }
    LCUpdaterSigField(sig, app.name);
    LCUpdaterSigField(sig, app.bundleIdentifier);
    LCUpdaterSigField(sig, app.developerName);
    LCUpdaterSigField(sig, app.subtitle);
    LCUpdaterSigField(sig, app.appDescription);
    LCUpdaterSigURL(sig, app.iconURL);
    LCUpdaterSigField(sig, app.sourceName);
    LCUpdaterSigURL(sig, app.sourceURL);
    LCUpdaterSigBool(sig, app.isGitHub);
    LCUpdaterSigBool(sig, app.locked);
    LCUpdaterSigURL(sig, app.unlockURL);
    LCUpdaterSigURL(sig, app.payURL);
    LCUpdaterSigField(sig, app.gitHubFullName);
    LCUpdaterSigCount(sig, @"versions", app.versions.count);
    for (LCSourceVersion *version in app.versions ?: @[]) {
        LCUpdaterSigVersion(sig, version);
    }
    [sig appendString:@"<latest>"];
    LCUpdaterSigVersion(sig, app.latestVersion);
}
static void LCUpdaterSigInstalled(NSMutableString *sig,
                                  LCInstalledApp *app) {
    if (!app) {
        [sig appendString:@"<nil>;"];
        return;
    }
    LCUpdaterSigField(sig, app.displayName);
    LCUpdaterSigField(sig, app.bundleIdentifier);
    LCUpdaterSigField(sig, app.version);
    LCUpdaterSigField(sig, app.buildVersion);
    LCUpdaterSigField(sig, app.folderName);
    LCUpdaterSigField(sig, app.bundlePath);
    LCUpdaterSigField(sig, app.remark);
    LCUpdaterSigBool(sig, app.isShared);
    LCUpdaterSigBool(sig, app.isHidden);
    LCUpdaterSigBool(sig, app.isLocked);
    LCUpdaterSigField(sig, app.secondaryLabel);
}
static void LCUpdaterSigTargetSource(NSMutableString *sig,
                                     LCUpdaterTargetSource *source) {
    if (!source) {
        [sig appendString:@"<nil>;"];
        return;
    }
    LCUpdaterSigField(sig, source.sourceKey);
    LCUpdaterSigField(sig, source.sourceName);
    LCUpdaterSigField(sig, source.appName);
    LCUpdaterSigField(sig, source.bundleIdentifier);
    LCUpdaterSigField(sig, source.developerName);
    LCUpdaterSigURL(sig, source.iconURL);
    LCUpdaterSigField(sig, source.subtitle);
    LCUpdaterSigField(sig, source.appDescription);
    LCUpdaterSigURL(sig, source.sourceURL);
    LCUpdaterSigBool(sig, source.isGitHub);
    LCUpdaterSigField(sig, source.gitHubFullName);
    LCUpdaterSigCount(sig, @"candidates", source.candidates.count);
    for (LCUpdaterTargetCandidate *candidate in source.candidates ?: @[]) {
        LCUpdaterSigField(sig, candidate.version);
        LCUpdaterSigField(sig, candidate.buildVersion);
        LCUpdaterSigDate(sig, candidate.releaseDate);
        LCUpdaterSigURL(sig, candidate.downloadURL);
        LCUpdaterSigBool(sig, candidate.downloadRejected);
        LCUpdaterSigBool(sig, candidate.downloadPolicy.allowed);
        [sig appendFormat:@"%ld;", (long)candidate.downloadPolicy.decision];
        LCUpdaterSigURL(sig, candidate.downloadPolicy.resolvedURL);
        LCUpdaterSigField(sig, candidate.downloadPolicy.reason);
        // The version object the UI hands to download/install.
        if ([candidate.originalVersion isKindOfClass:[LCSourceVersion class]]) {
            LCUpdaterSigVersion(sig, candidate.originalVersion);
        } else {
            LCUpdaterSigField(sig, candidate.originalVersion
                ? NSStringFromClass([candidate.originalVersion class]) : nil);
        }
    }
    if ([source.originalSource isKindOfClass:[LCSourceApp class]]) {
        LCUpdaterSigSourceApp(sig, source.originalSource);
    } else {
        LCUpdaterSigField(sig, source.originalSource
            ? NSStringFromClass([source.originalSource class]) : nil);
    }
}
static void LCUpdaterSigResolution(NSMutableString *sig,
                                   LCUpdaterTargetResolution *resolution) {
    if (!resolution) {
        [sig appendString:@"<nil>;"];
        return;
    }
    [sig appendFormat:@"%ld;", (long)resolution.state];
    LCUpdaterSigBool(sig, resolution.hasAllowedDownload);
    LCUpdaterSigBool(sig, resolution.hasUpdate);
    LCUpdaterSigField(sig, resolution.targetSourceKey);
    LCUpdaterSigField(sig, resolution.metadataSourceKey);
    LCUpdaterSigField(sig, resolution.targetIdentity);
    LCUpdaterSigField(sig, resolution.metadataName);
    LCUpdaterSigField(sig, resolution.metadataBundleIdentifier);
    LCUpdaterSigField(sig, resolution.metadataDeveloperName);
    LCUpdaterSigURL(sig, resolution.metadataIconURL);
    LCUpdaterSigField(sig, resolution.metadataSubtitle);
    LCUpdaterSigField(sig, resolution.metadataAppDescription);
    LCUpdaterSigField(sig, resolution.metadataSourceName);
    LCUpdaterSigURL(sig, resolution.metadataSourceURL);
    LCUpdaterSigBool(sig, resolution.metadataIsGitHub);
    LCUpdaterSigField(sig, resolution.metadataGitHubFullName);
    [sig appendString:@"<targetCandidate>"];
    LCUpdaterTargetCandidate *target = resolution.targetCandidate;
    if (target) {
        LCUpdaterSigField(sig, target.version);
        LCUpdaterSigField(sig, target.buildVersion);
        LCUpdaterSigDate(sig, target.releaseDate);
        LCUpdaterSigURL(sig, target.downloadURL);
        LCUpdaterSigBool(sig, target.downloadRejected);
        LCUpdaterSigBool(sig, target.downloadPolicy.allowed);
        [sig appendFormat:@"%ld;", (long)target.downloadPolicy.decision];
        LCUpdaterSigURL(sig, target.downloadPolicy.resolvedURL);
        if ([target.originalVersion isKindOfClass:[LCSourceVersion class]]) {
            LCUpdaterSigVersion(sig, target.originalVersion);
        }
    } else {
        [sig appendString:@"<nil>;"];
    }
    [sig appendString:@"<targetSource>"];
    LCUpdaterSigTargetSource(sig, resolution.targetSource);
    [sig appendString:@"<metadataSource>"];
    LCUpdaterSigTargetSource(sig, resolution.metadataSource);
}
static void LCUpdaterSigMatch(NSMutableString *sig, LCAppUpdateMatch *match) {
    LCUpdaterSigInstalled(sig, match.installed);
    LCUpdaterSigSourceApp(sig, match.sourceApp);
    LCUpdaterSigCount(sig, @"allVersions", match.allVersions.count);
    for (LCSourceVersion *version in match.allVersions ?: @[]) {
        LCUpdaterSigVersion(sig, version);
    }
    LCUpdaterSigResolution(sig, match.targetResolution);
    [sig appendString:@"<lockedSourceApp>"];
    LCUpdaterSigSourceApp(sig, match.lockedSourceApp);
    LCUpdaterSigBool(sig, match.hasUpdate);
    LCUpdaterSigBool(sig, match.bound);
    LCUpdaterSigBool(sig, match.ignored);
}
static void LCUpdaterSigStatuses(NSMutableString *sig, NSString *section,
                                 NSArray<LCSourceStatus *> *statuses) {
    LCUpdaterSigCount(sig, section, statuses.count);
    for (LCSourceStatus *status in statuses ?: @[]) {
        LCUpdaterSigField(sig, status.name);
        LCUpdaterSigURL(sig, status.url);
        [sig appendFormat:@"%lu;", (unsigned long)status.appCount];
        LCUpdaterSigField(sig, status.errorMessage);
        LCUpdaterSigBool(sig, status.usedCache);
        LCUpdaterSigDate(sig, status.lastSuccessAt);
        LCUpdaterSigDate(sig, status.lastFailureAt);
        LCUpdaterSigBool(sig, status.isGitHub);
        LCUpdaterSigBool(sig, status.enabled);
        LCUpdaterSigURL(sig, status.unlockURL);
        LCUpdaterSigURL(sig, status.payURL);
        LCUpdaterSigBool(sig, status.unlockedFetch);
        LCUpdaterSigField(sig, status.gitHubFullName);
        LCUpdaterSigField(sig, status.boundBundleIdentifier);
        LCUpdaterSigCount(sig, @"statusApps", status.apps.count);
        for (LCSourceApp *app in status.apps ?: @[]) {
            LCUpdaterSigSourceApp(sig, app);
        }
    }
}
static NSString *LCUpdaterSnapshotDisplaySignature(LCUpdaterSnapshot *snapshot) {
    if (!snapshot) { return nil; }
    NSMutableString *sig = [NSMutableString string];
    LCUpdaterSigStatuses(sig, @"jsonStatuses", snapshot.jsonStatuses);
    LCUpdaterSigStatuses(sig, @"gitHubStatuses", snapshot.gitHubStatuses);
    LCUpdaterSigCount(sig, @"library", snapshot.library.count);
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        LCUpdaterSigSourceApp(sig, app);
    }
    LCUpdaterSigCount(sig, @"installedApps", snapshot.installedApps.count);
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        LCUpdaterSigInstalled(sig, app);
    }
    LCUpdaterSigCount(sig, @"updates", snapshot.updates.count);
    for (LCAppUpdateMatch *match in snapshot.updates ?: @[]) {
        LCUpdaterSigMatch(sig, match);
    }
    LCUpdaterSigCount(sig, @"upToDate", snapshot.upToDate.count);
    for (LCAppUpdateMatch *match in snapshot.upToDate ?: @[]) {
        LCUpdaterSigMatch(sig, match);
    }
    LCUpdaterSigCount(sig, @"unmatchedApps", snapshot.unmatchedApps.count);
    for (LCInstalledApp *app in snapshot.unmatchedApps ?: @[]) {
        LCUpdaterSigInstalled(sig, app);
    }
    [sig appendFormat:@"\n[updateCount %lu]\n",
        (unsigned long)snapshot.updateCount];
    return sig;
}

static NSString *LCUpdaterMeasuredVisibleHead(NSString *text, UIFont *font, CGFloat width) {
    NSArray<NSString *> *parts =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length) { [words addObject:part]; }
    }
    NSString *collapsed = [words componentsJoinedByString:@" "];
    if (collapsed.length == 0 || width <= 0 || font == nil) {
        return collapsed;
    }
    NSDictionary<NSAttributedStringKey, id> *attributes = @{NSFontAttributeName: font};
    if ([collapsed sizeWithAttributes:attributes].width <= width) {
        return collapsed;
    }
    __block NSMutableString *prefix = [NSMutableString string];
    __block BOOL stopped = NO;
    [collapsed enumerateSubstringsInRange:NSMakeRange(0, collapsed.length)
                                 options:NSStringEnumerationByComposedCharacterSequences
                              usingBlock:^(NSString *substring, __unused NSRange range,
                                           __unused NSRange enclosingRange, BOOL *stop) {
        NSString *candidate = [prefix stringByAppendingString:substring];
        if ([candidate sizeWithAttributes:attributes].width > width) {
            *stop = YES;
            stopped = YES;
            return;
        }
        [prefix appendString:substring];
    }];
    return stopped ? [prefix copy] : collapsed;
}

static NSUInteger LCUpdaterMeasuredGridMarkerBudget(UIFont *font, CGFloat width, NSUInteger lines) {
    if (!font || width <= 0 || lines == 0) {
        return 0;
    }
    NSDictionary<NSAttributedStringKey, id> *attributes = @{NSFontAttributeName: font};
    CGFloat wideLatin = [@"W" sizeWithAttributes:attributes].width;
    CGFloat wideCJK = [@"宽" sizeWithAttributes:attributes].width;
    CGFloat unit = MAX(wideLatin, wideCJK);
    if (unit <= 0) {
        return 0;
    }
    NSUInteger perLine = (NSUInteger)floor(width / unit);
    if (perLine == 0) {
        perLine = 1;
    }
    return perLine * lines;
}

static NSDictionary<NSString *, NSString *> *
LCUpdaterMeasuredSourceHeads(LCUpdaterSnapshot *snapshot, UIFont *font, CGFloat width) {
    NSMutableDictionary<NSString *, NSString *> *heads = [NSMutableDictionary dictionary];
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length) {
            heads[key] = LCUpdaterMeasuredVisibleHead(status.name, font, width) ?: @"";
        }
    }
    return heads;
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus *status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!status) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map ?: @{},
                                                LCUpdaterSourceKeyForStatus(status),
                                                status.name,
                                                status.url,
                                                status.isGitHub,
                                                status.gitHubFullName);
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map,
    NSString *key,
    NSString *fallbackName,
    NSURL *sourceURL,
    BOOL isGitHub,
    NSString *gitHubFullName) {
    NSString *normalizedKey = isGitHub
        ? (LCUpdaterGitHubSourceKey(gitHubFullName) ?: LCUpdaterNormalizedSourceKey(key))
        : (LCUpdaterCanonicalArchiveURLString(sourceURL) ?: LCUpdaterNormalizedSourceKey(key));
    if (normalizedKey.length) {
        key = normalizedKey;
    }
    LCUpdaterSourceDisplayIdentity *identity = key.length ? map[key] : nil;
    if (identity) {
        return identity;
    }
    NSArray<LCUpdaterSourceDisplayIdentity *> *one =
        LCUpdaterResolveSourceDisplayIdentities(@[
            [LCUpdaterSourceIdentityInput inputWithStableKey:key ?: @""
                                                      humanName:fallbackName
                                                      sourceURL:sourceURL
                                                       isGitHub:isGitHub
                                                 gitHubFullName:gitHubFullName]
        ], nil, LCLocalized(@"Unnamed Source"), LCLocalized(@"Source"));
    return one.firstObject;
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForVersion(
    LCSourceVersion *version,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!version) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map, version.sourceKey, version.sourceName,
                                                version.sourceURL, version.isGitHub, nil);
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp *app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!app) {
        return nil;
    }
    NSString *key = LCUpdaterTargetSourceKeyForSourceApp(app);
    return LCUpdaterDisplayIdentityForSourceKey(map, key, app.sourceName,
                                                app.sourceURL, app.isGitHub,
                                                app.gitHubFullName);
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource *source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!source) {
        return nil;
    }
    if (source.sourceKey.length == 0 && source.sourceName.length == 0 &&
        source.sourceURL == nil && source.gitHubFullName.length == 0) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map, source.sourceKey, source.sourceName,
                                                source.sourceURL, source.isGitHub,
                                                source.gitHubFullName);
}

static NSString *LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity *identity) {
    return identity.wideDisplayName;
}

static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForVersionWithCurrentSources(LCSourceVersion *version) {
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
        LCUpdaterSourceDisplayMap([LCUpdaterService sharedService].latestSnapshot);
    return LCUpdaterDisplayIdentityForVersion(version, map);
}

static LCUpdaterTargetResolution *LCUpdaterResolutionForSourceApp(LCSourceApp *app,
                                                                  LCUpdaterSnapshot *snapshot) {
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForBundleIdentifier(snapshot, app.bundleIdentifier);
    return LCUpdaterResolveSourceTarget(LCUpdaterTargetSourceFromSourceApp(app),
                                        installed.version, installed.buildVersion);
}

static LCUpdaterTargetResolution *LCUpdaterResolutionForMatch(LCAppUpdateMatch *match) {
    if (match.targetResolution) {
        return match.targetResolution;
    }
    return LCUpdaterResolveAggregateTarget(@[], match.installed.version, match.installed.buildVersion);
}

static LCInstalledApp *LCUpdaterInstalledForResolution(LCAppUpdateMatch *match,
                                                       LCInstalledApp *installed) {
    return match.installed ?: installed;
}

static LCSourceVersion *LCUpdaterTargetVersionForResolution(LCUpdaterTargetResolution *resolution) {
    id version = resolution.targetCandidate.originalVersion;
    return [version isKindOfClass:[LCSourceVersion class]] ? (LCSourceVersion *)version : nil;
}

static LCUpdaterTargetResolution *LCUpdaterResolutionForSingleVersion(LCSourceVersion *version,
                                                                      LCInstalledApp *installed) {
    LCUpdaterTargetSource *source = [[LCUpdaterTargetSource alloc] init];
    source.sourceKey = LCUpdaterNormalizedSourceKey(version.sourceKey) ?: LCUpdaterCanonicalArchiveURLString(version.sourceURL) ?: @"";
    source.sourceName = version.sourceName ?: @"";
    source.sourceURL = version.sourceURL;
    source.isGitHub = version.isGitHub;
    LCUpdaterTargetCandidate *candidate = [[LCUpdaterTargetCandidate alloc] init];
    candidate.version = version.version ?: @"";
    candidate.buildVersion = version.buildVersion;
    candidate.releaseDate = version.releaseDate;
    candidate.downloadURL = version.downloadURL;
    candidate.downloadPolicy = LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL,
                                                                   version.sourceURL, version.isGitHub);
    candidate.downloadRejected = version.downloadRejected;
    candidate.originalVersion = version;
    source.candidates = @[candidate];
    return LCUpdaterResolveSourceTarget(source, installed.version, installed.buildVersion);
}

static NSString *LCUpdaterResolutionHeaderStatus(LCUpdaterTargetResolution *resolution,
                                                 LCInstalledApp *installed) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.displayVersion ?: resolution.targetCandidate.version ?: @"?";
    switch (resolution.state) {
        case LCUpdaterTargetStateNoMatchedSource:
            return LCLocalized(@"No matching source");
        case LCUpdaterTargetStateNoInstallableVersion:
            return LCLocalized(@"No installable version");
        case LCUpdaterTargetStateDownloadUnavailable:
            return LCLocalized(@"Download unavailable");
        case LCUpdaterTargetStateUpdate:
            return LCLocalizedFormat(@"Update available: %@", version);
        case LCUpdaterTargetStateCurrent:
            return LCLocalizedFormat(@"Up to date: %@", version);
        case LCUpdaterTargetStateInstall:
        default:
            if (installed.version.length) {
                // Header already shows the installed version above.
                return LCLocalizedFormat(@"Version %@ available", version);
            }
            return LCLocalizedFormat(@"Version %@ available", version);
    }
}

// Grid cells are narrow: plain version only (no build/asset/prerelease
// suffixes from displayVersion) and arrow-compact status.
static NSString *LCUpdaterGridPlainVersion(LCUpdaterTargetResolution *resolution,
                                           NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    // Plain display version: absoluteVersion when the source gave
    // one, matching displayVersion in list/detail (target.version
    // stays the bundle identity for comparison).
    NSString *version = target.absoluteVersion.length ? target.absoluteVersion
        : (target.version.length ? target.version
           : resolution.targetCandidate.version);
    if (version.length == 0) { version = fallback; }
    return version.length ? version : @"?";
}
static NSString *LCUpdaterResolutionGridStatus(LCUpdaterTargetResolution *resolution,
                                               LCInstalledApp *installed) {
    NSString *version = LCUpdaterGridPlainVersion(resolution, nil);
    switch (resolution.state) {
        case LCUpdaterTargetStateNoMatchedSource:
            return LCLocalized(@"No matching source");
        case LCUpdaterTargetStateNoInstallableVersion:
            return LCLocalized(@"No installable version");
        case LCUpdaterTargetStateDownloadUnavailable:
            return LCLocalized(@"Download unavailable");
        case LCUpdaterTargetStateUpdate:
            return [NSString stringWithFormat:@"→ %@", version];
        case LCUpdaterTargetStateCurrent:
            return LCLocalized(@"Up to date");
        case LCUpdaterTargetStateInstall:
        default:
            // Plain install: the version line above already says it;
            // repeating "Install X" under it was noise.
            return installed.version.length
                ? [NSString stringWithFormat:@"→ %@", version]
                : nil;
    }
}

static NSString *LCUpdaterResolutionActionTitle(LCUpdaterTargetResolution *resolution) {
    // Fixed 68x30 pills carry short titles only. The target version stays
    // in the accessibility label and the install-confirmation dialog.
    switch (resolution.state) {
        case LCUpdaterTargetStateUpdate:
            return LCLocalized(@"Update");
        case LCUpdaterTargetStateCurrent:
            return LCLocalized(@"Reinstall");
        case LCUpdaterTargetStateInstall:
            return LCLocalized(@"Install");
        default:
            return nil;
    }
}

static LCPillStyle LCUpdaterResolutionActionStyle(LCUpdaterTargetResolution *resolution) {
    return resolution.state == LCUpdaterTargetStateCurrent
        ? LCPillStyleSecondary : LCPillStylePrimary;
}

static NSString *LCUpdaterInstallAccessibilityHint(void) {
    return LCLocalized(@"Downloads first, then confirms before handing off to LiveContainer");
}

static NSString *LCUpdaterResolutionVersionString(LCUpdaterTargetResolution *resolution,
                                                  NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.displayVersion ?: resolution.targetCandidate.version;
    if (version.length == 0) {
        version = fallback;
    }
    return version.length ? version : LCLocalized(@"No Version Available");
}

static UIColor *LCUpdaterResolutionStatusColor(LCUpdaterTargetResolution *resolution) {
    if (resolution.state == LCUpdaterTargetStateUpdate ||
        resolution.state == LCUpdaterTargetStateInstall) {
        return [UIColor systemBlueColor];
    }
    if (resolution.state == LCUpdaterTargetStateCurrent) {
        return [UIColor systemGreenColor];
    }
    if (resolution.state == LCUpdaterTargetStateDownloadUnavailable ||
        resolution.state == LCUpdaterTargetStateNoMatchedSource) {
        return [UIColor systemOrangeColor];
    }
    return [UIColor secondaryLabelColor];
}

static NSString *LCUpdaterDetailsAccessibilityLabel(NSString *appName,
                                                    NSString *version,
                                                    LCUpdaterTargetResolution *resolution,
                                                    LCInstalledApp * _Nullable installed,
                                                    NSString * _Nullable subtitle,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (appName.length) { [parts addObject:appName]; }
    if (version.length) { [parts addObject:version]; }
    NSString *state = LCUpdaterResolutionHeaderStatus(resolution, installed);
    if (state.length) { [parts addObject:state]; }
    if (subtitle.length) { [parts addObject:subtitle]; }
    if (sourceIdentity.accessibleLabel.length) { [parts addObject:sourceIdentity.accessibleLabel]; }
    return [parts componentsJoinedByString:LCLocalized(@", ")];
}

static NSString *LCUpdaterInstallAccessibilityLabel(LCUpdaterTargetResolution *resolution,
                                                    NSString *appName,
                                                    NSString *version,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity) {
    NSString *source = sourceIdentity.accessibleLabel ?: @"";
    switch (resolution.state) {
        case LCUpdaterTargetStateUpdate:
            return LCLocalizedFormat(@"Update %@ to %@ from %@", appName, version, source);
        case LCUpdaterTargetStateCurrent:
            return LCLocalizedFormat(@"Reinstall %@ %@ from %@", appName, version, source);
        case LCUpdaterTargetStateInstall:
            return LCLocalizedFormat(@"Install %@ %@ from %@", appName, version, source);
        default:
            return nil;
    }
}

@interface LCUpdaterVersionsViewController : UITableViewController
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp * _Nullable)installed
                     versions:(NSArray<LCSourceVersion *> *)versions
                        match:(LCAppUpdateMatch * _Nullable)match
           bundleIdentifier:(NSString * _Nullable)bundleIdentifier
                      iconURL:(NSURL * _Nullable)iconURL;
/// 1.5.20: optional source-metadata introduction, set by the caller before
/// pushing. Shown as its own section when non-empty.
@property (nonatomic, copy, nullable) NSString *appDescription;
/// 1.5.20: optional short tagline shown under the title in the header card.
@property (nonatomic, copy, nullable) NSString *appSubtitle;
/// Set only by source-scoped Browse/Source detail. nil means aggregate scope.
@property (nonatomic, strong, nullable) LCSourceApp *selectedSourceApp;
/// All sources carrying this bundle ID (Sources "All" merged entry).
/// When more than one, the detail page shows a source picker and
/// versions / install action follow the picked source.
@property (nonatomic, copy, nullable) NSArray<LCSourceApp *> *sourceApps;
/// Source identities captured when this detail page was opened.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *sourceDisplayMap;
@end

@interface LCUpdaterAddSourceViewController : UIViewController <UITextViewDelegate>
@end

@interface LCUpdaterTokenViewController : UITableViewController <UIDocumentPickerDelegate>
@end

/// 1.5.21: Settings-style single-choice list (checkmark on the current
/// value, explanation as the section footer). Replaces action sheets
/// whose long message iOS 26 renders as oversized capsules that clip
/// the explanation and the last option.
@interface LCUpdaterChoiceViewController : UITableViewController
/// Modal fallback (no navigation controller to pop): show a Cancel
/// button so the page is never a dead end.
@property (nonatomic) BOOL showsCancelButton;
/// Clears the selection (a cancelled pop must leave the page usable).
- (void)resetSelection;
- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect;
@end

@interface LCUpdaterBindViewController : UITableViewController
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed;
@end

/// Action-style choice list (link source / choose asset / restore):
/// pushes LCUpdaterChoiceViewController with nothing pre-selected,
/// pops it on selection, and only then runs the handler, so handlers
/// that present alerts or dismiss their own page act on the host page
/// again instead of underneath the choice list. Falls back to a
/// modal presentation when the host has no navigation controller.
static void LCUpdaterPushChoiceAttempt(UIViewController *host, NSString *title,
                                       NSArray<NSString *> *options,
                                       void (^onSelect)(NSInteger index),
                                       NSUInteger attempt,
                                       NSUInteger maxAttempts) {
    if (!host || options.count == 0 || !onSelect) {
        return;
    }
    // Double-tap / covered-host guard: a choice page is already on
    // top, a modal covers the host (pushing would land underneath
    // it, and the handler would act on a covered page), or the host
    // is not its navigation stack's top page (the choice would pop
    // back to a different page than the one that asked).
    UIViewController *visible = LCUpdaterPresentableHost(host);
    if (!visible ||
        [visible isKindOfClass:[LCUpdaterChoiceViewController class]] ||
        [visible isKindOfClass:[UIAlertController class]] ||
        visible.presentedViewController ||
        (visible != host &&
         ![host isKindOfClass:[UINavigationController class]] &&
         ![host isKindOfClass:[UITabBarController class]])) {
        // A choice page already up is a double-tap: never queue a
        // second one. Other busy states (alert/modal up after the
        // user cancelled a waiting card) retry briefly; the
        // WhenFree variant waits ~30s for waiting-card completions
        // whose next step is this choice.
        if (![visible isKindOfClass:[LCUpdaterChoiceViewController class]] &&
            attempt < maxAttempts) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPushChoiceAttempt(host, title, options, onSelect,
                                           attempt + 1, maxAttempts);
            });
        } else if (maxAttempts > 10) {
            LCUpdaterLog(@"Choice not presented (host busy): %@", title);
        }
        return;
    }
    __block BOOL handled = NO;
    __block __weak LCUpdaterChoiceViewController *weakChoice = nil;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:title
               footer:nil
              options:options
        selectedIndex:-1
             onSelect:^(NSInteger index) {
                 if (handled) {
                     return;
                 }
                 handled = YES;
                 LCUpdaterChoiceViewController *controller = weakChoice;
                 UINavigationController *navigation = controller.navigationController;
                 if (navigation && navigation.viewControllers.count > 1 &&
                     navigation.topViewController == controller) {
                     [navigation popViewControllerAnimated:YES];
                     id<UIViewControllerTransitionCoordinator> coordinator =
                         navigation.transitionCoordinator;
                     if (coordinator) {
                         [coordinator animateAlongsideTransition:nil
                                                      completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                             if (context.isCancelled) {
                                 // Pop was cancelled: the choice page is
                                 // still up. Reset so the user can pick
                                 // again instead of a dead page whose
                                 // handled/selected state blocks every row.
                                 handled = NO;
                                 [controller resetSelection];
                                 return;
                             }
                             onSelect(index);
                         }];
                         return;
                     }
                 } else if (controller.presentingViewController) {
                     [controller dismissViewControllerAnimated:YES completion:^{
                         onSelect(index);
                     }];
                     return;
                 }
                 onSelect(index);
             }];
    weakChoice = choice;
    if (host.navigationController) {
        [host.navigationController pushViewController:choice animated:YES];
    } else {
        choice.showsCancelButton = YES;
        UINavigationController *navigation =
            [[UINavigationController alloc] initWithRootViewController:choice];
        [visible presentViewController:navigation animated:YES completion:nil];
    }
}
static void LCUpdaterPushChoice(UIViewController *host, NSString *title,
                                NSArray<NSString *> *options,
                                void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, onSelect, 0, 3);
}
static void LCUpdaterPushChoiceWhenFree(UIViewController *host,
                                        NSString *title,
                                        NSArray<NSString *> *options,
                                        void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, onSelect, 0, 100);
}


static UIView *LCMakeAppSummaryHeader(CGFloat width,
                                      NSString *name,
                                      LCInstalledApp *installed,
                                      LCAppUpdateMatch *match,
                                      LCUpdaterTargetResolution *resolution,
                                      BOOL directSource,
                                      NSString *bundleIdentifier,
                                      NSURL *iconURL,
                                      NSArray<LCSourceVersion *> *versions,
                                      NSString *subtitle,
                                      NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                      void (^manageHandler)(void),
                                      NSString *primaryTitle,
                                      void (^primaryHandler)(void),
                                      NSString *latestLine) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = LCMakeAppIconView();
    LCApplyIcon(icon, installed.icon);
    if (!installed.icon && iconURL.absoluteString.length) {
        __weak UIImageView *weakIcon = icon;
        [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
            if (image) {
                LCApplyIcon(weakIcon, image);
            }
        }];
    }
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 0;
    [title setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    title.adjustsFontForContentSizeCategory = YES;
    title.text = name.length ? name : (installed.displayName ?: LCLocalized(@"App"));
    UILabel *tagline = [[UILabel alloc] init];
    tagline.translatesAutoresizingMaskIntoConstraints = NO;
    tagline.font = LCScaledFont(13, UIFontWeightRegular);
    tagline.textColor = [UIColor secondaryLabelColor];
    tagline.numberOfLines = 0;
    tagline.adjustsFontForContentSizeCategory = YES;
    tagline.lineBreakMode = NSLineBreakByWordWrapping;
    [tagline setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    tagline.text = subtitle.length ? subtitle : nil;
    tagline.hidden = subtitle.length == 0;
    UILabel *bundle = [[UILabel alloc] init];
    bundle.translatesAutoresizingMaskIntoConstraints = NO;
    bundle.font = LCScaledFont(12, UIFontWeightRegular);
    bundle.textColor = [UIColor secondaryLabelColor];
    bundle.numberOfLines = 0;
    bundle.adjustsFontForContentSizeCategory = YES;
    bundle.lineBreakMode = NSLineBreakByWordWrapping;
    [bundle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    if (installed) {
        bundle.text = installed.secondaryLabel.length ? installed.secondaryLabel : LCLocalized(@"App information unavailable");
    } else if (bundleIdentifier.length) {
        bundle.text = LCLocalizedFormat(@"%@ · Not installed", bundleIdentifier);
    } else {
        bundle.text = LCLocalized(@"No bundle ID · browse/install only, update matching unavailable");
        bundle.textColor = [UIColor systemOrangeColor];
    }
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledFont(14, UIFontWeightSemibold);
    version.textColor = [UIColor labelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.numberOfLines = 0;
    [version setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    version.text = installed.version.length ? LCLocalizedFormat(@"Installed %@", installed.version) : LCLocalized(@"This app is not installed");
    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(13, UIFontWeightSemibold);
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 0;
    [status setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    status.text = LCUpdaterResolutionHeaderStatus(resolution, installed);
    if (resolution.state == LCUpdaterTargetStateUpdate || resolution.state == LCUpdaterTargetStateInstall) {
        status.textColor = [UIColor systemBlueColor];
    } else if (resolution.state == LCUpdaterTargetStateCurrent) {
        status.textColor = [UIColor systemGreenColor];
    } else if (resolution.state == LCUpdaterTargetStateNoMatchedSource ||
               resolution.state == LCUpdaterTargetStateDownloadUnavailable) {
        status.textColor = [UIColor systemOrangeColor];
    } else {
        status.textColor = [UIColor secondaryLabelColor];
    }
    UILabel *latest = [[UILabel alloc] init];
    latest.translatesAutoresizingMaskIntoConstraints = NO;
    latest.font = LCScaledFont(13, UIFontWeightSemibold);
    latest.textColor = [UIColor labelColor];
    latest.numberOfLines = 0;
    latest.adjustsFontForContentSizeCategory = YES;
    [latest setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    latest.text = latestLine;
    latest.hidden = latestLine.length == 0;
    LCUpdaterSourceDisplayIdentity *metadataIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.metadataSource, displayMap);
    LCUpdaterSourceDisplayIdentity *targetIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, displayMap);
    NSMutableArray<NSString *> *sourceLines = [NSMutableArray array];
    NSMutableArray<NSString *> *accessibleSourceLines = [NSMutableArray array];
    if (directSource) {
        LCUpdaterSourceDisplayIdentity *identity = targetIdentity ?: metadataIdentity;
        if (identity) {
            [sourceLines addObject:LCLocalizedFormat(@"Source: %@",
                                                     LCUpdaterWideSourceLabel(identity))];
            [accessibleSourceLines addObject:LCLocalizedFormat(@"Source: %@",
                                                               identity.accessibleLabel)];
        }
    } else {
        BOOL sameSource = resolution.metadataSourceKey.length && resolution.targetSourceKey.length &&
            [resolution.metadataSourceKey isEqualToString:resolution.targetSourceKey];
        if (metadataIdentity) {
            NSString *key = sameSource && resolution.hasAllowedDownload
                ? @"Source: %@" : @"Metadata source: %@";
            [sourceLines addObject:LCLocalizedFormat(key,
                                                     LCUpdaterWideSourceLabel(metadataIdentity))];
            [accessibleSourceLines addObject:LCLocalizedFormat(key,
                                                               metadataIdentity.accessibleLabel)];
        }
        if (resolution.hasAllowedDownload && targetIdentity && !sameSource) {
            NSString *key = resolution.state == LCUpdaterTargetStateUpdate
                ? @"Update source: %@"
                : (resolution.state == LCUpdaterTargetStateCurrent
                    ? @"Reinstall source: %@" : @"Install source: %@");
            [sourceLines addObject:LCLocalizedFormat(key,
                                                     LCUpdaterWideSourceLabel(targetIdentity))];
            [accessibleSourceLines addObject:LCLocalizedFormat(key,
                                                               targetIdentity.accessibleLabel)];
        }
    }
    UILabel *sources = [[UILabel alloc] init];
    sources.translatesAutoresizingMaskIntoConstraints = NO;
    sources.font = LCScaledFont(12, UIFontWeightRegular);
    sources.textColor = [UIColor secondaryLabelColor];
    sources.adjustsFontForContentSizeCategory = YES;
    sources.numberOfLines = 0;
    sources.lineBreakMode = NSLineBreakByWordWrapping;
    [sources setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    sources.text = [sourceLines componentsJoinedByString:@"\n"];
    sources.accessibilityLabel = accessibleSourceLines.count
        ? [accessibleSourceLines componentsJoinedByString:@"\n"] : nil;
    sources.hidden = sources.text.length == 0;
    // Prominent Manage entry below the app info (the nav-bar gear alone
    // was too easy to miss, especially coming from the grid).
    UIButton *primaryButton = nil;
    if (primaryHandler && primaryTitle.length) {
        primaryButton = [UIButton buttonWithType:UIButtonTypeCustom];
        primaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        primaryButton.backgroundColor = [UIColor systemBlueColor];
        primaryButton.layer.cornerRadius = 12;
        primaryButton.layer.cornerCurve = kCACornerCurveContinuous;
        [primaryButton setTitle:primaryTitle forState:UIControlStateNormal];
        [primaryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        primaryButton.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        primaryButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        primaryButton.accessibilityLabel = primaryTitle;
        primaryButton.accessibilityHint = LCUpdaterInstallAccessibilityHint();
        [primaryButton addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            primaryHandler();
        }] forControlEvents:UIControlEventTouchUpInside];
    }
    UIButton *manageButton = nil;
    if (manageHandler) {
        manageButton = [UIButton buttonWithType:UIButtonTypeCustom];
        manageButton.translatesAutoresizingMaskIntoConstraints = NO;
        manageButton.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.14];
        manageButton.layer.cornerRadius = 12;
        manageButton.layer.cornerCurve = kCACornerCurveContinuous;
        UIImageSymbolConfiguration *gearConfig =
            [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
        [manageButton setImage:[UIImage systemImageNamed:@"gearshape" withConfiguration:gearConfig]
                      forState:UIControlStateNormal];
        [manageButton setTitle:LCLocalized(@"Manage") forState:UIControlStateNormal];
        [manageButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
        manageButton.tintColor = [UIColor systemBlueColor];
        manageButton.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
        manageButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        manageButton.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
        manageButton.titleEdgeInsets = UIEdgeInsetsMake(0, 6, 0, 0);
        manageButton.accessibilityLabel = LCLocalized(@"Manage");
        manageButton.accessibilityHint = LCLocalized(@"Open source linking, archives, and app options");
        [manageButton addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            manageHandler();
        }] forControlEvents:UIControlEventTouchUpInside];
    }
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, tagline, bundle, version, status, latest, sources]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    if (primaryButton) {
        [card addSubview:primaryButton];
    }
    if (manageButton) {
        [card addSubview:manageButton];
    }
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.widthAnchor constraintEqualToConstant:kAppIconSize],
        [icon.heightAnchor constraintEqualToConstant:kAppIconSize],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    NSMutableArray<UIButton *> *headerButtons = [NSMutableArray array];
    if (primaryButton) [headerButtons addObject:primaryButton];
    if (manageButton) [headerButtons addObject:manageButton];
    if (headerButtons.count) {
        UIView *above = text;
        for (UIButton *button in headerButtons) {
            [constraints addObjectsFromArray:@[
                [button.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
                [button.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
                [button.topAnchor constraintEqualToAnchor:above.bottomAnchor constant:12],
                [button.heightAnchor constraintEqualToConstant:44]
            ]];
            above = button;
        }
        [constraints addObject:
            [headerButtons.firstObject.topAnchor constraintGreaterThanOrEqualToAnchor:icon.bottomAnchor constant:12]];
        [constraints addObject:
            [above.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY]];
    } else {
        [constraints addObject:
            [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY]];
        [constraints addObject:
            [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}

#pragma mark - Versions

/// Collapsed version history shows only the latest few rows (plus the
/// current/target rows, pinned into the visible set) so the sections
/// below stay reachable; the section footer expands to the full list.
static const NSUInteger kLCUpdaterCollapsedVersionCount = 3;

typedef NS_ENUM(NSInteger, LCUpdaterVersionsSectionKind) {
    LCUpdaterVersionsSectionSources = 0,
    LCUpdaterVersionsSectionVersions,
    LCUpdaterVersionsSectionDescription,
    LCUpdaterVersionsSectionCopy,
};

@implementation LCUpdaterVersionsViewController {
    NSString *_pageTitle;
    LCInstalledApp *_installed;
    NSArray<LCSourceVersion *> *_versions;
    LCAppUpdateMatch *_match;
    NSString *_bundleIdentifier;
    NSURL *_iconURL;
    LCUpdaterTargetResolution *_resolution;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    BOOL _directSource;
    NSMutableSet<NSNumber *> *_expandedRows;
    NSMutableDictionary<NSNumber *, NSString *> *_translatedNotes;
    NSMutableSet<NSNumber *> *_translationHidden;
    NSMutableSet<NSNumber *> *_translatingRows;
    NSMutableSet<NSNumber *> *_autoTranslateAttempted;
    LCUpdaterDescriptionTranslator *_descriptionTranslator;
    BOOL _showAllVersions;
    NSArray<NSNumber *> *_collapsedVersionIndexes;
    NSInteger _selectedSourceIndex;
}
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp *)installed
                     versions:(NSArray<LCSourceVersion *> *)versions
                        match:(LCAppUpdateMatch *)match
           bundleIdentifier:(NSString *)bundleIdentifier
                      iconURL:(NSURL *)iconURL {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _pageTitle = [title copy];
        _installed = installed;
        _versions = [versions copy] ?: @[];
        _match = match;
        _bundleIdentifier = [LCTrimmedBundleIdentifier(bundleIdentifier) copy];
        _iconURL = iconURL;
        _expandedRows = [NSMutableSet set];
        _translatedNotes = [NSMutableDictionary dictionary];
        _translationHidden = [NSMutableSet set];
        _translatingRows = [NSMutableSet set];
        _autoTranslateAttempted = [NSMutableSet set];
        _descriptionTranslator = [[LCUpdaterDescriptionTranslator alloc] init];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _pageTitle.length ? _pageTitle : LCLocalized(@"Version History");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (_installed) {
        // Discoverable Manage entry (grid only had long-press);
        // shown for unmatched apps too so they can link a source.
        [self refreshDetailNavigationButtons];
    }
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 128;
    [self.tableView registerClass:[LCUpdaterVersionCell class] forCellReuseIdentifier:@"ver"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _displayMap = self.sourceDisplayMap ?:
        LCUpdaterSourceDisplayMap([LCUpdaterService sharedService].latestSnapshot);
    _sourceApps = self.sourceApps.count > 1 ? self.sourceApps : nil;
    _selectedSourceIndex = -1;
    if (_sourceApps) {
        // Default to the aggregate target's source (the merged
        // entry's representative), else the first source.
        for (NSUInteger i = 0; i < _sourceApps.count; i++) {
            if (_sourceApps[i] == self.selectedSourceApp) {
                _selectedSourceIndex = (NSInteger)i;
                break;
            }
        }
        if (_selectedSourceIndex < 0) {
            _selectedSourceIndex = 0;
            self.selectedSourceApp = _sourceApps[0];
            _versions = self.selectedSourceApp.versions ?: @[];
        }
    }
    _directSource = self.selectedSourceApp != nil;
    if (_directSource) {
        _resolution = LCUpdaterResolveSourceTarget(LCUpdaterTargetSourceFromSourceApp(self.selectedSourceApp),
                                                   _installed.version, _installed.buildVersion);
    } else {
        _resolution = _match ? LCUpdaterResolutionForMatch(_match)
            : LCUpdaterResolveAggregateTarget(@[], _installed.version, _installed.buildVersion);
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    // A refresh (above all a post-unlock one) replaces the library
    // objects this page captured; rebind instead of staying locked
    // on the stale selectedSourceApp/_versions/_resolution.
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(snapshotDidRefresh:)
                                                 name:LCUpdaterSnapshotDidRefreshNotification
                                               object:nil];
    [self reloadAppHeader];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (LCTableHeaderNeedsRefresh(self.tableView, self.tableView.bounds.size.width)) {
        [self reloadAppHeader];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self reloadAppHeader];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    [self reloadAppHeader];
}
- (NSString *)sourceIdentityKeyForApp:(LCSourceApp *)app {
    if (!app) {
        return nil;
    }
    if (app.isGitHub) {
        return [@"gh:" stringByAppendingString:
            app.gitHubFullName.lowercaseString ?: @""];
    }
    NSString *key = LCUpdaterCanonicalJSONSourceKey(
        app.sourceURL.absoluteString);
    return key.length ? key : (app.sourceURL.absoluteString ?: @"");
}
- (void)snapshotDidRefresh:(NSNotification *)note {
    LCUpdaterSnapshot *snapshot =
        [note.object isKindOfClass:[LCUpdaterSnapshot class]]
            ? note.object
            : [LCUpdaterService sharedService].latestSnapshot;
    if (!snapshot || !self.isViewLoaded) {
        return;
    }
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    NSString *bundle = LCTrimmedBundleIdentifier(
        _bundleIdentifier.length ? _bundleIdentifier
            : (_installed.bundleIdentifier.length
                ? _installed.bundleIdentifier
                : self.selectedSourceApp.bundleIdentifier)).lowercaseString;
    LCAppUpdateMatch *newMatch = bundle.length
        ? LCUpdaterMatchForBundleIdentifier(snapshot, bundle) : nil;
    if (newMatch) {
        _match = newMatch;
        if (newMatch.installed) {
            _installed = newMatch.installed;
        }
    } else if (!_directSource && bundle.length) {
        _match = nil;
    }
    BOOL hadPicker = _sourceApps.count > 1;
    if (_directSource || hadPicker) {
        NSMutableArray<LCSourceApp *> *group = [NSMutableArray array];
        if (hadPicker && bundle.length) {
            for (LCSourceApp *candidate in snapshot.library) {
                if ([LCTrimmedBundleIdentifier(candidate.bundleIdentifier)
                        .lowercaseString isEqualToString:bundle]) {
                    [group addObject:candidate];
                }
            }
            _sourceApps = group.count > 1 ? [group copy] : nil;
        }
        // Rebind the picked source by exact source URL + bundle
        // identity first, canonical source identity as fallback.
        LCSourceApp *old = self.selectedSourceApp;
        NSString *oldKey = [self sourceIdentityKeyForApp:old];
        NSArray<LCSourceApp *> *pool = group.count ? group : snapshot.library;
        LCSourceApp *rebound = nil;
        for (NSUInteger pass = 0; pass < 2 && !rebound; pass++) {
            for (LCSourceApp *candidate in pool) {
                BOOL sameApp = bundle.length
                    ? [LCTrimmedBundleIdentifier(candidate.bundleIdentifier)
                          .lowercaseString isEqualToString:bundle]
                    : [candidate.name isEqualToString:old.name ?: @""];
                if (!sameApp) {
                    continue;
                }
                BOOL sameSource = pass == 0
                    ? [candidate.sourceURL.absoluteString
                          isEqualToString:old.sourceURL.absoluteString ?: @""]
                    : [oldKey isEqualToString:
                          [self sourceIdentityKeyForApp:candidate] ?: @""];
                if (sameSource) {
                    rebound = candidate;
                    break;
                }
            }
        }
        if (!rebound && group.count) {
            id original = newMatch.targetResolution.targetSource.originalSource;
            rebound = [original isKindOfClass:[LCSourceApp class]] &&
                      [group containsObject:original]
                ? original : group.firstObject;
        }
        if (rebound) {
            self.selectedSourceApp = rebound;
            _selectedSourceIndex = _sourceApps
                ? (NSInteger)[_sourceApps indexOfObject:rebound] : -1;
            if (_selectedSourceIndex == NSNotFound) {
                _selectedSourceIndex = -1;
            }
            _versions = rebound.versions ?: @[];
            _directSource = YES;
            _resolution = LCUpdaterResolveSourceTarget(
                LCUpdaterTargetSourceFromSourceApp(rebound),
                _installed.version, _installed.buildVersion);
            if (rebound.iconURL) {
                _iconURL = rebound.iconURL;
            }
            self.appDescription = rebound.appDescription;
            self.appSubtitle = rebound.subtitle;
        } else {
            // The source is gone from the refreshed library: do
            // not keep showing (or unlocking) the stale capture.
            self.selectedSourceApp = nil;
            _sourceApps = nil;
            _selectedSourceIndex = -1;
            _directSource = NO;
            _versions = newMatch.allVersions ?: @[];
            _resolution = newMatch
                ? LCUpdaterResolutionForMatch(newMatch)
                : LCUpdaterResolveAggregateTarget(
                      @[], _installed.version, _installed.buildVersion);
        }
    } else if (newMatch) {
        // Aggregate installed page: follow the refreshed match,
        // locked identity included.
        _versions = newMatch.allVersions ?: @[];
        _resolution = LCUpdaterResolutionForMatch(newMatch);
        if (newMatch.sourceApp.iconURL) {
            _iconURL = newMatch.sourceApp.iconURL;
        }
        self.appDescription = newMatch.sourceApp.appDescription;
        self.appSubtitle = newMatch.sourceApp.subtitle;
    } else if (bundle.length) {
        _versions = @[];
        _resolution = LCUpdaterResolveAggregateTarget(
            @[], _installed.version, _installed.buildVersion);
    }
    [_expandedRows removeAllObjects];
    [_translatedNotes removeAllObjects];
    [_translationHidden removeAllObjects];
    [_translatingRows removeAllObjects];
    _collapsedVersionIndexes = nil;
    if (_installed) {
        [self refreshDetailNavigationButtons];
    }
    [self reloadAppHeader];
    [self.tableView reloadData];
}
- (void)refreshDetailNavigationButtons {
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray arrayWithObject:
        LCSymbolBarItem(@"gearshape", LCLocalized(@"Manage"), self, @selector(openManage))];
    NSDictionary *ignoredEntry = [[LCUpdaterService sharedService]
        ignoredEntryForBundleIdentifier:_bundleIdentifier];
    if (_installed.bundleIdentifier.length) {
        __weak typeof(self) weakSelf = self;
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        if (!ignoredEntry) {
            [actions addObject:[UIAction
                actionWithTitle:LCLocalized(@"Ignore This App")
                          image:[UIImage systemImageNamed:@"bell.slash"]
                     identifier:nil
                        handler:^(__unused UIAction *action) {
                            LCUpdaterVersionsViewController *controller = weakSelf;
                            if (controller && LCUpdaterIgnoreApp(controller->_installed.displayName, controller->_installed.bundleIdentifier)) {
                                controller->_match.ignored = YES;
                                [controller refreshDetailNavigationButtons];
                                [controller.tableView reloadData];
                            }
                        }]];
        }
        if (ignoredEntry) {
            [actions addObject:[UIAction
                actionWithTitle:LCLocalized(@"Stop Ignoring")
                          image:[UIImage systemImageNamed:@"bell"]
                     identifier:nil
                        handler:^(__unused UIAction *action) {
                            LCUpdaterVersionsViewController *controller = weakSelf;
                            if (!controller) {
                                return;
                            }
                            LCUpdaterRestoreIgnoredBundle(controller->_bundleIdentifier);
                            controller->_match.ignored = NO;
                            [controller refreshDetailNavigationButtons];
                            [controller.tableView reloadData];
                        }]];
        }
        UIBarButtonItem *menu = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
                    style:UIBarButtonItemStylePlain
                   target:nil action:nil];
        menu.menu = [UIMenu menuWithTitle:@"" children:actions];
        menu.accessibilityLabel = LCLocalized(@"More Actions");
        [items addObject:menu];
    }
    self.navigationItem.rightBarButtonItems = items;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_installed) {
        [self refreshDetailNavigationButtons];
    }
    // Returning from translation settings may have added a key or
    // changed the UI language: re-sync and auto-translate now.
    [self syncDescriptionTranslation];
    [self.tableView reloadData];
}
- (void)openManage {
    if (!_installed) return;
    LCUpdaterInstalledManageViewController *page =
        [[LCUpdaterInstalledManageViewController alloc] initWithApp:_installed match:_match];
    [self.navigationController pushViewController:page animated:YES];
}
- (BOOL)hasSourcePicker {
    return _sourceApps.count > 1;
}
- (NSInteger)versionsSectionIndex {
    return [self hasSourcePicker] ? 1 : 0;
}
- (void)selectSourceAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_sourceApps.count ||
        index == _selectedSourceIndex) {
        return;
    }
    _selectedSourceIndex = index;
    LCSourceApp *app = _sourceApps[(NSUInteger)index];
    self.selectedSourceApp = app;
    _versions = app.versions ?: @[];
    _directSource = YES;
    _resolution = LCUpdaterResolveSourceTarget(
        LCUpdaterTargetSourceFromSourceApp(app),
        _installed.version, _installed.buildVersion);
    if (app.iconURL) {
        _iconURL = app.iconURL;
    }
    self.appDescription = app.appDescription;
    self.appSubtitle = app.subtitle;
    [_expandedRows removeAllObjects];
    [_translatedNotes removeAllObjects];
    [_translationHidden removeAllObjects];
    [_translatingRows removeAllObjects];
    _showAllVersions = NO;
    _collapsedVersionIndexes = nil;
    LCUpdaterLightHaptic();
    [self reloadAppHeader];
    [self.tableView reloadData];
}
/// The real locked source app behind this page, if unlocking is
/// the way to a download: the picked source on a direct page, or
/// the aggregate match's preserved locked source on the installed
/// (aggregate) page, which has no selectedSourceApp.
- (LCSourceApp *)lockedSourceApp {
    if (_directSource) {
        return LCUpdaterAppNeedsUnlock(self.selectedSourceApp)
            ? self.selectedSourceApp : nil;
    }
    return LCUpdaterAppNeedsUnlock(_match.lockedSourceApp)
        ? _match.lockedSourceApp : nil;
}
/// Locked app for one version row: on the aggregate page only
/// rows belonging to the locked source offer Unlock.
- (LCSourceApp *)lockedSourceAppForVersion:(LCSourceVersion *)version {
    LCSourceApp *locked = [self lockedSourceApp];
    if (!locked || _directSource) {
        return locked;
    }
    if ([locked.versions containsObject:version]) {
        return locked;
    }
    NSString *rowKey = LCUpdaterCanonicalJSONSourceKey(
        version.sourceURL.absoluteString);
    NSString *lockedKey = LCUpdaterCanonicalJSONSourceKey(
        locked.sourceURL.absoluteString);
    return rowKey.length && [rowKey isEqualToString:lockedKey ?: @""]
        ? locked : nil;
}
/// Point the description translator at the current originals and
/// kick auto-translation (key configured + language differs). The
/// reload rebuilds the header tagline and the Description section.
- (void)syncDescriptionTranslation {
    [_descriptionTranslator setDescription:self.appDescription
                                  subtitle:self.appSubtitle];
    __weak typeof(self) weakSelf = self;
    [_descriptionTranslator autoTranslateWithReload:^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller || !controller.isViewLoaded) {
            return;
        }
        [controller reloadAppHeader];
        if ([controller hasAppDescription]) {
            NSInteger section = [controller versionsSectionIndex] + 1;
            if (section < [controller numberOfSectionsInTableView:controller.tableView]) {
                [controller.tableView reloadSections:
                    [NSIndexSet indexSetWithIndex:(NSUInteger)section]
                    withRowAnimation:UITableViewRowAnimationAutomatic];
            }
        }
    }];
}
- (void)reloadAppHeader {
    [self syncDescriptionTranslation];
    __weak typeof(self) weakSelf = self;
    void (^manageHandler)(void) = _installed ? ^{
        [weakSelf openManage];
    } : nil;
    // Header primary action: Update (installed detail) or Install/
    // Update (Sources detail) without hunting the version rows.
    // Sources detail also pins a Latest line (version/date/size).
    NSString *primaryTitle = nil;
    void (^primaryHandler)(void) = nil;
    NSString *latestLine = nil;
    LCSourceVersion *target = [self latestDownloadableVersion];
    LCSourceApp *headerLockedApp = [self lockedSourceApp];
    if (!target && headerLockedApp) {
        primaryTitle = LCLocalized(@"Unlock");
        __weak typeof(self) weakSelfUnlock = self;
        LCSourceApp *lockedApp = headerLockedApp;
        id targetOriginal = _resolution.targetCandidate.originalVersion;
        LCSourceVersion *preferred =
            [targetOriginal isKindOfClass:[LCSourceVersion class]]
                ? targetOriginal : nil;
        primaryHandler = ^{
            LCUpdaterVersionsViewController *controller = weakSelfUnlock;
            if (!controller) return;
            LCUpdaterPresentUnlock(controller, lockedApp,
                controller->_installed.version,
                controller->_bundleIdentifier,
                controller->_iconURL, controller->_installed.icon,
                preferred);
        };
    } else if (target && (_directSource ||
                   _resolution.state == LCUpdaterTargetStateUpdate)) {
        NSString *action = LCUpdaterResolutionActionTitle(
            LCUpdaterResolutionForSingleVersion(target, _installed));
        primaryTitle = LCLocalizedFormat(@"%@ %@", action, target.displayVersion);
        __weak typeof(self) weakSelf2 = self;
        LCSourceVersion *picked = target;
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForVersion(target, _displayMap);
        primaryHandler = ^{
            LCUpdaterVersionsViewController *controller = weakSelf2;
            if (!controller) return;
            LCUpdaterDownloadThenInstallWithSourceIdentity(
                controller,
                controller->_installed.displayName.length
                    ? controller->_installed.displayName : controller->_pageTitle,
                controller->_installed.version,
                picked.displayVersion, picked,
                controller->_bundleIdentifier, action,
                identity, controller->_iconURL,
                controller->_installed.icon);
        };
    }
    if (_directSource && _versions.count) {
        LCSourceVersion *latestVersion = _versions.firstObject;
        NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:
            LCLocalizedFormat(@"Latest %@", latestVersion.displayVersion)];
        NSString *date = LCFormatDate(latestVersion.releaseDate);
        if (date.length) [parts addObject:date];
        NSString *size = LCFormatSize(latestVersion.size);
        if (size.length) [parts addObject:size];
        latestLine = [parts componentsJoinedByString:@" · "];
    }
    LCSizeTableHeader(self.tableView,
                      LCMakeAppSummaryHeader(self.tableView.bounds.size.width,
                                             _pageTitle,
                                             _installed,
                                             _match,
                                             _resolution,
                                             _directSource,
                                             _bundleIdentifier,
                                             _iconURL,
                                             _versions,
                                             _descriptionTranslator.displaySubtitle,
                                             _displayMap,
                                             manageHandler,
                                             primaryTitle,
                                             primaryHandler,
                                             latestLine));
}
// 1.5.20 section layout: versions first, then the optional introduction,
// then copy actions (bundle ID / latest IPA link). Kinds are computed from
// what is actually available so empty sections never appear.
- (LCSourceVersion *)latestDownloadableVersion {
    return _resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(_resolution) : nil;
}
- (BOOL)hasCopySection {
    return _bundleIdentifier.length > 0 || [self latestDownloadableVersion] != nil;
}
- (BOOL)hasAppDescription {
    // Whitespace-only metadata must not produce a blank 简介 section.
    return [self.appDescription stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
}
/// Indexes into _versions shown while collapsed: the latest
/// kLCUpdaterCollapsedVersionCount rows, plus any current/target row
/// beyond them (pinned into the visible set, original order kept).
- (NSArray<NSNumber *> *)collapsedVersionIndexes {
    if (_collapsedVersionIndexes) {
        return _collapsedVersionIndexes;
    }
    NSUInteger head = MIN(kLCUpdaterCollapsedVersionCount, _versions.count);
    NSMutableIndexSet *indexes =
        [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, head)];
    if (!_resolution) {
        // Resolution is set in viewDidLoad; don't cache a guess.
        NSMutableArray<NSNumber *> *result = [NSMutableArray array];
        [indexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
            (void)stop;
            [result addObject:@(idx)];
        }];
        return result;
    }
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(_resolution);
    for (NSUInteger i = head; i < _versions.count; i++) {
        LCSourceVersion *version = _versions[i];
        BOOL pinned = version == target;
        if (!pinned && (_installed || _resolution.targetIdentity.length)) {
            LCUpdaterTargetResolution *rowResolution =
                LCUpdaterResolutionForSingleVersion(version, _installed);
            pinned = rowResolution.state == LCUpdaterTargetStateCurrent ||
                (_resolution.targetIdentity.length &&
                 [rowResolution.targetIdentity isEqualToString:_resolution.targetIdentity]);
        }
        if (pinned) {
            [indexes addIndex:i];
        }
    }
    NSMutableArray<NSNumber *> *result = [NSMutableArray array];
    [indexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
        (void)stop;
        [result addObject:@(idx)];
    }];
    _collapsedVersionIndexes = [result copy];
    return _collapsedVersionIndexes;
}
- (BOOL)versionsCollapsed {
    return !_showAllVersions &&
        _versions.count > [self collapsedVersionIndexes].count;
}
- (NSInteger)visibleVersionCount {
    return _showAllVersions ? (NSInteger)_versions.count
        : (NSInteger)[self collapsedVersionIndexes].count;
}
/// Display row -> index into _versions (identity when expanded).
- (NSInteger)versionIndexForDisplayRow:(NSInteger)row {
    if (_showAllVersions || _versions.count <= kLCUpdaterCollapsedVersionCount) {
        return row;
    }
    NSArray<NSNumber *> *indexes = [self collapsedVersionIndexes];
    return row < (NSInteger)indexes.count ? indexes[row].integerValue : row;
}
- (void)showAllVersionsTapped {
    _showAllVersions = YES;
    [self.tableView reloadSections:
        [NSIndexSet indexSetWithIndex:(NSUInteger)[self versionsSectionIndex]]
                  withRowAnimation:UITableViewRowAnimationAutomatic];
}
- (LCUpdaterVersionsSectionKind)sectionKindAtIndex:(NSInteger)section {
    NSInteger index = section;
    if ([self hasSourcePicker]) {
        if (index == 0) {
            return LCUpdaterVersionsSectionSources;
        }
        index--;
    }
    if (index == 0) {
        return LCUpdaterVersionsSectionVersions;
    }
    if (index == 1 && [self hasAppDescription]) {
        return LCUpdaterVersionsSectionDescription;
    }
    return LCUpdaterVersionsSectionCopy;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    NSInteger count = 1;
    if ([self hasSourcePicker]) {
        count++;
    }
    if ([self hasAppDescription]) {
        count++;
    }
    if ([self hasCopySection]) {
        count++;
    }
    return count;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self sectionKindAtIndex:section]) {
        case LCUpdaterVersionsSectionSources:
            return (NSInteger)_sourceApps.count;
        case LCUpdaterVersionsSectionDescription:
            return 1 + (_descriptionTranslator.showsToggle ? 1 : 0);
        case LCUpdaterVersionsSectionCopy: {
            NSInteger rows = 0;
            if (_bundleIdentifier.length > 0) {
                rows++;
            }
            if ([self latestDownloadableVersion]) {
                rows++;
            }
            return rows;
        }
        case LCUpdaterVersionsSectionVersions:
        default:
            return _versions.count > 0 ? [self visibleVersionCount] : 1;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self sectionKindAtIndex:section]) {
        case LCUpdaterVersionsSectionSources:
            return LCLocalized(@"Sources");
        case LCUpdaterVersionsSectionDescription:
            return LCLocalized(@"Description");
        case LCUpdaterVersionsSectionCopy:
            return LCLocalized(@"Bundle ID & Links");
        case LCUpdaterVersionsSectionVersions:
        default:
            return LCLocalizedFormat(@"Version History · %lu", (unsigned long)_versions.count);
    }
}
- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    if ([self sectionKindAtIndex:section] != LCUpdaterVersionsSectionVersions ||
        ![self versionsCollapsed]) {
        return nil;
    }
    UIView *footer = [[UIView alloc] initWithFrame:
        CGRectMake(0, 0, tableView.bounds.size.width, 52)];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = footer.bounds;
    button.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [button setTitle:LCLocalizedFormat(@"Show All %lu Versions",
                                       (unsigned long)_versions.count)
            forState:UIControlStateNormal];
    button.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    [button addTarget:self action:@selector(showAllVersionsTapped)
     forControlEvents:UIControlEventTouchUpInside];
    [footer addSubview:button];
    return footer;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LCUpdaterVersionsSectionKind kind = [self sectionKindAtIndex:indexPath.section];
    if (kind == LCUpdaterVersionsSectionSources) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"source"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"source"];
        }
        LCSourceApp *app = _sourceApps[(NSUInteger)indexPath.row];
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceApp(app, _displayMap);
        cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.textLabel.text = identity.wideDisplayName.length
            ? identity.wideDisplayName
            : (app.sourceName.length ? app.sourceName : LCLocalized(@"Source"));
        cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        LCSourceVersion *latest = app.latestVersion ?: app.versions.firstObject;
        NSString *detail = latest
            ? LCLocalizedFormat(@"Latest %@", latest.displayVersion ?: @"?")
            : LCLocalized(@"No Version Available");
        // Same-source duplicate listings share the source title:
        // distinguish them by listing name, or by ordinal when the
        // name is also the same, so no picker row is a mystery twin.
        NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(app);
        NSUInteger sameSource = 0;
        NSUInteger sameSourceOrdinal = 0;
        for (LCSourceApp *member in _sourceApps) {
            if (sourceKey.length &&
                [sourceKey isEqualToString:
                    LCUpdaterTargetSourceKeyForSourceApp(member)]) {
                sameSource++;
                if (member == app) {
                    sameSourceOrdinal = sameSource;
                }
            }
        }
        if (sameSource > 1 && app.name.length) {
            detail = LCLocalizedFormat(@"%@ · %@", detail, app.name);
            NSUInteger sameName = 0;
            for (LCSourceApp *member in _sourceApps) {
                if ([member.name isEqualToString:app.name] &&
                    [sourceKey isEqualToString:
                        LCUpdaterTargetSourceKeyForSourceApp(member)]) {
                    sameName++;
                }
            }
            if (sameName > 1) {
                detail = LCLocalizedFormat(@"%@ (%lu)", detail,
                                            (unsigned long)sameSourceOrdinal);
            }
        }
        cell.detailTextLabel.text = detail;
        BOOL selected = indexPath.row == _selectedSourceIndex;
        cell.accessoryType = selected
            ? UITableViewCellAccessoryCheckmark
            : UITableViewCellAccessoryNone;
        cell.accessibilityTraits = UIAccessibilityTraitButton |
            (selected ? UIAccessibilityTraitSelected : 0);
        cell.accessibilityLabel = [NSString stringWithFormat:@"%@, %@",
            cell.textLabel.text, cell.detailTextLabel.text];
        return cell;
    }
    if (kind == LCUpdaterVersionsSectionDescription) {
        if (indexPath.row > 0) {
            UITableViewCell *toggle = [tableView dequeueReusableCellWithIdentifier:@"desc-translate"];
            if (!toggle) {
                toggle = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"desc-translate"];
            }
            toggle.selectionStyle = UITableViewCellSelectionStyleDefault;
            toggle.textLabel.numberOfLines = 1;
            toggle.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
            toggle.textLabel.textColor = [UIColor systemBlueColor];
            toggle.textLabel.adjustsFontForContentSizeCategory = YES;
            toggle.textLabel.text = _descriptionTranslator.toggleTitle;
            toggle.accessoryType = UITableViewCellAccessoryNone;
            return toggle;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"desc"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"desc"];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = LCScaledFont(14, UIFontWeightRegular);
        cell.textLabel.textColor = [UIColor labelColor];
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        NSString *displayDescription = _descriptionTranslator.displayDescription;
        NSAttributedString *notes = LCDescriptionAttributedString(displayDescription);
        if (notes.length) {
            cell.textLabel.attributedText = notes;
        } else {
            NSString *bounded = LCUpdaterBoundedTextPrefix(displayDescription, 30000, 20000, @"…", NULL);
            cell.textLabel.text = [bounded stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        }
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (kind == LCUpdaterVersionsSectionCopy) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"copy"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"copy"];
        }
        BOOL bundleRow = _bundleIdentifier.length > 0 && indexPath.row == 0;
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.detailTextLabel.numberOfLines = 1;
        cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (bundleRow) {
            cell.textLabel.text = LCLocalized(@"Copy bundle ID");
            cell.detailTextLabel.text = _bundleIdentifier;
        } else {
            LCSourceVersion *latest = [self latestDownloadableVersion];
            cell.textLabel.text = LCLocalized(@"Copy Latest IPA Link");
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForResolutionSource(_resolution.targetSource, _displayMap);
            NSString *context = [NSString stringWithFormat:@"%@ · %@",
                                 latest.displayVersion ?: @"", identity.wideDisplayName ?: @""];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@",
                                         context, latest.downloadURL.absoluteString];
            cell.accessibilityLabel = LCLocalizedFormat(@"Copy latest version %@ from %@",
                                                        latest.displayVersion ?: @"",
                                                        identity.accessibleLabel ?: @"");
        }
        return cell;
    }
    if (_versions.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_installed) {
            [empty configureSymbol:@"questionmark.circle" title:LCLocalized(@"No matching source") detail:LCLocalized(@"No JSON source or linked GitHub repository matches this bundle ID.") actionTitle:nil];
        } else {
            [empty configureSymbol:@"clock" title:LCLocalized(@"No installable version") detail:LCLocalized(@"No downloadable IPA for this app exists in the current sources.") actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterVersionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ver" forIndexPath:indexPath];
    NSInteger versionIndex = [self versionIndexForDisplayRow:indexPath.row];
    LCSourceVersion *version = _versions[versionIndex];
    LCUpdaterTargetResolution *rowResolution =
        LCUpdaterResolutionForSingleVersion(version, _installed);
    BOOL current = rowResolution.state == LCUpdaterTargetStateCurrent;
    BOOL targetNotFirst = _resolution.hasAllowedDownload &&
        _resolution.targetIdentity.length &&
        [rowResolution.targetIdentity isEqualToString:_resolution.targetIdentity] &&
        versionIndex != 0;
    cell.versionLabel.text = [version displayVersion];
    BOOL latest = versionIndex == 0 && !current;
    BOOL ignoredRow = _match.ignored && _match.hasUpdate &&
        [version.version isEqualToString:
            _match.targetResolution.targetCandidate.version];
    cell.badgeLabel.hidden = !(targetNotFirst || current || latest || ignoredRow);
    cell.badgeLabel.text = ignoredRow ? LCLocalized(@"Ignored")
        : (current ? LCLocalized(@"Current")
        : (targetNotFirst ? LCLocalized(@"Target") : LCLocalized(@"Latest")));
    NSMutableArray *meta = [NSMutableArray array];
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    NSString *size = LCFormatSize(version.size);
    if (size.length) {
        [meta addObject:size];
    }
    LCUpdaterSourceDisplayIdentity *sourceIdentity =
        LCUpdaterDisplayIdentityForVersion(version, _displayMap);
    if (sourceIdentity.wideDisplayName.length) {
        [meta addObject:sourceIdentity.wideDisplayName];
    }
    if (version.assetName.length) {
        [meta addObject:version.assetName];
    }
    if (rowResolution.state == LCUpdaterTargetStateDownloadUnavailable) {
        [meta addObject:LCLocalized(@"Download unavailable")];
    } else if (rowResolution.state == LCUpdaterTargetStateNoInstallableVersion && !version.downloadURL) {
        [meta addObject:LCLocalized(@"No download link")];
    }
    if (targetNotFirst) {
        [meta addObject:LCLocalized(@"Target Version")];
    }
    cell.metaLabel.text = [meta componentsJoinedByString:@" · "];
    cell.metaLabel.hidden = meta.count == 0;
    NSString *translatedNotes = _translatedNotes[@(versionIndex)];
    BOOL showingTranslation = translatedNotes.length &&
        ![_translationHidden containsObject:@(versionIndex)];
    NSAttributedString *notes = LCNotesAttributedString(
        showingTranslation ? translatedNotes : version.localizedDescription);
    cell.notesLabel.attributedText = notes;
    cell.notesLabel.hidden = notes.length == 0;
    // Compact rows: notes preview ~3 lines, expand on demand. "Has more"
    // is approximated by length so short notes show no expand button.
    BOOL expanded = [_expandedRows containsObject:@(versionIndex)];
    [cell setNotesExpanded:expanded hasMore:notes.length > 180];
    __weak typeof(self) weakSelfForExpand = self;
    NSInteger expandRow = versionIndex;
    cell.expandHandler = ^{
        [weakSelfForExpand toggleNotesExpandedForRow:expandRow];
    };
    BOOL needsTranslation = LCUpdaterTextNeedsTranslation(
        version.localizedDescription,
        LCUpdaterTranslationTargetLanguage());
    if (version.localizedDescription.length &&
        (needsTranslation || showingTranslation ||
         [_translatingRows containsObject:@(versionIndex)])) {
        [cell setTranslateTitle:[_translatingRows containsObject:@(versionIndex)]
            ? LCLocalized(@"Translating…")
            : (showingTranslation ? LCLocalized(@"Original")
                                  : LCLocalized(@"Translate"))];
        LCSourceVersion *translateVersion = version;
        cell.translateHandler = ^{
            [weakSelfForExpand translateNotesForRow:expandRow
                                            version:translateVersion];
        };
        // Auto-translate: key configured + language differs, no
        // manual tap needed. Once per row per page visit; a
        // failure leaves the manual Translate button for retry.
        if (needsTranslation && !showingTranslation &&
            !_translatedNotes[@(versionIndex)].length &&
            ![_translatingRows containsObject:@(versionIndex)] &&
            ![_autoTranslateAttempted containsObject:@(versionIndex)] &&
            LCUpdaterTranslationAPIKeyRead()) {
            [_autoTranslateAttempted addObject:@(versionIndex)];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelfForExpand translateNotesForRow:expandRow
                                                version:translateVersion];
            });
        }
    } else {
        [cell setTranslateTitle:nil];
        cell.translateHandler = nil;
    }
    LCSourceApp *rowLockedApp = [self lockedSourceAppForVersion:version];
    BOOL needsUnlock = !rowResolution.hasAllowedDownload &&
        rowLockedApp != nil;
    BOOL hasAction = rowResolution.hasAllowedDownload || needsUnlock;
    cell.actionButton.hidden = !hasAction;
    cell.actionButton.enabled = hasAction;
    cell.actionButton.accessibilityElementsHidden = !hasAction;
    if (hasAction) {
        NSString *actionTitle = needsUnlock ? LCLocalized(@"Unlock")
            : LCUpdaterResolutionActionTitle(rowResolution);
        LCStylePillButton(cell.actionButton, actionTitle, LCUpdaterResolutionActionStyle(rowResolution));
        cell.actionButton.accessibilityLabel = LCLocalizedFormat(@"%@, %@ from %@",
            actionTitle, version.displayVersion, sourceIdentity.accessibleLabel ?: @"");
        cell.actionButton.accessibilityHint = LCUpdaterInstallAccessibilityHint();
    } else {
        cell.actionButton.accessibilityLabel = nil;
    }
    __weak typeof(self) weakSelf = self;
    LCSourceVersion *picked = version;
    LCUpdaterTargetResolution *capturedResolution = rowResolution;
    NSString *capturedAction = LCUpdaterResolutionActionTitle(rowResolution);
    LCInstalledApp *capturedInstalled = _installed;
    NSString *capturedTitle = _pageTitle;
    NSString *capturedBundle = _bundleIdentifier;
    LCUpdaterSourceDisplayIdentity *capturedIdentity = sourceIdentity;
    NSURL *capturedIconURL = _iconURL;
    LCSourceApp *capturedLockedApp = rowLockedApp;
    BOOL capturedNeedsUnlock = needsUnlock;
    cell.actionHandler = ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (capturedNeedsUnlock) {
            LCUpdaterPresentUnlock(controller, capturedLockedApp,
                capturedInstalled.version, capturedBundle,
                capturedIconURL, capturedInstalled.icon, picked);
            return;
        }
        if (!capturedResolution.hasAllowedDownload) {
            return;
        }
        LCUpdaterDownloadThenInstallWithSourceIdentity(
            controller,
            capturedInstalled.displayName.length ? capturedInstalled.displayName : capturedTitle,
            capturedInstalled.version,
            picked.displayVersion,
            picked,
            capturedBundle,
            capturedAction,
            capturedIdentity, capturedIconURL, capturedInstalled.icon);
    };
    return cell;
}
- (void)copyText:(NSString *)text context:(nullable NSString *)context {
    if (!text.length) {
        return;
    }
    [UIPasteboard generalPasteboard].string = text;
    NSString *shown = text;
    if (text.length > 60) {
        NSRange cut = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 60)];
        shown = [[text substringToIndex:cut.length] stringByAppendingString:@"…"];
    }
    UIAlertController *done = [UIAlertController alertControllerWithTitle:LCLocalized(@"Copied")
                                                                  message:context.length
                                                                      ? [NSString stringWithFormat:@"%@\n%@", context, shown]
                                                                      : shown
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [done addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:done animated:YES completion:nil];
}
- (void)copyText:(NSString *)text {
    [self copyText:text context:nil];
}

- (void)reloadVersionRow:(NSInteger)versionIndex {
    NSInteger row = versionIndex;
    if ([self versionsCollapsed]) {
        row = (NSInteger)[[self collapsedVersionIndexes]
            indexOfObject:@(versionIndex)];
        if (row == NSNotFound) {
            return;
        }
    }
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row
        inSection:[self versionsSectionIndex]]]
                          withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)translateNotesForRow:(NSInteger)versionIndex
                     version:(LCSourceVersion *)version {
    NSNumber *key = @(versionIndex);
    if (_translatedNotes[key].length) {
        if ([_translationHidden containsObject:key]) {
            [_translationHidden removeObject:key];
            [_expandedRows addObject:key];
        } else {
            [_translationHidden addObject:key];
        }
        [self reloadVersionRow:versionIndex];
        return;
    }
    if (!LCUpdaterTranslationAPIKeyRead()) {
        LCUpdaterTranslationSettingsViewController *settings =
            [[LCUpdaterTranslationSettingsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:settings animated:YES];
        return;
    }
    [_translatingRows addObject:key];
    [self reloadVersionRow:versionIndex];
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslateText(version.localizedDescription,
        LCUpdaterTranslationTargetLanguage(),
        ^(NSString *result, NSString *error) {
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [controller->_translatingRows removeObject:key];
        if (result.length) {
            controller->_translatedNotes[key] = result;
            [controller->_translationHidden removeObject:key];
            [controller->_expandedRows addObject:key];
        } else {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Translation Failed")
                                 message:error
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault handler:nil]];
            [controller presentViewController:alert animated:YES completion:nil];
        }
        [controller reloadVersionRow:versionIndex];
    });
}

/// `versionIndex` indexes _versions, not the display row (the two
/// differ while the list is collapsed to the latest few + pinned).
- (void)toggleNotesExpandedForRow:(NSInteger)versionIndex {
    NSNumber *key = @(versionIndex);
    if ([_expandedRows containsObject:key]) {
        [_expandedRows removeObject:key];
    } else {
        [_expandedRows addObject:key];
    }
    NSInteger row = versionIndex;
    if ([self versionsCollapsed]) {
        row = (NSInteger)[[self collapsedVersionIndexes] indexOfObject:key];
        if (row == NSNotFound) {
            return;
        }
    }
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row
        inSection:[self versionsSectionIndex]]]
                          withRowAnimation:UITableViewRowAnimationAutomatic];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self sectionKindAtIndex:indexPath.section] == LCUpdaterVersionsSectionSources) {
        [self selectSourceAtIndex:indexPath.row];
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] == LCUpdaterVersionsSectionVersions &&
        indexPath.row < [self visibleVersionCount]) {
        [self toggleNotesExpandedForRow:[self versionIndexForDisplayRow:indexPath.row]];
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] == LCUpdaterVersionsSectionDescription) {
        if (indexPath.row > 0) {
            __weak typeof(self) weakSelf = self;
            [_descriptionTranslator toggleFromHost:self reload:^{
                LCUpdaterVersionsViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reloadAppHeader];
                [controller.tableView reloadData];
            }];
        }
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] != LCUpdaterVersionsSectionCopy) {
        return;
    }
    BOOL bundleRow = _bundleIdentifier.length > 0 && indexPath.row == 0;
    if (bundleRow) {
        [self copyText:_bundleIdentifier];
    } else {
        LCSourceVersion *target = [self latestDownloadableVersion];
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForResolutionSource(_resolution.targetSource, _displayMap);
        NSString *context = [NSString stringWithFormat:@"%@ · %@",
                             target.displayVersion ?: @"", identity.wideDisplayName ?: @""];
        [self copyText:target.downloadURL.absoluteString context:context];
    }
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    if ([self sectionKindAtIndex:indexPath.section] != LCUpdaterVersionsSectionVersions ||
        indexPath.row >= [self visibleVersionCount]) {
        return nil;
    }
    LCSourceVersion *version =
        _versions[[self versionIndexForDisplayRow:indexPath.row]];
    LCUpdaterTargetResolution *rowResolution =
        LCUpdaterResolutionForSingleVersion(version, _installed);
    if (!rowResolution.hasAllowedDownload && !_bundleIdentifier.length) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    NSString *bundleIdentifier = _bundleIdentifier;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *capturedMap = _displayMap;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        if (rowResolution.hasAllowedDownload) {
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForVersion(version, capturedMap);
            NSString *context = [NSString stringWithFormat:@"%@ · %@",
                                 version.displayVersion ?: @"", identity.wideDisplayName ?: @""];
            [actions addObject:[UIAction actionWithTitle:LCLocalized(@"Copy IPA Link")
                                                   image:[UIImage systemImageNamed:@"link"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
                [weakSelf copyText:version.downloadURL.absoluteString context:context];
            }]];
        }
        if (bundleIdentifier.length) {
            [actions addObject:[UIAction actionWithTitle:LCLocalized(@"Copy bundle ID")
                                                   image:[UIImage systemImageNamed:@"doc.on.doc"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
                [weakSelf copyText:bundleIdentifier];
            }]];
        }
        return [UIMenu menuWithTitle:@"" children:actions];
    }];
}
@end

#pragma mark - Downloads page (1.5.17)

/// Compact right-side text for the Settings Downloads row: just the
/// stored size ("5 MB"), prefixed by active counts when present
/// ("下载中 1 · 5 MB"); "暂无下载" when empty.
static NSString *LCUpdaterDownloadsCompactSummary(void) {
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    NSUInteger downloading = 0;
    NSUInteger paused = 0;
    for (LCUpdaterAppDownload *download in [manager allDownloads]) {
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            downloading++;
        } else if (download.state == LCUpdaterAppDownloadStatePaused) {
            paused++;
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (downloading > 0) {
        [parts addObject:LCLocalizedFormat(@"Downloading: %lu", (unsigned long)downloading)];
    }
    if (paused > 0) {
        [parts addObject:LCLocalizedFormat(@"Paused: %lu", (unsigned long)paused)];
    }
    int64_t total = [manager totalArchivedBytes];
    NSString *stored = LCFormatSize(@(total));
    if (stored.length && total > 0) {
        [parts addObject:stored];
    }
    if (parts.count == 0) {
        return LCLocalized(@"No Downloads");
    }
    return [parts componentsJoinedByString:@" · "];
}

/// In-progress download row: name + version, status line, progress bar,
/// and two small text buttons (pause/resume + cancel/retry). These are
/// not the 68x30 install/update pills — those stay on install rows only.
@interface LCUpdaterDownloadCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) NSLayoutConstraint *progressHeight;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *secondaryButton;
@property (nonatomic, copy) void (^primaryHandler)(void);
@property (nonatomic, copy) void (^secondaryHandler)(void);
/// Returns YES when the row's automatic height may have changed
/// (progress bar shown/hidden, status/title text changed), so the
/// table can recalculate heights after in-place progress ticks.
- (BOOL)configureWithDownload:(LCUpdaterAppDownload *)download;
@end

@implementation LCUpdaterDownloadCell {
    __weak LCUpdaterAppDownload *_representedDownload;
    float _shownProgress;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.numberOfLines = 2;
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.numberOfLines = 2;
        _statusLabel.adjustsFontForContentSizeCategory = YES;
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        _progressView.translatesAutoresizingMaskIntoConstraints = NO;
        _primaryButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _primaryButton.titleLabel.font = LCScaledFont(14, UIFontWeightSemibold);
        _primaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_primaryButton addTarget:self action:@selector(handlePrimary) forControlEvents:UIControlEventTouchUpInside];
        _secondaryButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _secondaryButton.titleLabel.font = LCScaledFont(14, UIFontWeightRegular);
        [_secondaryButton setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
        _secondaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_secondaryButton addTarget:self action:@selector(handleSecondary) forControlEvents:UIControlEventTouchUpInside];
        [_primaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
        [_secondaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
        _progressHeight = [_progressView.heightAnchor constraintEqualToConstant:6];
        _progressView.progressTintColor = [UIColor systemBlueColor];
        _progressView.trackTintColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.15];
        _progressView.layer.cornerRadius = 3;
        _progressView.clipsToBounds = YES;
        _progressHeight.active = YES;
        UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_primaryButton, _secondaryButton]];
        buttons.axis = UILayoutConstraintAxisHorizontal;
        buttons.spacing = 16;
        buttons.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_statusLabel];
        [self.contentView addSubview:_progressView];
        [self.contentView addSubview:buttons];
        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_statusLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_statusLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_statusLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:4],
            [_progressView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_progressView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_progressView.topAnchor constraintEqualToAnchor:_statusLabel.bottomAnchor constant:8],
            [buttons.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [buttons.topAnchor constraintEqualToAnchor:_progressView.bottomAnchor constant:8],
            [buttons.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY]
        ]];
    }
    return self;
}
- (void)handlePrimary {
    if (self.primaryHandler) { self.primaryHandler(); }
}
- (void)handleSecondary {
    if (self.secondaryHandler) { self.secondaryHandler(); }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.primaryHandler = nil;
    self.secondaryHandler = nil;
    _representedDownload = nil;
    _shownProgress = 0;
    // No animation into the next row's value: a reused cell used to
    // sweep the bar from 0 (or the previous download's value) on
    // every reload.
    [self.progressView.layer removeAllAnimations];
    [self.progressView setProgress:0 animated:NO];
    self.primaryButton.accessibilityLabel = nil;
    self.secondaryButton.accessibilityLabel = nil;
    self.accessibilityLabel = nil;
}
- (BOOL)configureWithDownload:(LCUpdaterAppDownload *)download {
    BOOL sameDownload = _representedDownload == download;
    NSString *oldTitle = self.titleLabel.text;
    NSString *oldStatus = self.statusLabel.text;
    BOOL oldProgressHidden = self.progressView.hidden;
    CGFloat oldProgressHeight = self.progressHeight.constant;
    _representedDownload = download;
    self.titleLabel.text = download.version.length
        ? [NSString stringWithFormat:@"%@ %@", download.appName, download.version]
        : download.appName;
    // Buttons repeat on every row ("Pause"/"Cancel"); VoiceOver
    // needs which app/version each one acts on.
    NSString *context = self.titleLabel.text ?: @"";
    self.secondaryButton.accessibilityLabel =
        LCLocalizedFormat(@"Cancel download of %@", context);
    switch (download.state) {
        case LCUpdaterAppDownloadStateDownloading: {
            self.statusLabel.text = LCUpdaterDownloadProgressText(download);
            self.progressView.hidden = download.progress < 0;
            self.progressHeight.constant = download.progress < 0 ? 0 : 6;
            {
                float value = (float)MAX(0, download.progress);
                // Animate only a genuine in-place tick of the same
                // download; first configure / reuse / state change
                // sets the value directly (no re-animation).
                BOOL animate = sameDownload && value > _shownProgress &&
                    download.state == LCUpdaterAppDownloadStateDownloading;
                [self.progressView setProgress:value animated:animate];
                _shownProgress = value;
            }
            self.progressView.accessibilityValue = download.progress >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)lround(download.progress * 100)] : nil;
            [self.primaryButton setTitle:LCLocalized(@"Pause") forState:UIControlStateNormal];
            self.primaryButton.accessibilityLabel =
                LCLocalizedFormat(@"Pause %@", context);
            [self.secondaryButton setTitle:LCLocalized(@"Cancel") forState:UIControlStateNormal];
            break;
        }
        case LCUpdaterAppDownloadStatePaused: {
            // Unknown total (expectedBytes <= 0) must not render as
            // "x / 0 bytes"; show just what was received, if anything.
            NSString *received = download.receivedBytes > 0
                ? LCFormatSize(@(download.receivedBytes)) : nil;
            NSString *expected = download.expectedBytes > 0
                ? LCFormatSize(@(download.expectedBytes)) : nil;
            self.statusLabel.text = (received.length && expected.length)
                ? LCLocalizedFormat(@"Paused · %@ / %@", received, expected)
                : (received.length
                    ? LCLocalizedFormat(@"Paused · %@", received)
                    : LCLocalized(@"Paused"));
            self.progressView.hidden = download.progress < 0;
            self.progressHeight.constant = download.progress < 0 ? 0 : 6;
            {
                float value = (float)MAX(0, download.progress);
                // Animate only a genuine in-place tick of the same
                // download; first configure / reuse / state change
                // sets the value directly (no re-animation).
                BOOL animate = sameDownload && value > _shownProgress &&
                    download.state == LCUpdaterAppDownloadStateDownloading;
                [self.progressView setProgress:value animated:animate];
                _shownProgress = value;
            }
            self.progressView.accessibilityValue = download.progress >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)lround(download.progress * 100)] : nil;
            [self.primaryButton setTitle:LCLocalized(@"Resume") forState:UIControlStateNormal];
            self.primaryButton.accessibilityLabel =
                LCLocalizedFormat(@"Resume %@", context);
            [self.secondaryButton setTitle:LCLocalized(@"Cancel") forState:UIControlStateNormal];
            break;
        }
        case LCUpdaterAppDownloadStateFailed: {
            self.statusLabel.text = download.errorMessage.length
                ? LCLocalizedFormat(@"Download failed: %@", download.errorMessage)
                : LCLocalized(@"Download Failed");
            self.progressView.hidden = YES;
            self.progressHeight.constant = 0;
            [self.primaryButton setTitle:LCLocalized(@"Retry") forState:UIControlStateNormal];
            self.primaryButton.accessibilityLabel =
                LCLocalizedFormat(@"Retry %@", context);
            [self.secondaryButton setTitle:LCLocalized(@"Cancel") forState:UIControlStateNormal];
            break;
        }
        default: {
            self.statusLabel.text = nil;
            self.progressView.hidden = YES;
            self.progressHeight.constant = 0;
            [self.primaryButton setTitle:@"" forState:UIControlStateNormal];
            [self.secondaryButton setTitle:@"" forState:UIControlStateNormal];
            self.primaryButton.accessibilityLabel = nil;
            self.secondaryButton.accessibilityLabel = nil;
            break;
        }
    }
    if (download.state == LCUpdaterAppDownloadStateFailed ||
        download.progress < 0) {
        _shownProgress = 0;
    }
    return ![oldTitle isEqualToString:self.titleLabel.text ?: @""] ||
        ![oldStatus isEqualToString:self.statusLabel.text ?: @""] ||
        oldProgressHidden != self.progressView.hidden ||
        fabs(oldProgressHeight - self.progressHeight.constant) > 0.5;
}
@end

static UIViewController *LCUpdaterPluginPresentableController(UIViewController *preferred) {
    if (!preferred) {
        return nil;
    }
    UIViewController *root = preferred.tabBarController ?: preferred.navigationController ?: preferred;
    if (!root.isViewLoaded || !root.view.window) {
        return nil;
    }
    if ([root isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)root).selectedViewController;
        UINavigationController *nav = [selected isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)selected
            : selected.navigationController;
        return nav.topViewController ?: selected;
    }
    if ([root isKindOfClass:[UINavigationController class]]) {
        return ((UINavigationController *)root).topViewController;
    }
    return root;
}

static void LCUpdaterPresentAlertRetrying(UIViewController *preferred,
                                          UIAlertController *alert,
                                          NSUInteger attempt) {
    UIViewController *presenter = LCUpdaterPluginPresentableController(preferred);
    if (!presenter) {
        LCUpdaterLog(@"Delete result alert skipped (plugin UI is no longer visible)");
        return;
    }
    if (presenter.presentedViewController &&
        !presenter.presentedViewController.isBeingDismissed &&
        attempt < 3) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            LCUpdaterPresentAlertRetrying(preferred, alert, attempt + 1);
        });
        return;
    }
    if (presenter.presentedViewController) {
        LCUpdaterLog(@"Delete result alert skipped (another modal is presented)");
        return;
    }
    [presenter presentViewController:alert animated:YES completion:nil];
}

static void LCUpdaterPresentAlertFromController(UIViewController *preferred, UIAlertController *alert) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCUpdaterPresentAlertRetrying(preferred, alert, 0);
    });
}

@interface LCUpdaterDownloadsViewController : UITableViewController
@end

@implementation LCUpdaterDownloadsViewController {
    NSArray<LCUpdaterAppDownload *> *_downloads;
    NSArray<LCUpdaterArchivedIPA *> *_archives;
    NSMutableSet<NSString *> *_deletingPaths;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    _deletingPaths = [NSMutableSet set];
    self.title = LCLocalized(@"Download Manager");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self.tableView registerClass:[LCUpdaterDownloadCell class] forCellReuseIdentifier:@"download"];
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 88;
    [self reloadFromManager];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsDidChange:) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[LCUpdaterAppDownloadManager sharedManager] reconcileInstallHandoffs];
    [self reloadFromManager];
}
- (void)bindHandlersForDownloadCell:(LCUpdaterDownloadCell *)cell
                           download:(LCUpdaterAppDownload *)download {
    __weak typeof(self) weakSelf = self;
    cell.primaryHandler = ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            [manager pauseDownload:download];
        } else {
            [manager resumeDownload:download];
        }
        [controller reloadFromManager];
    };
    cell.secondaryHandler = ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterAppDownloadManager sharedManager] cancelDownload:download];
        [controller reloadFromManager];
    };
}
- (void)downloadsDidChange:(__unused NSNotification *)note {
    if (!self.isViewLoaded) return;
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    NSArray<LCUpdaterAppDownload *> *downloads = [manager allDownloads];
    // Progress ticks: update visible cells in place, no reload churn.
    // Same count is not enough — a finished download replaced by a new
    // one (or a reorder) keeps the count but changes which download a
    // row shows; reconfiguring in place would leave the cell's button
    // handlers capturing the old download. Reload then.
    BOOL sameIdentityAndOrder = downloads.count == _downloads.count;
    if (sameIdentityAndOrder) {
        for (NSUInteger i = 0; i < downloads.count; i++) {
            if (downloads[i] != _downloads[i]) {
                sameIdentityAndOrder = NO;
                break;
            }
        }
    }
    if (sameIdentityAndOrder && downloads.count > 0) {
        _downloads = downloads;
        BOOL heightChanged = NO;
        for (UITableViewCell *cell in self.tableView.visibleCells) {
            NSIndexPath *ip = [self.tableView indexPathForCell:cell];
            if (ip && ip.section == 0 && ip.row < (NSInteger)_downloads.count &&
                [cell isKindOfClass:[LCUpdaterDownloadCell class]]) {
                LCUpdaterDownloadCell *downloadCell = (LCUpdaterDownloadCell *)cell;
                LCUpdaterAppDownload *download = _downloads[(NSUInteger)ip.row];
                if ([downloadCell configureWithDownload:download]) {
                    heightChanged = YES;
                }
                [self bindHandlersForDownloadCell:downloadCell download:download];
            }
        }
        if (heightChanged) {
            // Automatic-dimension rows keep their cached height until
            // told otherwise; a status line wrapping to two lines or
            // the progress bar appearing used to clip/jump. Recalc
            // without animation so progress ticks don't bounce rows.
            [UIView performWithoutAnimation:^{
                [self.tableView beginUpdates];
                [self.tableView endUpdates];
            }];
        }
        return;
    }
    [self reloadFromManager];
}
- (void)reloadFromManager {
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    _downloads = [manager allDownloads];
    _archives = [manager archivedIPAs];
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // 0: in progress, 1: archived, 2: clear all (only when archives exist).
    return _archives.count > 0 ? 3 : 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return MAX(1, (NSInteger)_downloads.count);
    }
    if (section == 1) {
        return MAX(1, (NSInteger)_archives.count);
    }
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"In Progress");
    }
    if (section == 1) {
        return LCLocalized(@"Downloaded");
    }
    return nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1 && _archives.count > 0) {
        int64_t total = [[LCUpdaterAppDownloadManager sharedManager] totalArchivedBytes];
        NSString *size = LCFormatSize(@(total));
        if (size.length) {
            NSUInteger keep = LCUpdaterAppArchiveKeepCount();
            if (keep == 0) {
                return LCLocalizedFormat(@"Total: %@ · 2 GB cap", size);
            }
            return LCLocalizedFormat(@"Total: %@ · Keep %lu per app · 2 GB cap", size, (unsigned long)keep);
        }
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        if (_downloads.count == 0) {
            LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
            [empty configureSymbol:@"arrow.down.circle" title:LCLocalized(@"No downloads in progress") detail:nil actionTitle:nil];
            return empty;
        }
        LCUpdaterDownloadCell *cell = [tableView dequeueReusableCellWithIdentifier:@"download" forIndexPath:indexPath];
        LCUpdaterAppDownload *download = _downloads[indexPath.row];
        [cell configureWithDownload:download];
        [self bindHandlersForDownloadCell:cell download:download];
        return cell;
    }
    if (indexPath.section == 1) {
        if (_archives.count == 0) {
            LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
            [empty configureSymbol:@"tray.and.arrow.down" title:LCLocalized(@"No Downloaded IPAs") detail:nil actionTitle:nil];
            return empty;
        }
        LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
        LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
        [cell configureTitle:archived.appName
                 versionFrom:nil
                   versionTo:archived.version
               emphasizeNew:NO
                  secondary:nil
                     source:nil
                actionTitle:LCLocalized(@"Install")
                actionStyle:LCPillStylePrimary];
        NSMutableArray<NSString *> *meta = [NSMutableArray array];
        NSString *size = LCFormatSize(@(archived.size));
        if (size.length) {
            [meta addObject:size];
        }
        NSString *date = LCFormatDate(archived.modifiedDate);
        if (date.length) {
            [meta addObject:date];
        }
        if (archived.sourceLabel.length) {
            [meta addObject:archived.sourceLabel];
        }
        [cell setMetaText:[meta componentsJoinedByString:@" · "]];
        // Same app/version can be archived from several sources;
        // the install button must say which source this copy is from.
        [cell setActionAccessibilityLabel:archived.sourceLabel.length
            ? LCLocalizedFormat(@"Install %@ %@ from %@", archived.appName,
                               archived.version, archived.sourceLabel)
            : LCLocalizedFormat(@"Install %@ %@", archived.appName,
                                archived.version)];
        NSMutableArray<NSString *> *accessible =
            [NSMutableArray arrayWithObject:
                [NSString stringWithFormat:@"%@ %@", archived.appName,
                                           archived.version]];
        [accessible addObjectsFromArray:meta];
        cell.accessibilityLabel =
            [accessible componentsJoinedByString:@", "];
        __weak typeof(self) weakSelf = self;
        cell.actionHandler = ^{
            LCUpdaterDownloadsViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [controller installArchivedIPA:archived];
        };
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"clear"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"clear"];
    }
    cell.textLabel.text = LCLocalized(@"Clear All Downloads");
    cell.textLabel.textColor = [UIColor systemRedColor];
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    // Swipe to delete an archived IPA (the in-progress rows have their
    // own Cancel button; the Clear All row is not deletable).
    return indexPath.section == 1 && _archives.count > 0;
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete || indexPath.section != 1 || indexPath.row >= (NSInteger)_archives.count) {
        return;
    }
    LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
    [self deleteArchivedIPA:archived];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 1 || indexPath.row >= (NSInteger)_archives.count) {
        return nil;
    }
    LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
        title:LCLocalized(@"Delete")
        handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
            [weakSelf deleteArchivedIPA:archived];
            completionHandler(YES);
        }];
    UIContextualAction *share = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
        title:LCLocalized(@"Share")
        handler:^(__unused UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            [weakSelf shareArchivedIPA:archived sourceView:sourceView];
            completionHandler(YES);
        }];
    share.backgroundColor = [UIColor systemBlueColor];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:@[deleteAction, share]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    if (indexPath.section != 1 || indexPath.row >= (NSInteger)_archives.count) {
        return nil;
    }
    LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggestedActions) {
            UIAction *share = [UIAction actionWithTitle:LCLocalized(@"Share")
                image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
                    [weakSelf shareArchivedIPA:archived sourceView:cell ?: tableView];
                }];
            UIAction *deleteAction = [UIAction actionWithTitle:LCLocalized(@"Delete")
                image:[UIImage systemImageNamed:@"trash"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    [weakSelf deleteArchivedIPA:archived];
                }];
            deleteAction.attributes = UIMenuElementAttributesDestructive;
            return [UIMenu menuWithTitle:@"" children:@[share, deleteAction]];
        }];
}
- (void)shareArchivedIPA:(LCUpdaterArchivedIPA *)archived sourceView:(UIView *)sourceView {
    if (!archived.filePath.length ||
        ![[NSFileManager defaultManager] fileExistsAtPath:archived.filePath]) {
        return;
    }
    NSURL *fileURL = [NSURL fileURLWithPath:archived.filePath];
    UIActivityViewController *activity =
        [[UIActivityViewController alloc] initWithActivityItems:@[fileURL]
                                          applicationActivities:nil];
    activity.popoverPresentationController.sourceView = sourceView ?: self.view;
    activity.popoverPresentationController.sourceRect =
        (sourceView ?: self.view).bounds;
    [self presentViewController:activity animated:YES completion:nil];
}
- (void)clearDeletingPath:(NSString *)path {
    if (path.length) {
        [_deletingPaths removeObject:path];
    }
}
- (void)deleteArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    if (!archived.filePath.length || [_deletingPaths containsObject:archived.filePath]) {
        return;
    }
    [_deletingPaths addObject:archived.filePath];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterAppDownloadManager sharedManager] deleteArchivedIPA:archived completion:^(NSError *error) {
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [controller clearDeletingPath:archived.filePath];
        [controller reloadFromManager];
        if (error) {
            [controller presentArchiveDeleteError:error forArchived:archived];
        }
    }];
}
- (void)presentArchiveDeleteError:(NSError *)error forArchived:(LCUpdaterArchivedIPA *)archived {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Unable to Delete IPA")
                                                                   message:LCUpdaterLocalizedErrorMessage(error)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    BOOL retryable = [error.domain isEqualToString:LCUpdaterAppDownloadsDeleteErrorDomain] &&
        (error.code == LCUpdaterAppDownloadsDeleteErrorBusy || error.code == LCUpdaterAppDownloadsDeleteErrorFailed);
    if (retryable && archived) {
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Retry") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [weakSelf deleteArchivedIPA:archived];
        }]];
    }
    LCUpdaterPresentAlertFromController(self, alert);
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2) {
        [self confirmClearAll];
    }
}
/// Install (or roll back to) an archived IPA: confirm first, then the
/// same file:// handoff as a fresh download. LiveContainer does the
/// replace and shows its own replace dialog; the plugin never swaps
/// .app folders itself.
- (void)installArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    if (!archived.filePath.length) {
        return;
    }
    NSURL *fileURL = [NSURL fileURLWithPath:archived.filePath];
    NSString *installedVersion = nil;
    UIImage *installedIcon = nil;
    LCUpdaterSnapshot *snapshot = [LCUpdaterService sharedService].latestSnapshot;
    if (archived.bundleIdentifier.length) {
        for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
            if ([app.bundleIdentifier isEqualToString:archived.bundleIdentifier]) {
                installedVersion = app.version;
                installedIcon = app.icon;
                break;
            }
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterConfirmInstall(self, archived.appName, installedVersion, archived.version, nil, nil, LCLocalized(@"Install"), nil, installedIcon, archived.filePath, archived.bundleIdentifier, ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
        NSDictionary *entry = [manager archiveIndexEntryForFileName:archived.fileName];
        NSString *handoffBundle = archived.bundleIdentifier.length
            ? archived.bundleIdentifier
            : LCSafeString(entry[@"bundleIdentifier"]);
        NSNumber *expectedSize = LCSafeNumber(entry[@"actualSize"]) ?: LCSafeNumber(entry[@"size"]);
        NSString *expectedSHA = LCSafeString(entry[@"actualSHA256"]) ?: LCSafeString(entry[@"sha256"]);
        [manager verifyArchivedFileAtPath:archived.filePath
                             expectedSize:expectedSize
                           expectedSHA256:expectedSHA
                               completion:^(BOOL valid) {
            LCUpdaterDownloadsViewController *strongController = weakSelf;
            if (!strongController) {
                return;
            }
            if (valid) {
                [manager beginInstallHandoffForPath:archived.filePath bundleIdentifier:handoffBundle];
                LCUpdaterLog(@"Install handoff (archived, Downloads page): %@ %@ -> %@", archived.appName, archived.version, archived.filePath);
                LCDismissAndInstall(strongController, fileURL, handoffBundle,
                                    archived.version, nil);
                return;
            }
            // S1: the archived file no longer matches its download
            // record — delete it and say so instead of installing it.
            LCUpdaterLog(@"Archived IPA failed verification, deleting: %@", archived.filePath);
            [manager deleteArchivedFileAtPath:archived.filePath completion:^(NSError *deleteError) {
                LCUpdaterDownloadsViewController *reloadController = weakSelf;
                if (reloadController) {
                    [reloadController reloadFromManager];
                    NSString *message = deleteError
                        ? LCLocalizedFormat(@"This IPA no longer matches its download record, and it could not be deleted: %@", LCUpdaterLocalizedErrorMessage(deleteError))
                        : LCLocalized(@"This IPA file no longer matches its download record. It has been deleted; please download it again.");
                    UIAlertController *damaged = [UIAlertController alertControllerWithTitle:LCLocalized(@"Downloaded File Damaged")
                                                                                     message:message
                                                                              preferredStyle:UIAlertControllerStyleAlert];
                    [damaged addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                    LCUpdaterPresentAlertFromController(reloadController, damaged);
                }
            }];
        }];
    });
}
- (void)confirmClearAll {
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear All Downloads?")
                                                                   message:LCLocalized(@"Deletes all deletable downloaded IPAs. Install-protected files are kept, with an explanation.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Clear") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterAppDownloadManager sharedManager] clearAllArchivesWithCompletion:^(NSUInteger deletedCount, NSArray<NSString *> *skippedMessages) {
            LCUpdaterDownloadsViewController *strongController = weakSelf;
            if (!strongController) {
                return;
            }
            [strongController reloadFromManager];
            if (skippedMessages.count > 0) {
                NSString *details = LCUpdaterTruncatedNameList(skippedMessages);
                NSString *message = deletedCount > 0
                    ? LCLocalizedFormat(@"Files deleted: %lu. Not deleted:\n%@", (unsigned long)deletedCount, details)
                    : LCLocalizedFormat(@"Not deleted:\n%@", details);
                NSString *title = deletedCount > 0
                    ? LCLocalized(@"Some Files Were Not Deleted")
                    : LCLocalized(@"Unable to Delete IPA");
                UIAlertController *partial = [UIAlertController alertControllerWithTitle:title
                                                                                 message:message
                                                                          preferredStyle:UIAlertControllerStyleAlert];
                [partial addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentAlertFromController(strongController, partial);
            }
        }];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end


#pragma mark - Installed tab

static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query) {
    if (query.length == 0) {
        return YES;
    }
    NSString *field = LCUpdaterNormalizeBrowseSearchableField(value).lowercaseString;
    return field.length > 0 && [field containsString:query];
}

static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query) {
    NSString *normalized = LCUpdaterNormalizeBrowseQuery(query).lowercaseString;
    return LCUpdaterStringContainsQuery(match.installed.displayName, normalized) ||
           LCUpdaterStringContainsQuery(match.installed.bundleIdentifier, normalized) ||
           LCUpdaterStringContainsQuery(match.sourceApp.sourceName, normalized);
}

static void LCApplyBrowseButtonFont(UIButtonConfiguration *config);

typedef NS_ENUM(NSInteger, LCUpdaterInstalledFilter) {
    LCUpdaterInstalledFilterAll = 0,
    LCUpdaterInstalledFilterUpdates,
    LCUpdaterInstalledFilterLatest,
    LCUpdaterInstalledFilterUnmatched,
};

/// Recent search queries (max 8), shared by Installed/Sources.
/// Shown as search suggestions when the field is empty (iOS 16+);
/// saved on Search button / dismiss with a non-empty query.
static NSString *const kLCUpdaterSearchHistoryKey = @"LCAppUpdaterSearchHistory";
static NSArray<NSString *> *LCUpdaterSearchHistory(void) {
    NSArray *stored = [[NSUserDefaults standardUserDefaults]
        arrayForKey:kLCUpdaterSearchHistoryKey];
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (id item in stored) {
        if ([item isKindOfClass:[NSString class]] && [item length]) {
            [result addObject:item];
        }
    }
    return result;
}
static void LCUpdaterRecordSearchQuery(NSString *query) {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 2) return;
    NSMutableArray<NSString *> *history =
        [LCUpdaterSearchHistory() mutableCopy];
    [history removeObject:trimmed];
    [history insertObject:trimmed atIndex:0];
    while (history.count > 8) [history removeLastObject];
    [[NSUserDefaults standardUserDefaults] setObject:history
                                              forKey:kLCUpdaterSearchHistoryKey];
}
static void LCUpdaterApplySearchSuggestions(UISearchController *search) {
    if (@available(iOS 16.0, *)) {
        NSMutableArray<UISearchSuggestionItem *> *items = [NSMutableArray array];
        for (NSString *query in LCUpdaterSearchHistory()) {
            UISearchSuggestionItem *item =
                [[UISearchSuggestionItem alloc] initWithLocalizedSuggestion:query];
            item.representedObject = query;
            [items addObject:item];
        }
        search.searchSuggestions = items;
    }
}

@interface LCUpdaterInstalledViewController : UIViewController <UISearchResultsUpdating, UISearchBarDelegate, UISearchControllerDelegate,
    UITableViewDataSource, UITableViewDelegate,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
/// Floating-button entry: land on the Updates filter when updates exist.
- (void)showUpdatesFilter;
@end

/// Installed page, rebuilt to mirror Sources: status filter pills,
/// one-row sort/layout/count toolbar, list/grid layouts sharing
/// the browse layout preference. Tap opens version history; the list
/// Detail header gear and long-press context menu open the Manage page.
@implementation LCUpdaterInstalledViewController {
    LCUpdaterSnapshot *_snapshot;
    NSString *_lastDisplaySignature;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UISearchController *_search;
    LCUpdaterInstalledFilter _filter;
    BOOL _sortByName;
    LCUpdaterBrowseLayout _layout;
    id<LCUpdaterPreferenceStorage> _preferenceStorage;
    NSArray *_items;
    NSUInteger _counts[4];
    UIView *_headerContainer;
    UIScrollView *_pillScrollView;
    UIStackView *_pillStack;
    NSMutableArray<UIButton *> *_pillButtons;
    NSMutableArray<NSLayoutConstraint *> *_pillWidths;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
    BOOL _autoLinkInFlight;
}
- (void)loadView {
    self.view = [[LCUpdaterExpandedHitRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Installed");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    [self refreshNavigationButtons];
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.delegate = self;
    _search.searchBar.delegate = self;
    LCUpdaterApplySearchSuggestions(_search);
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.automaticallyShowsCancelButton = YES;
    // System Cancel title follows the device language; pin it to
    // the UI language like the Done/Cancel bar buttons.
    @try {
        [_search.searchBar setValue:LCLocalized(@"Cancel")
                             forKey:@"cancelButtonText"];
    } @catch (__unused NSException *exception) {
    }
    _search.searchBar.placeholder = LCLocalized(@"Search apps, bundle IDs, or sources");
    _search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.navigationItem.searchController = _search;
    // Search bar and inline title stay fixed: the native large-title/
    // search collapse (hidesSearchBarWhenScrolling + content scroll
    // view) reappeared over content on pull-down refresh, ghosting
    // a double header. Only the pill-row overlay collapses.
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.definesPresentationContext = YES;
    _preferenceStorage =
        [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    _layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    _items = @[];
    _pillButtons = [NSMutableArray array];
    _pillWidths = [NSMutableArray array];

    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _pillScrollView = [[UIScrollView alloc] init];
    _pillScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _pillScrollView.showsHorizontalScrollIndicator = NO;
    _pillScrollView.alwaysBounceHorizontal = NO;
    _pillScrollView.directionalLockEnabled = YES;
    _pillStack = [[UIStackView alloc] init];
    _pillStack.axis = UILayoutConstraintAxisHorizontal;
    _pillStack.spacing = 8;
    _pillStack.alignment = UIStackViewAlignmentCenter;
    _pillStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_pillScrollView addSubview:_pillStack];
    [NSLayoutConstraint activateConstraints:@[
        [_pillScrollView.heightAnchor constraintEqualToConstant:36],
        [_pillStack.leadingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.leadingAnchor constant:14],
        [_pillStack.trailingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.trailingAnchor constant:-14],
        [_pillStack.topAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.topAnchor constant:2],
        [_pillStack.bottomAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.bottomAnchor constant:-2]
    ]];
    for (NSInteger i = 0; i < 4; i++) {
        UIButton *pill = [self pillButtonForFilter:(LCUpdaterInstalledFilter)i];
        NSLayoutConstraint *width = [pill.widthAnchor constraintEqualToConstant:44];
        width.active = YES;
        [_pillButtons addObject:pill];
        [_pillWidths addObject:width];
        [_pillStack addArrangedSubview:pill];
    }
    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    UIView *pillRow = LCUpdaterPillRowWithControl(_pillScrollView, _sortLayoutControl);
    UIStackView *topStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _headerContainer, pillRow]];
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 3;
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topStack];
    _topCollapser = [[LCUpdaterTopBarCollapser alloc] initWithStack:topStack hostView:self.view];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _tableView.rowHeight = UITableViewAutomaticDimension;
    _tableView.estimatedRowHeight = 72;
    [_tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [_tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _tableRefresh = [[UIRefreshControl alloc] init];
    [_tableRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = _tableRefresh;
    [self.view addSubview:_tableView];

    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.sectionInset = UIEdgeInsetsMake(12, 16, 16, 16);
    flow.minimumLineSpacing = 12;
    flow.minimumInteritemSpacing = 12;
    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _collectionView.alwaysBounceVertical = YES;
    [_collectionView registerClass:[LCUpdaterBrowseGridCell class] forCellWithReuseIdentifier:@"grid"];
    _collectionRefresh = [[UIRefreshControl alloc] init];
    [_collectionRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _collectionRefresh;
    [self.view addSubview:_collectionView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:2],
        [topStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_collectionView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    [self refreshControlMenus];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    // Overlay header: floats above content, which scrolls under it.
    // Registered after applySnapshot so the header height (and thus
    // the content inset) is known before first layout/display.
    [self.view bringSubviewToFront:topStack];
    [self.view layoutIfNeeded];
    [_topCollapser registerScrollView:_tableView];
    [_topCollapser registerScrollView:_collectionView];
    if (!_snapshot) {
        [self manualRefresh];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_topCollapser expandAnimated:NO];
    LCUpdaterBrowseLayout layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    if (layout != _layout) {
        _layout = layout;
        [self refreshControlMenus];
        [self reloadContent];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [_topCollapser refreshMetrics];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        [self refreshWarningHeader];
        [self refreshPills];
        [_collectionView.collectionViewLayout invalidateLayout];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    NSString *signature = LCUpdaterSnapshotDisplaySignature(snapshot);
    [_tableRefresh endRefreshing];
    [_collectionRefresh endRefreshing];
    [_topCollapser refreshMetrics];
    if (signature.length && [signature isEqualToString:_lastDisplaySignature]) {
        // Badge-poll tick with no display change. Keep the old
        // snapshot object: displayed items are its objects and
        // statusOfItem: identity-checks against _snapshot.updates.
        return;
    }
    _snapshot = snapshot;
    _lastDisplaySignature = signature;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    [self rebuildItems];
    [self refreshWarningHeader];
    [self reloadContent];
}
- (LCUpdaterInstalledFilter)statusOfItem:(id)item {
    if (![item isKindOfClass:[LCAppUpdateMatch class]]) {
        return LCUpdaterInstalledFilterUnmatched;
    }
    return [_snapshot.updates containsObject:item]
        ? LCUpdaterInstalledFilterUpdates : LCUpdaterInstalledFilterLatest;
}
- (NSString *)nameOfItem:(id)item {
    return [item isKindOfClass:[LCAppUpdateMatch class]]
        ? ((LCAppUpdateMatch *)item).installed.displayName
        : ((LCInstalledApp *)item).displayName;
}
- (void)rebuildItems {
    NSString *query = LCUpdaterNormalizeBrowseQuery(_search.searchBar.text).lowercaseString;
    NSMutableArray *updates = [NSMutableArray array];
    NSMutableArray *latest = [NSMutableArray array];
    NSMutableArray *unmatched = [NSMutableArray array];
    for (LCAppUpdateMatch *match in _snapshot.updates) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [updates addObject:match]; }
    }
    for (LCAppUpdateMatch *match in _snapshot.upToDate) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [latest addObject:match]; }
    }
    for (LCInstalledApp *app in _snapshot.unmatchedApps) {
        BOOL matches = LCUpdaterStringContainsQuery(app.displayName, query) ||
                       LCUpdaterStringContainsQuery(app.bundleIdentifier, query) ||
                       LCUpdaterStringContainsQuery(app.remark, query);
        if (matches) { [unmatched addObject:app]; }
    }
    NSUInteger visibleUpdates = 0;
    for (LCAppUpdateMatch *match in updates) {
        if (!match.ignored) {
            visibleUpdates++;
        }
    }
    _counts[LCUpdaterInstalledFilterAll] = updates.count + latest.count + unmatched.count;
    _counts[LCUpdaterInstalledFilterUpdates] = visibleUpdates;
    _counts[LCUpdaterInstalledFilterLatest] = latest.count;
    _counts[LCUpdaterInstalledFilterUnmatched] = unmatched.count;
    NSMutableArray *items = [NSMutableArray array];
    switch (_filter) {
        case LCUpdaterInstalledFilterUpdates:
            for (LCAppUpdateMatch *match in updates) {
                if (!match.ignored) {
                    [items addObject:match];
                }
            }
            break;
        case LCUpdaterInstalledFilterLatest: [items addObjectsFromArray:latest]; break;
        case LCUpdaterInstalledFilterUnmatched: [items addObjectsFromArray:unmatched]; break;
        case LCUpdaterInstalledFilterAll:
        default:
            [items addObjectsFromArray:updates];
            [items addObjectsFromArray:latest];
            [items addObjectsFromArray:unmatched];
            break;
    }
    if (_sortByName) {
        [items sortUsingComparator:^NSComparisonResult(id a, id b) {
            return [[self nameOfItem:a] localizedStandardCompare:[self nameOfItem:b]];
        }];
    }
    _items = items;
    [self refreshPills];
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    if (_search.isActive) {
        [_topCollapser expandAnimated:YES];
        return;
    }
    [_topCollapser handleScrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDragging:scrollView
                             willDecelerate:decelerate
                                   velocity:[scrollView.panGestureRecognizer
                                       velocityInView:scrollView]];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
}
- (void)reloadContent {
    if (_items.count == 0) {
        [_topCollapser expandAnimated:YES];
    }
    BOOL showTable = _layout == LCUpdaterBrowseLayoutList || _items.count == 0;
    _tableView.hidden = !showTable;
    _collectionView.hidden = showTable;
    [_tableView reloadData];
    [_collectionView reloadData];
}
- (void)refreshWarningHeader {
    for (UIView *subview in [_headerContainer.subviews copy]) {
        [subview removeFromSuperview];
    }
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(self.view.bounds.size.width, _snapshot, nil,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        NO);
    if (!header) {
        _headerContainer.hidden = YES;
        return;
    }
    _headerContainer.hidden = NO;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerContainer addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:_headerContainer.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:_headerContainer.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:_headerContainer.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:_headerContainer.bottomAnchor]
    ]];
}
#pragma mark - Pills & toolbar
- (NSString *)titleForFilter:(LCUpdaterInstalledFilter)filter {
    switch (filter) {
        case LCUpdaterInstalledFilterUpdates: return LCLocalized(@"Updates");
        case LCUpdaterInstalledFilterLatest: return LCLocalized(@"Up to date");
        case LCUpdaterInstalledFilterUnmatched: return LCLocalized(@"No matching source");
        case LCUpdaterInstalledFilterAll:
        default: return LCLocalized(@"All");
    }
}
- (UIButton *)pillButtonForFilter:(LCUpdaterInstalledFilter)filter {
    UIButton *button = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    [button.heightAnchor constraintEqualToConstant:32].active = YES;
    __weak typeof(self) weakSelf = self;
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakSelf selectFilter:filter];
    }] forControlEvents:UIControlEventTouchUpInside];
    return button;
}
- (void)refreshPills {
    CGFloat viewport = MAX(self.view.bounds.size.width, 1.0);
    for (NSInteger i = 0; i < (NSInteger)_pillButtons.count; i++) {
        UIButton *button = _pillButtons[i];
        NSString *base = [self titleForFilter:(LCUpdaterInstalledFilter)i];
        NSString *title = LCLocalizedFormat(@"%@ (%lu)", base, (unsigned long)_counts[i]);
        BOOL selected = (LCUpdaterInstalledFilter)i == _filter;
        UIButtonConfiguration *config = selected
            ? [UIButtonConfiguration filledButtonConfiguration]
            : [UIButtonConfiguration plainButtonConfiguration];
        if (!selected) {
            config.background.backgroundColor = [UIColor tertiarySystemFillColor];
            config.baseForegroundColor = [UIColor labelColor];
        }
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
        config.title = title;
        config.titleLineBreakMode = NSLineBreakByTruncatingTail;
        LCApplyBrowseButtonFont(config);
        button.configuration = config;
        button.accessibilityLabel = LCLocalizedFormat(@"%@, Apps: %lu", base, (unsigned long)_counts[i]);
        button.accessibilityTraits = selected
            ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
            : UIAccessibilityTraitButton;
        CGSize textSize = [title sizeWithAttributes:
            @{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]}];
        _pillWidths[i].constant = MIN(ceil(textSize.width) + 28.0, MAX(44.0, viewport - 28.0));
    }
}
- (void)showUpdatesFilter {
    if (!self.isViewLoaded) {
        _filter = LCUpdaterInstalledFilterUpdates;
        return;
    }
    [self selectFilter:LCUpdaterInstalledFilterUpdates];
}
- (void)refreshNavigationButtons {
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray arrayWithObject:
        LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"Refresh"), self,
                        @selector(manualRefresh))];
    if (_filter == LCUpdaterInstalledFilterUnmatched) {
        UIBarButtonItem *autoLink = [[UIBarButtonItem alloc]
            initWithTitle:LCLocalized(@"Auto-Link")
                    style:UIBarButtonItemStylePlain
                   target:self
                   action:@selector(confirmAutoLinkUnmatched)];
        autoLink.accessibilityLabel = LCLocalized(@"Auto-Link Unmatched Apps?");
        [items addObject:autoLink];
    }
    self.navigationItem.rightBarButtonItems = items;
}

/// Batch auto-link, effective for unmatched apps: the matcher
/// already aggregates every exact bundle-ID match in the loaded
/// library, so an unmatched app by definition has no candidate
/// there — planning against the current snapshot alone could
/// almost never link anything. Instead this first force-fetches
/// every configured source (including failed / not-yet-loaded
/// JSON sources and GitHub repos), then plans against the fresh
/// library plus the configured repo list (a repo with a stored
/// bundle ID is a candidate even if its fetch still fails; the
/// binding takes effect once it loads). Only exact, declared
/// bundle IDs count: a GitHub app whose bundle ID was merely
/// suggested from its name is not a candidate. Ambiguous apps —
/// the same bundle ID in more than one distinct source — are
/// skipped, never guessed; apps with an existing link are never
/// overwritten. Sources that still fail to load are reported, so
/// "no exact match" is not overstated.
- (void)confirmAutoLinkUnmatched {
    if (_autoLinkInFlight) {
        return;
    }
    NSMutableArray<NSString *> *originalUnmatched = [NSMutableArray array];
    for (LCInstalledApp *app in _snapshot.unmatchedApps ?: @[]) {
        if (app.bundleIdentifier.length) {
            [originalUnmatched addObject:app.bundleIdentifier];
        }
    }
    _autoLinkInFlight = YES;
    if (!_tableView.hidden) {
        [_tableRefresh beginRefreshing];
    } else if (!_collectionView.hidden) {
        [_collectionRefresh beginRefreshing];
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_autoLinkInFlight = NO;
        [controller->_tableRefresh endRefreshing];
        [controller->_collectionRefresh endRefreshing];
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                          object:snapshot];
        [controller applySnapshot:snapshot];
        [controller presentAutoLinkPlanForUnmatched:originalUnmatched
                                           snapshot:snapshot];
    }];
}

- (void)presentAutoLinkPlanForUnmatched:(NSArray<NSString *> *)originalUnmatched
                               snapshot:(LCUpdaterSnapshot *)snapshot {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableSet<NSString *> *stillInstalled = [NSMutableSet set];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if (app.bundleIdentifier.length) {
            [stillInstalled addObject:app.bundleIdentifier.lowercaseString];
        }
    }
    NSMutableArray<NSString *> *unmatched = [NSMutableArray array];
    NSMutableSet<NSString *> *alreadyLinked = [NSMutableSet set];
    for (NSString *bundleID in originalUnmatched) {
        if (![stillInstalled containsObject:bundleID.lowercaseString]) {
            continue;
        }
        [unmatched addObject:bundleID];
        if ([service appBindingForBundleIdentifier:bundleID]) {
            [alreadyLinked addObject:bundleID];
        }
    }
    NSMutableDictionary<NSString *, LCGitHubRepo *> *reposByName =
        [NSMutableDictionary dictionary];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        reposByName[repo.fullName.lowercaseString] = repo;
    }
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    for (LCSourceApp *sourceApp in snapshot.library ?: @[]) {
        if (!sourceApp.bundleIdentifier.length) {
            continue;
        }
        NSMutableDictionary *binding = [NSMutableDictionary dictionary];
        NSString *key = nil;
        if (sourceApp.isGitHub) {
            if (!sourceApp.gitHubFullName.length) {
                continue;
            }
            // Exact only: skip a bundle ID suggested from the repo
            // name; the stored bundle ID is the declared one.
            LCGitHubRepo *repo =
                reposByName[sourceApp.gitHubFullName.lowercaseString];
            if (!repo.bundleIdentifier.length ||
                [repo.bundleIdentifier
                    caseInsensitiveCompare:sourceApp.bundleIdentifier] !=
                    NSOrderedSame) {
                continue;
            }
            binding[@"kind"] = @"github";
            binding[@"repo"] = sourceApp.gitHubFullName;
            binding[@"sourceName"] = sourceApp.sourceName ?: @"";
            key = [@"github:" stringByAppendingString:
                sourceApp.gitHubFullName.lowercaseString];
        } else {
            NSString *url = LCUpdaterCanonicalArchiveURLString(
                sourceApp.sourceURL);
            if (!url.length) {
                continue;
            }
            binding[@"kind"] = @"json";
            binding[@"url"] = url;
            binding[@"sourceName"] = sourceApp.sourceName ?: @"";
            key = [NSString stringWithFormat:@"json:%@|%@",
                url, (sourceApp.name ?: @"").lowercaseString];
        }
        binding[@"appName"] = sourceApp.name ?: @"";
        [candidates addObject:@{
            @"bundleID": sourceApp.bundleIdentifier,
            @"key": key,
            @"binding": binding,
        }];
    }
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        if (!repo.bundleIdentifier.length) {
            continue;
        }
        [candidates addObject:@{
            @"bundleID": repo.bundleIdentifier,
            @"key": [@"github:" stringByAppendingString:
                repo.fullName.lowercaseString],
            @"binding": @{
                @"kind": @"github",
                @"repo": repo.fullName,
                @"sourceName": [NSString stringWithFormat:@"GitHub · %@",
                                 repo.fullName],
                @"appName": repo.displayName.length
                    ? repo.displayName : repo.repo,
            },
        }];
    }
    NSUInteger notLoaded = 0;
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        if (status.errorMessage.length && status.apps.count == 0) {
            notLoaded++;
        }
    }
    LCUpdaterAutoLinkPlan *plan =
        LCUpdaterPlanAutoLinks(unmatched, candidates, alreadyLinked);
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObjects:
        LCLocalized(@"Only exact bundle ID matches are linked. Ambiguous apps are skipped."),
        LCLocalizedFormat(@"Will link: %lu", (unsigned long)plan.links.count),
        LCLocalizedFormat(@"Ambiguous (skipped): %lu",
                          (unsigned long)plan.ambiguousCount),
        LCLocalizedFormat(@"No exact match: %lu",
                          (unsigned long)plan.noMatchCount),
        nil];
    if (plan.alreadyLinkedCount > 0) {
        [lines addObject:LCLocalizedFormat(@"Already linked: %lu",
            (unsigned long)plan.alreadyLinkedCount)];
    }
    if (notLoaded > 0) {
        [lines addObject:LCLocalizedFormat(@"Sources not loaded: %lu",
            (unsigned long)notLoaded)];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Auto-Link Unmatched Apps?")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *confirm = [UIAlertAction
        actionWithTitle:LCLocalized(@"Auto-Link")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        for (NSDictionary *link in plan.links) {
            [[LCUpdaterService sharedService]
                saveAppBinding:link[@"binding"]
                forBundleIdentifier:link[@"bundleID"]];
        }
        LCUpdaterNotifyHaptic(YES);
        LCUpdaterRefreshAfterSourceChange();
        UIAlertController *result = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Auto-Link")
            message:[NSString stringWithFormat:@"%@\n%@",
                LCLocalizedFormat(@"Apps linked: %lu",
                    (unsigned long)plan.links.count),
                LCLocalizedFormat(@"Ambiguous (skipped): %lu",
                    (unsigned long)plan.ambiguousCount)]
            preferredStyle:UIAlertControllerStyleAlert];
        [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
            style:UIAlertActionStyleDefault handler:nil]];
        LCUpdaterPresentResult(controller, result);
    }];
    confirm.enabled = plan.links.count > 0;
    [alert addAction:confirm];
    alert.preferredAction = confirm.enabled ? confirm : nil;
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)selectFilter:(LCUpdaterInstalledFilter)filter {
    if (filter == _filter) { return; }
    _filter = filter;
    [self refreshNavigationButtons];
    LCUpdaterLightHaptic();
    [self rebuildItems];
    [self reloadContent];
    UIButton *button = _pillButtons[filter];
    [_pillScrollView layoutIfNeeded];
    CGRect frame = [button convertRect:button.bounds toView:_pillScrollView];
    CGFloat offset = LCUpdaterPillScrollOffset(frame.origin.x, frame.size.width,
                                               _pillScrollView.bounds.size.width,
                                               _pillScrollView.contentSize.width, 14.0);
    [_pillScrollView setContentOffset:CGPointMake(offset, 0) animated:YES];
}
- (NSString *)layoutTitle:(LCUpdaterBrowseLayout)layout {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3: return LCLocalized(@"3-Column Grid");
        case LCUpdaterBrowseLayoutGrid4: return LCLocalized(@"4-Column Grid");
        case LCUpdaterBrowseLayoutList:
        default: return LCLocalized(@"List");
    }
}
- (void)refreshControlMenus {
    __weak typeof(self) weakSelf = self;
    NSArray<NSString *> *sortTitles = @[LCLocalized(@"Default Order"), LCLocalized(@"Name A–Z")];
    NSMutableArray<UIMenuElement *> *sortActions = [NSMutableArray array];
    for (NSInteger i = 0; i < 2; i++) {
        BOOL byName = i == 1;
        UIAction *action = [UIAction actionWithTitle:sortTitles[i]
                                               image:[UIImage systemImageNamed:byName ? @"textformat.abc" : @"arrow.up.arrow.down"]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            LCUpdaterInstalledViewController *controller = weakSelf;
            if (controller && controller->_sortByName != byName) {
                controller->_sortByName = byName;
                LCUpdaterLightHaptic();
                [controller refreshControlMenus];
                [controller rebuildItems];
                [controller reloadContent];
            }
        }];
        action.state = _sortByName == byName ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    _sortLayoutControl.sortButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"Sort") children:sortActions];
    [_sortLayoutControl setSortSymbol:@"arrow.up.arrow.down"
                                value:sortTitles[_sortByName ? 1 : 0]];

    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList), @(LCUpdaterBrowseLayoutGrid3),
                                     @(LCUpdaterBrowseLayoutGrid4)];
    NSArray<NSString *> *layoutSymbols = @[@"list.bullet", @"square.grid.3x3.fill",
                                           @"square.grid.4x3.fill"];
    NSMutableArray<UIMenuElement *> *layoutActions = [NSMutableArray array];
    for (NSUInteger i = 0; i < layouts.count; i++) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)layouts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self layoutTitle:layout]
                                               image:[UIImage systemImageNamed:layoutSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            LCUpdaterInstalledViewController *controller = weakSelf;
            if (controller && controller->_layout != layout) {
                controller->_layout = layout;
                LCUpdaterSaveBrowseLayout(controller->_preferenceStorage, layout);
                LCUpdaterLightHaptic();
                [controller->_topCollapser expandAnimated:YES];
                [controller refreshControlMenus];
                [controller reloadContent];
            }
        }];
        action.state = layout == _layout ? UIMenuElementStateOn : UIMenuElementStateOff;
        [layoutActions addObject:action];
    }
    _sortLayoutControl.layoutButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"Layout") children:layoutActions];
    [_sortLayoutControl setLayoutSymbol:layoutSymbols[(NSUInteger)_layout]
                                  value:[self layoutTitle:_layout]];
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    LCUpdaterRecordSearchQuery(searchBar.text);
    LCUpdaterApplySearchSuggestions(_search);
}
- (void)didDismissSearchController:(UISearchController *)searchController {
    LCUpdaterRecordSearchQuery(searchController.searchBar.text);
    LCUpdaterApplySearchSuggestions(_search);
}
- (void)searchController:(UISearchController *)searchController
    didSelectSearchSuggestion:(UISearchSuggestionItem *)searchSuggestion
    API_AVAILABLE(ios(16.0)) {
    NSString *query = searchSuggestion.representedObject;
    if ([query isKindOfClass:[NSString class]]) {
        searchController.searchBar.text = query;
        [self updateSearchResultsForSearchController:searchController];
    }
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self rebuildItems];
    [self reloadContent];
}
- (void)manualRefresh {
    // Nav-bar refresh feedback: spin the visible list's refresh control.
    if (!_tableView.hidden) {
        [_tableRefresh beginRefreshing];
    } else if (!_collectionView.hidden) {
        [_collectionRefresh beginRefreshing];
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
#pragma mark - Item presentation
- (LCInstalledApp *)installedOfItem:(id)item {
    return [item isKindOfClass:[LCAppUpdateMatch class]]
        ? ((LCAppUpdateMatch *)item).installed : (LCInstalledApp *)item;
}
- (NSString *)statusTextOfItem:(id)item {
    switch ([self statusOfItem:item]) {
        case LCUpdaterInstalledFilterUpdates: {
            LCAppUpdateMatch *match = (LCAppUpdateMatch *)item;
            if (match.ignored) {
                return LCLocalized(@"Ignored");
            }
            LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(match);
            return LCLocalizedFormat(@"Update to %@",
                LCUpdaterResolutionVersionString(resolution, match.installed.version));
        }
        case LCUpdaterInstalledFilterLatest: return LCLocalized(@"Up to date");
        default: return LCLocalized(@"No matching source");
    }
}
- (void)openVersionsForItem:(id)item {
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:installed.displayName
                                                                                        installed:installed
                                                                                         versions:match.allVersions ?: @[]
                                                                                            match:match
                                                                                 bundleIdentifier:installed.bundleIdentifier
                                                                                          iconURL:match ? match.sourceApp.iconURL : nil];
    page.appDescription = match.sourceApp.appDescription;
    page.appSubtitle = match.sourceApp.subtitle;
    [self.navigationController pushViewController:page animated:YES];
}
- (void)showManagePageForApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    LCUpdaterInstalledManageViewController *page =
        [[LCUpdaterInstalledManageViewController alloc] initWithApp:app match:match];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)startUpdateForMatch:(LCAppUpdateMatch *)match {
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(match);
    LCSourceVersion *version = LCUpdaterTargetVersionForResolution(resolution);
    if (!match.hasUpdate || match.ignored ||
        !resolution.hasAllowedDownload || !version) {
        return;
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource,
                                                   _displayMap ?: @{});
    NSString *targetVersion =
        LCUpdaterResolutionVersionString(resolution, version.displayVersion);
    LCUpdaterDownloadThenInstallWithSourceIdentity(
        self, match.installed.displayName, match.installed.version,
        targetVersion, version, match.installed.bundleIdentifier,
        LCLocalizedFormat(@"Update to %@", targetVersion), identity,
        match.sourceApp.iconURL, match.installed.icon);
}
- (UIContextMenuConfiguration *)manageContextMenuForItem:(id)item {
    __weak typeof(self) weakSelf = self;
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];
        [children addObject:[UIAction actionWithTitle:LCLocalized(@"Manage")
                                               image:[UIImage systemImageNamed:@"gearshape"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [weakSelf showManagePageForApp:installed match:match];
        }]];
        if (match && !match.ignored) {
            [children addObject:[UIAction
                actionWithTitle:LCLocalized(@"Ignore This App")
                          image:[UIImage systemImageNamed:@"bell.slash"]
                     identifier:nil
                        handler:^(__unused UIAction *action) {
                            LCUpdaterIgnoreMatch(match);
                        }]];
        }
        if (match.ignored) {
            [children addObject:[UIAction
                actionWithTitle:LCLocalized(@"Stop Ignoring")
                          image:[UIImage systemImageNamed:@"bell"]
                     identifier:nil
                        handler:^(__unused UIAction *action) {
                            LCUpdaterRestoreIgnoredBundle(
                                installed.bundleIdentifier);
                        }]];
        }
        return [UIMenu menuWithTitle:@"" children:children];
    }];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    leadingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)_items.count) {
        return nil;
    }
    id item = _items[indexPath.row];
    LCAppUpdateMatch *match =
        [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    LCUpdaterTargetResolution *resolution =
        match ? LCUpdaterResolutionForMatch(match) : nil;
    if (!match.hasUpdate || match.ignored ||
        !resolution.hasAllowedDownload) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    UIContextualAction *update = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:LCLocalized(@"Update")
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completionHandler)(BOOL)) {
            [weakSelf startUpdateForMatch:match];
            completionHandler(YES);
        }];
    update.backgroundColor = [UIColor systemBlueColor];
    update.image = [UIImage systemImageNamed:@"arrow.down.circle"];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:@[update]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)_items.count) {
        return nil;
    }
    id item = _items[indexPath.row];
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match =
        [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIContextualAction *> *actions = [NSMutableArray array];
    UIContextualAction *manage = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:LCLocalized(@"Manage")
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completionHandler)(BOOL)) {
            [weakSelf showManagePageForApp:installed match:match];
            completionHandler(YES);
        }];
    manage.backgroundColor = [UIColor systemGrayColor];
    manage.image = [UIImage systemImageNamed:@"gearshape"];
    [actions addObject:manage];
    if (match && !match.ignored) {
        UIContextualAction *ignore = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:LCLocalized(@"Ignore")
                              handler:^(__unused UIContextualAction *action,
                                        __unused UIView *sourceView,
                                        void (^completionHandler)(BOOL)) {
                LCUpdaterIgnoreMatch(match);
                completionHandler(YES);
            }];
        ignore.backgroundColor = [UIColor systemOrangeColor];
        ignore.image = [UIImage systemImageNamed:@"bell.slash"];
        [actions addObject:ignore];
    } else if (match.ignored) {
        UIContextualAction *restore = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:LCLocalized(@"Restore")
                              handler:^(__unused UIContextualAction *action,
                                        __unused UIView *sourceView,
                                        void (^completionHandler)(BOOL)) {
                LCUpdaterRestoreIgnoredBundle(installed.bundleIdentifier);
                completionHandler(YES);
            }];
        restore.backgroundColor = [UIColor systemGreenColor];
        restore.image = [UIImage systemImageNamed:@"bell"];
        [actions addObject:restore];
    }
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:actions];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
#pragma mark - Table
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _items.count > 0 ? (NSInteger)_items.count : 1;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (!_snapshot) {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"Reading Installed Apps") detail:nil actionTitle:nil];
        } else if (_snapshot.installedApps.count == 0) {
            [empty configureSymbol:@"apps.iphone" title:LCLocalized(@"No Installed Apps") detail:nil actionTitle:nil];
        } else {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"No matching apps") detail:LCLocalized(@"Clear the search or try another keyword.") actionTitle:nil];
        }
        return empty;
    }
    id item = _items[indexPath.row];
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:match.sourceApp.iconURL];
    }
    LCUpdaterTargetResolution *resolution = match ? LCUpdaterResolutionForMatch(match) : nil;
    BOOL isUpdate = [self statusOfItem:item] == LCUpdaterInstalledFilterUpdates;
    LCUpdaterSourceDisplayIdentity *identity = resolution
        ? LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap) : nil;
    [cell configureTitle:installed.displayName
             versionFrom:isUpdate ? (installed.version ?: @"?") : nil
               versionTo:match ? (LCUpdaterResolutionVersionString(resolution, installed.version) ?: @"?")
                               : (installed.version ?: @"?")
           emphasizeNew:isUpdate && !match.ignored
              secondary:match.ignored ? LCLocalized(@"Ignored") : nil
                 source:identity.wideDisplayName
            actionTitle:nil
            actionStyle:LCPillStyleNeutral];
    cell.actionHandler = nil;
    // One VoiceOver element per row: name, installed -> target
    // version/status, and source. Without this the row read as
    // disconnected label fragments (Sources rows already do this).
    NSMutableArray<NSString *> *accessibleParts =
        [NSMutableArray arrayWithObject:installed.displayName ?: @""];
    [accessibleParts addObject:[self statusTextOfItem:item]];
    if (isUpdate && !match.ignored) {
        [accessibleParts addObject:[NSString stringWithFormat:@"%@ → %@",
            installed.version ?: @"?",
            LCUpdaterResolutionVersionString(resolution,
                                             installed.version) ?: @"?"]];
    } else {
        [accessibleParts addObject:installed.version ?: @"?"];
    }
    if (identity.accessibleLabel.length) {
        [accessibleParts addObject:identity.accessibleLabel];
    }
    cell.accessibilityLabel =
        [accessibleParts componentsJoinedByString:@", "];
    cell.accessibilityHint =
        LCLocalized(@"Shows version history and app details");
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < (NSInteger)_items.count) {
        [self openVersionsForItem:_items[indexPath.row]];
    }
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    if (indexPath.row >= (NSInteger)_items.count) { return nil; }
    return [self manageContextMenuForItem:_items[indexPath.row]];
}
#pragma mark - Collection
- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_items.count;
}
- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    id item = _items[indexPath.item];
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    NSString *status = [self statusTextOfItem:item];
    __weak typeof(self) weakSelf = self;
    NSString *gridStatus = status;
    if ([self statusOfItem:item] == LCUpdaterInstalledFilterUpdates && match && !match.ignored) {
        gridStatus = [NSString stringWithFormat:@"→ %@",
            LCUpdaterGridPlainVersion(LCUpdaterResolutionForMatch(match),
                                      installed.version)];
    }
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid" forIndexPath:indexPath];
    [cell configureName:installed.displayName
                version:installed.version ?: @"?"
                 status:gridStatus
                iconURL:installed.icon ? nil : match.sourceApp.iconURL
                   icon:installed.icon];
    [cell setDetailsAccessibilityLabel:LCLocalizedFormat(@"%@, %@", installed.displayName, status)];
    cell.detailsHandler = ^{ [weakSelf openVersionsForItem:item]; };
    return cell;
}
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < (NSInteger)_items.count) {
        [self openVersionsForItem:_items[indexPath.item]];
    }
}
- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
    contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                         point:(CGPoint)point {
    (void)point;
    if (indexPath.item >= (NSInteger)_items.count) { return nil; }
    return [self manageContextMenuForItem:_items[indexPath.item]];
}
- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat available = collectionView.bounds.size.width - 32;
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat width = floor((available - spacing) / (CGFloat)columns);
    return CGSizeMake(MAX(width, 1), LCUpdaterGridCellHeight());
}
@end

/// Normalized name for bind-candidate matching: lowercase, alphanumeric
/// only — "My App!" and "myapp" compare equal.
static NSString *LCBindNormalizedName(NSString *name) {
    NSString *text = LCSafeString(name).lowercaseString;
    if (text.length == 0) {
        return @"";
    }
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

typedef NS_ENUM(NSInteger, LCUpdaterManageSectionKind) {
    LCUpdaterManageSectionActions = 0,
    LCUpdaterManageSectionSource,
    LCUpdaterManageSectionDescription,
    LCUpdaterManageSectionInfo,
    LCUpdaterManageSectionDanger,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageActionRow) {
    LCUpdaterManageActionUpdate = 0,
    LCUpdaterManageActionReinstall,
    LCUpdaterManageActionIgnore,
    LCUpdaterManageActionRestoreIgnored,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageSourceRow) {
    LCUpdaterManageSourceStatus = 0,
    LCUpdaterManageSourceBind,
    LCUpdaterManageSourceChange,
    LCUpdaterManageSourceUnbind,
    LCUpdaterManageSourceSearchGitHub,
};

static BOOL LCUpdaterSameInstalledApp(LCInstalledApp *a, LCInstalledApp *b) {
    if (!a || !b) {
        return NO;
    }
    if (a == b) {
        return YES;
    }
    if (a.bundlePath.length && b.bundlePath.length) {
        return [a.bundlePath isEqualToString:b.bundlePath];
    }
    NSString *aFolder = a.folderName ?: @"";
    NSString *bFolder = b.folderName ?: @"";
    return a.bundleIdentifier.length && b.bundleIdentifier.length &&
        [a.bundleIdentifier caseInsensitiveCompare:b.bundleIdentifier] == NSOrderedSame &&
        [aFolder isEqualToString:bFolder];
}

static BOOL LCUpdaterSourceNameLooksLikeRawValue(NSString *text,
                                                 NSURL *url,
                                                 NSString *repo) {
    if (text.length == 0) {
        return YES;
    }
    if (url && [text isEqualToString:url.absoluteString]) {
        return YES;
    }
    if (repo.length && [text caseInsensitiveCompare:repo] == NSOrderedSame) {
        return YES;
    }
    NSString *trimmed =
        [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURLComponents *components = [NSURLComponents componentsWithString:trimmed];
    return components.scheme.length > 0 &&
        (components.host.length > 0 || components.path.length > 0);
}

static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForBinding(NSDictionary *binding,
                                   NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *kind = LCSafeString(binding[@"kind"]);
    NSString *repo = LCSafeString(binding[@"repo"]);
    NSString *urlString = LCSafeString(binding[@"url"]);
    NSURL *url = urlString.length ? LCSafeURL(urlString, nil) : nil;
    BOOL isGitHub = [kind isEqualToString:@"github"] || repo.length > 0;
    NSString *storedName = LCSafeString(binding[@"sourceName"]);
    if (isGitHub) {
        NSString *fullName = repo;
        if (fullName.length == 0 && url) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
                if (part.length) {
                    [parts addObject:part];
                }
            }
            if (parts.count >= 2) {
                fullName = [NSString stringWithFormat:@"%@/%@",
                            parts[parts.count - 2], parts.lastObject];
            }
        }
        NSString *key = LCUpdaterGitHubSourceKey(fullName) ?: @"";
        LCUpdaterSourceDisplayIdentity *mapped = key.length ? map[key] : nil;
        if (mapped) {
            return mapped;
        }
        NSURL *sourceURL = url ?: (fullName.length
            ? [NSURL URLWithString:[@"https://github.com/" stringByAppendingString:fullName]]
            : nil);
        BOOL rawName = LCUpdaterSourceNameLooksLikeRawValue(storedName, url, fullName);
        NSString *humanName = rawName ? @"" : storedName;
        LCUpdaterSourceDisplayIdentity *probe =
            LCUpdaterDisplayIdentityForSourceKey(@{}, key, @"", sourceURL, YES, fullName);
        if (rawName) {
            humanName = sourceURL ? probe.spokenOrigin : LCLocalized(@"Unnamed Source");
        }
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceKey(@{}, key, humanName, sourceURL, YES, fullName);
        if (rawName && identity && [identity.humanName isEqualToString:identity.spokenOrigin]) {
            identity.accessibleLabel = identity.spokenOrigin;
        }
        return identity;
    }
    NSString *key = LCUpdaterCanonicalArchiveURLString(url) ?: LCUpdaterNormalizedSourceKey(urlString) ?: @"";
    LCUpdaterSourceDisplayIdentity *mapped = key.length ? map[key] : nil;
    if (mapped) {
        return mapped;
    }
    BOOL rawName = LCUpdaterSourceNameLooksLikeRawValue(storedName, url, repo);
    LCUpdaterSourceDisplayIdentity *probe =
        LCUpdaterDisplayIdentityForSourceKey(@{}, key, @"", url, NO, nil);
    NSString *humanName = rawName ? (url ? probe.spokenOrigin : LCLocalized(@"Unnamed Source"))
                                  : storedName;
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceKey(@{}, key, humanName, url, NO, nil);
    if (rawName && identity && [identity.humanName isEqualToString:identity.spokenOrigin]) {
        identity.accessibleLabel = identity.spokenOrigin;
    }
    return identity;
}

static void LCUpdaterStyleManageCell(UITableViewCell *cell,
                                     NSString *symbol,
                                     UIColor *tint,
                                     UIColor *titleColor) {
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.textColor = titleColor ?: [UIColor labelColor];
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
    if (symbol.length) {
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightRegular];
        cell.imageView.image = [UIImage systemImageNamed:symbol withConfiguration:config];
        cell.imageView.tintColor = tint ?: [UIColor systemBlueColor];
    } else {
        cell.imageView.image = nil;
        cell.imageView.tintColor = nil;
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
}

static BOOL LCManageHasDescription(LCAppUpdateMatch *match) {
    return [match.sourceApp.appDescription stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
}

@implementation LCUpdaterInstalledManageViewController {
    LCInstalledApp *_app;
    LCAppUpdateMatch *_match;
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, id> *_binding;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    NSMutableArray<NSNumber *> *_sections;
    BOOL _searchingGitHub;
    LCUpdaterDescriptionTranslator *_descriptionTranslator;
}

- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _app = app;
        _match = match;
        _snapshot = [LCUpdaterService sharedService].latestSnapshot;
        _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
        _binding = [[LCUpdaterService sharedService] appBindingForBundleIdentifier:app.bundleIdentifier];
        _sections = [NSMutableArray array];
        _descriptionTranslator = [[LCUpdaterDescriptionTranslator alloc] init];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Manage");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(snapshotArrived:)
                                                 name:LCUpdaterSnapshotDidRefreshNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    [self applySnapshot:_snapshot];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (LCTableHeaderNeedsRefresh(self.tableView, self.tableView.bounds.size.width)) {
        [self refreshHeader];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self refreshHeader];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self refreshHeader];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    if (snapshot) {
        _snapshot = snapshot;
        _displayMap = LCUpdaterSourceDisplayMap(snapshot);
        for (LCInstalledApp *app in snapshot.installedApps) {
            if (LCUpdaterSameInstalledApp(app, _app)) {
                _app = app;
                break;
            }
        }
        _match = nil;
        NSMutableArray<LCAppUpdateMatch *> *matches = [NSMutableArray array];
        [matches addObjectsFromArray:snapshot.updates ?: @[]];
        [matches addObjectsFromArray:snapshot.upToDate ?: @[]];
        for (LCAppUpdateMatch *match in matches) {
            if (LCUpdaterSameInstalledApp(match.installed, _app)) {
                _match = match;
                _app = match.installed;
                break;
            }
        }
    }
    _binding = [[LCUpdaterService sharedService] appBindingForBundleIdentifier:_app.bundleIdentifier];
    [self rebuildSections];
    [self refreshHeader];
    [self.tableView reloadData];
}

- (void)rebuildSections {
    [_sections removeAllObjects];
    if ([self actionRows].count) {
        [_sections addObject:@(LCUpdaterManageSectionActions)];
    }
    [_sections addObject:@(LCUpdaterManageSectionSource)];
    if (LCManageHasDescription(_match)) {
        [_sections addObject:@(LCUpdaterManageSectionDescription)];
    }
    if (_app.bundleIdentifier.length) {
        [_sections addObject:@(LCUpdaterManageSectionInfo)];
    }
    if (!_app.isShared) {
        [_sections addObject:@(LCUpdaterManageSectionDanger)];
    }
}

- (LCUpdaterManageSectionKind)sectionKind:(NSInteger)section {
    return (LCUpdaterManageSectionKind)_sections[section].integerValue;
}

- (LCSourceVersion *)updateVersion {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    return resolution.state == LCUpdaterTargetStateUpdate && resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(resolution) : nil;
}

- (LCSourceVersion *)reinstallVersion {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    BOOL installable = resolution.state == LCUpdaterTargetStateCurrent ||
        resolution.state == LCUpdaterTargetStateInstall;
    return installable && resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(resolution) : nil;
}

- (NSArray<NSNumber *> *)actionRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if ([self updateVersion]) {
        [rows addObject:@(LCUpdaterManageActionUpdate)];
    }
    if ([self reinstallVersion]) {
        [rows addObject:@(LCUpdaterManageActionReinstall)];
    }
    NSDictionary *ignoredEntry = [[LCUpdaterService sharedService]
        ignoredEntryForBundleIdentifier:_app.bundleIdentifier];
    if (!ignoredEntry && _app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageActionIgnore)];
    }
    if (ignoredEntry) {
        [rows addObject:@(LCUpdaterManageActionRestoreIgnored)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)sourceRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(LCUpdaterManageSourceStatus)];
    BOOL bound = _match.bound || (!_match && _binding != nil);
    if (bound) {
        [rows addObject:@(LCUpdaterManageSourceChange)];
        [rows addObject:@(LCUpdaterManageSourceUnbind)];
    } else if (!_match && _app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageSourceBind)];
    }
    // Unmatched apps (no match at all, including a saved link whose
    // source vanished) can search all of GitHub for a repo to bind.
    if (!_match && _app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageSourceSearchGitHub)];
    }
    return rows;
}

/// Same description auto-translation as the detail page.
- (void)syncDescriptionTranslation {
    [_descriptionTranslator setDescription:_match.sourceApp.appDescription
                                  subtitle:_match.sourceApp.subtitle];
    __weak typeof(self) weakSelf = self;
    [_descriptionTranslator autoTranslateWithReload:^{
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller || !controller.isViewLoaded) {
            return;
        }
        [controller refreshHeader];
        [controller.tableView reloadData];
    }];
}
- (void)refreshHeader {
    [self syncDescriptionTranslation];
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    LCUpdaterTargetResolution *resolution = _match
        ? LCUpdaterResolutionForMatch(_match)
        : LCUpdaterResolveAggregateTarget(@[], _app.version, _app.buildVersion);
    UIView *header = LCMakeAppSummaryHeader(width,
                                            _app.displayName,
                                            _app,
                                            _match,
                                            resolution,
                                            NO,
                                            _app.bundleIdentifier,
                                            _match.sourceApp.iconURL,
                                            _match.allVersions ?: @[],
                                            _descriptionTranslator.displaySubtitle,
                                            _displayMap ?: @{},
                                            nil, nil, nil, nil);
    LCSizeTableHeader(self.tableView, header);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return (NSInteger)[self actionRows].count;
        case LCUpdaterManageSectionSource:
            return (NSInteger)[self sourceRows].count;
        case LCUpdaterManageSectionDescription:
            return 1 + (_descriptionTranslator.showsToggle ? 1 : 0);
        case LCUpdaterManageSectionInfo:
        case LCUpdaterManageSectionDanger:
            return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return LCLocalized(@"Update & Install");
        case LCUpdaterManageSectionSource:
            return LCLocalized(@"Update Source");
        case LCUpdaterManageSectionDescription:
            return LCLocalized(@"Description");
        case LCUpdaterManageSectionInfo:
            return LCLocalized(@"App Info");
        case LCUpdaterManageSectionDanger:
            return LCLocalized(@"Danger Zone");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return nil;
}

- (NSString *)sourceStatusTitle {
    if (_match.bound) {
        return LCLocalized(@"Linked");
    }
    if (!_match && _binding) {
        return LCLocalized(@"Link unavailable");
    }
    if (_match) {
        return LCLocalized(@"Auto-matched");
    }
    return LCLocalized(@"Not Linked");
}

- (NSString *)matchedSourceDisplayName {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(
            resolution.metadataSource ?: resolution.targetSource, _displayMap);
    if (identity.wideDisplayName.length) {
        return identity.wideDisplayName;
    }
    return resolution.metadataSourceName ?: resolution.targetSource.sourceName
        ?: _match.sourceApp.sourceName;
}

- (NSString *)matchedSourceAccessibleName {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(
            resolution.metadataSource ?: resolution.targetSource, _displayMap);
    if (identity.accessibleLabel.length) {
        return identity.accessibleLabel;
    }
    return [self matchedSourceDisplayName] ?: @"";
}

- (NSString *)sourceStatusDetail {
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *bindingName = bindingIdentity.wideDisplayName ?: @"";
    if (_match.bound) {
        return bindingName.length
            ? bindingName
            : ([self matchedSourceDisplayName] ?: @"");
    }
    if (!_match && _binding) {
        return bindingName;
    }
    if (_match) {
        return [self matchedSourceDisplayName] ?: @"";
    }
    return LCLocalized(@"Not Linked");
}

- (NSString *)sourceStatusAccessibleDetail {
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *bindingName = bindingIdentity.accessibleLabel ?: @"";
    if (_match.bound) {
        return bindingName.length
            ? bindingName
            : ([self matchedSourceAccessibleName] ?: @"");
    }
    if (!_match && _binding) {
        return bindingName;
    }
    if (_match) {
        return [self matchedSourceAccessibleName] ?: @"";
    }
    return LCLocalized(@"Not Linked");
}

- (UITableViewCell *)actionCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageActionRow)row {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-action"];
    }
    if (row == LCUpdaterManageActionIgnore ||
        row == LCUpdaterManageActionRestoreIgnored) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-ignore"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"manage-ignore"];
        }
        BOOL restore = row == LCUpdaterManageActionRestoreIgnored;
        LCUpdaterStyleManageCell(cell,
                                 restore ? @"bell" : @"bell.slash",
                                 restore ? [UIColor systemGreenColor]
                                         : [UIColor systemOrangeColor],
                                 restore ? [UIColor systemGreenColor]
                                         : [UIColor systemOrangeColor]);
        cell.textLabel.text = restore
            ? LCLocalized(@"Stop Ignoring")
            : LCLocalized(@"Ignore This App");
        cell.detailTextLabel.text = restore
            ? LCLocalized(@"Updates for this app are ignored.")
            : LCLocalized(@"Ignore all updates for this app.");
        return cell;
    }
    LCSourceVersion *version = row == LCUpdaterManageActionUpdate
        ? [self updateVersion]
        : [self reinstallVersion];
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, version.displayVersion);
    NSString *title = row == LCUpdaterManageActionUpdate
        ? LCLocalizedFormat(@"Update to %@", targetVersion)
        : LCUpdaterResolutionActionTitle(resolution);
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (targetVersion.length) {
        [meta addObject:targetVersion];
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap ?: @{});
    if (identity.wideDisplayName.length) {
        [meta addObject:identity.wideDisplayName];
    }
    NSString *size = LCFormatSize(version.size);
    if (size.length) {
        [meta addObject:size];
    }
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    LCUpdaterStyleManageCell(cell,
                             row == LCUpdaterManageActionUpdate ? @"arrow.down.circle" : @"arrow.clockwise",
                             [UIColor systemBlueColor],
                             [UIColor systemBlueColor]);
    cell.textLabel.text = title;
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    return cell;
}

- (UITableViewCell *)sourceCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageSourceRow)row {
    if (row == LCUpdaterManageSourceStatus) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-status"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"manage-source-status"];
        }
        LCUpdaterStyleManageCell(cell, @"link", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"Current Update Source");
        NSString *statusTitle = [self sourceStatusTitle];
        NSString *statusDetail = [self sourceStatusDetail];
        NSString *accessibleDetail = [self sourceStatusAccessibleDetail];
        cell.detailTextLabel.text = statusDetail.length
            ? [NSString stringWithFormat:@"%@ · %@", statusTitle, statusDetail]
            : statusTitle;
        cell.accessibilityLabel = accessibleDetail.length
            ? LCLocalizedFormat(@"%@, %@", statusTitle, accessibleDetail)
            : statusTitle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-source-action"];
    }
    BOOL destructive = row == LCUpdaterManageSourceUnbind;
    BOOL searchRow = row == LCUpdaterManageSourceSearchGitHub;
    NSString *symbol = searchRow ? @"magnifyingglass"
        : (row == LCUpdaterManageSourceBind ? @"plus.circle"
        : (row == LCUpdaterManageSourceChange ? @"arrow.triangle.2.circlepath" : @"minus.circle"));
    NSString *title = searchRow
        ? (_searchingGitHub ? LCLocalized(@"Searching GitHub…")
                            : LCLocalized(@"Search GitHub"))
        : (row == LCUpdaterManageSourceBind ? LCLocalized(@"Link Update Source")
        : (row == LCUpdaterManageSourceChange ? LCLocalized(@"Change Link") : LCLocalized(@"Unlink")));
    LCUpdaterStyleManageCell(cell,
                             symbol,
                             destructive ? [UIColor systemRedColor] : [UIColor systemBlueColor],
                             destructive ? [UIColor systemRedColor] : [UIColor systemBlueColor]);
    cell.textLabel.text = title;
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *visibleDetail = searchRow
        ? LCLocalized(@"Search all of GitHub by bundle ID and app name.")
        : (row == LCUpdaterManageSourceBind
        ? LCLocalized(@"Choose a source or enter a repository/URL manually.")
        : (bindingIdentity.wideDisplayName ?: @""));
    NSString *accessibleDetail = (searchRow || row == LCUpdaterManageSourceBind)
        ? visibleDetail
        : (bindingIdentity.accessibleLabel ?: visibleDetail);
    cell.selectionStyle = (searchRow && _searchingGitHub)
        ? UITableViewCellSelectionStyleNone
        : UITableViewCellSelectionStyleDefault;
    cell.detailTextLabel.text = visibleDetail;
    cell.accessibilityLabel = accessibleDetail.length
        ? LCLocalizedFormat(@"%@, %@", title, accessibleDetail)
        : title;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            return [self actionCellForTableView:tableView
                                            row:(LCUpdaterManageActionRow)rows[indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            return [self sourceCellForTableView:tableView
                                            row:(LCUpdaterManageSourceRow)rows[indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionDescription: {
            if (indexPath.row > 0) {
                UITableViewCell *toggle = [tableView dequeueReusableCellWithIdentifier:@"manage-description-translate"];
                if (!toggle) {
                    toggle = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                    reuseIdentifier:@"manage-description-translate"];
                }
                toggle.selectionStyle = UITableViewCellSelectionStyleDefault;
                toggle.textLabel.numberOfLines = 1;
                toggle.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
                toggle.textLabel.textColor = [UIColor systemBlueColor];
                toggle.textLabel.adjustsFontForContentSizeCategory = YES;
                toggle.textLabel.text = _descriptionTranslator.toggleTitle;
                toggle.detailTextLabel.text = nil;
                toggle.imageView.image = nil;
                toggle.accessoryType = UITableViewCellAccessoryNone;
                return toggle;
            }
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-description"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"manage-description"];
            }
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.font = LCScaledFont(14, UIFontWeightRegular);
            cell.textLabel.textColor = [UIColor labelColor];
            cell.textLabel.adjustsFontForContentSizeCategory = YES;
            NSString *displayDescription = _descriptionTranslator.displayDescription;
            NSAttributedString *notes = LCDescriptionAttributedString(displayDescription);
            if (notes.length) {
                cell.textLabel.attributedText = notes;
            } else {
                cell.textLabel.text = [displayDescription stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }
            cell.accessoryType = UITableViewCellAccessoryNone;
            return cell;
        }
        case LCUpdaterManageSectionInfo: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-copy"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                              reuseIdentifier:@"manage-copy"];
            }
            LCUpdaterStyleManageCell(cell, @"doc.on.doc", [UIColor systemBlueColor], [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"Copy bundle ID");
            cell.detailTextLabel.text = _app.bundleIdentifier;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        case LCUpdaterManageSectionDanger: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-danger"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"manage-danger"];
            }
            LCUpdaterStyleManageCell(cell, @"trash", [UIColor systemRedColor], [UIColor systemRedColor]);
            cell.textLabel.text = LCLocalized(@"Uninstall");
            return cell;
        }
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            LCUpdaterManageActionRow row =
                (LCUpdaterManageActionRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterManageActionIgnore) {
                if (LCUpdaterIgnoreApp(_app.displayName, _app.bundleIdentifier)) {
                    _match.ignored = YES;
                    [self rebuildSections];
                    [self.tableView reloadData];
                }
                return;
            }
            if (row == LCUpdaterManageActionRestoreIgnored) {
                LCUpdaterRestoreIgnoredBundle(_app.bundleIdentifier);
                _match.ignored = NO;
                [self rebuildSections];
                [self.tableView reloadData];
                return;
            }
            LCSourceVersion *version = row == LCUpdaterManageActionUpdate
                ? [self updateVersion]
                : [self reinstallVersion];
            LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
            if (!resolution.hasAllowedDownload || !version) {
                return;
            }
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap ?: @{});
            NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, version.displayVersion);
            NSString *action = row == LCUpdaterManageActionUpdate
                ? LCLocalizedFormat(@"Update to %@", targetVersion)
                : LCUpdaterResolutionActionTitle(resolution);
            LCUpdaterDownloadThenInstallWithSourceIdentity(self,
                                                           _app.displayName,
                                                           _app.version,
                                                           targetVersion,
                                                           version,
                                                           _app.bundleIdentifier,
                                                           action,
                                                           identity,
                                                           _match.sourceApp.iconURL,
                                                           _app.icon);
            return;
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            LCUpdaterManageSourceRow row =
                (LCUpdaterManageSourceRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterManageSourceStatus) {
                return;
            }
            if (row == LCUpdaterManageSourceBind || row == LCUpdaterManageSourceChange) {
                [self showBindPickerForApp:_app indexPath:indexPath];
            } else if (row == LCUpdaterManageSourceSearchGitHub) {
                [self searchGitHubForApp:_app];
            } else if (row == LCUpdaterManageSourceUnbind) {
                [self unbindApp:_app];
            }
            return;
        }
        case LCUpdaterManageSectionDescription:
            if (indexPath.row > 0) {
                __weak typeof(self) weakSelf = self;
                [_descriptionTranslator toggleFromHost:self reload:^{
                    LCUpdaterInstalledManageViewController *controller = weakSelf;
                    if (!controller) {
                        return;
                    }
                    [controller refreshHeader];
                    [controller.tableView reloadData];
                }];
            }
            return;
        case LCUpdaterManageSectionInfo:
            [UIPasteboard generalPasteboard].string = _app.bundleIdentifier;
            [self showManageAlertWithTitle:LCLocalized(@"Copied")
                                   message:_app.bundleIdentifier
                                      popOnOK:NO];
            return;
        case LCUpdaterManageSectionDanger:
            [self confirmUninstallApp:_app];
            return;
    }
}

- (void)showManageAlertWithTitle:(NSString *)title
                         message:(NSString *)message
                        popOnOK:(BOOL)popOnOK {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        if (!popOnOK) {
            return;
        }
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)refreshAfterSourceChange {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                                                            object:snapshot];
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller applySnapshot:snapshot];
        }
    }];
}

/// Candidate source apps that plausibly ARE this app: same bundle ID or
/// same normalized name. Apps with no bundle ID are excluded — they can
/// never match updates, so binding one would be a dead link. One
/// candidate → confirm; several → pick; none → manual entry of a GitHub
/// repo or JSON source URL.
- (void)showBindPickerForApp:(LCInstalledApp *)app indexPath:(NSIndexPath *)indexPath {
    NSArray<LCSourceApp *> *library = _snapshot.library ?: @[];
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap =
        _displayMap ?: LCUpdaterSourceDisplayMap(_snapshot);
    NSString *wantedName = LCBindNormalizedName(app.displayName);
    NSMutableArray<LCSourceApp *> *candidates = [NSMutableArray array];
    for (LCSourceApp *sourceApp in library) {
        BOOL sameID = sourceApp.bundleIdentifier.length &&
            [sourceApp.bundleIdentifier caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame;
        BOOL sameName = wantedName.length && [LCBindNormalizedName(sourceApp.name) isEqualToString:wantedName];
        if (sourceApp.bundleIdentifier.length && (sameID || sameName)) {
            [candidates addObject:sourceApp];
        }
    }
    BOOL hasBinding = _binding != nil;
    if (candidates.count == 0) {
        if (!hasBinding) {
            [self showManualBindEntryForApp:app];
            return;
        }
    } else if (candidates.count == 1 && !hasBinding) {
        [self confirmBindApp:app toSourceApp:candidates.firstObject];
        return;
    }
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (LCSourceApp *candidate in candidates) {
        LCUpdaterSourceDisplayIdentity *identity = LCUpdaterDisplayIdentityForSourceApp(candidate, displayMap);
        NSString *sourceLabel = identity.wideDisplayName.length
            ? [NSString stringWithFormat:@"%@ \· %@", identity.wideDisplayName, identity.spokenOrigin]
            : identity.accessibleLabel;
        [titles addObject:sourceLabel.length
            ? [NSString stringWithFormat:@"%@ \· %@", candidate.name ?: @"", sourceLabel]
            : (candidate.name ?: @"")];
    }
    [titles addObject:LCLocalized(@"Enter manually…")];
    __weak typeof(self) weakSelf = self;
    LCUpdaterPushChoice(self, LCLocalized(@"Link Update Source"), titles, ^(NSInteger index) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) return;
        if (index >= (NSInteger)candidates.count) [controller showManualBindEntryForApp:app];
        else [controller confirmBindApp:app toSourceApp:candidates[(NSUInteger)index]];
    });
}

- (void)confirmBindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap =
        _displayMap ?: LCUpdaterSourceDisplayMap(_snapshot);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(sourceApp, displayMap);
    NSString *sourceLabel = identity.wideDisplayName.length
        ? [NSString stringWithFormat:@"%@ · %@",
           identity.wideDisplayName, identity.spokenOrigin]
        : identity.accessibleLabel;
    NSString *detail = sourceLabel.length
        ? [NSString stringWithFormat:@"%@ · %@", sourceApp.name ?: @"", sourceLabel]
        : (sourceApp.name ?: @"");
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:LCLocalized(@"Link this update source?")
                                                                     message:[NSString stringWithFormat:@"%@\n%@", app.displayName, detail]
                                                              preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Link") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller bindApp:app toSourceApp:sourceApp];
        }
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)bindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSMutableDictionary *binding = [NSMutableDictionary dictionary];
    if (sourceApp.isGitHub) {
        binding[@"kind"] = @"github";
        binding[@"repo"] = sourceApp.gitHubFullName ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    } else {
        binding[@"kind"] = @"json";
        binding[@"url"] = LCUpdaterCanonicalArchiveURLString(sourceApp.sourceURL) ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    }
    binding[@"appName"] = sourceApp.name ?: @"";
    [[LCUpdaterService sharedService] saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
    [self refreshAfterSourceChange];
}

- (void)showManualBindEntryForApp:(LCInstalledApp *)app {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Link Update Source")
                                                                   message:LCLocalized(@"Enter a GitHub repository (owner/repo) or a JSON source URL. It will be added as a source first, then linked to this app.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"owner/repo or https://example.com/apps.json");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.keyboardType = UIKeyboardTypeURL;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Link") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        NSString *input = alert.textFields.firstObject.text;
        if (!controller || !input.length) {
            return;
        }
        LCUpdaterService *service = [LCUpdaterService sharedService];
        NSMutableDictionary *binding = [NSMutableDictionary dictionary];
        if ([LCUpdaterService inputLooksLikeGitHubRepo:input]) {
            NSString *owner = nil;
            NSString *repoName = nil;
            if (![LCGitHubRepo parseInput:input owner:&owner repo:&repoName]) {
                [controller showBindError:LCLocalized(@"Could not recognize a GitHub repository. Use https://github.com/owner/repo or owner/repo.")];
                return;
            }
            NSError *addError = [service addGitHubRepoFromInput:input];
            if (addError && addError.code != 5) {
                [controller showBindError:LCUpdaterLocalizedErrorMessage(addError)];
                return;
            }
            binding[@"kind"] = @"github";
            binding[@"repo"] = [NSString stringWithFormat:@"%@/%@", owner, repoName];
            binding[@"sourceName"] = [NSString stringWithFormat:@"GitHub · %@/%@", owner, repoName];
        } else {
            NSError *addError = [service addJSONSourceURLString:input];
            if (addError && addError.code != 3) {
                [controller showBindError:LCUpdaterLocalizedErrorMessage(addError)];
                return;
            }
            NSURL *url = LCSafeURL([input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]], nil);
            binding[@"kind"] = @"json";
            binding[@"url"] = LCUpdaterCanonicalArchiveURLString(url) ?: @"";
            binding[@"sourceName"] = url.host.length ? url.host : LCLocalized(@"JSON Source");
        }
        binding[@"appName"] = app.displayName ?: @"";
        [service saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
        [controller refreshAfterSourceChange];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Search GitHub (unmatched apps)

/// Localized reason line for a search candidate, e.g.
/// "Bundle ID in description · IPA in Releases · ★ 1.2k".
- (NSString *)gitHubCandidateReasonText:(LCUpdaterGitHubCandidate *)candidate {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    LCUpdaterGitHubCandidateReason reasons = candidate.reasons;
    if (reasons & LCUpdaterGitHubCandidateReasonBundleIdentifierInMetadata) {
        [parts addObject:LCLocalized(@"Bundle ID in repo info")];
    } else if (reasons & LCUpdaterGitHubCandidateReasonBundleIdentifierInReadme) {
        [parts addObject:LCLocalized(@"Bundle ID found on GitHub")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonExactName) {
        [parts addObject:LCLocalized(@"Name matches")];
    } else if (reasons & LCUpdaterGitHubCandidateReasonSimilarName) {
        [parts addObject:LCLocalized(@"Similar name")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonNameInDescription) {
        [parts addObject:LCLocalized(@"Name in description")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonHasIPA) {
        [parts addObject:candidate.latestIPATag.length
            ? LCLocalizedFormat(@"IPA %@ in Releases", candidate.latestIPATag)
            : LCLocalized(@"IPA in Releases")];
    } else if (reasons & LCUpdaterGitHubCandidateReasonNoIPA) {
        [parts addObject:LCLocalized(@"No IPA in Releases")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonRecentlyUpdated) {
        [parts addObject:LCLocalized(@"Recently updated")];
    }
    if (candidate.stars > 0) {
        NSString *stars = candidate.stars >= 1000
            ? [NSString stringWithFormat:@"%.1fk", candidate.stars / 1000.0]
            : [NSString stringWithFormat:@"%ld", (long)candidate.stars];
        [parts addObject:[NSString stringWithFormat:@"★ %@", stars]];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonFork) {
        [parts addObject:LCLocalized(@"Fork")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonArchived) {
        [parts addObject:LCLocalized(@"Archived")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonAlreadyAdded) {
        [parts addObject:LCLocalized(@"Already added")];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (void)searchGitHubForApp:(LCInstalledApp *)app {
    if (_searchingGitHub || !app.bundleIdentifier.length) {
        return;
    }
    _searchingGitHub = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        searchGitHubCandidatesForAppName:app.displayName
                        bundleIdentifier:app.bundleIdentifier
                              completion:^(NSArray<LCUpdaterGitHubCandidate *> *candidates,
                                           NSError *error) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_searchingGitHub = NO;
        [controller.tableView reloadData];
        if (error) {
            [controller showManageAlertWithTitle:LCLocalized(@"GitHub Search Failed")
                                         message:LCUpdaterLocalizedErrorMessage(error)
                                        popOnOK:NO];
            return;
        }
        if (candidates.count == 0) {
            [controller showManageAlertWithTitle:LCLocalized(@"No GitHub Candidates")
                                         message:LCLocalizedFormat(
                                             @"No repository matching %@ or %@ was found on GitHub.",
                                             app.bundleIdentifier,
                                             app.displayName ?: @"")
                                        popOnOK:NO];
            return;
        }
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (LCUpdaterGitHubCandidate *candidate in candidates) {
            NSString *reasonText = [controller gitHubCandidateReasonText:candidate];
            [titles addObject:[NSString stringWithFormat:@"%@ · %ld\n%@",
                candidate.fullName, (long)candidate.score, reasonText]];
        }
        LCUpdaterPushChoice(controller, LCLocalized(@"Search GitHub"), titles,
            ^(NSInteger index) {
                LCUpdaterInstalledManageViewController *host = weakSelf;
                if (host && index >= 0 && index < (NSInteger)candidates.count) {
                    [host confirmBindApp:app
                     toGitHubCandidate:candidates[(NSUInteger)index]];
                }
            });
    }];
}

/// Confirm before binding a search result — a wrong repo would feed
/// this app someone else's IPA, so the score/reasons (and the no-IPA
/// warning) are shown again here, not just in the list.
- (void)confirmBindApp:(LCInstalledApp *)app
   toGitHubCandidate:(LCUpdaterGitHubCandidate *)candidate {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"%@\n%@ · %ld",
        app.displayName, candidate.fullName, (long)candidate.score]];
    NSString *reasonText = [self gitHubCandidateReasonText:candidate];
    if (reasonText.length) {
        [lines addObject:reasonText];
    }
    if (candidate.repoDescription.length) {
        [lines addObject:candidate.repoDescription];
    }
    if (candidate.reasons & LCUpdaterGitHubCandidateReasonNoIPA) {
        [lines addObject:LCLocalized(
            @"This repository's Releases contain no .ipa files, so binding it will not provide updates yet. For a tweak repo, use Tweaks → + → Import Tweak from GitHub Repo.")];
    }
    [lines addObject:LCLocalized(
        @"The repository will be added as a GitHub source, then linked to this app.")];
    UIAlertController *confirm = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Link this update source?")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                                 style:UIAlertActionStyleCancel
                                               handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Link")
                                                 style:UIAlertActionStyleDefault
                                               handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller bindApp:app toGitHubCandidate:candidate];
        }
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

/// Same binding mechanism as manual entry: add the repo as a GitHub
/// source (already-added is fine), then save the app binding. The
/// repo's own bundleIdentifier/displayName are deliberately left
/// alone, so Unlink fully unmatches the app again.
- (void)bindApp:(LCInstalledApp *)app
    toGitHubCandidate:(LCUpdaterGitHubCandidate *)candidate {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSError *addError = [service addGitHubRepoFromInput:candidate.fullName];
    if (addError && addError.code != 5) {
        [self showBindError:LCUpdaterLocalizedErrorMessage(addError)];
        return;
    }
    NSDictionary *binding = @{
        @"kind": @"github",
        @"repo": candidate.fullName,
        @"sourceName": [NSString stringWithFormat:@"GitHub · %@", candidate.fullName],
        @"appName": app.displayName ?: @"",
    };
    [service saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
    [self refreshAfterSourceChange];
}

- (void)unbindApp:(LCInstalledApp *)app {
    [[LCUpdaterService sharedService] removeAppBindingForBundleIdentifier:app.bundleIdentifier];
    [self refreshAfterSourceChange];
}

- (void)showBindError:(NSString *)message {
    [self showManageAlertWithTitle:LCLocalized(@"Linking Failed") message:message popOnOK:NO];
}

- (void)confirmUninstallApp:(LCInstalledApp *)app {
    NSArray<NSString *> *containers = [[LCUpdaterService sharedService] dataContainerPathsForApp:app];
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:LCLocalizedFormat(@"Uninstall %@?", app.displayName)
                                                                     message:LCLocalized(@"This deletes the app itself. LiveContainer's app list refreshes on next open.")
                                                              preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Uninstall") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (containers.count == 0) {
            [controller runUninstallApp:app deleteData:NO];
            return;
        }
        UIAlertController *data = [UIAlertController alertControllerWithTitle:LCLocalized(@"Also delete app data?")
                                                                      message:LCLocalizedFormat(@"Data folders found: %lu (saves, settings, etc.). Deleted data cannot be recovered; keychain leftovers cannot be removed from the plugin.", (unsigned long)containers.count)
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [data addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Keep Data") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:NO];
            }
        }]];
        [data addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Delete Data") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:YES];
            }
        }]];
        [controller presentViewController:data animated:YES completion:nil];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)runUninstallApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] uninstallInstalledApp:app deleteData:deleteData completion:^(BOOL success, NSString *message) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (success) {
            [controller refreshAfterSourceChange];
        }
        [controller showManageAlertWithTitle:success ? LCLocalized(@"Uninstalled") : LCLocalized(@"Uninstall Failed")
                                    message:message
                                   popOnOK:success];
    }];
}

@end

#pragma mark - Ignored apps list

@implementation LCUpdaterIgnoredAppsViewController {
    NSArray<NSString *> *_bundleIdentifiers;
    NSDictionary<NSString *, NSDictionary *> *_entries;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Ignored Apps");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self.tableView registerClass:[LCUpdaterEmptyCell class]
           forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(reloadEntries)
            name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [self reloadEntries];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadEntries];
}
- (void)reloadEntries {
    _entries = [[LCUpdaterService sharedService] ignoredApps];
    _bundleIdentifiers = [_entries.allKeys sortedArrayUsingComparator:
        ^NSComparisonResult(NSString *a, NSString *b) {
            NSString *nameA = _entries[a][@"appName"] ?: a;
            NSString *nameB = _entries[b][@"appName"] ?: b;
            return [nameA localizedStandardCompare:nameB];
        }];
    self.navigationItem.rightBarButtonItem = _bundleIdentifiers.count
        ? [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Restore All")
                                          style:UIBarButtonItemStylePlain
                                         target:self
                                         action:@selector(confirmRestoreAll)]
        : nil;
    [self.tableView reloadData];
}
- (void)confirmRestoreAll {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Stop Ignoring All Apps?")
        message:LCLocalizedFormat(@"Ignored apps: %lu",
            (unsigned long)_bundleIdentifiers.count)
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Restore All")
        style:UIAlertActionStyleDestructive
        handler:^(__unused UIAlertAction *action) {
            [[LCUpdaterService sharedService] removeAllIgnoredApps];
            LCUpdaterNotifyHaptic(YES);
            LCUpdaterRefreshAfterIgnoreChange();
            [weakSelf reloadEntries];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return _bundleIdentifiers.count > 0
        ? (NSInteger)_bundleIdentifiers.count : 1;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_bundleIdentifiers.count == 0) {
        LCUpdaterEmptyCell *empty =
            [tableView dequeueReusableCellWithIdentifier:@"empty"
                                            forIndexPath:indexPath];
        [empty configureSymbol:@"bell.slash"
                         title:LCLocalized(@"No Ignored Apps")
                        detail:nil
                   actionTitle:nil];
        return empty;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ignored"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"ignored"];
    }
    NSString *bundleID = _bundleIdentifiers[indexPath.row];
    NSDictionary *entry = _entries[bundleID];
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.text = entry[@"appName"] ?: bundleID;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.detailTextLabel.text = bundleID;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)_bundleIdentifiers.count) {
        return nil;
    }
    NSString *bundleID = _bundleIdentifiers[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *restore = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:LCLocalized(@"Restore")
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completionHandler)(BOOL)) {
            LCUpdaterRestoreIgnoredBundle(bundleID);
            [weakSelf reloadEntries];
            completionHandler(YES);
        }];
    restore.backgroundColor = [UIColor systemGreenColor];
    restore.image = [UIImage systemImageNamed:@"bell"];
    return [UISwipeActionsConfiguration configurationWithActions:@[restore]];
}
@end

#pragma mark - Browse tab

static void LCUpdaterConfigureSourceAppCellWithSourceLabel(
    LCUpdaterAppCell *cell, LCSourceApp *app, LCUpdaterSnapshot *snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
    UIViewController *controller, BOOL showSourceName,
    LCUpdaterTargetResolution *cachedResolution,
    NSString * _Nullable sourceLabelOverride);
static void LCUpdaterConfigureSourceAppCell(LCUpdaterAppCell *cell,
                                            LCSourceApp *app,
                                            LCUpdaterSnapshot *snapshot,
                                            NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                            UIViewController *controller,
                                            BOOL showSourceName,
                                            LCUpdaterTargetResolution *cachedResolution) {
    LCUpdaterConfigureSourceAppCellWithSourceLabel(cell, app, snapshot,
        displayMap, controller, showSourceName, cachedResolution, nil);
}
static void LCUpdaterConfigureSourceAppCellWithSourceLabel(
                                            LCUpdaterAppCell *cell,
                                            LCSourceApp *app,
                                            LCUpdaterSnapshot *snapshot,
                                            NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                            UIViewController *controller,
                                            BOOL showSourceName,
                                            LCUpdaterTargetResolution *cachedResolution,
                                            NSString * _Nullable sourceLabelOverride) {
    LCUpdaterTargetResolution *resolution = cachedResolution ?:
        LCUpdaterResolutionForSourceApp(app, snapshot);
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, displayMap);
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *versionTo = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"No Version Available"));
    // In the merged All view the representative may not be the
    // locked member; the match preserves that identity.
    LCSourceApp *unlockApp = LCUpdaterAppNeedsUnlock(app) ? app
        : (showSourceName && LCUpdaterAppNeedsUnlock(match.lockedSourceApp)
            ? match.lockedSourceApp : nil);
    BOOL needsUnlock = !resolution.hasAllowedDownload && unlockApp != nil;
    NSString *actionTitle = needsUnlock ? LCLocalized(@"Unlock")
        : LCUpdaterResolutionActionTitle(resolution);
    NSString *secondary = nil;
    if (!actionTitle.length) {
        secondary = LCUpdaterResolutionHeaderStatus(resolution, installed);
    } else if (needsUnlock) {
        secondary = LCLocalized(@"Locked");
    }
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:app.iconURL];
    }
    [cell configureTitle:app.name
             versionFrom:resolution.state == LCUpdaterTargetStateUpdate
                ? (installed.version ?: @"?") : nil
               versionTo:versionTo
           emphasizeNew:resolution.state == LCUpdaterTargetStateUpdate
              secondary:secondary
                 source:showSourceName
                    ? (sourceLabelOverride.length
                        ? sourceLabelOverride : identity.wideDisplayName)
                    : nil
            actionTitle:actionTitle
            actionStyle:LCUpdaterResolutionActionStyle(resolution)];
    [cell setActionAccessibilityLabel:needsUnlock
        ? LCLocalizedFormat(@"Unlock %@", app.name)
        : LCUpdaterInstallAccessibilityLabel(resolution, app.name, versionTo, identity)];
    NSString *capturedName = app.name ?: @"";
    NSString *capturedBundle = app.bundleIdentifier.length
        ? app.bundleIdentifier : installed.bundleIdentifier;
    LCUpdaterTargetResolution *capturedResolution = resolution;
    LCSourceVersion *capturedTarget = target;
    LCUpdaterSourceDisplayIdentity *capturedIdentity = identity;
    NSURL *capturedIconURL = app.iconURL;
    UIImage *capturedIcon = installed.icon;
    __weak UIViewController *weakController = controller;
    LCSourceApp *capturedApp = unlockApp ?: app;
    NSString *capturedInstalledVersion = installed.version;
    cell.actionHandler = needsUnlock
        ? ^{
            UIViewController *host = weakController;
            if (!host) { return; }
            LCUpdaterPresentUnlock(host, capturedApp,
                capturedInstalledVersion, capturedBundle,
                capturedIconURL, capturedIcon, capturedTarget);
        }
        : (capturedResolution.hasAllowedDownload
        ? ^{
            UIViewController *host = weakController;
            if (!host || !capturedTarget) { return; }
            LCUpdaterDownloadThenInstallWithSourceIdentity(
                host,
                capturedName,
                installed.version,
                LCUpdaterResolutionVersionString(capturedResolution, nil),
                capturedTarget,
                capturedBundle,
                LCUpdaterResolutionActionTitle(capturedResolution),
                capturedIdentity, capturedIconURL, capturedIcon);
        } : nil);
    cell.accessibilityLabel = LCUpdaterDetailsAccessibilityLabel(
        app.name, versionTo, resolution, installed, nil,
        showSourceName ? identity : nil);
    cell.accessibilityHint = LCLocalized(@"Shows version history and app details");
}

static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status) {
    if (status.isGitHub) {
        return LCUpdaterGitHubSourceKey(status.gitHubFullName) ?: @"";
    }
    return LCUpdaterCanonicalArchiveURLString(status.url) ?: status.name ?: @"";
}

/// 1.5.20: source pills replace the grouped/collapsible sections, and the
/// entries can be shown as a list (default) or 3/4-column grids,
/// sorted by default order / recently updated / name. Layout and sort
/// persist; the pill selection does not (all sources on each open).
static char kLCUpdaterPillKeyAssociation;
static char kLCUpdaterPillTitleAssociation;
static char kLCUpdaterPillWidthConstraintAssociation;
static char kLCUpdaterPillHeightConstraintAssociation;

// Browse pill/menu buttons are configuration-based; setting
// titleLabel.font directly is overwritten whenever the configuration is
// reassigned (pill selection restyle, menu title refresh), silently
// falling back to the configuration's default font. Route the font
// through the configuration's text-attributes transformer instead.
// 1.5.21: fixed 13pt semibold, matching the reference pill spec
// (32pt height, 16pt radius, single line) the user asked to follow.
static void LCApplyBrowseButtonFont(UIButtonConfiguration *config) {
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated = [attributes mutableCopy];
            updated[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return updated;
        };
}

static NSString *LCUpdaterBrowseEntryStableKey(LCSourceApp *app) {
    if (!app) {
        return @"";
    }
    return [NSString stringWithFormat:@"%@\n%@\n%@",
            LCUpdaterTargetSourceKeyForSourceApp(app) ?: @"",
            LCTrimmedBundleIdentifier(app.bundleIdentifier) ?: @"",
            app.name ?: @""];
}

@interface LCUpdaterBrowseViewController : UIViewController <UISearchResultsUpdating, UISearchBarDelegate, UISearchControllerDelegate,
    UITableViewDataSource, UITableViewDelegate,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@end

@implementation LCUpdaterBrowseViewController {
    LCUpdaterSnapshot *_snapshot;
    NSArray<LCSourceStatus *> *_sources;
    NSArray<NSArray<LCSourceApp *> *> *_nameSortedAppsBySource;
    NSArray<LCSourceApp *> *_entries;
    /// All view only: lowercase bundle ID -> every source app with
    /// that bundle ID (one merged entry per bundle ID).
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *_mergedGroups;
    NSString *_selectedSourceKey;
    LCUpdaterBrowseLayout _layout;
    LCUpdaterBrowseSort _sort;
    id<LCUpdaterPreferenceStorage> _preferenceStorage;
    UISearchController *_search;
    UIView *_headerContainer;
    UIScrollView *_pillScrollView;
    UIStackView *_pillStack;
    NSLayoutConstraint *_pillScrollHeight;
    UIView *_errorContainer;
    UILabel *_errorLabel;
    UIButton *_errorRetryButton;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    NSUInteger _searchGeneration;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
    LCUpdaterBrowseStateResolution *_browseState;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    NSString *_displayMapSignature;
    NSString *_lastDisplaySignature;
    NSUInteger _snapshotGeneration;
    NSMutableDictionary<NSString *, LCUpdaterTargetResolution *> *_resolutionCache;
    UIButton *_allPillButton;
    NSMutableDictionary<NSString *, UIButton *> *_pillButtons;
    BOOL _retrying;
    NSString *_retrySourceKey;
    NSUInteger _retryGeneration;
}
- (void)loadView {
    self.view = [[LCUpdaterExpandedHitRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Sources");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    // 1.5.1: "+" shortcut for adding a source (same flow as 源管理);
    // the refresh after adding reaches this tab via the snapshot
    // notification, so no extra wiring is needed.
    self.navigationItem.rightBarButtonItems = @[
        LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"Refresh"), self, @selector(manualRefresh)),
        LCSymbolBarItem(@"plus", LCLocalized(@"Add"), self, @selector(addSource))
    ];
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.delegate = self;
    _search.searchBar.delegate = self;
    LCUpdaterApplySearchSuggestions(_search);
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.automaticallyShowsCancelButton = YES;
    // System Cancel title follows the device language; pin it to
    // the UI language like the Done/Cancel bar buttons.
    @try {
        [_search.searchBar setValue:LCLocalized(@"Cancel")
                             forKey:@"cancelButtonText"];
    } @catch (__unused NSException *exception) {
    }
    _search.searchBar.placeholder = LCLocalized(@"Search apps, bundle IDs, or sources");
    _search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.navigationItem.searchController = _search;
    // Search bar and inline title stay fixed: the native large-title/
    // search collapse (hidesSearchBarWhenScrolling + content scroll
    // view) reappeared over content on pull-down refresh, ghosting
    // a double header. Only the pill-row overlay collapses.
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.definesPresentationContext = YES;

    _preferenceStorage =
        [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    _layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    _sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    _sources = @[];
    _entries = @[];
    _pillButtons = [NSMutableDictionary dictionary];
    _displayMap = @{};
    _resolutionCache = [NSMutableDictionary dictionary];

    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;

    _pillScrollView = [[UIScrollView alloc] init];
    _pillScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _pillScrollView.showsHorizontalScrollIndicator = YES;
    _pillScrollView.alwaysBounceHorizontal = NO;
    _pillScrollView.directionalLockEnabled = YES;
    _pillStack = [[UIStackView alloc] init];
    _pillStack.axis = UILayoutConstraintAxisHorizontal;
    _pillStack.spacing = 8;
    _pillStack.alignment = UIStackViewAlignmentCenter;
    _pillStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_pillScrollView addSubview:_pillStack];
    _pillScrollHeight = [_pillScrollView.heightAnchor constraintEqualToConstant:36];
    _pillScrollHeight.priority = UILayoutPriorityRequired;
    [NSLayoutConstraint activateConstraints:@[
        _pillScrollHeight,
        [_pillStack.leadingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.leadingAnchor constant:14],
        [_pillStack.trailingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.trailingAnchor constant:-14],
        [_pillStack.topAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.topAnchor constant:2],
        [_pillStack.bottomAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.bottomAnchor constant:-2]
    ]];
    _allPillButton = [self pillButtonWithKey:nil];

    _errorLabel = [[UILabel alloc] init];
    _errorLabel.font = LCScaledFont(12, UIFontWeightRegular);
    _errorLabel.textColor = [UIColor systemOrangeColor];
    _errorLabel.numberOfLines = 0;
    _errorLabel.lineBreakMode = NSLineBreakByWordWrapping;
    _errorLabel.adjustsFontForContentSizeCategory = YES;
    _errorLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_errorLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                 forAxis:UILayoutConstraintAxisHorizontal];
    [_errorLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisVertical];
    _errorRetryButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _errorRetryButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *retryConfig = [UIButtonConfiguration grayButtonConfiguration];
    retryConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    retryConfig.contentInsets = NSDirectionalEdgeInsetsMake(8, 12, 8, 12);
    retryConfig.title = LCLocalized(@"Retry");
    _errorRetryButton.configuration = retryConfig;
    [_errorRetryButton addTarget:self
                          action:@selector(retrySelectedSource)
                forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [_errorRetryButton.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        [_errorRetryButton.heightAnchor constraintGreaterThanOrEqualToConstant:44]
    ]];
    _errorContainer = [[UIView alloc] init];
    _errorContainer.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *errorRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        _errorLabel, _errorRetryButton
    ]];
    errorRow.axis = UILayoutConstraintAxisHorizontal;
    errorRow.alignment = UIStackViewAlignmentCenter;
    errorRow.spacing = 8;
    errorRow.translatesAutoresizingMaskIntoConstraints = NO;
    [_errorContainer addSubview:errorRow];
    [NSLayoutConstraint activateConstraints:@[
        [errorRow.leadingAnchor constraintEqualToAnchor:_errorContainer.leadingAnchor constant:16],
        [errorRow.trailingAnchor constraintEqualToAnchor:_errorContainer.trailingAnchor constant:-16],
        [errorRow.topAnchor constraintEqualToAnchor:_errorContainer.topAnchor constant:2],
        [errorRow.bottomAnchor constraintEqualToAnchor:_errorContainer.bottomAnchor constant:-2]
    ]];
    _errorContainer.hidden = YES;

    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    UIView *pillRow = LCUpdaterPillRowWithControl(_pillScrollView, _sortLayoutControl);

    UIStackView *topStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _headerContainer, pillRow, _errorContainer]];
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 3;
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topStack];
    _topCollapser = [[LCUpdaterTopBarCollapser alloc] initWithStack:topStack hostView:self.view];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _tableView.rowHeight = UITableViewAutomaticDimension;
    _tableView.estimatedRowHeight = 88;
    [_tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [_tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _tableRefresh = [[UIRefreshControl alloc] init];
    [_tableRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = _tableRefresh;
    [self.view addSubview:_tableView];

    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.sectionInset = UIEdgeInsetsMake(12, 16, 16, 16);
    flow.minimumLineSpacing = 12;
    flow.minimumInteritemSpacing = 12;
    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _collectionView.alwaysBounceVertical = YES;
    [_collectionView registerClass:[LCUpdaterBrowseGridCell class] forCellWithReuseIdentifier:@"grid"];
    _collectionRefresh = [[UIRefreshControl alloc] init];
    [_collectionRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _collectionRefresh;
    [self.view addSubview:_collectionView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:2],
        [topStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_collectionView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    [self refreshControlMenus];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    // Overlay header: floats above content, which scrolls under it.
    // Registered after applySnapshot so the header height (and thus
    // the content inset) is known before first layout/display.
    [self.view bringSubviewToFront:topStack];
    [self.view layoutIfNeeded];
    [_topCollapser registerScrollView:_tableView];
    [_topCollapser registerScrollView:_collectionView];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_topCollapser expandAnimated:NO];
    // Pick up layout/sort restored from a config backup while this page
    // already existed.
    LCUpdaterBrowseLayout layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    LCUpdaterBrowseSort sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    if (layout != _layout || sort != _sort) {
        BOOL layoutChanged = layout != _layout;
        _layout = layout;
        _sort = sort;
        [self refreshControlMenus];
        if (layoutChanged) {
            [self rebuildPills];
        }
        [self applyFilter];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self scrollSelectedPillIntoViewAnimated:NO];
    });
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [_topCollapser refreshMetrics];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        [self refreshWarningHeader];
        [self rebuildPills];
        [self refreshControlMenus];
        [self applyFilter];
        [_collectionView.collectionViewLayout invalidateLayout];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self handleMetricsChange];
    }
}

- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    [self handleMetricsChange];
}

- (void)handleMetricsChange {
    if (!self.isViewLoaded) {
        return;
    }
    [self refreshWarningHeader];
    [self rebuildPills];
    [self refreshControlMenus];
    [self applyFilter];
    [_collectionView.collectionViewLayout invalidateLayout];
}

- (NSString *)layoutTitle:(LCUpdaterBrowseLayout)layout {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3: return LCLocalized(@"3-Column Grid");
        case LCUpdaterBrowseLayoutGrid4: return LCLocalized(@"4-Column Grid");
        case LCUpdaterBrowseLayoutList:
        default: return LCLocalized(@"List");
    }
}

- (NSString *)sortTitle:(LCUpdaterBrowseSort)sort {
    switch (sort) {
        case LCUpdaterBrowseSortRecent: return LCLocalized(@"Recently Updated");
        case LCUpdaterBrowseSortName: return LCLocalized(@"Name A–Z");
        case LCUpdaterBrowseSortDefault:
        default: return LCLocalized(@"Default Order");
    }
}

- (void)refreshControlMenus {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *layoutActions = [NSMutableArray array];
    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList), @(LCUpdaterBrowseLayoutGrid3),
                                     @(LCUpdaterBrowseLayoutGrid4)];
    NSArray<NSString *> *layoutSymbols = @[@"list.bullet", @"square.grid.3x3.fill",
                                           @"square.grid.4x3.fill"];
    for (NSUInteger i = 0; i < layouts.count; i++) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)layouts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self layoutTitle:layout]
                                               image:[UIImage systemImageNamed:layoutSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            [weakSelf selectLayout:layout];
        }];
        action.state = layout == _layout ? UIMenuElementStateOn : UIMenuElementStateOff;
        [layoutActions addObject:action];
    }
    _sortLayoutControl.layoutButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"Layout") children:layoutActions];
    [_sortLayoutControl setLayoutSymbol:layoutSymbols[(NSUInteger)_layout]
                                  value:[self layoutTitle:_layout]];

    NSMutableArray<UIMenuElement *> *sortActions = [NSMutableArray array];
    NSArray<NSNumber *> *sorts = @[@(LCUpdaterBrowseSortDefault), @(LCUpdaterBrowseSortRecent),
                                   @(LCUpdaterBrowseSortName)];
    NSArray<NSString *> *sortSymbols = @[@"arrow.up.arrow.down", @"clock", @"textformat.abc"];
    for (NSUInteger i = 0; i < sorts.count; i++) {
        LCUpdaterBrowseSort sort = (LCUpdaterBrowseSort)sorts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self sortTitle:sort]
                                               image:[UIImage systemImageNamed:sortSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            [weakSelf selectSort:sort];
        }];
        action.state = sort == _sort ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    _sortLayoutControl.sortButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"Sort") children:sortActions];
    [_sortLayoutControl setSortSymbol:@"arrow.up.arrow.down"
                                value:[self sortTitle:_sort]];
}

- (void)selectLayout:(LCUpdaterBrowseLayout)layout {
    if (layout == _layout) {
        return;
    }
    _layout = layout;
    LCUpdaterSaveBrowseLayout(_preferenceStorage, layout);
    LCUpdaterLightHaptic();
    [_topCollapser expandAnimated:YES];
    [self refreshControlMenus];
    [self rebuildPills];
    [self applyFilter];
    [_collectionView.collectionViewLayout invalidateLayout];
}

- (void)selectSort:(LCUpdaterBrowseSort)sort {
    if (sort == _sort) {
        return;
    }
    _sort = sort;
    LCUpdaterSaveBrowseSort(_preferenceStorage, sort);
    LCUpdaterLightHaptic();
    [self refreshControlMenus];
    [self applyFilter];
}

- (void)close {
    // Inside the manager this dismisses the whole sheet; presented on its own
    // it dismisses just this page.
    UIViewController *presenter = self.tabBarController ?: self.presentingViewController;
    [presenter dismissViewControllerAnimated:YES completion:nil];
}

/// 1.5.1: same Add Source flow as 源管理 (LCUpdaterPresentAddSource).
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}

- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}

- (void)refreshWarningHeader {
    for (UIView *subview in [_headerContainer.subviews copy]) {
        [subview removeFromSuperview];
    }
    CGFloat width = MAX(self.view.bounds.size.width, 1.0);
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(width, _snapshot, _displayMap,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        NO);
    if (!header) {
        _headerContainer.hidden = YES;
        return;
    }
    _headerContainer.hidden = NO;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerContainer addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:_headerContainer.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:_headerContainer.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:_headerContainer.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:_headerContainer.bottomAnchor]
    ]];
    [self.view setNeedsLayout];
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    NSString *signature = LCUpdaterSnapshotDisplaySignature(snapshot);
    if (!_retrying && signature.length &&
        [signature isEqualToString:_lastDisplaySignature]) {
        [_tableRefresh endRefreshing];
        [_collectionRefresh endRefreshing];
        return; // badge-poll tick with no display change
    }
    _lastDisplaySignature = signature;
    NSString *previousKey = [_selectedSourceKey copy];
    BOOL wasRetrying = _retrying;
    id focusedBefore = UIAccessibilityFocusedElement(
        UIAccessibilityNotificationVoiceOverIdentifier);
    UIButton *removedButton = previousKey.length ? _pillButtons[previousKey] : nil;
    BOOL retryWasRemovedSource = wasRetrying && previousKey.length &&
        [previousKey isEqualToString:_retrySourceKey];
    _snapshot = snapshot;
    _snapshotGeneration++;
    _displayMapSignature = nil;
    [_resolutionCache removeAllObjects];
    [_tableRefresh endRefreshing];
    [_collectionRefresh endRefreshing];
    [_topCollapser refreshMetrics];
    NSArray *allSources = [(_snapshot.jsonStatuses ?: @[]) arrayByAddingObjectsFromArray:_snapshot.gitHubStatuses ?: @[]];
    NSMutableArray<LCSourceStatus *> *enabledSources = [NSMutableArray array];
    for (LCSourceStatus *status in allSources) {
        if (status.enabled) { [enabledSources addObject:status]; }
    }
    _sources = [enabledSources sortedArrayUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    NSMutableArray<NSArray<LCSourceApp *> *> *sortedBySource =
        [NSMutableArray arrayWithCapacity:_sources.count];
    for (LCSourceStatus *status in _sources) {
        [sortedBySource addObject:
            [status.apps sortedArrayUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
                return [a.name localizedStandardCompare:b.name];
            }] ?: @[]];
    }
    _nameSortedAppsBySource = sortedBySource;
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    BOOL selectedRemoved = previousKey.length && ![availableKeys containsObject:previousKey];
    if (selectedRemoved) {
        _selectedSourceKey = nil;
    }
    if (_retrySourceKey.length && ![availableKeys containsObject:_retrySourceKey]) {
        _retrying = NO;
        _retrySourceKey = nil;
        _retryGeneration++;
    }
    BOOL focusWasRemoved = selectedRemoved &&
        ((removedButton && focusedBefore == removedButton) ||
         (wasRetrying && focusedBefore == _errorRetryButton) ||
         (retryWasRemovedSource && [focusedBefore isKindOfClass:[UIButton class]]));
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [self refreshWarningHeader];
    [self rebuildPills];
    [self applyFilter];
    if (selectedRemoved) {
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
                                        LCLocalized(@"Source removed. Showing all sources."));
        if (focusWasRemoved && UIAccessibilityIsVoiceOverRunning()) {
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification,
                                            _allPillButton);
        }
    }
}

- (void)manualRefresh {
    if (_layout == LCUpdaterBrowseLayoutList || _entries.count == 0) {
        [_tableRefresh beginRefreshing];
    } else {
        [_collectionRefresh beginRefreshing];
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}

- (NSArray<LCSourceApp *> *)mergedGroupForApp:(LCSourceApp *)app {
    NSString *bundle =
        LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString;
    if (_selectedSourceKey || bundle.length == 0) {
        return nil;
    }
    NSArray<LCSourceApp *> *group = _mergedGroups[bundle];
    return group.count > 1 ? group : nil;
}
- (LCUpdaterTargetResolution *)resolutionForApp:(LCSourceApp *)app {
    NSArray<LCSourceApp *> *group = [self mergedGroupForApp:app];
    // Pointer + stable key: duplicate same-source/bundle/name entries in
    // one snapshot must not share a cached resolution. A merged All
    // entry resolves in aggregate across its sources, so the row
    // shows the best target and installs from that source.
    NSString *key = nil;
    if (group) {
        // Key by the group's actual members, not just the bundle:
        // a cached aggregate must never outlive the membership it
        // was resolved from (applyFilter also clears the cache).
        NSMutableArray<NSString *> *members = [NSMutableArray array];
        for (LCSourceApp *member in group) {
            [members addObject:[NSString stringWithFormat:@"%p", member]];
        }
        key = [NSString stringWithFormat:@"merged|%@|%@",
            LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString,
            [members componentsJoinedByString:@","]];
    } else {
        key = [NSString stringWithFormat:@"%p|%@",
            app, LCUpdaterBrowseEntryStableKey(app)];
    }
    LCUpdaterTargetResolution *cached = key.length ? _resolutionCache[key] : nil;
    if (cached) {
        return cached;
    }
    LCUpdaterTargetResolution *resolution;
    if (group) {
        LCAppUpdateMatch *match =
            LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
        LCInstalledApp *installed = match.installed ?:
            LCUpdaterInstalledAppForBundleIdentifier(_snapshot,
                                                     app.bundleIdentifier);
        NSMutableArray<LCUpdaterTargetSource *> *sources = [NSMutableArray array];
        for (LCSourceApp *member in group) {
            [sources addObject:LCUpdaterTargetSourceFromSourceApp(member)];
        }
        resolution = LCUpdaterResolveAggregateTarget(
            sources, installed.version, installed.buildVersion);
    } else {
        resolution = LCUpdaterResolutionForSourceApp(app, _snapshot);
    }
    if (key.length && resolution) {
        _resolutionCache[key] = resolution;
    }
    return resolution;
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)
measuredSourceHeadsForCurrentSurfacesWithViewport:(CGFloat)viewport {
    if (!_snapshot) {
        return @[];
    }
    CGFloat safeViewport = MAX(viewport, 1.0);
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *surfaces = [NSMutableArray array];
    BOOL accessibilitySize =
        UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory);
    if (accessibilitySize) {
        CGFloat maxPillWidth = MAX(44.0, safeViewport - 32.0);
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(13, UIFontWeightSemibold),
                                         MAX(20.0, MIN(maxPillWidth - 28.0, safeViewport)))];
    }
    if (_layout == LCUpdaterBrowseLayoutList) {
        CGFloat cellWidth = MAX(safeViewport - 32.0, 1.0);
        // Fixed 68x30 action pill: no all-apps traversal to measure titles.
        CGFloat textWidth = MAX(40.0, cellWidth - kCellMargin - kAppIconSize - kIconTextGap -
                                      kTextButtonGap - kActionPillWidth - kCellMargin);
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(12, UIFontWeightRegular),
                                         textWidth)];
    } else if (_layout == LCUpdaterBrowseLayoutGrid3 ||
               _layout == LCUpdaterBrowseLayoutGrid4) {
        CGFloat available = MAX(safeViewport - 32.0, 1.0);
        NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
        CGFloat spacing = 12.0 * (CGFloat)(columns - 1);
        CGFloat cellWidth = floor((available - spacing) / (CGFloat)columns);
        CGFloat textWidth = MAX(cellWidth - 8.0, 1.0) * 2.0;
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(11, UIFontWeightRegular),
                                         textWidth)];
    }
    return surfaces;
}

- (NSDictionary<NSString *, NSNumber *> *)gridMarkerBudgetsForCurrentViewport:(CGFloat)viewport {
    NSMutableDictionary<NSString *, NSNumber *> *budgets = [NSMutableDictionary dictionary];
    if (!_snapshot || (_layout != LCUpdaterBrowseLayoutGrid3 &&
                       _layout != LCUpdaterBrowseLayoutGrid4)) {
        return budgets;
    }
    CGFloat safeViewport = MAX(viewport, 1.0);
    CGFloat available = MAX(safeViewport - 32.0, 1.0);
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12.0 * (CGFloat)(columns - 1);
    CGFloat cellWidth = floor((available - spacing) / (CGFloat)columns);
    CGFloat textWidth = MAX(cellWidth - 8.0, 1.0);
    NSUInteger budget = LCUpdaterMeasuredGridMarkerBudget(
        LCScaledFont(11, UIFontWeightRegular), textWidth, 2);
    if (budget == 0) {
        return budgets;
    }
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(_snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length) {
            budgets[key] = @(budget);
        }
    }
    return budgets;
}

- (void)rebuildPills {
    CGFloat viewport = self.view.bounds.size.width;
    if (viewport < 1.0) {
        viewport = UIScreen.mainScreen.bounds.size.width;
    }
    NSString *signature = [NSString stringWithFormat:@"%lu|%ld|%.2f|%@|%d",
        (unsigned long)_snapshotGeneration, (long)_layout, viewport,
        self.traitCollection.preferredContentSizeCategory ?: @"",
        UIAccessibilityIsBoldTextEnabled() ? 1 : 0];
    if (![signature isEqualToString:_displayMapSignature]) {
        _displayMapSignature = signature;
        _displayMap = LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
            _snapshot, [self measuredSourceHeadsForCurrentSurfacesWithViewport:viewport],
            [self gridMarkerBudgetsForCurrentViewport:viewport]);
    }
    NSUInteger totalApps = 0;
    for (LCSourceStatus *status in _sources) {
        totalApps += status.apps.count;
    }
    NSMutableArray<NSString *> *orderedKeys = [NSMutableArray arrayWithObject:@""];
    for (LCSourceStatus *status in _sources) {
        [orderedKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    NSMutableSet<NSString *> *wanted = [NSMutableSet setWithArray:orderedKeys];
    for (NSString *key in [_pillButtons.allKeys copy]) {
        if (![wanted containsObject:key]) {
            UIButton *gone = _pillButtons[key];
            [_pillStack removeArrangedSubview:gone];
            [gone removeFromSuperview];
            [_pillButtons removeObjectForKey:key];
        }
    }
    for (UIView *view in [_pillStack.arrangedSubviews copy]) {
        [_pillStack removeArrangedSubview:view];
    }
    CGFloat tallest = 32.0;
    for (NSString *key in orderedKeys) {
        UIButton *button = nil;
        NSString *baseTitle = nil;
        NSString *accessibleBase = nil;
        NSUInteger count = totalApps;
        if (key.length == 0) {
            button = _allPillButton;
            baseTitle = LCLocalized(@"All");
            accessibleBase = LCLocalized(@"All");
        } else {
            for (LCSourceStatus *status in _sources) {
                if ([LCUpdaterSourceKeyForStatus(status) isEqualToString:key]) {
                    count = status.apps.count;
                    LCUpdaterSourceDisplayIdentity *identity = _displayMap[key];
                    if (status.isGitHub) {
                        // Pill shows the repo name only ("CarCanvas (1)"),
                        // not "CarCanvas · owner/CarCanvas". Owner is added
                        // back only when another source has the same repo
                        // name; accessibility keeps the full owner/repo.
                        NSString *full = status.gitHubFullName.length
                            ? status.gitHubFullName : status.name;
                        NSArray<NSString *> *parts =
                            [full componentsSeparatedByString:@"/"];
                        NSString *repo = parts.lastObject.length
                            ? parts.lastObject : full;
                        NSUInteger sameRepo = 0;
                        for (LCSourceStatus *other in _sources) {
                            if (!other.isGitHub) {
                                continue;
                            }
                            NSString *otherFull = other.gitHubFullName.length
                                ? other.gitHubFullName : other.name;
                            if ([otherFull.lastPathComponent
                                    caseInsensitiveCompare:repo] == NSOrderedSame) {
                                sameRepo++;
                            }
                        }
                        baseTitle = (sameRepo > 1 && parts.count >= 2)
                            ? [NSString stringWithFormat:@"%@ · %@",
                               repo, parts[parts.count - 2]]
                            : repo;
                    } else {
                        baseTitle = identity.wideDisplayName.length
                            ? identity.wideDisplayName : status.name;
                    }
                    accessibleBase = identity.accessibleLabel.length
                        ? identity.accessibleLabel
                        : [NSString stringWithFormat:@"%@, %@",
                           status.name ?: @"", LCUpdaterDisplayIdentityForSourceKey(
                               _displayMap, key, status.name, status.url, status.isGitHub,
                               status.gitHubFullName).spokenOrigin ?: @""];
                    break;
                }
            }
            if (!baseTitle.length) {
                continue;
            }
            button = _pillButtons[key];
            if (!button) {
                button = [self pillButtonWithKey:key];
                _pillButtons[key] = button;
            }
        }
        NSString *visibleTitle = LCLocalizedFormat(@"%@ (%lu)", baseTitle, (unsigned long)count);
        NSString *accessible = LCLocalizedFormat(@"%@, Apps: %lu", accessibleBase, (unsigned long)count);
        objc_setAssociatedObject(button, &kLCUpdaterPillTitleAssociation, visibleTitle,
                                 OBJC_ASSOCIATION_COPY_NONATOMIC);
        button.accessibilityLabel = accessible;
        [_pillStack addArrangedSubview:button];
        [self updatePillButtonMetrics:button];
        NSLayoutConstraint *height = objc_getAssociatedObject(
            button, &kLCUpdaterPillHeightConstraintAssociation);
        tallest = MAX(tallest, ceil(height.constant));
    }
    _pillScrollHeight.constant = MAX(36.0, tallest + 4.0);
    [self refreshPillSelection];
    [_pillScrollView layoutIfNeeded];
    BOOL fits = _pillScrollView.contentSize.width <= _pillScrollView.bounds.size.width + 0.5;
    _pillScrollView.scrollEnabled = !fits;
    _pillScrollView.alwaysBounceHorizontal = !fits;
    _pillScrollView.showsHorizontalScrollIndicator = !fits;
    if (fits) {
        _pillScrollView.contentOffset = CGPointZero;
    } else {
        CGFloat maxOffset = MAX(_pillScrollView.contentSize.width -
                                _pillScrollView.bounds.size.width, 0);
        CGPoint offset = _pillScrollView.contentOffset;
        _pillScrollView.contentOffset = CGPointMake(MIN(MAX(offset.x, 0), maxOffset), 0);
    }
}

- (UIButton *)pillButtonWithKey:(NSString *)key {
    UIButton *button = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                             forAxis:UILayoutConstraintAxisVertical];
    NSLayoutConstraint *width = [button.widthAnchor constraintEqualToConstant:44];
    NSLayoutConstraint *height = [button.heightAnchor constraintEqualToConstant:32];
    [NSLayoutConstraint activateConstraints:@[width, height]];
    objc_setAssociatedObject(button, &kLCUpdaterPillWidthConstraintAssociation, width,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, &kLCUpdaterPillHeightConstraintAssociation, height,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak typeof(self) weakSelf = self;
    __weak UIButton *weakButton = button;
    NSString *pillKey = [key copy];
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakSelf selectSourceKey:pillKey scrollToButton:weakButton];
    }] forControlEvents:UIControlEventTouchUpInside];
    // Stash key and display title for selection restyling.
    objc_setAssociatedObject(button, &kLCUpdaterPillKeyAssociation, pillKey,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    return button;
}

- (void)updatePillButtonMetrics:(UIButton *)button {
    CGFloat viewport = MAX(self.view.bounds.size.width, _lastLayoutWidth);
    if (viewport < 1.0) {
        viewport = UIScreen.mainScreen.bounds.size.width;
    }
    NSString *title = objc_getAssociatedObject(button, &kLCUpdaterPillTitleAssociation);
    UIButtonConfiguration *config = button.configuration ?: [UIButtonConfiguration plainButtonConfiguration];
    config.title = title;
    config.titleLineBreakMode = NSLineBreakByTruncatingTail;
    config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    LCApplyBrowseButtonFont(config);
    button.configuration = config;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    CGSize textSize = [title sizeWithAttributes:
        @{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]}];
    CGFloat width = MIN(ceil(textSize.width) + 28.0, MAX(44.0, viewport - 28.0));
    NSLayoutConstraint *widthConstraint = objc_getAssociatedObject(
        button, &kLCUpdaterPillWidthConstraintAssociation);
    NSLayoutConstraint *heightConstraint = objc_getAssociatedObject(
        button, &kLCUpdaterPillHeightConstraintAssociation);
    widthConstraint.constant = width;
    heightConstraint.constant = 32.0;
}

- (void)refreshPillSelection {
    for (UIView *subview in _pillStack.arrangedSubviews) {
        if (![subview isKindOfClass:[UIButton class]]) {
            continue;
        }
        UIButton *button = (UIButton *)subview;
        NSString *key = objc_getAssociatedObject(button, &kLCUpdaterPillKeyAssociation);
        BOOL selected = (key == nil && _selectedSourceKey == nil) ||
                        [key isEqualToString:_selectedSourceKey];
        NSString *title = objc_getAssociatedObject(button, &kLCUpdaterPillTitleAssociation);
        UIButtonConfiguration *config = selected
            ? [UIButtonConfiguration filledButtonConfiguration]
            : [UIButtonConfiguration plainButtonConfiguration];
        if (!selected) {
            config.background.backgroundColor = [UIColor tertiarySystemFillColor];
            config.baseForegroundColor = [UIColor labelColor];
        }
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
        config.title = title;
        config.titleLineBreakMode = NSLineBreakByTruncatingTail;
        config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
        LCApplyBrowseButtonFont(config);
        button.configuration = config;
        button.titleLabel.numberOfLines = 1;
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        button.accessibilityTraits = selected
            ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
            : UIAccessibilityTraitButton;
        button.accessibilityValue = selected ? LCLocalized(@"Selected") : nil;
    }
}

- (void)selectSourceKey:(NSString *)key scrollToButton:(UIButton *)button {
    if ((key == nil && _selectedSourceKey == nil) ||
        [key isEqualToString:_selectedSourceKey]) {
        return;
    }
    _selectedSourceKey = [key copy];
    LCUpdaterLightHaptic();
    [self applyFilter];
    if (!button) {
        button = _selectedSourceKey.length ? _pillButtons[_selectedSourceKey] : _allPillButton;
    }
    [self scrollPillButtonIntoView:button animated:YES];
}

- (void)scrollSelectedPillIntoViewAnimated:(BOOL)animated {
    UIButton *button = _selectedSourceKey.length ? _pillButtons[_selectedSourceKey] : _allPillButton;
    [self scrollPillButtonIntoView:button animated:animated];
}

- (void)scrollPillButtonIntoView:(UIButton *)button animated:(BOOL)animated {
    if (!button) {
        return;
    }
    [_pillScrollView layoutIfNeeded];
    CGRect frame = [button convertRect:button.bounds toView:_pillScrollView];
    // convertRect:toView: yields bounds coordinates (origin = contentOffset);
    // convert to content coordinates, then clamp via policy so a
    // long-name pill is never scrolled into the hidden left area.
    CGFloat offset = LCUpdaterPillScrollOffset(frame.origin.x, frame.size.width,
                                               _pillScrollView.bounds.size.width,
                                               _pillScrollView.contentSize.width, 14.0);
    [_pillScrollView setContentOffset:CGPointMake(offset, 0) animated:animated];
}

- (LCSourceStatus *)selectedSourceStatus {
    if (!_selectedSourceKey) {
        return nil;
    }
    for (LCSourceStatus *status in _sources) {
        if ([LCUpdaterSourceKeyForStatus(status) isEqualToString:_selectedSourceKey]) {
            return status;
        }
    }
    return nil;
}

- (NSString *)browseEntryKeyForCell:(UIView *)cell {
    if ([cell isKindOfClass:[UITableViewCell class]]) {
        NSIndexPath *indexPath = [_tableView indexPathForCell:(UITableViewCell *)cell];
        if (indexPath && indexPath.row < (NSInteger)_entries.count) {
            return LCUpdaterBrowseEntryStableKey(_entries[indexPath.row]);
        }
    } else if ([cell isKindOfClass:[UICollectionViewCell class]]) {
        NSIndexPath *indexPath = [_collectionView indexPathForCell:(UICollectionViewCell *)cell];
        if (indexPath && indexPath.item < (NSInteger)_entries.count) {
            return LCUpdaterBrowseEntryStableKey(_entries[indexPath.item]);
        }
    }
    return nil;
}

- (NSString *)focusedInstallEntryKeyForElement:(id)focused {
    if (!focused) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterAppCell class]]) {
            continue;
        }
        LCUpdaterAppCell *appCell = (LCUpdaterAppCell *)cell;
        if ((id)appCell.actionButton == focused) {
            return [self browseEntryKeyForCell:cell];
        }
    }
    return nil;
}

- (UIButton *)visibleInstallControlForEntryKey:(NSString *)entryKey {
    if (entryKey.length == 0) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterAppCell class]] ||
            ![entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            continue;
        }
        UIButton *button = ((LCUpdaterAppCell *)cell).actionButton;
        if (button && !button.hidden && !button.accessibilityElementsHidden) {
            return button;
        }
    }
    return nil;
}

- (UIView *)visibleDetailsTargetForEntryKey:(NSString *)entryKey {
    if (entryKey.length == 0) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if ([cell isKindOfClass:[LCUpdaterAppCell class]] &&
            [entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            return cell;
        }
    }
    for (UICollectionViewCell *cell in _collectionView.visibleCells) {
        if (![entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            continue;
        }
        if ([cell isKindOfClass:[LCUpdaterBrowseGridCell class]]) {
            return ((LCUpdaterBrowseGridCell *)cell).detailsControl;
        }
    }
    return nil;
}

- (void)applyFilter {
    // Search/filter/selection changes can change which group a
    // row resolves over; a merged resolution cached under the old
    // filter must not install from a now-excluded source.
    [_resolutionCache removeAllObjects];
    id focusedBefore = UIAccessibilityIsVoiceOverRunning()
        ? UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier) : nil;
    NSString *focusedInstallKey = [self focusedInstallEntryKeyForElement:focusedBefore];
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    _selectedSourceKey = LCUpdaterBrowseEffectiveSourceKey(_selectedSourceKey, availableKeys);

    NSString *query = LCUpdaterNormalizeBrowseQuery(_search.searchBar.text);
    NSMutableArray<LCSourceApp *> *entries = [NSMutableArray array];
    NSMutableArray<LCSourceApp *> *fullEntries = [NSMutableArray array];
    NSMutableSet<LCSourceApp *> *matched = [NSMutableSet set];
    for (NSUInteger i = 0; i < _sources.count; i++) {
        LCSourceStatus *status = _sources[i];
        if (_selectedSourceKey &&
            ![LCUpdaterSourceKeyForStatus(status) isEqualToString:_selectedSourceKey]) {
            continue;
        }
        // Per-source name order is cached at snapshot time; filtering
        // preserves it, so the default sort needs no further work.
        NSArray<LCSourceApp *> *apps = i < _nameSortedAppsBySource.count
            ? _nameSortedAppsBySource[i] : status.apps;
        for (LCSourceApp *app in apps) {
            [fullEntries addObject:app];
            if (LCUpdaterBrowseMatchesQuery(query, app.name, app.bundleIdentifier,
                                            app.sourceName, app.gitHubFullName)) {
                [matched addObject:app];
                [entries addObject:app];
            }
        }
    }
    _mergedGroups = nil;
    if (!_selectedSourceKey) {
        // All view: one entry per bundle ID, grouped from the FULL
        // set before search filtering. A group is shown when ANY
        // member matches, and the representative, picker, and
        // count include every member — filtering first would hide
        // non-matching sources of a matched app (and could pick a
        // worse install source). Same-source duplicate listings
        // stay separate members; nothing is dropped by source key.
        NSMutableDictionary<NSString *, NSMutableArray<LCSourceApp *> *> *groups =
            [NSMutableDictionary dictionary];
        for (LCSourceApp *app in fullEntries) {
            NSString *bundle =
                LCTrimmedBundleIdentifier(app.bundleIdentifier)
                    .lowercaseString;
            if (bundle.length == 0) {
                continue;
            }
            if (!groups[bundle]) {
                groups[bundle] = [NSMutableArray array];
            }
            [groups[bundle] addObject:app];
        }
        NSMutableDictionary<NSString *, NSArray<LCSourceApp *> *> *merged =
            [NSMutableDictionary dictionary];
        NSMutableArray<LCSourceApp *> *mergedEntries = [NSMutableArray array];
        NSMutableSet<NSString *> *emitted = [NSMutableSet set];
        for (LCSourceApp *app in fullEntries) {
            if (![matched containsObject:app]) {
                continue;
            }
            NSString *bundle =
                LCTrimmedBundleIdentifier(app.bundleIdentifier)
                    .lowercaseString;
            NSArray<LCSourceApp *> *group = bundle.length ? groups[bundle] : nil;
            if (group.count <= 1) {
                [mergedEntries addObject:app];
                continue;
            }
            if ([emitted containsObject:bundle]) {
                continue;
            }
            [emitted addObject:bundle];
            merged[bundle] = group;
            LCSourceApp *representative = group.firstObject;
            LCAppUpdateMatch *match =
                LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
            LCInstalledApp *installed = match.installed ?:
                LCUpdaterInstalledAppForBundleIdentifier(_snapshot,
                                                         app.bundleIdentifier);
            NSMutableArray<LCUpdaterTargetSource *> *sources = [NSMutableArray array];
            for (LCSourceApp *member in group) {
                [sources addObject:LCUpdaterTargetSourceFromSourceApp(member)];
            }
            LCUpdaterTargetResolution *aggregate =
                LCUpdaterResolveAggregateTarget(sources, installed.version,
                                                installed.buildVersion);
            id original = aggregate.targetSource.originalSource;
            if ([original isKindOfClass:[LCSourceApp class]] &&
                [group containsObject:original]) {
                representative = original;
            }
            [mergedEntries addObject:representative];
        }
        _mergedGroups = merged;
        entries = mergedEntries;
    }
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *mergedGroups = _mergedGroups;
    _entries = LCUpdaterBrowseSortedItems(entries, _sort,
        ^NSString *(LCSourceApp *app) { return app.name; },
        ^NSDate *(LCSourceApp *app) {
            NSDate *latest = app.latestVersion.releaseDate;
            NSString *bundle =
                LCTrimmedBundleIdentifier(app.bundleIdentifier)
                    .lowercaseString;
            for (LCSourceApp *member in
                     (bundle.length ? mergedGroups[bundle] : nil) ?: @[]) {
                NSDate *date = member.latestVersion.releaseDate;
                if (date && (!latest || [date compare:latest] == NSOrderedDescending)) {
                    latest = date;
                }
            }
            return latest;
        },
        ^NSString *(LCSourceApp *app) { return app.sourceName; },
        ^NSString *(LCSourceApp *app) {
            return LCTrimmedBundleIdentifier(app.bundleIdentifier);
        });

    LCSourceStatus *selected = [self selectedSourceStatus];
    BOOL selectedExists = selected != nil;
    BOOL selectedFailed = selected.errorMessage.length > 0;
    NSUInteger selectedUsableCount = selected.apps.count;
    _browseState = LCUpdaterResolveBrowseState(
        _snapshot != nil,
        selectedExists,
        selectedFailed,
        selectedUsableCount,
        _sources.count,
        query,
        _entries.count);
    if (_browseState.showsTopErrorBar && selected.errorMessage.length) {
        _errorLabel.text = selected.errorMessage;
        _errorContainer.hidden = NO;
    } else {
        _errorLabel.text = nil;
        _errorContainer.hidden = YES;
    }
    BOOL retryingSelected = _retrying &&
        [LCUpdaterSourceKeyForStatus(selected) isEqualToString:_retrySourceKey];
    NSString *retryTitle = retryingSelected ? LCLocalized(@"Retrying…") : LCLocalized(@"Retry");
    UIButtonConfiguration *retryConfig = _errorRetryButton.configuration;
    retryConfig.title = retryTitle;
    _errorRetryButton.configuration = retryConfig;
    _errorRetryButton.enabled = !retryingSelected;
    _errorRetryButton.accessibilityLabel = [self retryControlTitleForSelectedSource:selected];
    if (_entries.count == 0) {
        [_topCollapser expandAnimated:YES];
    }
    [self refreshPillSelection];
    [self updateContentVisibility];
    [_tableView reloadData];
    [_collectionView reloadData];
    if (focusedInstallKey.length > 0) {
        [_tableView layoutIfNeeded];
        [_collectionView layoutIfNeeded];
        if (![self visibleInstallControlForEntryKey:focusedInstallKey] &&
            UIAccessibilityIsVoiceOverRunning()) {
            UIView *detailsTarget = [self visibleDetailsTargetForEntryKey:focusedInstallKey];
            UIView *target = detailsTarget ?:
                ([_sortLayoutControl.sortButton isDescendantOfView:self.view]
                    ? _sortLayoutControl.sortButton : nil);
            if (target) {
                UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, target);
            }
        }
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    if (_search.isActive) {
        [_topCollapser expandAnimated:YES];
        return;
    }
    [_topCollapser handleScrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDragging:scrollView
                             willDecelerate:decelerate
                                   velocity:[scrollView.panGestureRecognizer
                                       velocityInView:scrollView]];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
}
- (void)updateContentVisibility {
    // Empty states always render in the table so the existing empty cell
    // (with its add-source / retry actions) covers every layout.
    BOOL showTable = _layout == LCUpdaterBrowseLayoutList || _entries.count == 0;
    _tableView.hidden = !showTable;
    _collectionView.hidden = showTable;
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    LCUpdaterRecordSearchQuery(searchBar.text);
    LCUpdaterApplySearchSuggestions(_search);
}
- (void)didDismissSearchController:(UISearchController *)searchController {
    LCUpdaterRecordSearchQuery(searchController.searchBar.text);
    LCUpdaterApplySearchSuggestions(_search);
}
- (void)searchController:(UISearchController *)searchController
    didSelectSearchSuggestion:(UISearchSuggestionItem *)searchSuggestion
    API_AVAILABLE(ios(16.0)) {
    NSString *query = searchSuggestion.representedObject;
    if ([query isKindOfClass:[NSString class]]) {
        searchController.searchBar.text = query;
        [self updateSearchResultsForSearchController:searchController];
    }
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    // Debounce typing; clearing the query applies immediately.
    NSUInteger generation = ++_searchGeneration;
    if (LCUpdaterNormalizeBrowseQuery(_search.searchBar.text).length == 0) {
        [self applyFilter];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (controller && controller->_searchGeneration == generation) {
            [controller applyFilter];
        }
    });
}

- (void)openVersionsForApp:(LCSourceApp *)app {
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                        installed:installed
                                                                                         versions:app.versions
                                                                                            match:match
                                                                                 bundleIdentifier:app.bundleIdentifier
                                                                                          iconURL:app.iconURL];
    page.appDescription = app.appDescription;
    page.appSubtitle = app.subtitle;
    page.selectedSourceApp = app;
    page.sourceApps = [self mergedGroupForApp:app];
    page.sourceDisplayMap = _displayMap;
    [self.navigationController pushViewController:page animated:YES];
}

- (void)retrySelectedSource {
    if (_retrying || !_snapshot) {
        return;
    }
    LCSourceStatus *selected = [self selectedSourceStatus];
    if (!selected) {
        return;
    }
    _retrying = YES;
    _retrySourceKey = [LCUpdaterSourceKeyForStatus(selected) copy];
    NSUInteger generation = ++_retryGeneration;
    [self applyFilter];
    NSString *sourceKey = [_retrySourceKey copy];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:selected
                                                        completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller || controller->_retryGeneration != generation ||
            !controller->_retrying ||
            ![controller->_retrySourceKey isEqualToString:sourceKey]) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        if (controller->_retryGeneration == generation) {
            controller->_retrying = NO;
            controller->_retrySourceKey = nil;
            controller->_retryGeneration++;
            [controller applyFilter];
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                          object:snapshot];
    }];
}

- (NSString *)retryControlTitleForSelectedSource:(LCSourceStatus *)selected {
    BOOL retryingSelected = _retrying && selected &&
        [LCUpdaterSourceKeyForStatus(selected) isEqualToString:_retrySourceKey];
    if (retryingSelected) {
        return LCLocalized(@"Retrying…");
    }
    LCUpdaterSourceDisplayIdentity *identity =
        selected ? LCUpdaterDisplayIdentityForSourceKey(
            _displayMap, LCUpdaterSourceKeyForStatus(selected), selected.name,
            selected.url, selected.isGitHub, selected.gitHubFullName) : nil;
    NSString *source = identity.spokenOrigin.length ? identity.spokenOrigin :
        (selected.name ?: LCLocalized(@"Source"));
    return LCLocalizedFormat(@"Retry loading %@", source);
}

#pragma mark UITableView

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _entries.count > 0 ? (NSInteger)_entries.count : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_entries.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        empty.actionHandler = nil;
        empty.actionButton.enabled = YES;
        empty.actionButton.accessibilityLabel = nil;
        __weak typeof(self) weakSelf = self;
        LCSourceStatus *selected = [self selectedSourceStatus];
        LCUpdaterSourceDisplayIdentity *identity = selected
            ? LCUpdaterDisplayIdentityForSourceKey(
                _displayMap, LCUpdaterSourceKeyForStatus(selected), selected.name,
                selected.url, selected.isGitHub, selected.gitHubFullName)
            : nil;
        BOOL retryingSelected = _retrying && selected &&
            [LCUpdaterSourceKeyForStatus(selected) isEqualToString:_retrySourceKey];
        switch (_browseState.state) {
            case LCUpdaterBrowsePresentationStateLoading: {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"Loading sources") detail:nil actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateNoMatches: {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"No matching apps") detail:LCLocalized(@"Try another keyword or clear the search.") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateNoSources: {
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"Sources are empty") detail:nil actionTitle:LCLocalized(@"Add Source")];
            empty.actionButton.accessibilityLabel = LCLocalized(@"Add Source");
            empty.actionHandler = ^{
                LCUpdaterPresentAddSource(weakSelf);
            };
            // One-tap paths besides manual Add Source: load the
            // already-saved defaults list when the snapshot is empty
            // but defaults are not, otherwise batch-import a list
            // from the clipboard — plus the recommended sources
            // below, each showing Added once configured.
            NSUInteger savedCount =
                [[LCUpdaterService sharedService] jsonSourceURLs].count +
                [[LCUpdaterService sharedService] gitHubRepos].count;
            if (savedCount > 0) {
                [empty setSecondaryActionTitle:LCLocalized(@"Load Saved Sources")
                    handler:^{
                        LCUpdaterLightHaptic();
                        LCUpdaterRefreshAfterSourceChange();
                    }];
            } else {
                [empty setSecondaryActionTitle:LCLocalized(@"Import Sources")
                    handler:^{
                        LCUpdaterImportSourcesFromClipboard(weakSelf);
                    }];
            }
            [empty setRecommendedSourcesVisible:YES onSourcesChanged:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty: {
            [empty configureSymbol:@"exclamationmark.triangle"
                              title:LCLocalized(@"This source failed to load")
                             detail:LCLocalizedFormat(@"%@ · %@",
                                                      selected.errorMessage ?: @"",
                                                      identity.accessibleLabel ?: @"")
                        actionTitle:retryingSelected ? LCLocalized(@"Retrying…") : LCLocalized(@"Retry")];
            empty.actionButton.enabled = !retryingSelected;
            empty.actionButton.accessibilityLabel =
                [self retryControlTitleForSelectedSource:selected];
            empty.actionHandler = ^{
                LCUpdaterBrowseViewController *controller = weakSelf;
                if (controller) {
                    LCUpdaterLightHaptic();
                    [controller retrySelectedSource];
                }
            };
            break;
            }
            case LCUpdaterBrowsePresentationStateEmptySelectedSource: {
            [empty configureSymbol:@"tray" title:LCLocalized(@"No apps in this source") detail:nil actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateEmptyAllSources: {
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"No apps to browse") detail:LCLocalized(@"The sources did not return any apps. Check their status.") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateContent:
            default:
            break;
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCSourceApp *app = _entries[indexPath.row];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    NSArray<LCSourceApp *> *group = [self mergedGroupForApp:app];
    LCUpdaterConfigureSourceAppCellWithSourceLabel(cell, app, _snapshot,
        _displayMap ?: @{}, self, _selectedSourceKey == nil,
        [self resolutionForApp:app],
        group ? LCLocalizedFormat(@"%lu sources", (unsigned long)group.count)
              : nil);
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_entries.count) {
        return;
    }
    [self openVersionsForApp:_entries[indexPath.row]];
}

#pragma mark UICollectionView

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_entries.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    LCSourceApp *app = _entries[indexPath.item];
    BOOL showSource = _selectedSourceKey == nil;
    LCUpdaterTargetResolution *resolution = [self resolutionForApp:app];
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, _displayMap);
    NSString *version = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"No Version Available"));
    __weak typeof(self) weakSelf = self;
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid"
                                                                              forIndexPath:indexPath];
    [cell configureName:app.name
                version:LCUpdaterGridPlainVersion(resolution, version)
                 status:(!resolution.hasAllowedDownload &&
                         (LCUpdaterAppNeedsUnlock(app) ||
                          (showSource &&
                           LCUpdaterAppNeedsUnlock(match.lockedSourceApp))))
                     ? LCLocalized(@"Unlock")
                     : LCUpdaterResolutionGridStatus(resolution, installed)
                iconURL:app.iconURL
                   icon:installed.icon];
    [cell setDetailsAccessibilityLabel:LCUpdaterDetailsAccessibilityLabel(
        app.name, version, resolution, installed, nil,
        showSource ? identity : nil)];
    cell.detailsHandler = ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (controller) {
            [controller openVersionsForApp:app];
        }
    };
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    if (indexPath.item >= (NSInteger)_entries.count) {
        return;
    }
    [self openVersionsForApp:_entries[indexPath.item]];
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat available = collectionView.bounds.size.width - 32; // section insets
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat width = floor((available - spacing) / (CGFloat)columns);
    return CGSizeMake(MAX(width, 1), LCUpdaterGridCellHeight());
}

@end

#pragma mark - Link GitHub repo

@implementation LCUpdaterBindViewController {
    LCGitHubRepo *_repo;
    NSArray<LCInstalledApp *> *_installed;
}
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _repo = repo;
        _installed = [installed copy] ?: @[];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Link App");
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)_installed.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? LCLocalized(@"Current Link") : LCLocalized(@"Installed Apps");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"b"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"b"];
        cell.detailTextLabel.numberOfLines = 2;
    }
    if (indexPath.section == 0) {
        cell.textLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"Not Linked");
        cell.detailTextLabel.text = LCLocalized(@"Tap to unlink");
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textColor = _repo.bundleIdentifier.length ? [UIColor labelColor] : [UIColor secondaryLabelColor];
        return cell;
    }
    LCInstalledApp *app = _installed[indexPath.row];
    cell.textLabel.text = app.displayName;
    cell.detailTextLabel.text = app.secondaryLabel;
    cell.textLabel.textColor = [UIColor labelColor];
    BOOL selected = _repo.bundleIdentifier.length && [app.bundleIdentifier caseInsensitiveCompare:_repo.bundleIdentifier] == NSOrderedSame;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        _repo.bundleIdentifier = nil;
    } else {
        _repo.bundleIdentifier = _installed[indexPath.row].bundleIdentifier;
        _repo.displayName = _installed[indexPath.row].displayName;
    }
    [[LCUpdaterService sharedService] saveGitHubRepo:_repo];
    [tableView reloadData];
}
@end

#pragma mark - Add source

/// Detect every source in free text: JSON-array/object text goes
/// through the batch parser; otherwise one entry per line (JSON
/// source URL, GitHub repo URL incl. /releases, owner/repo, a
/// scheme-less JSON URL, or a local JSON file path). Invalid
/// non-blank lines count as invalid, never silently dropped.
static LCUpdaterSourceListParseResult *
LCUpdaterDetectSourcesInText(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed hasPrefix:@"["] || [trimmed hasPrefix:@"{"]) {
        return LCUpdaterParseSourceListText(text);
    }
    LCUpdaterSourceListParseResult *result =
        [[LCUpdaterSourceListParseResult alloc] init];
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    NSUInteger invalid = 0;
    for (NSString *rawLine in [text componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length == 0 || [line hasPrefix:@"#"]) {
            continue;
        }
        NSDictionary *entry = LCUpdaterSourceEntryFromString(line);
        if (!entry) {
            NSString *owner = nil;
            NSString *repo = nil;
            if ([LCGitHubRepo parseInput:line owner:&owner repo:&repo]) {
                entry = LCUpdaterSourceEntryFromString(
                    [NSString stringWithFormat:@"%@/%@", owner, repo]);
            }
        }
        if (!entry && [line hasPrefix:@"/"]) {
            NSString *fileURL = [NSURL fileURLWithPath:line].absoluteString;
            if (fileURL.length) {
                entry = @{
                    LCUpdaterSourceEntryKindKey: LCUpdaterSourceEntryKindJSON,
                    LCUpdaterSourceEntryValueKey: fileURL,
                    LCUpdaterSourceEntryKeyKey:
                        [@"raw:" stringByAppendingString:fileURL],
                };
            }
        }
        if (!entry && ![line containsString:@"://"] &&
            [line containsString:@"."] && [line containsString:@"/"]) {
            entry = LCUpdaterSourceEntryFromString(
                [@"https://" stringByAppendingString:line]);
        }
        if (entry) {
            [entries addObject:entry];
        } else {
            invalid++;
        }
    }
    result.entries = entries;
    result.invalidCount = invalid;
    return result;
}

/// Add Source sheet: title + description, Manual/Pasteboard
/// segmented input, multiline text (one source per line), live
/// detection preview (count + list, duplicates against existing
/// sources and within the text), Add enabled only when at least
/// one new valid source is detected, and the recommended sources
/// below (tap / Add All, Added once configured; adding one stays
/// in the sheet and refreshes the preview dedupe). The sheet
/// scrolls so the recommended list fits the medium detent and the
/// keyboard. Encrypted JSON sources decode with the built-in keystream.
@implementation LCUpdaterAddSourceViewController {
    UIScrollView *_scrollView;
    UISegmentedControl *_segmented;
    UITextView *_textView;
    UILabel *_placeholder;
    UITextView *_previewView;
    UILabel *_errorLabel;
    LCUpdaterRecommendedSourcesView *_recommendedView;
    UIBarButtonItem *_addItem;
    NSString *_manualText;
    NSArray<NSDictionary *> *_newEntries;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Add Source");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Cancel") style:UIBarButtonItemStylePlain
                             target:self action:@selector(cancel)];
    _addItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Add")
                style:UIBarButtonItemStyleDone
               target:self action:@selector(confirm)];
    _addItem.enabled = NO;
    self.navigationItem.rightBarButtonItem = _addItem;


    _segmented = [[UISegmentedControl alloc] initWithItems:@[
        LCLocalized(@"Manual"), LCLocalized(@"Pasteboard")]];
    _segmented.selectedSegmentIndex = 0;
    [_segmented addTarget:self action:@selector(segmentChanged)
         forControlEvents:UIControlEventValueChanged];

    _textView = [[UITextView alloc] init];
    _textView.font = LCScaledFont(15, UIFontWeightRegular);
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _textView.autocorrectionType = UITextAutocorrectionTypeNo;
    _textView.keyboardType = UIKeyboardTypeURL;
    _textView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    _textView.layer.cornerRadius = 12;
    _textView.layer.cornerCurve = kCACornerCurveContinuous;
    _textView.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 8);
    _textView.delegate = self;
    _textView.accessibilityLabel = LCLocalized(@"JSON source or GitHub repository");
    _placeholder = [[UILabel alloc] init];
    _placeholder.text = LCLocalized(@"One source per line: https://example.com/apps.json or owner/repo");
    _placeholder.font = _textView.font;
    _placeholder.textColor = [UIColor placeholderTextColor];
    _placeholder.numberOfLines = 0;
    _placeholder.translatesAutoresizingMaskIntoConstraints = NO;
    [_textView addSubview:_placeholder];
    [NSLayoutConstraint activateConstraints:@[
        [_placeholder.leadingAnchor constraintEqualToAnchor:_textView.frameLayoutGuide.leadingAnchor constant:13],
        [_placeholder.topAnchor constraintEqualToAnchor:_textView.frameLayoutGuide.topAnchor constant:10],
        [_placeholder.trailingAnchor constraintLessThanOrEqualToAnchor:_textView.frameLayoutGuide.trailingAnchor constant:-13],
    ]];

    _previewView = [[UITextView alloc] init];
    _previewView.font = LCScaledFont(13, UIFontWeightRegular);
    _previewView.textColor = [UIColor secondaryLabelColor];
    _previewView.adjustsFontForContentSizeCategory = YES;
    _previewView.editable = NO;
    _previewView.backgroundColor = [UIColor clearColor];
    _previewView.textContainerInset = UIEdgeInsetsZero;
    _previewView.textContainer.lineFragmentPadding = 0;
    _errorLabel = [[UILabel alloc] init];
    _errorLabel.font = LCScaledFont(13, UIFontWeightRegular);
    _errorLabel.textColor = [UIColor systemRedColor];
    _errorLabel.numberOfLines = 0;
    _errorLabel.adjustsFontForContentSizeCategory = YES;
    _errorLabel.hidden = YES;

    _recommendedView = [[LCUpdaterRecommendedSourcesView alloc] init];
    __weak typeof(self) weakSelf = self;
    _recommendedView.onSourcesChanged = ^{
        // A recommended source just landed in the defaults, so a
        // manual entry for the same URL is now a duplicate.
        [weakSelf updatePreview];
    };

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _segmented, _textView, _previewView,
        _errorLabel, _recommendedView]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    // Scrolling keeps every section reachable at the medium detent
    // and with the keyboard up, instead of compressing the text /
    // preview views (which clipped the segmented control before).
    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:_scrollView];
    [_scrollView addSubview:stack];
    for (UIView *fixed in @[_segmented, _errorLabel]) {
        [fixed setContentHuggingPriority:UILayoutPriorityRequired
                                 forAxis:UILayoutConstraintAxisVertical];
        [fixed setContentCompressionResistancePriority:UILayoutPriorityRequired
                                              forAxis:UILayoutConstraintAxisVertical];
    }
    for (UIView *flexible in @[_textView, _previewView]) {
        [flexible setContentHuggingPriority:UILayoutPriorityDefaultLow
                                    forAxis:UILayoutConstraintAxisVertical];
        [flexible setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                 forAxis:UILayoutConstraintAxisVertical];
    }
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = _scrollView.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [_scrollView.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
        [stack.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor constant:-40],
        [_segmented.heightAnchor constraintGreaterThanOrEqualToConstant:36],
        [_textView.heightAnchor constraintGreaterThanOrEqualToConstant:56],
        [_textView.heightAnchor constraintLessThanOrEqualToConstant:120],
        [_previewView.heightAnchor constraintGreaterThanOrEqualToConstant:20],
        [_previewView.heightAnchor constraintLessThanOrEqualToConstant:88],
    ]];
    // Preferred heights inside the scroll view (the old fill
    // distribution no longer stretches them to the sheet height);
    // both stay within their previous min/max ranges.
    NSLayoutConstraint *textHeight =
        [_textView.heightAnchor constraintEqualToConstant:72];
    textHeight.priority = UILayoutPriorityDefaultHigh;
    textHeight.active = YES;
    NSLayoutConstraint *previewHeight =
        [_previewView.heightAnchor constraintEqualToConstant:40];
    previewHeight.priority = UILayoutPriorityDefaultHigh;
    previewHeight.active = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(keyboardWillChangeFrame:)
            name:UIKeyboardWillChangeFrameNotification object:nil];
    [self updatePreview];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_recommendedView refreshState];
}
/// Keep the whole stack scrollable above the keyboard instead of
/// letting it cover the preview / recommended sections.
- (void)keyboardWillChangeFrame:(NSNotification *)note {
    CGRect keyboardFrame =
        [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect scrollFrame = [_scrollView convertRect:_scrollView.bounds
                                           toView:nil];
    CGFloat overlap = MAX(0.0,
        CGRectGetMaxY(scrollFrame) - CGRectGetMinY(keyboardFrame));
    UIEdgeInsets insets = _scrollView.contentInset;
    insets.bottom = overlap;
    _scrollView.contentInset = insets;
    _scrollView.verticalScrollIndicatorInsets = insets;
}
- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)segmentChanged {
    _errorLabel.hidden = YES;
    if (_segmented.selectedSegmentIndex == 1) {
        _manualText = _textView.text;
        NSString *clipboard = [UIPasteboard generalPasteboard].string;
        _textView.text = clipboard ?: @"";
        if (![clipboard stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
            _errorLabel.text = LCLocalized(@"Clipboard is empty or has no text.");
            _errorLabel.hidden = NO;
        }
        [_textView resignFirstResponder];
    } else {
        _textView.text = _manualText ?: @"";
        [_textView becomeFirstResponder];
    }
    [self updatePreview];
}
- (void)textViewDidChange:(UITextView *)textView {
    if (_segmented.selectedSegmentIndex == 0) {
        _manualText = textView.text;
    }
    _errorLabel.hidden = YES;
    [self updatePreview];
}
- (void)updatePreview {
    _placeholder.hidden = _textView.text.length > 0;
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *configuredURLs = [NSMutableArray array];
    for (NSURL *url in [service jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [configuredURLs addObject:url.absoluteString];
        }
    }
    NSMutableSet<NSString *> *existingKeys =
        [LCUpdaterExistingJSONSourceKeys(configuredURLs) mutableCopy];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        NSString *key = LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindGitHub, repo.fullName);
        if (key.length) {
            [existingKeys addObject:key];
        }
    }
    LCUpdaterSourceListParseResult *parsed =
        LCUpdaterDetectSourcesInText(_textView.text ?: @"");
    LCUpdaterSourceListClassification *classified =
        LCUpdaterClassifySourceEntries(parsed.entries, existingKeys);
    _newEntries = classified.addedEntries;
    _addItem.enabled = _newEntries.count > 0;
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
        LCLocalizedFormat(@"%lu detected · %lu new · %lu duplicate · %lu invalid",
            (unsigned long)parsed.entries.count,
            (unsigned long)classified.addedEntries.count,
            (unsigned long)classified.duplicateCount,
            (unsigned long)parsed.invalidCount)];
    NSUInteger shown = MIN(_newEntries.count, (NSUInteger)20);
    for (NSUInteger i = 0; i < shown; i++) {
        NSDictionary *entry = _newEntries[i];
        BOOL github = [entry[LCUpdaterSourceEntryKindKey]
            isEqualToString:LCUpdaterSourceEntryKindGitHub];
        [lines addObject:[NSString stringWithFormat:@"%@ · %@",
            github ? @"GitHub" : @"JSON",
            entry[LCUpdaterSourceEntryValueKey]]];
    }
    if (_newEntries.count > shown) {
        [lines addObject:LCLocalizedFormat(@"More: %lu…",
            (unsigned long)(_newEntries.count - shown))];
    }
    _previewView.text = [lines componentsJoinedByString:@"\n"];
    _previewView.accessibilityLabel = _previewView.text;
}
- (void)confirm {
    if (_newEntries.count == 0) {
        return;
    }
    NSUInteger added = 0;
    NSMutableArray<NSString *> *errors = [NSMutableArray array];
    for (NSDictionary *entry in _newEntries) {
        NSError *error = nil;
        if ([entry[LCUpdaterSourceEntryKindKey]
                isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
            error = [[LCUpdaterService sharedService]
                addGitHubRepoFromInput:entry[LCUpdaterSourceEntryValueKey]];
        } else {
            error = [[LCUpdaterService sharedService]
                addJSONSourceURLString:entry[LCUpdaterSourceEntryValueKey]];
        }
        if (error) {
            [errors addObject:LCUpdaterLocalizedErrorMessage(error) ?: @""];
        } else {
            added++;
        }
    }
    if (added > 0) {
        LCUpdaterNotifyHaptic(errors.count == 0);
        [self dismissViewControllerAnimated:YES completion:^{
            LCUpdaterRefreshAfterSourceChange();
        }];
        return;
    }
    _errorLabel.text = errors.firstObject.length
        ? errors.firstObject : LCLocalized(@"Unable to Add");
    _errorLabel.hidden = NO;
    LCUpdaterNotifyHaptic(NO);
    [self updatePreview];
}
@end

static void LCUpdaterPresentAddSource(UIViewController *host) {
    if (!host) {
        return;
    }
    LCUpdaterAddSourceViewController *page =
        [[LCUpdaterAddSourceViewController alloc] init];
    UINavigationController *nav =
        [[UINavigationController alloc] initWithRootViewController:page];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        sheet.detents = @[UISheetPresentationControllerDetent.largeDetent,
                          UISheetPresentationControllerDetent.mediumDetent];
        sheet.prefersGrabberVisible = YES;
    }
    [host presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Source list clipboard import / export

static void LCUpdaterShowSourceListAlert(UIViewController *host,
                                         NSString *title,
                                         NSString *message,
                                         BOOL success) {
    if (!host) {
        return;
    }
    LCUpdaterNotifyHaptic(success);
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
        style:UIAlertActionStyleDefault handler:nil]];
    [host presentViewController:alert animated:YES completion:nil];
}

/// Export is clipboard-only: a JSON array of the JSON source URLs
/// followed by owner/repo strings, copied as configured.
static void LCUpdaterCopySourceListToClipboard(UIViewController *host) {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    for (NSURL *url in [service jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [urls addObject:url.absoluteString];
        }
    }
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        [repos addObject:repo.fullName];
    }
    NSUInteger total = urls.count + repos.count;
    if (total == 0) {
        LCUpdaterShowSourceListAlert(host, LCLocalized(@"Copy Sources"),
            LCLocalized(@"No sources to copy."), NO);
        return;
    }
    [UIPasteboard generalPasteboard].string =
        LCUpdaterSourceListExportText(urls, repos);
    LCUpdaterShowSourceListAlert(host, LCLocalized(@"Copied"),
        [NSString stringWithFormat:@"%@\n%@",
            LCLocalizedFormat(@"Sources copied: %lu", (unsigned long)total),
            LCLocalized(@"Source URLs are copied as configured.")],
        YES);
}

/// Import is clipboard-only: parse (JSON array/objects or plain
/// lines), validate http/https / owner-repo, dedupe against existing
/// sources and within the import, preview counts, confirm, then add.
static void LCUpdaterImportSourcesFromClipboard(UIViewController *host) {
    if (!host) {
        return;
    }
    NSString *text = [UIPasteboard generalPasteboard].string;
    if (![text stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
        LCUpdaterShowSourceListAlert(host,
            LCLocalized(@"Import Sources"),
            LCLocalized(@"Clipboard is empty or has no text."), NO);
        return;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *configuredURLs = [NSMutableArray array];
    for (NSURL *url in [service jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [configuredURLs addObject:url.absoluteString];
        }
    }
    NSMutableSet<NSString *> *existingKeys =
        [LCUpdaterExistingJSONSourceKeys(configuredURLs) mutableCopy];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        NSString *key = LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindGitHub, repo.fullName);
        if (key.length) {
            [existingKeys addObject:key];
        }
    }
    LCUpdaterSourceListParseResult *parsed =
        LCUpdaterParseSourceListText(text);
    LCUpdaterSourceListClassification *classified =
        LCUpdaterClassifySourceEntries(parsed.entries, existingKeys);
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObjects:
        LCLocalizedFormat(@"New sources: %lu",
            (unsigned long)classified.addedEntries.count),
        LCLocalizedFormat(@"Duplicate sources: %lu",
            (unsigned long)classified.duplicateCount),
        LCLocalizedFormat(@"Invalid entries: %lu",
            (unsigned long)parsed.invalidCount),
        nil];
    NSUInteger previewCount = MIN(classified.addedEntries.count, (NSUInteger)5);
    for (NSUInteger i = 0; i < previewCount; i++) {
        [lines addObject:classified.addedEntries[i]
            [LCUpdaterSourceEntryValueKey]];
    }
    if (classified.addedEntries.count > previewCount) {
        [lines addObject:LCLocalizedFormat(@"More: %lu…",
            (unsigned long)(classified.addedEntries.count - previewCount))];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Import Sources from Clipboard?")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak UIViewController *weakHost = host;
    NSArray *addedEntries = classified.addedEntries;
    UIAlertAction *confirm = [UIAlertAction
        actionWithTitle:LCLocalized(@"Add")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        UIViewController *controller = weakHost;
        NSUInteger added = 0;
        for (NSDictionary *entry in addedEntries) {
            NSError *error = nil;
            if ([entry[LCUpdaterSourceEntryKindKey]
                    isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
                error = [[LCUpdaterService sharedService]
                    addGitHubRepoFromInput:
                        entry[LCUpdaterSourceEntryValueKey]];
            } else {
                error = [[LCUpdaterService sharedService]
                    addJSONSourceURLString:
                        entry[LCUpdaterSourceEntryValueKey]];
            }
            if (!error) {
                added++;
            }
        }
        if (added > 0) {
            LCUpdaterRefreshAfterSourceChange();
        }
        LCUpdaterShowSourceListAlert(controller,
            LCLocalized(@"Import Sources"),
            LCLocalizedFormat(@"Sources added: %lu", (unsigned long)added),
            added > 0);
    }];
    confirm.enabled = classified.addedEntries.count > 0;
    [alert addAction:confirm];
    alert.preferredAction = confirm.enabled ? confirm : nil;
    [host presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Token


#pragma mark - Plugin self-update helpers

/// Joins two complete localized sentences. English needs the separating
/// space after the first full stop; Chinese does not want one.
static NSString *LCUpdaterJoinSentences(NSString *first, NSString *second) {
    if (!first.length) {
        return second ?: @"";
    }
    if (!second.length) {
        return first;
    }
    return [first stringByAppendingFormat:@"%@%@", LCUpdaterUsesEnglish() ? @" " : @"", second];
}

/// Returns YES only when the prompt was actually presented, so callers can
/// avoid marking a one-per-session prompt as consumed when the host is busy.
static BOOL LCUpdaterShowRestartPrompt(UIViewController *host, NSString *message) {
    // Queued-or-shown dedupe: completions after a cancelled waiting
    // card can land while another modal/alert is up. PresentResult
    // waits for a free host instead of dropping the prompt (the old
    // host-busy return lost it); a second prompt while one is
    // queued/shown is the same restart notice, so report success.
    static BOOL restartPromptQueuedOrShown = NO;
    static BOOL restartPromptQueued = NO;
    // Weak holder for the shown alert (a static __weak is not
    // allowed under ARC; the hash table zeroes on dealloc).
    static NSHashTable<UIAlertController *> *restartPromptAlerts;
    if (!restartPromptAlerts) {
        restartPromptAlerts = [NSHashTable weakObjectsHashTable];
    }
    if (restartPromptQueuedOrShown && !restartPromptQueued &&
        !restartPromptAlerts.anyObject.presentingViewController) {
        // Shown once and dismissed without an action handler
        // running (host torn down): do not let the flag poison
        // every later restart prompt for the rest of the process.
        restartPromptQueuedOrShown = NO;
    }
    if (restartPromptQueuedOrShown) {
        return YES;
    }
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter) {
        return NO;
    }
    restartPromptQueuedOrShown = YES;
    restartPromptQueued = YES;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Restart Required")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Later") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        restartPromptQueuedOrShown = NO;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Restart Now") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        restartPromptQueuedOrShown = NO;
        NSError *error = nil;
        if (![[LCUpdaterSelfUpdate sharedUpdater] restartLiveContainer:&error]) {
            UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
            UIAlertController *fail = [UIAlertController alertControllerWithTitle:LCLocalized(@"Automatic Restart Failed")
                                                                         message:LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Remove LiveContainer from the app switcher, then open it again.")
                                                                  preferredStyle:UIAlertControllerStyleAlert];
            [fail addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(top, fail);
        }
    }]];
    [restartPromptAlerts removeAllObjects];
    [restartPromptAlerts addObject:alert];
    LCUpdaterPresentResultWithHandlers(presenter, alert, ^{
        restartPromptQueued = NO;
    }, ^{
        // Dropped after the full queue window: clear the dedupe
        // flag so the next completion can prompt again.
        restartPromptQueued = NO;
        restartPromptQueuedOrShown = NO;
        [restartPromptAlerts removeAllObjects];
    });
    return YES;
}

static void LCUpdaterStartPluginInstall(UIViewController *host,
                                        LCUpdaterSelfUpdateInfo *info) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter) {
        return;
    }
    // Same ring download card as app downloads (manual progress
    // mode; no pause — the install cannot be paused, Cancel only
    // dismisses the card while the work finishes).
    LCUpdaterDownloadProgressViewController *card =
        [[LCUpdaterDownloadProgressViewController alloc] init];
    card.manualTitle = @"LCAppUpdater";
    card.manualVersion = info.version;
    if (!LCUpdaterBeginWaitingOperation(LCUpdaterFolderGuardKey(nil), card)) {
        UIAlertController *busy = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Operation Failed")
                             message:LCLocalized(@"Another operation is in progress. Please try again later.")
                      preferredStyle:UIAlertControllerStyleAlert];
        [busy addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                 style:UIAlertActionStyleDefault
                                               handler:nil]];
        LCUpdaterPresentResult(presenter, busy);
        return;
    }
    __weak LCUpdaterDownloadProgressViewController *weakCard = card;
    LCUpdaterPresentDownloadProgressAttempt(presenter, card, 0);
    [[LCUpdaterSelfUpdate sharedUpdater] installInfo:info
        progress:^(int64_t received, int64_t expected) {
        LCUpdaterDownloadProgressViewController *progressCard = weakCard;
        if (!progressCard) { return; }
        NSString *status = (expected > 0 && received >= expected)
            ? LCLocalized(@"Verifying and signing…") : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            [progressCard updateManualReceived:received
                                      expected:expected
                                        status:status];
        });
    } completion:^(BOOL success, NSString *message, BOOL needsRestart) {
        [card markFinished];
        LCUpdaterDismissWaitingAlert(card, ^{
            UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
            if (success && needsRestart) {
                if (!LCUpdaterShowRestartPrompt(top, message)) {
                    LCUpdaterLog(@"Restart prompt not shown (host busy) after plugin self-update: %@", message);
                }
                return;
            }
            UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? LCLocalized(@"Update Complete") : LCLocalized(@"Update Failed")
                                                                            message:message
                                                                     preferredStyle:UIAlertControllerStyleAlert];
            [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(top, result);
        });
    }];
}

static void LCUpdaterPresentPluginUpdate(UIViewController *host) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    LCUpdaterSelfUpdateInfo *latest = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!presenter || !latest.isNewer) {
        return;
    }
    // Capture the shown offer field-by-field: confirming installs
    // exactly this, even if a background check replaces latestInfo
    // while the sheet is up.
    LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
    info.version = latest.version;
    info.tagName = latest.tagName;
    info.notes = latest.notes;
    info.browserDownloadURL = latest.browserDownloadURL;
    info.apiAssetURL = latest.apiAssetURL;
    info.size = latest.size;
    info.isNewer = latest.isNewer;
    info.isPrerelease = latest.isPrerelease;
    info.assetSHA256 = latest.assetSHA256;
    // Same confirm sheet as app/tweak updates (Hui 2026-12-17: every
    // update prompt uses the new sheet, plugin self-update included).
    // Notes render in the sheet's scrollable card; only when the
    // excerpt cap truncates them does a footnote point at the full
    // text (Settings "查看完整更新说明"). Cancel/swipe-down just
    // closes; onConfirm fires after dismissal so the install wait
    // alert can present from the host.
    BOOL notesTruncated = NO;
    if (info.notes.length) {
        (void)LCUpdaterBoundedTextPrefix(info.notes, 8192, 2000, @"…", &notesTruncated);
    }
    LCUpdaterConfirmInstallViewController *sheet =
        [[LCUpdaterConfirmInstallViewController alloc] init];
    sheet.appName = @"LCAppUpdater";
    sheet.subtitle = LCLocalized(@"LCAppUpdater Update Available");
    sheet.fromVersion = LCUpdaterVersion;
    sheet.toVersion = info.version.length ? info.version : @"?";
    sheet.metaLine = info.size
        ? LCLocalizedFormat(@"Size: %@", LCFormatSize(info.size)) : nil;
    sheet.notesText = LCUpdaterConfirmNotesText(info.notes)
        ?: LCUpdaterConfirmNotesText(LCLocalized(@"This release did not include update notes."));
    sheet.notesRawText = info.notes;
    sheet.footnote = notesTruncated
        ? LCLocalized(@"Notes truncated; see Settings for the full text.") : nil;
    sheet.confirmTitle = LCLocalized(@"Update Now");
    sheet.placeholderSymbol = @"arrow.down.app";
    sheet.onConfirm = ^{
        LCUpdaterStartPluginInstall(presenter, info);
    };
    LCUpdaterPresentConfirmSheet(presenter, sheet);
}

static UIView *LCUpdaterMakeSelfUpdateBanner(UIViewController *host, CGFloat width) {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!info.isNewer) {
        return nil;
    }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.adjustsFontForContentSizeCategory = YES;
    title.text = LCLocalized(@"LCAppUpdater Update Available");
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.adjustsFontForContentSizeCategory = YES;
    version.attributedText = LCVersionTransitionText(LCUpdaterVersion, info.version, YES);
    UIButton *update = LCMakePillButton(LCLocalized(@"Update"), LCPillStylePrimary);
    [update addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        LCUpdaterPresentPluginUpdate(host);
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:icon];
    [card addSubview:title];
    [card addSubview:version];
    [card addSubview:update];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:kAppIconSize],
        [icon.heightAnchor constraintEqualToConstant:kAppIconSize],
        [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [title.trailingAnchor constraintEqualToAnchor:update.leadingAnchor constant:-kTextButtonGap],
        [version.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [version.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [version.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:5],
        [version.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [update.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [update.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-8]
    ]];
    return wrap;
}

/// Config backup whitelist (1.5.1): this plugin's own user configuration
/// only, with the expected class for each key. The GitHub token is NEVER
/// in this list — a credential must never land in an exported file.
/// Transient state is excluded too: the pending install queue, the
/// reopen-hint flag, the legacy floating-button flag, the fixed self-update
/// repo (its setter is a no-op in 1.5.1), and the tweak original-payload
/// hashes. Note the JSON sources live under LCAltStoreSourceURLs (not
/// LCAppUpdater-prefixed) — included here by constant because it is the
/// software-sources list.
static NSDictionary<NSString *, Class> *LCConfigBackupWhitelist(void) {
    static NSDictionary<NSString *, Class> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            LCUpdaterJSONSourceDefaultsKey: [NSArray class],
            LCUpdaterGitHubReposDefaultsKey: [NSArray class],
            LCUpdaterTweakSourcesDefaultsKey: [NSDictionary class],
            LCUpdaterAppBindingsDefaultsKey: [NSDictionary class],
            LCUpdaterIgnoredAppsDefaultsKey: [NSDictionary class],
            // Legacy per-version ignores: accepted on restore so
            // old backups migrate to per-app ignores on read.
            LCUpdaterLegacyIgnoredVersionsDefaultsKey: [NSDictionary class],
            // 1.5.9: the GitHub account name is a public username, not a
            // credential, so it may be backed up. The token stays out.
            LCUpdaterGitHubAccountDefaultsKey: [NSString class],
            LCUpdaterLanguageDefaultsKey: [NSString class],
            // Disabled-source list is a preference; the device UDID
            // and unlocked-source marks are device state, excluded.
            @"LCAppUpdaterDisabledSources": [NSArray class],
            LCUpdaterSourceRefreshIntervalDefaultsKey: [NSNumber class],
            LCUpdaterAutoCheckIntervalDefaultsKey: [NSNumber class],
            // 1.5.17: per-app archive keep count (NSNumber, 0-3).
            LCUpdaterAppArchiveKeepCountDefaultsKey: [NSNumber class],
            LCUpdaterFloatingPageModeDefaultsKey: [NSString class],
            // 1.5.20: browse-page layout and sort preferences.
            LCUpdaterBrowseLayoutDefaultsKey: [NSString class],
            LCUpdaterBrowseSortDefaultsKey: [NSString class],
            LCUpdaterBetaChannelDefaultsKey: [NSNumber class],
            // Update-notification toggle (default off). Its dedupe
            // fingerprint is transient state and stays out, as does
            // the GitHub token above.
            LCUpdaterNotifyUpdatesDefaultsKey: [NSNumber class],
            // Translation provider/base/model are preferences; the
            // API key itself is a credential and stays out, as do
            // the per-provider key origin binding and authoritative
            // store marker — restoring a base URL must never
            // redirect a stored key (the key only reads back when
            // scheme/host/port/path all match the origin it was
            // entered for, so a same-host https->http downgrade in
            // a restored backup cannot receive it).
            @"LCAppUpdaterTranslationProvider": [NSString class],
            @"LCAppUpdaterTranslationBaseURL": [NSString class],
            @"LCAppUpdaterTranslationModel.openai": [NSString class],
            @"LCAppUpdaterTranslationModel.deepseek": [NSString class],
            @"LCAppUpdaterTranslationModel.qwen": [NSString class],
            @"LCAppUpdaterTranslationModel.custom": [NSString class],
            kPillSideKey: [NSNumber class],
            kPillYKey: [NSNumber class],
        };
    });
    return map;
}

/// 1.5.16: diagnostics log viewer (Livebox idea). Read-only text view
/// over Caches/LCAppUpdater.log; share exports the file, "清空" truncates
/// it. The log itself redacts the GitHub token and the home path.
@interface LCUpdaterLogViewController : UIViewController
@end

@implementation LCUpdaterLogViewController {
    UITextView *_textView;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Log");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _textView = [[UITextView alloc] init];
    _textView.editable = NO;
    _textView.selectable = YES;
    _textView.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular]];
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.textColor = [UIColor labelColor];
    _textView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    _textView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_textView];
    [NSLayoutConstraint activateConstraints:@[
        [_textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_textView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [_textView.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [_textView.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor]
    ]];
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Clear") style:UIBarButtonItemStylePlain target:self action:@selector(confirmClearLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(shareLog)]
    ];
    [self reloadLog];
}
- (void)reloadLog {
    NSString *text = LCUpdaterLogContents();
    _textView.text = text.length ? text : LCLocalized(@"The log is empty.");
}
- (void)shareLog {
    NSURL *url = LCUpdaterLogFileURL();
    if (!url || ![[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Log Empty")
                                                                       message:LCLocalized(@"There is no log to export yet.")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.lastObject;
    [self presentViewController:share animated:YES completion:nil];
}
- (void)confirmClearLog {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear Log")
                                                                   message:LCLocalized(@"Are you sure you want to clear the log? This cannot be undone.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Clear") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterLogClear();
        [weakSelf reloadLog];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

@implementation LCUpdaterChoiceViewController {
    NSString *_footer;
    NSArray<NSString *> *_options;
    NSInteger _selectedIndex;
    void (^_onSelect)(NSInteger index);
}

- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = title;
        _footer = [footer copy];
        _options = [options copy];
        _selectedIndex = selectedIndex;
        _onSelect = [onSelect copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Self-sizing rows: GitHub search candidates carry a second
    // score/reason line that a fixed 44pt row would clip.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 44;
    [self applyCancelButton];
}
- (void)setShowsCancelButton:(BOOL)showsCancelButton {
    _showsCancelButton = showsCancelButton;
    if (self.isViewLoaded) {
        [self applyCancelButton];
    }
}
- (void)applyCancelButton {
    self.navigationItem.leftBarButtonItem = _showsCancelButton
        ? [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Cancel")
                                                        style:UIBarButtonItemStylePlain
                                                        target:self
                                                        action:@selector(cancelTapped)]
        : nil;
}
- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)resetSelection {
    _selectedIndex = -1;
    if (self.isViewLoaded) {
        [self.tableView reloadData];
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_options.count;
}
// Automatic height, stated explicitly: with only the table-level
// rowHeight set, a reused default cell whose label gained a second
// line (GitHub candidate score line) kept its cached 44pt height
// and clipped. The delegate pair forces per-row self-sizing.
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return UITableViewAutomaticDimension;
}
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return 44;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _footer;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuseID = @"LCUpdaterChoiceCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseID];
    }
    cell.textLabel.text = _options[(NSUInteger)indexPath.row];
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.lineBreakMode = NSLineBreakByWordWrapping;
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    [cell.textLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisVertical];
    BOOL selected = indexPath.row == _selectedIndex;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityTraits = selected
        ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
        : UIAccessibilityTraitButton;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == _selectedIndex) {
        return;
    }
    NSInteger previousIndex = _selectedIndex;
    _selectedIndex = indexPath.row;
    LCUpdaterLightHaptic();
    // Reload only the two checkmark rows: a full reloadData
    // recalculates every automatic height and jumps the scroll
    // position on long choice lists.
    NSMutableArray<NSIndexPath *> *rows =
        [NSMutableArray arrayWithObject:indexPath];
    if (previousIndex >= 0 && previousIndex != indexPath.row &&
        previousIndex < (NSInteger)_options.count) {
        [rows addObject:[NSIndexPath indexPathForRow:previousIndex
                                           inSection:indexPath.section]];
    }
    [UIView performWithoutAnimation:^{
        [tableView reloadRowsAtIndexPaths:rows
                         withRowAnimation:UITableViewRowAnimationNone];
    }];
    if (_onSelect) {
        _onSelect(indexPath.row);
    }
}

@end

#pragma mark - Translation settings

@implementation LCUpdaterTranslationSettingsViewController {
    BOOL _fetchingModels;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Translation");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 4 : 1;
}

- (NSString *)providerDisplayName:(NSString *)provider {
    if ([provider isEqualToString:@"deepseek"]) { return @"DeepSeek"; }
    if ([provider isEqualToString:@"qwen"]) { return LCLocalized(@"Qwen"); }
    if ([provider isEqualToString:@"openai"]) { return @"OpenAI"; }
    return LCLocalized(@"Custom");
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tr"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:@"tr"];
    }
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.section == 1) {
        cell.textLabel.text = LCLocalized(@"Clear Translation Cache");
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else if (indexPath.row == 0) {
        cell.textLabel.text = LCLocalized(@"Provider");
        cell.detailTextLabel.text =
            [self providerDisplayName:LCUpdaterTranslationProvider()];
    } else if (indexPath.row == 1) {
        cell.textLabel.text = @"API Key";
        cell.detailTextLabel.text = LCUpdaterTranslationAPIKeyRead()
            ? LCLocalized(@"Saved") : LCLocalized(@"Not configured");
    } else if (indexPath.row == 2) {
        cell.textLabel.text = LCLocalized(@"API Base URL");
        cell.detailTextLabel.text = LCUpdaterTranslationBaseURL()
            ?: LCLocalized(@"Not configured");
    } else {
        cell.textLabel.text = LCLocalized(@"Model");
        cell.detailTextLabel.text = _fetchingModels
            ? LCLocalized(@"Loading Models…")
            : (LCUpdaterTranslationModel()
                   ?: LCLocalized(@"Not configured"));
        cell.selectionStyle = _fetchingModels
            ? UITableViewCellSelectionStyleNone
            : UITableViewCellSelectionStyleDefault;
    }
    return cell;
}

- (void)editTextWithTitle:(NSString *)title
                    value:(NSString *)value
                   secure:(BOOL)secure
                     save:(void (^)(NSString *))save {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = value;
        field.secureTextEntry = secure;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.keyboardType = secure ? UIKeyboardTypeASCIICapable
                                    : UIKeyboardTypeURL;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        save(alert.textFields.firstObject.text ?: @"");
        [weakSelf.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// Fetch /models with the saved key and let the user pick; falls
/// back to manual entry when the list cannot be loaded.
- (void)pickModel {
    if (_fetchingModels) {
        return;
    }
    if (!LCUpdaterTranslationAPIKeyRead()) {
        // Tapping Model must not open the API Key dialog: without a
        // key the model list cannot be fetched, so offer manual
        // entry (model can be set first) or setting the key.
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Model")
                             message:LCLocalized(@"Set an API key to load the model list, or enter a model name manually.")
                      preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Enter Manually")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            [weakSelf editModelManually];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Set API Key")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            [weakSelf editAPIKey];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Cancel")
                      style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    _fetchingModels = YES;
    [self.tableView reloadData];
    NSString *providerAtStart = LCUpdaterTranslationProvider();
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslationFetchModels(^(NSArray<NSString *> *models,
                                      NSString *error) {
        LCUpdaterTranslationSettingsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_fetchingModels = NO;
        [controller.tableView reloadData];
        if (![LCUpdaterTranslationProvider() isEqualToString:providerAtStart]) {
            // Provider switched while fetching: these models belong
            // to the previous provider; never save one as the new
            // provider's model.
            return;
        }
        if (!models.count) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Could Not Load Models")
                                 message:error
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Enter Manually")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                [controller editModelManually];
            }]];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                          style:UIAlertActionStyleCancel handler:nil]];
            [controller presentViewController:alert animated:YES completion:nil];
            return;
        }
        NSMutableArray<NSString *> *options = [models mutableCopy];
        [options addObject:LCLocalized(@"Custom…")];
        LCUpdaterPushChoice(controller, LCLocalized(@"Model"), options,
            ^(NSInteger index) {
            if (index < (NSInteger)models.count) {
                LCUpdaterTranslationSetModel(models[(NSUInteger)index]);
                [controller.tableView reloadData];
            } else {
                [controller editModelManually];
            }
        });
    });
}

- (void)editModelManually {
    [self editTextWithTitle:LCLocalized(@"Model")
                      value:LCUpdaterTranslationModel()
                     secure:NO
                       save:^(NSString *value) {
        LCUpdaterTranslationSetModel(value);
    }];
}

- (void)editBaseURLWithCompletion:(void (^)(void))completion {
    __weak typeof(self) weakSelf = self;
    [self editTextWithTitle:LCLocalized(@"API Base URL")
                      value:LCUpdaterTranslationBaseURL()
                     secure:NO
                       save:^(NSString *value) {
        LCUpdaterTranslationSetBaseURL(value);
        if (completion && LCUpdaterTranslationBaseURL()) {
            // Next alert after this one dismisses.
            dispatch_async(dispatch_get_main_queue(), ^{
                (void)weakSelf;
                completion();
            });
        }
    }];
}

- (void)editAPIKey {
    if (!LCUpdaterTranslationBaseURL()) {
        // Custom provider with no base URL yet: the key binds to
        // the host it is entered for, so set the base first —
        // entering a key now would have nowhere safe to send it.
        __weak typeof(self) weakSelf = self;
        [self editBaseURLWithCompletion:^{
            [weakSelf editAPIKey];
        }];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self editTextWithTitle:@"API Key"
                      value:LCUpdaterTranslationAPIKeyRead()
                     secure:YES
                       save:^(NSString *value) {
        NSString *trimmed = [value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        // Empty Save must not delete a stored key that only looks
        // absent because its bound origin no longer matches; only
        // a deliberately cleared readable key is a clear.
        if (trimmed.length || LCUpdaterTranslationAPIKeyRead()) {
            LCUpdaterTranslationAPIKeyWrite(value);
        }
        // Key entered: fetch the model list right away so the user
        // picks a model the key can actually use.
        if (trimmed.length) {
            [weakSelf pickModel];
        }
    }];
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        LCUpdaterTranslationClearCache();
        LCUpdaterLightHaptic();
        return;
    }
    if (indexPath.row == 0) {
        NSArray<NSString *> *providers = @[@"deepseek", @"openai", @"qwen", @"custom"];
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (NSString *provider in providers) {
            [names addObject:[self providerDisplayName:provider]];
        }
        __weak typeof(self) weakSelf = self;
        LCUpdaterPushChoice(self, LCLocalized(@"Provider"), names,
            ^(NSInteger index) {
            LCUpdaterTranslationSetProvider(providers[(NSUInteger)index]);
            [weakSelf.tableView reloadData];
        });
        return;
    }
    if (indexPath.row == 1) {
        [self editAPIKey];
        return;
    }
    if (indexPath.row == 2) {
        [self editBaseURLWithCompletion:nil];
        return;
    }
    [self pickModel];
}

@end

@implementation LCUpdaterTokenViewController {
    NSString *_statusMessage;
    BOOL _checkingUpdate;
    BOOL _lastCheckFailed;
    // Last GitHub verify result (in-memory only; the token itself is
    // Keychain-backed via LCUpdaterTokenStore, UserDefaults fallback).
    NSString *_githubVerifyMessage;
    NSString *_rateLimitText;
    BOOL _verifyingGitHub;
    // Config backup/restore (1.5.1): which document picker is showing —
    // 1 = exporting a backup, 2 = importing one. Distinguishes the two
    // flows in the shared UIDocumentPickerDelegate callbacks below.
    NSInteger _configBackupMode;
    // Update Alerts authorization as last read from the system, so
    // the toggle reflects it instead of diverging (config restore
    // ON-but-unauthorized, permission revoked in Settings).
    BOOL _notifyAuthorizationKnown;
    BOOL _notifyAuthorized;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Settings");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    // 1.3.0: no Save button. Settings save instantly, so closing with X
    // can never silently lose an edit.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 6;
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsSummaryChanged) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshHeaderCard];
    [self.tableView reloadData];
    [self refreshNotifyAuthorization];
}
- (void)refreshNotifyAuthorization {
    __weak typeof(self) weakSelf = self;
    LCUpdaterUpdateNotificationAuthorization(
        ^(BOOL authorized, BOOL determined) {
        (void)determined;
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller ||
            (controller->_notifyAuthorizationKnown &&
             controller->_notifyAuthorized == authorized)) {
            return;
        }
        controller->_notifyAuthorizationKnown = YES;
        controller->_notifyAuthorized = authorized;
        if (controller.isViewLoaded &&
            [controller.tableView numberOfSections] > 7) {
            [controller.tableView reloadRowsAtIndexPaths:
                @[[NSIndexPath indexPathForRow:0 inSection:7]]
                withRowAnimation:UITableViewRowAnimationNone];
        }
    });
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeaderCard];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)selfUpdateChanged {
    [self refreshHeaderCard];
    [self.tableView reloadData];
}
- (void)downloadsSummaryChanged {
    if (!self.isViewLoaded) { return; }
    NSIndexPath *path = [NSIndexPath indexPathForRow:0 inSection:2];
    if (path.section < [self.tableView numberOfSections] &&
        path.row < [self.tableView numberOfRowsInSection:path.section]) {
        [self.tableView reloadRowsAtIndexPaths:@[path]
                              withRowAnimation:UITableViewRowAnimationNone];
    }
}

/// Header card (1.5.0): icon tile + name + version + update state in one
/// glance, with the Update pill laid out inside the card by Auto Layout.
/// The old design put the pill in a table cell's accessoryView — an
/// Auto Layout button there is laid out at the cell's left edge and
/// overlaps the title. Never use an Auto Layout view as accessoryView.
- (void)refreshHeaderCard {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = [self makeHeaderCardWithWidth:width];
    LCSizeTableHeader(self.tableView, header);
}

- (UIView *)makeHeaderCardWithWidth:(CGFloat)width {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 20;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:26 weight:UIImageSymbolWeightSemibold];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    icon.layer.cornerRadius = 14;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *name = [[UILabel alloc] init];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.font = LCScaledFont(20, UIFontWeightBold);
    name.textColor = [UIColor labelColor];
    name.adjustsFontForContentSizeCategory = YES;
    name.text = @"LCAppUpdater";
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.textColor = [UIColor secondaryLabelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.text = LCLocalizedFormat(@"Version %@", LCUpdaterVersion);
    UILabel *state = [[UILabel alloc] init];
    state.translatesAutoresizingMaskIntoConstraints = NO;
    state.font = LCScaledFont(13, UIFontWeightRegular);
    state.adjustsFontForContentSizeCategory = YES;
    state.numberOfLines = 1;
    if (_checkingUpdate) {
        state.text = LCLocalized(@"Checking for Updates…");
        state.textColor = [UIColor secondaryLabelColor];
    } else if (info.isNewer) {
        state.text = info.isPrerelease
            ? LCLocalizedFormat(@"Beta %@ available", info.version)
            : LCLocalizedFormat(@"Version %@ Available", info.version);
        state.textColor = [UIColor systemBlueColor];
    } else if (_lastCheckFailed) {
        state.text = LCLocalized(@"Update Check Failed");
        state.textColor = [UIColor systemRedColor];
    } else {
        state.text = LCLocalizedFormat(@"Up to date: %@", LCUpdaterVersion);
        state.textColor = [UIColor systemGreenColor];
    }
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, version, state]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2.0;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:56],
        [icon.heightAnchor constraintEqualToConstant:56],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-8]
    ]];
    if (info.isNewer && !_checkingUpdate) {
        UIButton *update = LCMakePillButton(LCLocalized(@"Update"), LCPillStylePrimary);
        [update addTarget:self action:@selector(installPluginUpdate) forControlEvents:UIControlEventTouchUpInside];
        update.accessibilityLabel = LCLocalizedFormat(@"Update to %@", info.version ?: @"");
        [card addSubview:update];
        [constraints addObjectsFromArray:@[
            [update.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
            [update.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [text.trailingAnchor constraintEqualToAnchor:update.leadingAnchor constant:-kTextButtonGap]
        ]];
    } else {
        [constraints addObject:[text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
/// Display sections (logical grouping, clean inset grouped):
/// 0 Update Checks (interval / alerts / ignored), 1 Sources,
/// 2 Downloads, 3 Interface, 4 LCAppUpdater, 5 GitHub, 6 Data.
/// Row rendering/selection key off original logical section numbers
/// via settingsLogicalIndexPath:.
- (NSIndexPath *)settingsLogicalIndexPath:(NSIndexPath *)display {
    NSInteger section = display.section, row = display.row;
    switch (section) {
        case 0: { NSInteger logical[] = {9, 7, 8}; section = logical[MIN(row, 2)]; row = 0; break; }
        case 1: section = 0; break;
        case 2: section = 3; break;
        case 3: { NSInteger logical[] = {4, 10, 11}; section = logical[MIN(row, 2)]; row = 0; break; }
        case 4: section = 1; break;
        case 5: section = 2; break;
        default: if (row < 2) { section = 5; } else { section = 6; row = 0; } break;
    }
    return [NSIndexPath indexPathForRow:row inSection:section];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 7; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 3;
        case 1: return 4;
        case 2: return 2;
        case 3: return 3;
        case 4: {
            LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
            return ((info.isNewer && info.notes.length) ? 2 : 1) + 1;
        }
        case 5: return 6;
        default: return 3;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return LCLocalized(@"Update Checks");
        case 1: return LCLocalized(@"Sources");
        case 2: return LCLocalized(@"Downloads");
        case 3: return LCLocalized(@"Interface");
        case 4: return @"LCAppUpdater";
        case 5: return @"GitHub";
        default: return LCLocalized(@"Data");
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 5 && _rateLimitText.length) return _rateLimitText;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return UITableViewAutomaticDimension;
}
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForHeaderInSection:(NSInteger)section {
    return 28;
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self tableView:tableView titleForFooterInSection:section].length ? UITableViewAutomaticDimension : 8;
}
- (void)styleSettingsCell:(UITableViewCell *)cell {
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.image = nil; // callers that want an icon set it below
}
/// Leading SF Symbol for a Settings row (1.5.0), same 16pt pattern as
/// the tab cells. Call after styleSettingsCell:.
- (void)setSettingsRowIcon:(UITableViewCell *)cell symbol:(NSString *)symbol tint:(UIColor *)tint {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium];
    cell.imageView.image = [UIImage systemImageNamed:symbol withConfiguration:config];
    cell.imageView.contentMode = UIViewContentModeCenter;
    cell.imageView.tintColor = tint ?: [UIColor systemBlueColor];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)displayIndexPath {
    NSIndexPath *indexPath = [self settingsLogicalIndexPath:displayIndexPath];
    if (indexPath.section == 0 && indexPath.row == 1) {
        // 1.5.16 (item 9): how long a source's cache counts as fresh
        // before it is re-fetched. One row, four choices.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"refreshinterval"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"refreshinterval"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"clock.arrow.2.circlepath" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Refresh Interval");
        cell.detailTextLabel.text = [self refreshIntervalLabel];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 0 && indexPath.row >= 2) {
        BOOL isCopy = indexPath.row == 2;
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:isCopy ? @"doc.on.clipboard" : @"clipboard"
                            tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(isCopy ? @"Copy Sources" : @"Import Sources");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sources"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sources"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.full" tint:[UIColor systemBlueColor]];
        cell.textLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        cell.textLabel.text = LCLocalized(@"Manage");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        NSUInteger jsonCount = [[LCUpdaterService sharedService] jsonSourceURLs].count;
        NSUInteger repoCount = [[LCUpdaterService sharedService] gitHubRepos].count;
        cell.detailTextLabel.text = LCLocalizedFormat(@"JSON: %lu · GitHub: %lu",
                                                      (unsigned long)jsonCount,
                                                      (unsigned long)repoCount);
        return cell;
    }
    if (indexPath.section == 1) {
        LCUpdaterSelfUpdateInfo *sectionInfo = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        NSInteger betaRow = (sectionInfo.isNewer && sectionInfo.notes.length) ? 2 : 1;
        if (indexPath.row == betaRow) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"beta"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"beta"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"testtube.2" tint:[UIColor systemOrangeColor]];
            cell.textLabel.text = LCLocalized(@"Beta");
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = LCUpdaterBetaChannelEnabled();
            toggle.accessibilityLabel = LCLocalized(@"Beta");
            [toggle addTarget:self action:@selector(betaChannelToggled:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"chk"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"chk"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.clockwise" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = _checkingUpdate ? LCLocalized(@"Checking…") : LCLocalized(@"Check Updates");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
            if (info && !info.isNewer) {
                cell.detailTextLabel.text = LCLocalizedFormat(@"Up to date: %@", info.version);
            } else if (info.isNewer) {
                cell.detailTextLabel.text = info.isPrerelease
                    ? LCLocalizedFormat(@"Beta %@ available", info.version)
                    : LCLocalizedFormat(@"Version %@ Available", info.version);
            } else {
                // 1.5.1: no repo shown here — the repo is fixed, and the
                // check row shows only the check state.
                cell.detailTextLabel.text = nil;
            }
            cell.selectionStyle = _checkingUpdate ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            return cell;
        }
        // Row 1 (only when a newer version has notes): full release notes.
        // The Current Version row and the Install row moved into the
        // header card (1.5.0); the install pill no longer sits in a cell.
        // The repo row is gone in 1.5.1: the repo is fixed to the default
        // and is not displayed or editable.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notes"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"notes"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"doc.text" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Release Notes");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 2) {
        // 1.5.9: GitHub Access redesigned after dompling/LC-SS-widget-export
        // (LCFloatingMenu GitHub page; AGPL — approach only, no code copied).
        // The inline Token input row is gone: three versions of alignment
        // fixes (1.5.7 icon, 1.5.8 imageView, 1.5.9 constants) could not
        // make a secure field + eye + label sit right in a table cell, so
        // the Token is never shown in the table any more. Status is
        // read-only text; editing happens in one alert (see
        // editGitHubCredentials). The token is Keychain-backed
        // (LCUpdaterTokenStore; a legacy UserDefaults token migrates on
        // first read, UserDefaults stays the fallback), the account is
        // a UserDefaults key (LCAppUpdaterGitHubAccount).
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghaccount"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghaccount"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"person" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Account");
            NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
            cell.detailTextLabel.text = account.length ? account : LCLocalized(@"Not configured");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghtoken"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghtoken"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"lock" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Token");
            BOOL hasToken = [[LCUpdaterService sharedService] gitHubToken].length > 0;
            cell.detailTextLabel.text = hasToken ? LCLocalized(@"Saved") : LCLocalized(@"Not configured");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 2) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghedit"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghedit"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"pencil" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Edit");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            return cell;
        }
        if (indexPath.row == 3) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghverify"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ghverify"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"checkmark.shield" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = _verifyingGitHub ? LCLocalized(@"Verifying connection…") : LCLocalized(@"Verify");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            // 1.5.6: no explanatory subtitle — the title is the action, and
            // the verify result (when there is one) is the subtitle. The
            // full Token explanation lives on the "About Tokens" row.
            cell.detailTextLabel.text = _githubVerifyMessage.length ? _githubVerifyMessage : nil;
            cell.selectionStyle = _verifyingGitHub ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (indexPath.row == 4) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghclear"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghclear"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"trash" tint:[UIColor systemRedColor]];
            cell.textLabel.text = LCLocalized(@"Clear");
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.textLabel.textAlignment = NSTextAlignmentNatural;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tokinfo"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"tokinfo"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"info.circle" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"About Tokens");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 3) {
        // 1.5.17: Downloads — open the Downloads page, or pick how many
        // archived IPAs to keep per app (0-3 since 1.5.18, default 2). Both rows are
        // functional, not display-only.
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"downloads"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"downloads"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.down.circle" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Download Manager");
            cell.detailTextLabel.text = LCUpdaterDownloadsCompactSummary();
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"archivekeep"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"archivekeep"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.and.arrow.down" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Keep IPAs");
        NSUInteger keep = LCUpdaterAppArchiveKeepCount();
        cell.detailTextLabel.text = keep == 0
            ? LCLocalized(@"Delete After Install")
            : [NSString stringWithFormat:@"%lu", (unsigned long)keep];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 4) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"floatingpage"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"floatingpage"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"square.on.square" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Floating Button");
        cell.detailTextLabel.text = LCUpdaterFloatingPageModeLabel(LCUpdaterFloatingPageModeGet());
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 10) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"translation"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"translation"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"character.book.closed" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Translation");
        cell.detailTextLabel.text = LCUpdaterTranslationAPIKeyRead()
            ? (LCUpdaterTranslationModel()
                   ?: LCLocalized(@"Not configured"))
            : LCLocalized(@"Not configured");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 11) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"language"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"language"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"globe" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Language");
        NSString *override = [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey];
        cell.detailTextLabel.text = !override.length
            ? LCLocalized(@"System")
            : ([override.lowercaseString hasPrefix:@"en"]
                ? @"English" : @"中文");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 5) {
        // 1.5.6: no subtitles — the row titles are the actions. Tapping a
        // row shows a short explanation alert first, then the file picker
        // (see confirmExportConfigBackup / confirmImportConfigBackup).
        BOOL isBackup = (indexPath.row == 0);
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:isBackup ? @"square.and.arrow.up" : @"square.and.arrow.down" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(isBackup ? @"Back Up" : @"Restore");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        return cell;
    }
    if (indexPath.section == 7) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notify"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"notify"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"bell.badge" tint:[UIColor systemOrangeColor]];
        cell.textLabel.text = LCLocalized(@"Update Alerts");
        BOOL notifyEnabled = LCUpdaterNotifyUpdatesEnabled();
        BOOL notifyUnauthorized = notifyEnabled &&
            _notifyAuthorizationKnown && !_notifyAuthorized;
        cell.detailTextLabel.text = notifyUnauthorized
            ? LCLocalized(@"Notifications Are Off") : nil;
        UISwitch *toggle = [[UISwitch alloc] init];
        // ON-but-unauthorized shows OFF: turning it on re-requests
        // permission instead of silently staying enabled-but-dead.
        toggle.on = notifyEnabled && !notifyUnauthorized;
        toggle.accessibilityLabel = LCLocalized(@"Update Alerts");
        [toggle addTarget:self action:@selector(notifyUpdatesToggled:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 8) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ignored"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ignored"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"bell.slash" tint:[UIColor systemOrangeColor]];
        cell.textLabel.text = LCLocalized(@"Ignored Apps");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)[[LCUpdaterService sharedService] ignoredApps].count];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 9) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"autocheck"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"autocheck"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"timer" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Check Interval");
        cell.detailTextLabel.text = [self autoCheckIntervalLabel:LCUpdaterAutoCheckInterval()];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 6) {
        // 1.5.16: diagnostics log viewer.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"log"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"log"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"doc.text.magnifyingglass" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"View Log");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"about"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"about"];
    }
    return cell; // unreachable; every section is handled above
}

/// 1.5.16 (item 10): push the log viewer.
- (void)openLogViewer {
    LCUpdaterLogViewController *controller = [[LCUpdaterLogViewController alloc] init];
    [self.navigationController pushViewController:controller animated:YES];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)displayIndexPath {
    [tableView deselectRowAtIndexPath:displayIndexPath animated:YES];
    NSIndexPath *indexPath = [self settingsLogicalIndexPath:displayIndexPath];
    if (indexPath.section == 0 && indexPath.row == 1) {
        [self pickRefreshInterval];
        return;
    }
    if (indexPath.section == 0 && indexPath.row == 2) {
        LCUpdaterCopySourceListToClipboard(self);
        return;
    }
    if (indexPath.section == 0 && indexPath.row == 3) {
        LCUpdaterImportSourcesFromClipboard(self);
        return;
    }
    if (indexPath.section == 0) {
        LCUpdaterOpenSourceManagement(self.tabBarController);
        return;
    }
    if (indexPath.section == 3 && indexPath.row == 0) {
        LCUpdaterDownloadsViewController *page = [[LCUpdaterDownloadsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 3 && indexPath.row == 1) {
        [self pickArchiveKeepCount];
        return;
    }
    if (indexPath.section == 4 && indexPath.row == 0) {
        [self pickFloatingPageMode];
        return;
    }
    if (indexPath.section == 11) {
        [self pickLanguage];
        return;
    }
    if (indexPath.section == 10) {
        LCUpdaterTranslationSettingsViewController *page =
            [[LCUpdaterTranslationSettingsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 6) {
        [self openLogViewer];
        return;
    }
    if (indexPath.section == 8) {
        LCUpdaterIgnoredAppsViewController *page =
            [[LCUpdaterIgnoredAppsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 0 && !_checkingUpdate) {
        [self checkPluginUpdate];
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 1) {
        LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        if (info.isNewer && info.notes.length) {
            LCUpdaterPresentFullNotes(self, LCLocalizedFormat(@"Release Notes · %@", info.version ?: @""), info.notes, YES);
        }
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 2) {
        [self editGitHubCredentials];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 3 && !_verifyingGitHub) {
        [self verifyGitHubConnection];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 4) {
        [self clearGitHubCredentials];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 5) {
        // 1.5.1: the full Token explanation moved off the footer onto
        // this detail page; the footer stays one short line.
        // 1.5.9: + the account sentence — the account is optional and only
        // used to check that the token belongs to the expected user.
        LCUpdaterPresentFullNotes(self, LCLocalized(@"About Tokens"),
            LCLocalized(@"Account optional (only checks token owner). No token: GitHub API limited to 60 requests/hour. Private repos return 404 without a token with Contents: Read; use a fine-grained token with minimal permissions. Stored in the Keychain; if the Keychain is unavailable it falls back to LiveContainer UserDefaults (LCAppUpdaterGitHubToken)."), NO);
        return;
    }
    if (indexPath.section == 9) {
        [self pickAutoCheckInterval];
        return;
    }
    if (indexPath.section == 5 && indexPath.row == 0) {
        [self confirmExportConfigBackup];
        return;
    }
    if (indexPath.section == 5 && indexPath.row == 1) {
        [self confirmImportConfigBackup];
        return;
    }
}
/// 1.5.16 (item 9): label for the current source-cache TTL.
- (NSString *)refreshIntervalLabel {
    NSTimeInterval ttl = LCUpdaterSourceCacheTTL();
    if (ttl == 3600) {
        return LCLocalized(@"1 hour");
    }
    if (ttl == 28800) {
        return LCLocalized(@"8 hours");
    }
    if (ttl == 0) {
        return LCLocalized(@"Always refresh");
    }
    return LCLocalized(@"15 minutes");
}
/// 1.5.16 (item 9): four TTL choices in an action sheet. Takes effect on
/// the next check; nothing already cached is thrown away.
- (void)pickRefreshInterval {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    NSTimeInterval current = LCUpdaterSourceCacheTTL();
    NSArray<NSNumber *> *values = @[@(900), @(3600), @(28800), @(0)];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < values.count; i++) {
        NSTimeInterval value = values[i].doubleValue;
        [labels addObject:value == 3600 ? LCLocalized(@"1 hour")
            : value == 28800 ? LCLocalized(@"8 hours")
            : value == 0 ? LCLocalized(@"Always refresh")
            : LCLocalized(@"15 minutes")];
        if (value == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Refresh Interval")
               footer:nil
              options:labels
        selectedIndex:selected
             onSelect:^(NSInteger index) {
                 [[NSUserDefaults standardUserDefaults] setObject:values[(NSUInteger)index]
                                                           forKey:LCUpdaterSourceRefreshIntervalDefaultsKey];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
/// Label for one auto-check interval choice.
- (NSString *)autoCheckIntervalLabel:(NSTimeInterval)interval {
    if (interval == LCUpdaterAutoCheckManualInterval) {
        return LCLocalized(@"Manual only");
    }
    if (interval == 3 * 60 * 60) {
        return LCLocalized(@"3 hours");
    }
    if (interval == 6 * 60 * 60) {
        return LCLocalized(@"6 hours");
    }
    if (interval == 12 * 60 * 60) {
        return LCLocalized(@"12 hours");
    }
    if (interval == 24 * 60 * 60) {
        return LCLocalized(@"24 hours");
    }
    return LCLocalized(@"1 hour");
}
/// Auto-check interval: 1/3/6/12/24 hours or manual only. Throttles
/// every background/badge check leg (app sources, plugin self-update,
/// managed tweaks); manual checks are never gated. Shortening the
/// interval can make a check due right away, so kick the legs once —
/// each still applies its own gate, and manual kicks nothing.
- (void)pickAutoCheckInterval {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    NSTimeInterval current = LCUpdaterAutoCheckInterval();
    NSArray<NSNumber *> *values = LCUpdaterAutoCheckIntervalChoices();
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < values.count; i++) {
        NSTimeInterval value = values[i].doubleValue;
        [labels addObject:[self autoCheckIntervalLabel:value]];
        if (value == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Check Interval")
               footer:nil
              options:labels
        selectedIndex:selected
             onSelect:^(NSInteger index) {
                 LCUpdaterSetAutoCheckInterval(values[(NSUInteger)index].doubleValue);
                 [weakSelf.tableView reloadData];
                 [[LCUpdaterCore sharedCore] refreshInBackgroundAfterIntervalChange];
                 [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
                 [[LCUpdaterTweakManager sharedManager] checkAllTweakUpdatesInBackgroundIfNeeded];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
/// 1.5.17: how many archived IPAs to keep per app (0-3 since 1.5.18, default 2).
/// Takes effect at once: lowering it prunes the extras right away.
/// The 2 GB global cap still applies on top.
- (void)pickArchiveKeepCount {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    NSUInteger current = LCUpdaterAppArchiveKeepCount();
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    for (NSUInteger value = 0; value <= 3; value++) {
        [labels addObject:value == 0
            ? LCLocalized(@"0 (delete after install)")
            : [NSString stringWithFormat:@"%lu", (unsigned long)value]];
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Keep IPAs")
               footer:nil
              options:labels
        selectedIndex:(NSInteger)MIN(current, 3)
             onSelect:^(NSInteger index) {
                 [[NSUserDefaults standardUserDefaults] setObject:@(index)
                                                           forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
                 [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
- (void)pickLanguage {
    NSArray<NSString *> *options = @[LCLocalized(@"System"), @"English", @"中文"];
    __weak typeof(self) weakSelf = self;
    LCUpdaterPushChoice(self, LCLocalized(@"Language"), options,
        ^(NSInteger index) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (index == 0) {
            [defaults removeObjectForKey:LCUpdaterLanguageDefaultsKey];
        } else {
            [defaults setObject:index == 1 ? @"en" : @"zh-CN"
                         forKey:LCUpdaterLanguageDefaultsKey];
        }
        // Rebuild the manager so every tab/page re-renders in the
        // chosen language (translation target follows it too).
        UITabBarController *tabs = weakSelf.tabBarController;
        [tabs dismissViewControllerAnimated:YES completion:^{
            [[LCUpdaterUI sharedUI] presentManager];
        }];
    });
}

- (void)pickFloatingPageMode {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    LCUpdaterFloatingPageMode current = LCUpdaterFloatingPageModeGet();
    NSArray<NSNumber *> *modes = @[
        @(LCUpdaterFloatingPageModeAppsOnly),
        @(LCUpdaterFloatingPageModeSourcesOnly),
        @(LCUpdaterFloatingPageModeBoth)
    ];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < modes.count; i++) {
        LCUpdaterFloatingPageMode mode = (LCUpdaterFloatingPageMode)modes[i].integerValue;
        [labels addObject:LCUpdaterFloatingPageModeLabel(mode)];
        if (mode == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Floating Button")
               footer:nil
              options:labels
        selectedIndex:selected
             onSelect:^(NSInteger index) {
                 LCUpdaterFloatingPageModeSet((LCUpdaterFloatingPageMode)modes[(NSUInteger)index].integerValue);
                 [[LCUpdaterUI sharedUI] reloadOverlayPreference];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
- (void)installPluginUpdate {
    LCUpdaterPresentPluginUpdate(self);
}
- (void)notifyUpdatesToggled:(UISwitch *)toggle {
    LCUpdaterLightHaptic();
    if (!toggle.on) {
        LCUpdaterSetNotifyUpdatesEnabled(NO);
        return;
    }
    // Permission is requested only here, when the user turns the
    // toggle on — never from a background check or config restore.
    toggle.enabled = NO;
    __weak typeof(self) weakSelf = self;
    LCUpdaterRequestUpdateNotificationPermission(^(BOOL granted) {
        LCUpdaterTokenViewController *controller = weakSelf;
        LCUpdaterSetNotifyUpdatesEnabled(granted);
        if (granted) {
            // Enabling evaluates the current update set now instead
            // of waiting for the next background wave.
            LCUpdaterEvaluateUpdateNotification();
        }
        if (!controller) {
            return;
        }
        controller->_notifyAuthorizationKnown = YES;
        controller->_notifyAuthorized = granted;
        [controller.tableView reloadData];
        if (!granted) {
            LCUpdaterNotifyHaptic(NO);
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Notifications Are Off")
                message:LCLocalized(@"Allow notifications for LiveContainer in system Settings to receive update alerts.")
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                style:UIAlertActionStyleDefault handler:nil]];
            [controller presentViewController:alert animated:YES completion:nil];
        }
    });
}
- (void)betaChannelToggled:(UISwitch *)toggle {
    [[NSUserDefaults standardUserDefaults] setBool:toggle.on
                                            forKey:LCUpdaterBetaChannelDefaultsKey];
    LCUpdaterLightHaptic();
    // Re-check immediately so the offered build matches the channel.
    // Mid-check toggles queue one follow-up check instead of letting
    // the in-flight (old-channel) result present.
    if (!_checkingUpdate) {
        [self checkPluginUpdate];
    }
    // Mid-check: the updater discards the old-channel result and
    // re-runs itself; this completion then carries the new result.
}
- (void)checkPluginUpdate {
    _checkingUpdate = YES;
    _statusMessage = LCLocalized(@"Checking for Updates…");
    [self refreshHeaderCard];
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_checkingUpdate = NO;
        if (error) {
            controller->_lastCheckFailed = YES;
            LCUpdaterNotifyHaptic(NO);
            controller->_statusMessage = LCUpdaterLocalizedErrorMessage(error);
            [controller refreshHeaderCard];
            [controller.tableView reloadData];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Update Check Failed")
                                                                           message:LCUpdaterLocalizedErrorMessage(error)
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            [controller presentViewController:alert animated:YES completion:nil];
            return;
        }
        controller->_lastCheckFailed = NO;
        if (info.isNewer) {
            LCUpdaterNotifyHaptic(YES);
            controller->_statusMessage = info.isPrerelease
                ? LCLocalizedFormat(@"Beta %@ available.", info.version)
                : LCLocalizedFormat(@"Version %@ is available.", info.version);
            [controller refreshHeaderCard];
            [controller.tableView reloadData];
            LCUpdaterPresentPluginUpdate(controller);
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        controller->_statusMessage = LCLocalizedFormat(@"Version %@ is up to date.", LCUpdaterVersion);
        [controller refreshHeaderCard];
        [controller.tableView reloadData];
    }];
}
/// Config backup (1.5.6): explain first, then pick a file. The old
/// subtitles said the same thing on every visit; now the explanation
/// only appears when the row is tapped, and the file picker follows
/// the Export tap.
- (void)confirmExportConfigBackup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Back Up")
                                                                   message:LCLocalized(@"Exports sources, tweak update sources, links and ignored apps to a JSON file. The token is never included in backups.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *export = [UIAlertAction actionWithTitle:LCLocalized(@"Export") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf exportConfigBackup];
    }];
    [alert addAction:export];
    alert.preferredAction = export;
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)confirmImportConfigBackup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Restore")
                                                                   message:LCLocalized(@"Restores sources, tweak update sources, links and ignored apps from a backup JSON file. Backups never include the token, so your token stays unchanged.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *choose = [UIAlertAction actionWithTitle:LCLocalized(@"Choose File") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf importConfigBackup];
    }];
    [alert addAction:choose];
    alert.preferredAction = choose;
    [self presentViewController:alert animated:YES completion:nil];
}
/// Config backup (1.5.1): collect the whitelisted preferences, write a
/// {name, version, exportTime, preferences} JSON document to a temp file,
/// and let the user pick where to save it with the Files picker. Same
/// concept as the backup/restore in LCFloatingMenu (LC-SS-widget-export),
/// implemented from scratch here — no code from that AGPL-3.0 repo.
- (void)exportConfigBackup {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *prefs = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, Class> *allowed = LCConfigBackupWhitelist();
    // Migrate any legacy per-version ignores before collecting, so
    // the backup carries per-app ignores only.
    (void)[[LCUpdaterService sharedService] ignoredApps];
    for (NSString *key in allowed) {
        if ([key isEqualToString:LCUpdaterLegacyIgnoredVersionsDefaultsKey]) {
            continue;
        }
        id value = [defaults objectForKey:key];
        Class expected = allowed[key];
        if (!value || ![value isKindOfClass:expected]) { continue; }
        if (expected == [NSNumber class] && !LCUpdaterConfigNumberIsValid(value)) {
            continue;
        }
        // NSString/NSNumber are always JSON-safe; containers are checked.
        if (([value isKindOfClass:[NSArray class]] || [value isKindOfClass:[NSDictionary class]]) &&
            ![NSJSONSerialization isValidJSONObject:value]) { continue; }
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            // Bindings persisted before credential redaction must not
            // leak source-URL credentials into an exported file.
            value = LCUpdaterSanitizedAppBindings(value);
        }
        if ([key isEqualToString:LCUpdaterJSONSourceDefaultsKey]) {
            value = LCUpdaterMergedJSONSourceEntries(value, NULL);
        }
        if ([key isEqualToString:LCUpdaterGitHubReposDefaultsKey]) {
            value = LCUpdaterMergedGitHubRepoEntries(value, NULL);
        }
        prefs[key] = value;
    }
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    NSDictionary *doc = @{
        @"name": @"LCAppUpdater",
        @"version": LCUpdaterVersion ?: @"",
        @"exportTime": [iso stringFromDate:[NSDate date]],
        @"preferences": prefs,
    };
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:doc options:NSJSONWritingPrettyPrinted error:&error];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"LCAppUpdater.json"];
    if (!data || ![data writeToFile:path options:NSDataWritingAtomic error:&error]) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Backup Failed") message:LCLocalized(@"Could not create the backup file.") success:NO];
        return;
    }
    NSURL *fileURL = [NSURL fileURLWithPath:path];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[fileURL] asCopy:YES];
    _configBackupMode = 1;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// Config restore (1.5.1): pick a .json backup file and apply it.
- (void)importConfigBackup {
    UTType *jsonType = [UTType typeWithFilenameExtension:@"json"];
    if (!jsonType) { jsonType = UTTypeJSON; }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[jsonType] asCopy:YES];
    _configBackupMode = 2;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)restoreConfigFromURL:(NSURL *)url {
    BOOL accessing = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (accessing) { [url stopAccessingSecurityScopedResource]; }
    if (!data) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(@"Could not read the backup file.") success:NO];
        return;
    }
    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    NSDictionary *doc = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    NSDictionary *prefs = nil;
    if (doc) {
        id inner = doc[@"preferences"];
        // Either the {preferences: {...}} document shape or a bare
        // preferences dictionary is accepted.
        prefs = [inner isKindOfClass:[NSDictionary class]] ? inner : doc;
    }
    if (!prefs) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(@"Not a valid LCAppUpdater backup file") success:NO];
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary<NSString *, Class> *allowed = LCConfigBackupWhitelist();
    NSUInteger restored = 0;
    BOOL needsRelaunchNote = NO;
    BOOL archiveKeepChanged = NO;
    for (NSString *key in prefs) {
        Class expected = allowed[key];
        if (!expected) { continue; } // never write arbitrary keys; the token is not whitelisted
        id value = prefs[key];
        if (![value isKindOfClass:expected]) { continue; }
        if (expected == [NSNumber class]) {
            if (!LCUpdaterConfigNumberIsValid(value)) { continue; }
            if ([key isEqualToString:LCUpdaterBetaChannelDefaultsKey] ||
                [key isEqualToString:LCUpdaterNotifyUpdatesDefaultsKey]) {
                // Bool toggles normalize to a real BOOL. Restoring
                // notify=ON never requests permission here; the
                // evaluator simply stays silent until the user
                // grants it via the Settings toggle.
                value = @([(NSNumber *)value boolValue]);
            } else if ([key isEqualToString:LCUpdaterAppArchiveKeepCountDefaultsKey]) {
                value = @(LCUpdaterNormalizeAppArchiveKeepCount(value));
            } else if ([key isEqualToString:LCUpdaterSourceRefreshIntervalDefaultsKey]) {
                double interval = [(NSNumber *)value doubleValue];
                if (interval != 0 && interval != 900 && interval != 3600 && interval != 28800) {
                    continue;
                }
                value = @(interval);
            } else if ([key isEqualToString:LCUpdaterAutoCheckIntervalDefaultsKey]) {
                double interval = [(NSNumber *)value doubleValue];
                if (![LCUpdaterAutoCheckIntervalChoices() containsObject:@(interval)]) {
                    continue;
                }
                value = @(interval);
            }
        }
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            value = LCUpdaterSanitizedAppBindings(value);
        }
        // A backup carrying the same source twice (or two spellings
        // of it) restores as one source.
        if ([key isEqualToString:LCUpdaterJSONSourceDefaultsKey]) {
            value = LCUpdaterMergedJSONSourceEntries(value, NULL);
        }
        if ([key isEqualToString:LCUpdaterGitHubReposDefaultsKey]) {
            value = LCUpdaterMergedGitHubRepoEntries(value, NULL);
        }
        [defaults setObject:value forKey:key];
        restored++;
        if ([key isEqualToString:LCUpdaterAppArchiveKeepCountDefaultsKey]) {
            archiveKeepChanged = YES;
        }
        if ([key isEqualToString:LCUpdaterLanguageDefaultsKey] || [key isEqualToString:kPillSideKey] || [key isEqualToString:kPillYKey]) {
            needsRelaunchNote = YES;
        }
    }
    if (restored == 0) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(@"Not a valid LCAppUpdater backup file") success:NO];
        return;
    }
    // A restored legacy per-version ignore store migrates to
    // per-app ignores now (merged with any restored per-app store).
    (void)[[LCUpdaterService sharedService] ignoredApps];
    // Sources, tweak sources and bindings are read from defaults on
    // demand, so they take effect as soon as the snapshot refreshes.
    // Floating-button page mode applies now; language and the saved pill
    // position apply on next launch.
    [[LCUpdaterUI sharedUI] reloadOverlayPreference];
    // Restored tweak sources may re-identify cached check results.
    [[LCUpdaterTweakManager sharedManager] pruneStaleUpdateResults];
    if (archiveKeepChanged) {
        [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    // A restored notify=ON reflects system authorization in the
    // toggle (re-request on tap when unauthorized) and evaluates
    // now when already authorized; it never prompts from restore.
    [self refreshNotifyAuthorization];
    if (LCUpdaterNotifyUpdatesEnabled()) {
        LCUpdaterEvaluateUpdateNotification();
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (controller) { [controller.tableView reloadData]; }
    }];
    [self.tableView reloadData];
    NSString *message = LCLocalizedFormat(@"Items restored: %lu.", (unsigned long)restored);
    if (needsRelaunchNote) {
        message = LCUpdaterJoinSentences(message, LCLocalized(@"Language and floating-button position apply the next time the plugin is opened."));
    }
    [self showConfigBackupAlertWithTitle:LCLocalized(@"Config Restored") message:message success:YES];
}

- (void)showConfigBackupAlertWithTitle:(NSString *)title message:(NSString *)message success:(BOOL)success {
    LCUpdaterNotifyHaptic(success);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                     message:message
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UIDocumentPickerDelegate (config backup / restore)

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (_configBackupMode == 1) {
        _configBackupMode = 0;
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Config Exported") message:LCLocalized(@"The backup file has been saved.") success:YES];
        return;
    }
    if (_configBackupMode != 2 || urls.count == 0) {
        _configBackupMode = 0;
        return;
    }
    _configBackupMode = 0;
    [self restoreConfigFromURL:urls.firstObject];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    _configBackupMode = 0;
}

/// GitHub Access (1.5.9): edit / verify / clear, after dompling's
/// LCFloatingMenu GitHub page (AGPL — flow only, this code is our own).
/// The token is never shown in the table any more; it lives only in the
/// edit alert's secure field while the user types it.
- (void)showGitHubMessage:(NSString *)message {
    if (self.presentedViewController) { return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"GitHub Access")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)editGitHubCredentials {
    if (self.presentedViewController) { return; }
    NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"GitHub Access Settings")
                                                                   message:LCLocalized(@"The account can be left empty. Leaving the token empty keeps the saved token.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = LCLocalized(@"GitHub account (optional)");
        field.text = account ?: @"";
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = LCLocalized(@"Token (leave empty to keep the saved one)");
        field.secureTextEntry = YES;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.textContentType = UITextContentTypePassword;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterTokenViewController *controller = weakSelf;
        UIAlertController *editor = weakAlert;
        if (!controller || !editor) { return; }
        [[LCUpdaterService sharedService] setGitHubAccount:editor.textFields[0].text];
        // An empty token keeps the saved one; only a non-empty value
        // overwrites it. The field is cleared so the token never lingers
        // in the alert.
        NSString *token = editor.textFields[1].text;
        if (token.length) {
            [[LCUpdaterService sharedService] setGitHubToken:token];
        }
        editor.textFields[1].text = @"";
        // A changed token invalidates the last verify result and the
        // rate-limit line.
        controller->_githubVerifyMessage = nil;
        controller->_rateLimitText = nil;
        [controller.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)clearGitHubCredentials {
    if (self.presentedViewController) { return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear GitHub Credentials?")
                                                                   message:LCLocalized(@"This removes the saved account and token. Update checks will then use anonymous access.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Remove") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        [[LCUpdaterService sharedService] setGitHubAccount:nil];
        [[LCUpdaterService sharedService] setGitHubToken:nil];
        controller->_githubVerifyMessage = nil;
        controller->_rateLimitText = nil;
        [controller.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)verifyGitHubConnection {
    if (_verifyingGitHub || self.presentedViewController) { return; }
    if (![[LCUpdaterService sharedService] gitHubToken].length) {
        NSString *message = LCLocalized(@"Configure a token first, then verify the connection.");
        _githubVerifyMessage = message;
        [self.tableView reloadData];
        [self showGitHubMessage:message];
        return;
    }
    _verifyingGitHub = YES;
    _githubVerifyMessage = nil;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubTokenWithCompletion:^(BOOL valid, NSString *login, NSInteger remaining, NSInteger limit, NSDate *resetDate, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_verifyingGitHub = NO;
        NSString *message = nil;
        if (error || !valid) {
            LCUpdaterNotifyHaptic(NO);
            message = LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Token is invalid");
        } else if (![login isKindOfClass:NSString.class] || !login.length || login.length > 100) {
            LCUpdaterNotifyHaptic(NO);
            message = LCLocalized(@"GitHub returned incomplete account information. Please try again later.");
        } else {
            NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
            if (account.length && [account caseInsensitiveCompare:login] != NSOrderedSame) {
                LCUpdaterNotifyHaptic(NO);
                message = LCLocalized(@"The token belongs to a different account than the configured one. Check the account or token.");
            } else {
                LCUpdaterNotifyHaptic(YES);
                message = LCLocalizedFormat(@"Connected, current account: %@", login);
            }
        }
        controller->_githubVerifyMessage = message;
        if (remaining >= 0 && limit > 0) {
            NSString *reset = resetDate ? LCFormatDateTime(resetDate) : LCLocalized(@"Unknown");
            controller->_rateLimitText = LCLocalizedFormat(@"GitHub API quota remaining: %ld / %ld, resets %@",
                                                           (long)remaining, (long)limit, reset);
        } else {
            controller->_rateLimitText = nil;
        }
        [controller.tableView reloadData];
        [controller showGitHubMessage:message];
    }];
}
@end

#pragma mark - Sources tab

static LCUpdaterSourceHealth LCUpdaterSourceHealthForStatus(LCSourceStatus *status) {
    NSUInteger appCount = status.apps.count ?: status.appCount;
    if (status.errorMessage.length && appCount == 0) {
        return LCUpdaterSourceHealthFailed;
    }
    if (status.errorMessage.length || status.usedCache) {
        return LCUpdaterSourceHealthCached;
    }
    return LCUpdaterSourceHealthHealthy;
}

static LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status) {
    if (!status.isGitHub || status.gitHubFullName.length == 0) {
        return nil;
    }
    for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
        if ([repo.fullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame) {
            return repo;
        }
    }
    return nil;
}

static void LCUpdaterConfirmSourceDeletion(UIViewController *host,
                                           LCSourceStatus *status,
                                           LCGitHubRepo *repo,
                                           void (^completion)(void)) {
    NSString *title = status.isGitHub ? LCLocalized(@"Delete GitHub Repository?") : LCLocalized(@"Delete JSON source?");
    NSString *message = status.isGitHub
        ? LCLocalized(@"This only removes the repository from this plugin. It will no longer be checked for updates.")
        : LCLocalized(@"This address will also be removed from LiveContainer's source list.");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Delete") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        if (status.isGitHub) {
            LCGitHubRepo *target = repo ?: LCUpdaterRepoForStatus(status);
            if (target) {
                [[LCUpdaterService sharedService] removeGitHubRepo:target];
            }
        } else if (status.url) {
            [[LCUpdaterService sharedService] removeJSONSourceURL:status.url];
        }
        if (completion) {
            completion();
        }
    }]];
    [host presentViewController:alert animated:YES completion:nil];
}

@interface LCUpdaterSourceDetailViewController : UITableViewController
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo * _Nullable)repo;
@end

@interface LCUpdaterSourcesViewController : UITableViewController
- (void)removeSourceFromDisplay:(LCSourceStatus *)status;
@end

@implementation LCUpdaterSourcesViewController {
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UIRefreshControl *_refresh;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Manage");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"plus", LCLocalized(@"Add"), self, @selector(addSource));
    [self.tableView registerClass:[LCUpdaterSourceCell class] forCellReuseIdentifier:@"src"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sourcesChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    [self refreshSelfUpdateBanner];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshSelfUpdateBanner];
    }
}
- (void)selfUpdateChanged {
    [self refreshSelfUpdateBanner];
}
- (void)refreshSelfUpdateBanner {
    UIView *banner = LCUpdaterMakeSelfUpdateBanner(self, self.tableView.bounds.size.width ?: self.view.bounds.size.width);
    LCSizeTableHeader(self.tableView, banner);
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)sourcesChanged {
    [_refresh beginRefreshing];
    [self.tableView reloadData];
}
- (void)removeSourceFromDisplay:(LCSourceStatus *)status {
    if (!_snapshot || !status) {
        return;
    }
    BOOL (^matches)(LCSourceStatus *) = ^BOOL(LCSourceStatus *item) {
        if (item.isGitHub || status.isGitHub) {
            return item.isGitHub == status.isGitHub &&
                [item.gitHubFullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame;
        }
        NSString *itemKey = LCUpdaterCanonicalJSONSourceKey(item.url.absoluteString);
        NSString *statusKey = LCUpdaterCanonicalJSONSourceKey(status.url.absoluteString);
        return itemKey.length && statusKey.length
            ? [itemKey isEqualToString:statusKey]
            : [item.url.absoluteString isEqualToString:status.url.absoluteString];
    };
    NSMutableArray<LCSourceStatus *> *json = [_snapshot.jsonStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *github = [_snapshot.gitHubStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepJSON = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepGitHub = [NSMutableArray array];
    for (LCSourceStatus *item in json) {
        if (!matches(item)) {
            [keepJSON addObject:item];
        }
    }
    for (LCSourceStatus *item in github) {
        if (!matches(item)) {
            [keepGitHub addObject:item];
        }
    }
    LCUpdaterSnapshot *display = [[LCUpdaterSnapshot alloc] init];
    display.installedApps = _snapshot.installedApps;
    display.unmatchedApps = _snapshot.unmatchedApps;
    display.updates = _snapshot.updates;
    display.upToDate = _snapshot.upToDate;
    display.library = _snapshot.library;
    display.jsonStatuses = keepJSON;
    display.gitHubStatuses = keepGitHub;
    display.refreshedAt = _snapshot.refreshedAt;
    display.updateCount = _snapshot.updateCount;
    _snapshot = display;
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [self.tableView reloadData];
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [_refresh endRefreshing];
    [self.tableView reloadData];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 4;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    if (section == 3) {
        return 2; // Copy Source List, Import from Clipboard
    }
    if (section == 1) {
        NSUInteger count = _snapshot.jsonStatuses.count;
        return count > 0 ? (NSInteger)count : 1;
    }
    NSUInteger count = _snapshot.gitHubStatuses.count;
    return count > 0 ? (NSInteger)count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"Status");
    }
    if (section == 1) {
        return LCLocalizedFormat(@"JSON sources · %lu", (unsigned long)_snapshot.jsonStatuses.count);
    }
    if (section == 3) {
        return LCLocalized(@"Batch Import / Export");
    }
    return LCLocalizedFormat(@"GitHub repositories · %lu", (unsigned long)_snapshot.gitHubStatuses.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        NSString *token = [[LCUpdaterService sharedService] gitHubToken];
        NSString *refresh = _snapshot.refreshedAt ? LCLocalizedFormat(@"Last refresh: %@", LCFormatRefreshText(_snapshot.refreshedAt)) : LCLocalized(@"Not refreshed yet");
        return LCLocalizedFormat(@"%@\nGitHub Token: %@", refresh, token.length ? LCLocalized(@"Configured") : LCLocalized(@"Not configured (60 requests/hour)"));
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"st"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"st"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        NSUInteger json = _snapshot.jsonStatuses.count;
        NSUInteger gh = _snapshot.gitHubStatuses.count;
        cell.textLabel.text = LCLocalizedFormat(@"JSON sources: %lu · GitHub repos: %lu", (unsigned long)json, (unsigned long)gh);
        cell.detailTextLabel.text = LCLocalizedFormat(@"Source apps: %lu · Updates: %lu",
                                                      (unsigned long)_snapshot.library.count, (unsigned long)_snapshot.updateCount);
        return cell;
    }
    if (indexPath.section == 3) {
        BOOL isCopy = indexPath.row == 0;
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        }
        cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.textLabel.text = LCLocalized(isCopy ? @"Copy Sources" : @"Import Sources");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium];
        cell.imageView.image = [UIImage systemImageNamed:isCopy ? @"doc.on.clipboard" : @"clipboard" withConfiguration:config];
        cell.imageView.tintColor = [UIColor systemBlueColor];
        return cell;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        BOOL json = indexPath.section == 1;
        [empty configureSymbol:json ? @"doc.text" : @"chevron.left.forwardslash.chevron.right"
                         title:json ? LCLocalized(@"No JSON Sources") : LCLocalized(@"No GitHub Repositories")
                        detail:LCLocalized(@"Add sources to browse apps and check for updates.")
                   actionTitle:LCLocalized(@"Add Source")];
        __weak typeof(self) weakSelf = self;
        empty.actionHandler = ^{
            [weakSelf addSource];
        };
        [empty setSecondaryActionTitle:LCLocalized(@"Import Sources")
            handler:^{
                LCUpdaterImportSourcesFromClipboard(weakSelf);
            }];
        // Recommended sources are JSON sources, so they belong to
        // the JSON empty state only, not the GitHub one.
        [empty setRecommendedSourcesVisible:json onSourcesChanged:nil];
        return empty;
    }
    LCUpdaterSourceCell *cell = [tableView dequeueReusableCellWithIdentifier:@"src" forIndexPath:indexPath];
    LCSourceStatus *status = items[indexPath.row];
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForStatus(status, _displayMap);
    cell.titleLabel.text = identity.wideDisplayName.length
        ? identity.wideDisplayName : status.name;
    BOOL github = indexPath.section == 2;
    [cell setGitHubBadge:github];
    [cell setHealth:LCUpdaterSourceHealthForStatus(status)];
    NSMutableArray *lines = [NSMutableArray array];
    // Row subtitle: health status · app count · last success
    // (relative). Full times live on the source detail page.
    NSMutableArray *meta = [NSMutableArray array];
    NSString *healthState = LCLocalized(@"Normal");
    if (!status.enabled) {
        healthState = LCLocalized(@"Disabled");
    } else if (status.usedCache) {
        healthState = LCLocalized(@"Using Cache");
    } else if (status.errorMessage.length) {
        healthState = LCLocalized(@"Failed to Load");
    }
    [meta addObject:healthState];
    [meta addObject:LCLocalizedFormat(@"Apps: %lu", (unsigned long)status.appCount)];
    // lastRefresh is the last attempt (set even when serving cache
    // after a failure); only lastSuccessAt is a success time.
    NSDate *lastSuccess = status.lastSuccessAt;
    if (lastSuccess) {
        [meta addObject:LCLocalizedFormat(@"Last success: %@",
                                          LCFormatRelativeAgo(lastSuccess))];
    } else {
        [meta addObject:LCLocalized(@"Last success: never")];
    }
    if (status.boundBundleIdentifier.length) {
        [meta addObject:LCLocalizedFormat(@"Linked to %@", status.boundBundleIdentifier)];
    }
    if (meta.count) {
        [lines addObject:[meta componentsJoinedByString:@" · "]];
    }
    if (status.errorMessage.length) {
        [lines addObject:status.errorMessage];
    }
    cell.detailLabel.text = [lines componentsJoinedByString:@"\n"];
    cell.detailLabel.textColor = (status.errorMessage.length || status.usedCache) ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
    NSString *spokenDetail = [lines componentsJoinedByString:@", "];
    cell.accessibilityLabel = spokenDetail.length
        ? [NSString stringWithFormat:@"%@, %@", identity.accessibleLabel, spokenDetail]
        : identity.accessibleLabel;
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 || indexPath.section == 3) {
        return NO;
    }
    NSArray *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    return items.count > 0;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 || indexPath.section == 3) { return nil; }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) { return nil; }
    LCSourceStatus *status = items[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *retry = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                        title:LCLocalized(@"Retry")
                                                                      handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterLightHaptic();
        [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:status completion:^(LCUpdaterSnapshot *snapshot) {
            LCUpdaterNotifyHaptic(YES);
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
            [controller applySnapshot:snapshot];
        }];
        completionHandler(YES);
    }];
    retry.backgroundColor = [UIColor systemBlueColor];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                               title:LCLocalized(@"Delete")
                                                                             handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterConfirmSourceDeletion(controller, status, repo, ^{
            [controller removeSourceFromDisplay:status];
            LCUpdaterRefreshAfterSourceChange();
        });
        completionHandler(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[deleteAction, retry]];
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete ||
        indexPath.section == 0 || indexPath.section == 3) {
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    __weak typeof(self) weakSelf = self;
    LCUpdaterConfirmSourceDeletion(self, status, repo, ^{
        [weakSelf removeSourceFromDisplay:status];
        LCUpdaterRefreshAfterSourceChange();
    });
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    if (indexPath.section == 0 || indexPath.section == 3) {
        return nil;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return nil;
    }
    LCSourceStatus *status = items[indexPath.row];
    BOOL github = indexPath.section == 2;
    NSString *value = github ? status.gitHubFullName : status.url.absoluteString;
    if (!value.length) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggestedActions) {
            UIAction *copy = [UIAction actionWithTitle:github ? LCLocalized(@"Copy owner/repo") : LCLocalized(@"Copy URL")
                image:[UIImage systemImageNamed:@"doc.on.doc"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    [UIPasteboard generalPasteboard].string = value;
                    LCUpdaterLightHaptic();
                }];
            UIAction *share = [UIAction actionWithTitle:LCLocalized(@"Share")
                image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    LCUpdaterSourcesViewController *controller = weakSelf;
                    if (!controller) { return; }
                    UIActivityViewController *activity =
                        [[UIActivityViewController alloc] initWithActivityItems:@[value]
                                                          applicationActivities:nil];
                    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
                    activity.popoverPresentationController.sourceView = cell ?: tableView;
                    activity.popoverPresentationController.sourceRect = (cell ?: tableView).bounds;
                    [controller presentViewController:activity animated:YES completion:nil];
                }];
            return [UIMenu menuWithTitle:@"" children:@[copy, share]];
        }];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        return;
    }
    if (indexPath.section == 3) {
        if (indexPath.row == 0) {
            LCUpdaterCopySourceListToClipboard(self);
        } else {
            LCUpdaterImportSourcesFromClipboard(self);
        }
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
    [self.navigationController pushViewController:page animated:YES];
}
@end

// Open one specific source's detail page (used by the warning banner, which
// names the failing source). Pushing the detail is deferred a tick so it does
// not race the Source Management push animation.
static void LCUpdaterOpenSourceDetail(UITabBarController *tabs, LCSourceStatus *status) {
    if (!tabs) { return; }
    if (!status) {
        LCUpdaterOpenSourceManagement(tabs);
        return;
    }
    LCUpdaterOpenSourceManagement(tabs);
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)tabs.selectedViewController : nil;
        if (!nav) { return; }
        LCGitHubRepo *repo = status.isGitHub ? LCUpdaterRepoForStatus(status) : nil;
        LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
        [nav pushViewController:page animated:YES];
    });
}

static void LCUpdaterOpenSourceManagement(UITabBarController *tabs) {
    if (!tabs) {
        return;
    }
    tabs.selectedIndex = 3; // Settings tab
    UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
        ? (UINavigationController *)tabs.selectedViewController
        : nil;
    if (!nav) {
        return;
    }
    for (UIViewController *controller in nav.viewControllers) {
        if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
            [nav popToViewController:controller animated:YES];
            return;
        }
    }
    LCUpdaterSourcesViewController *page = [[LCUpdaterSourcesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [nav pushViewController:page animated:YES];
}

#pragma mark - Source detail

@implementation LCUpdaterSourceDetailViewController {
    LCSourceStatus *_status;
    LCGitHubRepo *_repo;
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UIRefreshControl *_refresh;
}
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo *)repo {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _status = status;
        _repo = repo;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Source Details");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    BOOL bindingChanged = _status.isGitHub && _repo &&
        ![_repo.bundleIdentifier ?: @"" isEqualToString:_status.boundBundleIdentifier ?: @""];
    [self refreshRepo];
    [self.tableView reloadData];
    if (bindingChanged) {
        [self manualRefresh];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (BOOL)statusMatches:(LCSourceStatus *)status {
    if (_status.isGitHub) {
        return [status.gitHubFullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame;
    }
    NSString *statusKey = LCUpdaterCanonicalJSONSourceKey(status.url.absoluteString);
    NSString *ownKey = LCUpdaterCanonicalJSONSourceKey(_status.url.absoluteString);
    return statusKey.length && ownKey.length
        ? [statusKey isEqualToString:ownKey]
        : [status.url.absoluteString isEqualToString:_status.url.absoluteString];
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    [_refresh endRefreshing];
    NSArray<LCSourceStatus *> *items = _status.isGitHub ? snapshot.gitHubStatuses : snapshot.jsonStatuses;
    for (LCSourceStatus *status in items) {
        if ([self statusMatches:status]) {
            _status = status;
            break;
        }
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForStatus(_status, _displayMap);
    self.title = identity.wideDisplayName.length
        ? identity.wideDisplayName : LCLocalized(@"Source Details");
    [self refreshRepo];
    [self.tableView reloadData];
}
- (void)refreshRepo {
    if (_status.isGitHub) {
        for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
            if ([repo.fullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame) {
                _repo = repo;
                return;
            }
        }
    } else {
        _repo = nil;
    }
}
- (NSArray<LCInstalledApp *> *)installedApps {
    NSArray *apps = _snapshot.installedApps;
    return apps ?: [[LCUpdaterService sharedService] scanInstalledApps];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
// Per-source retry: reloads only this source and merges it into the snapshot,
// instead of re-fetching every source (the old behaviour of this page).
- (void)retrySingleSource {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:_status completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (void)sourceEnabledToggled:(UISwitch *)toggle {
    [[LCUpdaterService sharedService] setSourceEnabled:toggle.on
                                             forStatus:_status];
    LCUpdaterLightHaptic();
    [self.tableView reloadData];
    // Refresh rebuilds the snapshot without (or with) this source:
    // browse, matching and badge all follow from that.
    LCUpdaterRefreshAfterSourceChange();
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 5; // Address, Status, Last Success, Last Failure, Error
    }
    if (section == 1) {
        return _status.isGitHub ? 4 : 3; // Enabled + Link (GitHub only) + Retry + Delete
    }
    return _status.apps.count > 0 ? (NSInteger)_status.apps.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"Source Information");
    }
    if (section == 1) {
        return LCLocalized(@"Manage");
    }
    return LCLocalizedFormat(@"Apps · %lu", (unsigned long)_status.apps.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return _status.errorMessage.length ? _status.errorMessage : nil;
    }
    if (section == 1 && _status.isGitHub) {
        return nil;
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"info"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.textLabel.font = LCScaledFont(15, UIFontWeightMedium);
        cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.detailTextLabel.numberOfLines = 2;
        if (indexPath.row == 0) {
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForStatus(_status, _displayMap);
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"Repository") : LCLocalized(@"Address");
            cell.detailTextLabel.text = identity.spokenOrigin;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = LCLocalized(@"Status");
            NSString *state = LCLocalized(@"Normal");
            if (!_status.enabled) {
                state = LCLocalized(@"Disabled");
            } else if (_status.usedCache) {
                state = LCLocalized(@"Using Cache");
            } else if (_status.errorMessage.length) {
                state = LCLocalized(@"Failed to Load");
            }
            cell.detailTextLabel.text = LCLocalizedFormat(@"%@ · Apps: %lu", state, (unsigned long)_status.apps.count);
        } else if (indexPath.row == 2) {
            cell.textLabel.text = LCLocalized(@"Last Success");
            NSDate *success = _status.lastSuccessAt;
            cell.detailTextLabel.text = success
                ? LCFormatRefreshText(success)
                : LCLocalized(@"Never");
        } else if (indexPath.row == 3) {
            cell.textLabel.text = LCLocalized(@"Last Failure");
            cell.detailTextLabel.text = _status.lastFailureAt
                ? LCFormatRefreshText(_status.lastFailureAt)
                : LCLocalized(@"Never");
        } else {
            cell.textLabel.text = LCLocalized(@"Error");
            cell.detailTextLabel.text = _status.errorMessage.length
                ? _status.errorMessage
                : LCLocalized(@"None");
            cell.detailTextLabel.textColor = _status.errorMessage.length
                ? [UIColor systemOrangeColor]
                : [UIColor secondaryLabelColor];
        }
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"manage"];
            cell.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
            cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
        }
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        BOOL isEnabledRow = indexPath.row == 0;
        BOOL isBindRow = _status.isGitHub && indexPath.row == 1;
        BOOL isRetryRow = _status.isGitHub ? (indexPath.row == 2) : (indexPath.row == 1);
        if (isEnabledRow) {
            cell.textLabel.text = LCLocalized(@"Enabled");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = _status.enabled;
            [toggle addTarget:self action:@selector(sourceEnabledToggled:)
             forControlEvents:UIControlEventValueChanged];
            toggle.accessibilityLabel = LCLocalized(@"Enabled");
            cell.accessoryView = toggle;
        } else if (isBindRow) {
            cell.textLabel.text = LCLocalized(@"Link Installed App");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"Not Linked");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (isRetryRow) {
            cell.textLabel.text = LCLocalized(@"Retry This Source");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = LCLocalized(@"Reloads only this source, not the others");
        } else {
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"Delete Repository") : LCLocalized(@"Delete Source");
            cell.textLabel.textColor = [UIColor systemRedColor];
        }
        return cell;
    }
    if (_status.apps.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_status.errorMessage.length) {
            [empty configureSymbol:@"exclamationmark.triangle" title:LCLocalized(@"This source failed to load") detail:_status.errorMessage actionTitle:LCLocalized(@"Retry This Source")];
            __weak typeof(self) weakSelf = self;
            empty.actionHandler = ^{
                [weakSelf retrySingleSource];
            };
        } else if (!_status.enabled) {
            [empty configureSymbol:@"pause.circle" title:LCLocalized(@"Source Disabled") detail:nil actionTitle:nil];
        } else {
            [empty configureSymbol:@"tray" title:LCLocalized(@"No apps in this source") detail:nil actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCSourceApp *app = _status.apps[indexPath.row];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    LCUpdaterConfigureSourceAppCell(cell, app, _snapshot, _displayMap ?: @{}, self, NO, nil);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            return; // Enabled switch row
        }
        BOOL isRetryRow = _status.isGitHub ? (indexPath.row == 2) : (indexPath.row == 1);
        if (isRetryRow) {
            if (!_status.enabled) { return; }
            LCUpdaterLightHaptic();
            [self retrySingleSource];
            return;
        }
        if (_status.isGitHub && indexPath.row == 1) {
            if (_repo) {
                LCUpdaterBindViewController *page = [[LCUpdaterBindViewController alloc] initWithRepo:_repo installed:[self installedApps]];
                [self.navigationController pushViewController:page animated:YES];
            } else {
                UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Repository not found")
                                                                               message:LCLocalized(@"This GitHub repository is no longer in the source list. Go back and refresh.")
                                                                        preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                [self presentViewController:alert animated:YES completion:nil];
            }
            return;
        }
        __weak typeof(self) weakSelf = self;
        LCSourceStatus *status = _status;
        LCUpdaterConfirmSourceDeletion(self, status, _repo, ^{
            for (UIViewController *controller in weakSelf.navigationController.viewControllers) {
                if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
                    [(LCUpdaterSourcesViewController *)controller removeSourceFromDisplay:status];
                    break;
                }
            }
            LCUpdaterRefreshAfterSourceChange();
            [weakSelf.navigationController popViewControllerAnimated:YES];
        });
        return;
    }
    if (indexPath.section == 2 && _status.apps.count > 0) {
        LCSourceApp *app = _status.apps[indexPath.row];
        LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
        LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
        LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                            installed:installed
                                                                                             versions:app.versions
                                                                                                match:match
                                                                                     bundleIdentifier:app.bundleIdentifier
                                                                                              iconURL:app.iconURL];
        page.appDescription = app.appDescription;
        page.appSubtitle = app.subtitle;
        page.selectedSourceApp = app;
        page.sourceDisplayMap = _displayMap;
        [self.navigationController pushViewController:page animated:YES];
    }
}
@end

#pragma mark - Overlay + pill

@interface LCUpdaterUI ()
@property (nonatomic, strong) UIView *pill;
@property (nonatomic, strong) UILabel *badge;
@property (nonatomic, strong) NSTimer *visibilityTimer;
@property (nonatomic, assign) BOOL overlayVisible;
@property (nonatomic, assign) NSUInteger badgeCount;
@property (nonatomic, weak, nullable) UITabBarItem *tweaksTabItem;
@property (nonatomic, weak, nullable) UITabBarItem *installedTabItem;
@property (nonatomic, assign) BOOL badgeRefreshPending;
@property (nonatomic, strong, nullable) NSTimer *badgePollTimer;
@property (nonatomic, assign) NSUInteger preHandoffBadgeCount;
@property (nonatomic, assign) NSTimeInterval badgePollDeadline;
@property (nonatomic, assign) BOOL badgePollInFlight;
@property (nonatomic, assign) NSUInteger badgePollGeneration;
@property (nonatomic, copy, nullable) NSString *badgePollTargetBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *badgePollTargetVersion;
@property (nonatomic, copy, nullable) NSString *badgePollTargetBuildVersion;
@property (nonatomic, assign) NSUInteger badgePollPresentForcedGeneration;
@property (nonatomic, assign) NSTimeInterval lastPillLongPressTime;
@property (nonatomic, weak, nullable) UIView *overlayHostView;
@property (nonatomic, assign) CGSize overlayHostBoundsSize;
@end

@implementation LCUpdaterUI

+ (instancetype)sharedUI {
    static LCUpdaterUI *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterUI alloc] init];
        // 1.5.1: refresh the floating-button badge when a plugin update
        // check finishes (the singleton never deallocates, so no
        // removal is needed).
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(selfUpdateDidChange)
                                                     name:LCUpdaterSelfUpdateDidChangeNotification
                                                   object:nil];
        // 1.5.21 (Issue #26): recount the badge when tweak update
        // results change (background check, manual check, install).
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(selfUpdateDidChange)
                                                     name:LCUpdaterTweakUpdatesDidChangeNotification
                                                   object:nil];
        // After an install handoff the user returns from
        // LiveContainer's install flow: force a badge refresh then,
        // bypassing the 120s/60min background throttles.
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(applicationDidBecomeActive)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];
    });
    return instance;
}

- (void)selfUpdateDidChange {
    [self updateBadgeLabel];
}

- (void)noteInstallHandoff {
    [self noteInstallHandoffForBundleIdentifier:nil
                                  targetVersion:nil
                             targetBuildVersion:nil];
}

- (void)noteInstallHandoffForBundleIdentifier:(NSString *)bundleIdentifier
                                targetVersion:(NSString *)targetVersion
                           targetBuildVersion:(NSString *)targetBuildVersion {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                         targetVersion:targetVersion
                                    targetBuildVersion:targetBuildVersion];
        });
        return;
    }
    // Archived-IPAs carry the archive version string "8.0.60 (123)";
    // split it back into version + build for the landed check.
    if (!targetBuildVersion.length && [targetVersion hasSuffix:@")"]) {
        NSRange open = [targetVersion rangeOfString:@" (" options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *build = [targetVersion substringWithRange:
                NSMakeRange(open.location + 2,
                            targetVersion.length - open.location - 3)];
            if (build.length) {
                targetBuildVersion = build;
                targetVersion = [targetVersion substringToIndex:open.location];
            }
        }
    }
    // Returning from LiveContainer's in-process install flow does not
    // reliably fire DidBecomeActive (confirmed on device), so poll:
    // cache-only rescans every 4s for up to ~3min until the installed
    // version matches the target, or the update count changes.
    _badgePollGeneration++;
    _badgeRefreshPending = YES;
    _badgePollTargetBundleIdentifier = bundleIdentifier.length ? bundleIdentifier : nil;
    _badgePollTargetVersion = targetVersion.length ? targetVersion : nil;
    _badgePollTargetBuildVersion = targetBuildVersion.length ? targetBuildVersion : nil;
    _preHandoffBadgeCount = _badgeCount;
    _badgePollDeadline = [NSDate timeIntervalSinceReferenceDate] + 180.0;
    [self stopBadgePollTimer];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:4.0 repeats:YES block:^(__unused NSTimer *t) {
        [weakSelf badgePollTick];
    }];
    timer.tolerance = 0.5;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    _badgePollTimer = timer;
}

- (void)stopBadgePollTimer {
    [_badgePollTimer invalidate];
    _badgePollTimer = nil;
    _badgePollInFlight = NO;
}

/// Ends the poll: bumps the generation so any tick completion still in
/// flight is ignored instead of acting on a superseded handoff.
- (void)finishBadgePoll {
    _badgePollGeneration++;
    _badgeRefreshPending = NO;
    _badgePollTargetBundleIdentifier = nil;
    _badgePollTargetVersion = nil;
    _badgePollTargetBuildVersion = nil;
    [self stopBadgePollTimer];
}

- (BOOL)badgePollTargetLandedInSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (!_badgePollTargetBundleIdentifier.length ||
        !_badgePollTargetVersion.length) {
        return NO;
    }
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if ([app.bundleIdentifier caseInsensitiveCompare:
                _badgePollTargetBundleIdentifier] == NSOrderedSame) {
            return LCUpdaterVersionMatchesInstalled(_badgePollTargetVersion,
                                                    _badgePollTargetBuildVersion,
                                                    app.version,
                                                    app.buildVersion);
        }
    }
    return NO;
}

- (void)badgePollTick {
    if (!_badgeRefreshPending) {
        [self stopBadgePollTimer];
        return;
    }
    if ([NSDate timeIntervalSinceReferenceDate] > _badgePollDeadline) {
        // One final (full) refresh before stopping, so an install that
        // landed just past the deadline still clears the badge.
        [self finishBadgePoll];
        [self refreshBadgeAfterInstall];
        return;
    }
    if (_badgePollInFlight) {
        return;
    }
    _badgePollInFlight = YES;
    NSUInteger generation = _badgePollGeneration;
    __weak typeof(self) weakSelf = self;
    // Cache-only refresh: installed apps are rescanned, source data
    // comes from cache/previous snapshot — no network per tick,
    // whatever the TTL (0 included) or previous source errors.
    [[LCUpdaterService sharedService] refreshCacheOnlyWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUI *strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_badgePollGeneration ||
            !strongSelf->_badgeRefreshPending) {
            return; // superseded handoff; do not touch its state
        }
        strongSelf->_badgePollInFlight = NO;
        [strongSelf updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        if ([strongSelf badgePollTargetLandedInSnapshot:snapshot] ||
            snapshot.updateCount != strongSelf->_preHandoffBadgeCount) {
            [strongSelf finishBadgePoll];
            // Full forced pass once the install landed (tweak + plugin).
            [strongSelf refreshBadgeAfterInstall];
        }
    }];
}

- (void)applicationDidBecomeActive {
    if (_badgeRefreshPending) {
        [self badgePollTick];
    }
}

- (void)dealloc {
    [_badgePollTimer invalidate];
    [_visibilityTimer invalidate];
}

- (void)refreshBadgeAfterInstall {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshBadgeAfterInstall];
        });
        return;
    }
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
    [[LCUpdaterTweakManager sharedManager] checkAllTweakUpdatesInBackgroundForced];
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:nil];
    [self updateBadgeLabel];
}

- (void)installOverlay {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installOverlay];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    // 1.5.4 (LCGridLayout): the pill is mounted inside the host UI, so it
    // leaves the screen with the host when a guest app opens. 1.5.5 mounts
    // it on the host tab bar controller's view, above page-level overlays
    // such as LCGridLayout. 1.5.18 lets it appear on the Apps page, Sources
    // page, or both; the visibility tick below reuses this single pill and
    // hides it on other pages or while a modal is presented.
    [self startVisibilityTimer];
    LCUpdaterAttachFallbackGestures();
}

- (void)buildPillInView:(UIView *)view {
    LCUpdaterFloatingButton *pill = [LCUpdaterFloatingButton buttonWithType:UIButtonTypeSystem];
    pill.frame = CGRectMake(0, 0, kFloatingButtonSize, kFloatingButtonSize);
    pill.layer.cornerRadius = kFloatingButtonSize / 2.0;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.layer.shadowColor = [UIColor blackColor].CGColor;
    pill.layer.shadowOpacity = 0.18;
    pill.layer.shadowRadius = 7;
    pill.layer.shadowOffset = CGSizeMake(0, 3);
    pill.userInteractionEnabled = YES;
    pill.accessibilityTraits = UIAccessibilityTraitButton;

    // Liquid Glass on iOS 26+: UIGlassEffect backdrop inside the
    // same fixed 36pt circle. Resolved dynamically so the dylib
    // still builds/loads against older SDKs and systems; iOS < 26
    // keeps the current solid blue style exactly.
    BOOL glassApplied = NO;
    if (@available(iOS 26.0, *)) {
        Class glassClass = NSClassFromString(@"UIGlassEffect");
        id effect = glassClass ? [[glassClass alloc] init] : nil;
        if (effect) {
            if ([effect respondsToSelector:@selector(setTintColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    effect, @selector(setTintColor:),
                    [[UIColor systemBlueColor] colorWithAlphaComponent:0.55]);
            }
            if ([effect respondsToSelector:@selector(setIsInteractive:)]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    effect, @selector(setIsInteractive:), YES);
            }
            UIVisualEffectView *glass =
                [[UIVisualEffectView alloc] initWithEffect:effect];
            glass.frame = pill.bounds;
            glass.autoresizingMask =
                UIViewAutoresizingFlexibleWidth |
                UIViewAutoresizingFlexibleHeight;
            glass.layer.cornerRadius = kFloatingButtonSize / 2.0;
            glass.layer.cornerCurve = kCACornerCurveContinuous;
            glass.clipsToBounds = YES;
            glass.userInteractionEnabled = NO;
            [pill addSubview:glass];
            pill.backgroundColor = [UIColor clearColor];
            glassApplied = YES;
        }
    }
    if (!glassApplied) {
        pill.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.94];
        pill.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
        pill.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
    }

    UIImageSymbolConfiguration *symbolConfig = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.down.circle.fill" withConfiguration:symbolConfig]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:icon];

    UILabel *badge = [[UILabel alloc] init];
    badge.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightBold];
    badge.textColor = UIColor.whiteColor;
    badge.backgroundColor = [UIColor systemRedColor];
    badge.textAlignment = NSTextAlignmentCenter;
    badge.layer.cornerRadius = 9;
    badge.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    badge.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.72].CGColor;
    badge.clipsToBounds = YES;
    badge.hidden = YES;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:badge];

    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:pill.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:19],
        [icon.heightAnchor constraintEqualToConstant:19],
        [badge.topAnchor constraintEqualToAnchor:pill.topAnchor constant:-3],
        [badge.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:3],
        [badge.widthAnchor constraintGreaterThanOrEqualToConstant:18],
        [badge.heightAnchor constraintEqualToConstant:18],
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(presentManager)];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    // Long-press = quick refresh check (badge/tweaks/self-update);
    // the pill still cannot be hidden. Pan wins once dragging starts
    // because long-press requires a stationary press.
    UILongPressGestureRecognizer *longPress =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                      action:@selector(handlePillLongPress:)];
    longPress.minimumPressDuration = 0.5;
    // No requireGestureRecognizerToFail: that delayed every tap by
    // the long-press duration. Long-press suppresses the tap that
    // follows it via lastPillLongPressTime instead.
    [pill addGestureRecognizer:tap];
    [pill addGestureRecognizer:pan];
    [pill addGestureRecognizer:longPress];
    [view addSubview:pill];
    _pill = pill;
    _badge = badge;
    [self updateBadgeLabel];
    [self layoutPillInBounds:view.bounds animated:NO];
}

- (void)layoutPillInBounds:(CGRect)bounds animated:(BOOL)animated {
    if (!_pill) {
        return;
    }
    UIEdgeInsets insets = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) {
        insets = _pill.superview ? _pill.superview.safeAreaInsets : UIEdgeInsetsZero;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL snapRight = YES;
    if ([defaults objectForKey:kPillSideKey]) {
        snapRight = [defaults boolForKey:kPillSideKey];
    }
    CGFloat width = kFloatingButtonSize;
    CGFloat height = kFloatingButtonSize;
    CGFloat minY = insets.top + kFloatingButtonMargin;
    CGFloat bottomClearance = snapRight ? kFloatingButtonBottomClearance : kFloatingButtonMargin;
    CGFloat maxY = CGRectGetHeight(bounds) - insets.bottom - height - bottomClearance;
    if (maxY < minY) {
        maxY = minY;
    }
    CGFloat y = [defaults objectForKey:kPillYKey] ? [defaults floatForKey:kPillYKey] : (minY + (maxY - minY) * 0.28);
    y = MIN(MAX(y, minY), maxY);
    CGFloat x = snapRight ? (CGRectGetWidth(bounds) - insets.right - width - kFloatingButtonMargin) : (insets.left + kFloatingButtonMargin);
    CGRect frame = CGRectMake(x, y, width, height);
    void (^apply)(void) = ^{
        self.pill.frame = frame;
    };
    if (animated) {
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.4 options:UIViewAnimationOptionCurveEaseInOut animations:apply completion:nil];
    } else {
        apply();
    }
}

- (void)handlePillLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    _lastPillLongPressTime = [NSDate timeIntervalSinceReferenceDate];
    LCUpdaterLightHaptic();
    [self refreshBadgeAfterInstall];
}
- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *view = _pill.superview;
    if (!view || !_pill) {
        return;
    }
    CGPoint translation = [pan translationInView:view];
    if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint center = _pill.center;
        center.x += translation.x;
        center.y += translation.y;
        _pill.center = center;
        [pan setTranslation:CGPointZero inView:view];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGRect bounds = view.bounds;
        BOOL snapRight = _pill.center.x > CGRectGetMidX(bounds);
        [[NSUserDefaults standardUserDefaults] setBool:snapRight forKey:kPillSideKey];
        [[NSUserDefaults standardUserDefaults] setFloat:(float)_pill.frame.origin.y forKey:kPillYKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
        LCUpdaterLightHaptic();
        [self layoutPillInBounds:bounds animated:YES];
    }
}

- (void)removeOverlay {
    [self stopVisibilityTimer];
    [_pill removeFromSuperview];
    _pill = nil;
    _badge = nil;
    _overlayVisible = NO;
    _overlayHostView = nil;
    _overlayHostBoundsSize = CGSizeZero;
}

- (void)startVisibilityTimer {
    [self stopVisibilityTimer];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(__unused NSTimer *timer) {
        [weakSelf updateOverlayVisibility];
    }];
    timer.tolerance = 0.04;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    _visibilityTimer = timer;
    [self updateOverlayVisibility];
}

- (void)stopVisibilityTimer {
    [_visibilityTimer invalidate];
    _visibilityTimer = nil;
}

- (void)updateOverlayVisibility {
    // Keep one pill mounted on the host tab bar controller's view, one level
    // above page overlays such as LCGridLayout. Switching between Apps and
    // Sources does not recreate it: it only changes visibility and layout.
    UIViewController *hosting = nil;
    UITabBarController *tabs = nil;
    LCUpdaterHostPageKind page = LCUpdaterCurrentHostPage(&hosting, &tabs);
    if (page == LCUpdaterHostPageKindOther || !hosting) {
        if (_pill) {
            _pill.hidden = YES;
        }
        _overlayVisible = NO;
        _overlayHostView = nil;
        return;
    }

    UIView *attachView = tabs.view ?: hosting.tabBarController.view ?: hosting.view;
    if (!attachView) {
        if (_pill) {
            _pill.hidden = YES;
        }
        _overlayVisible = NO;
        _overlayHostView = nil;
        return;
    }

    BOOL sourcesAvailable = page == LCUpdaterHostPageKindSources ||
        LCUpdaterHostHasSourcesTab(tabs);
    BOOL allowed = LCUpdaterFloatingPageAllows(page, sourcesAvailable);
    BOOL attachChanged = NO;
    if (!_pill) {
        if (allowed) {
            [self buildPillInView:attachView];
            attachChanged = YES;
        }
    } else if (_pill.superview != attachView) {
        [attachView addSubview:_pill];
        attachChanged = YES;
    }
    if (!_pill) {
        _overlayVisible = NO;
        _overlayHostView = nil;
        return;
    }

    if (allowed && _pill.superview == attachView && attachView.subviews.lastObject != _pill) {
        [attachView bringSubviewToFront:_pill];
    }
    BOOL visible = allowed && _pill.superview == attachView;
    BOOL visibilityChanged = visible != _overlayVisible;
    if (visibilityChanged) {
        // A tab bar that appeared later gets its long-press recognizer.
        // Attach itself is throttled, and the recognizer is idempotent.
        LCUpdaterAttachFallbackGestures();
    }
    if (visible) {
        CGSize boundsSize = attachView.bounds.size;
        BOOL hostChanged = _overlayHostView != attachView;
        BOOL boundsChanged = !CGSizeEqualToSize(_overlayHostBoundsSize, boundsSize);
        if (visibilityChanged || attachChanged || hostChanged || boundsChanged) {
            [self layoutPillInBounds:attachView.bounds animated:NO];
            _overlayHostView = attachView;
            _overlayHostBoundsSize = boundsSize;
        }
    } else {
        _overlayHostView = nil;
    }
    _pill.hidden = !visible;
    _overlayVisible = visible;
    if (visible && visibilityChanged && _badgeRefreshPending) {
        [self badgePollTick];
    }
}

- (void)reloadOverlayPreference {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reloadOverlayPreference];
        });
        return;
    }
    if (!_visibilityTimer) {
        [self installOverlay];
        return;
    }
    [self updateOverlayVisibility];
}

- (void)updateBadgeWithSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeWithSnapshot:snapshot];
        });
        return;
    }
    _badgeCount = snapshot.updateCount;
    [self updateBadgeLabel];
    // Badge text changed; position did not — visibility/layout is owned by
    // updateOverlayVisibility, which only lays out when visibility flips.
    [self updateOverlayVisibility];
}

- (void)updateBadgeLabel {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeLabel];
        });
        return;
    }
    NSUInteger tweakCount = [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount;
    // 1.5.21: keep an already-presented Tweaks tab badge in sync too.
    if (_installedTabItem) {
        _installedTabItem.badgeValue = _badgeCount > 0
            ? [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount] : nil;
    }
    if (_tweaksTabItem) {
        _tweaksTabItem.badgeValue = tweakCount > 0
            ? [NSString stringWithFormat:@"%lu", (unsigned long)tweakCount] : nil;
    }
    if (!_badge) {
        return;
    }
    // 1.5.21 (Issue #26): the badge counts guest-app updates, managed
    // tweak updates, and a plugin self-update (+1). The old 10pt corner
    // dot for the plugin itself was too easy to miss, so it is gone;
    // the accessibility label below says which kinds are pending.
    BOOL pluginUpdate = [LCUpdaterSelfUpdate sharedUpdater].latestInfo.isNewer;
    NSUInteger total = _badgeCount + tweakCount + (pluginUpdate ? 1 : 0);
    if (total == 0) {
        _badge.hidden = YES;
        _badge.text = nil;
    } else {
        _badge.hidden = NO;
        _badge.text = total > 99 ? @"99+" : [NSString stringWithFormat:@"%lu", (unsigned long)total];
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (_badgeCount > 0) {
        [parts addObject:LCLocalizedFormat(@"App updates: %lu", (unsigned long)_badgeCount)];
    }
    if (tweakCount > 0) {
        [parts addObject:LCLocalizedFormat(@"Tweak updates: %lu", (unsigned long)tweakCount)];
    }
    if (pluginUpdate) {
        [parts addObject:LCLocalized(@"A new LCAppUpdater version is available")];
    }
    _pill.accessibilityLabel = parts.count
        ? [parts componentsJoinedByString:LCLocalized(@", ")]
        : LCLocalized(@"Update");
    _pill.accessibilityHint = LCLocalized(@"Tap to open LCAppUpdater. Long-press to check for updates. Drag to move.");
}

- (void)presentManager {
    // A tap that ends a long-press must not also open the manager.
    if ([NSDate timeIntervalSinceReferenceDate] - _lastPillLongPressTime < 1.0) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self presentManager];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    UIViewController *host = LCUpdaterHostTopViewController();
    if (!host) {
        return;
    }
    if ([host.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [host.tabBarController.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return;
    }
    // 1.5.4: the pill is a subview of the host page now, not its own
    // window — hide the button itself while the manager is up. The
    // tick re-shows it when the manager is dismissed.
    _pill.hidden = YES;
    _overlayVisible = NO;
    UITabBarController *tabs = [self makeTabBar];
    // 1.5.2: the sheet's grabber sits on the same row as the navigation
    // bar's buttons and overlaps the nav-bar buttons (reported on
    // device 2026-12-01): the nav bar is laid out flush with the sheet's
    // top edge, with no room reserved for the grabber. Push the whole
    // tab bar controller's content down so the nav bar clears the
    // grabber; the grabber itself stays visible. 16pt clears the ~5pt
    // grabber plus its top margin with a small gap. Applied to the tab
    // bar controller so all tabs move together.
    tabs.additionalSafeAreaInsets = UIEdgeInsetsMake(16.0, 0, 0, 0);
    tabs.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        if (tabs.sheetPresentationController) {
            tabs.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
            tabs.sheetPresentationController.prefersGrabberVisible = YES;
        }
    }
    [host presentViewController:tabs animated:YES completion:^{
        [self presentOnboardingIfNeededFrom:tabs];
    }];
    if (_badgeRefreshPending &&
        _badgePollPresentForcedGeneration != _badgePollGeneration) {
        // Opening the manager right after an install: one full forced
        // refresh (the poll keeps running until the target lands).
        _badgePollPresentForcedGeneration = _badgePollGeneration;
        [self refreshBadgeAfterInstall];
    } else if (_badgeRefreshPending) {
        [self badgePollTick];
    }
    if (![LCUpdaterService sharedService].latestSnapshot) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        }];
    }
    // 1.5.1: auto-check for a plugin update on first presentation per
    // launch (not on every tap / tab switch). checkForUpdateForced:NO
    // already throttles to the Settings auto-check interval and posts
    // LCUpdaterSelfUpdateDidChangeNotification, which drives the
    // floating-button badge; no alert is shown here.
    static BOOL autoCheckedPluginUpdate = NO;
    if (!autoCheckedPluginUpdate) {
        autoCheckedPluginUpdate = YES;
        [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
    }
}

- (void)presentOnboardingIfNeededFrom:(UITabBarController *)tabs {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:kOnboardingSeenKey]) {
        return;
    }
    // Upgrading users already have plugin state; don't onboard
    // them. Any prior plugin preference/state counts — including
    // a settings-only user who changed toggles/intervals/language
    // but never added a source or binding (the old hand-listed
    // keys missed exactly that user). Keys written automatically
    // before this first presentation (auto-check stamps, source
    // health, reopen hint, ...) are excluded inside the policy.
    BOOL existingUser = LCUpdaterDefaultsIndicateExistingUser(
        [defaults dictionaryRepresentation]);
    if (existingUser) {
        [defaults setBool:YES forKey:kOnboardingSeenKey];
        return;
    }
    if (tabs.presentedViewController || !tabs.view.window) {
        // Cannot present now: leave the flag unset so the guide
        // still shows on the next manager open instead of being
        // silently consumed.
        return;
    }
    [defaults setBool:YES forKey:kOnboardingSeenKey];
    LCUpdaterOnboardingViewController *onboarding =
        [[LCUpdaterOnboardingViewController alloc] init];
    onboarding.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        onboarding.sheetPresentationController.detents =
            @[UISheetPresentationControllerDetent.largeDetent];
        onboarding.sheetPresentationController.prefersGrabberVisible = YES;
    }
    __weak UITabBarController *weakTabs = tabs;
    onboarding.onFinish = ^(BOOL goToSources) {
        if (goToSources) {
            weakTabs.selectedIndex = 1; // Sources: add the first source
        }
    };
    [tabs presentViewController:onboarding animated:YES completion:nil];
}

- (UITabBarController *)makeTabBar {
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    LCUpdaterInstalledViewController *installed = [[LCUpdaterInstalledViewController alloc] init];
    LCUpdaterBrowseViewController *browse = [[LCUpdaterBrowseViewController alloc] init];
    LCUpdaterTweaksViewController *tweaks = [[LCUpdaterTweaksViewController alloc] initWithFolder:nil];
    LCUpdaterTokenViewController *settings = [[LCUpdaterTokenViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UIImage *img1 = [UIImage systemImageNamed:@"apps.iphone"];
    UIImage *img2 = [UIImage systemImageNamed:@"tray.full"];
    UIImage *img3 = [UIImage systemImageNamed:@"puzzlepiece"];
    UIImage *img4 = [UIImage systemImageNamed:@"gearshape"];
    installed.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Installed") image:img1 tag:0];
    browse.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Sources") image:img2 tag:1];
    tweaks.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Tweaks") image:img3 tag:2];
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Settings") image:img4 tag:3];
    UINavigationController *n2 = [[UINavigationController alloc] initWithRootViewController:installed];
    UINavigationController *n3 = [[UINavigationController alloc] initWithRootViewController:browse];
    UINavigationController *n4 = [[UINavigationController alloc] initWithRootViewController:tweaks];
    UINavigationController *n5 = [[UINavigationController alloc] initWithRootViewController:settings];
    n2.navigationBar.prefersLargeTitles = YES;
    n3.navigationBar.prefersLargeTitles = YES;
    n4.navigationBar.prefersLargeTitles = YES;
    n5.navigationBar.prefersLargeTitles = YES;
    tabs.viewControllers = @[n2, n3, n4, n5];
    // 1.5.1: the shared UI singleton owns the tab bar for as long as it
    // exists, so it is the delegate (see didSelectViewController: below).
    tabs.delegate = self;
    _installedTabItem = installed.tabBarItem;
    if (_badgeCount > 0) {
        installed.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount];
        // Floating-button entry lands on pending updates directly.
        [installed showUpdatesFilter];
    }
    _tweaksTabItem = tweaks.tabBarItem;
    NSUInteger tweakBadge = [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount;
    if (tweakBadge > 0) {
        tweaks.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)tweakBadge];
    }
    return tabs;
}

/// 1.5.1: every tab is an entry point. Selecting a tab — switching from
/// another tab or re-tapping the current one — returns it to its root
/// page (Installed / Sources / Tweaks / Settings main page).
/// Animated NO: this is a tab switch, not a navigation. The pop runs
/// synchronously at selection time, so programmatic flows that select a
/// tab and then push (LCUpdaterOpenSourceManagement / Detail) are
/// unaffected: their pushes happen after the selection.
- (void)tabBarController:(UITabBarController *)tabBarController
 didSelectViewController:(UIViewController *)viewController {
    if ([viewController isKindOfClass:[UINavigationController class]]) {
        [(UINavigationController *)viewController popToRootViewControllerAnimated:NO];
    }
}

@end

#pragma mark - Tweaks

@interface LCUpdaterTweakCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) void (^switchHandler)(BOOL enabled);
@end

@implementation LCUpdaterTweakCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleDefault;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 2;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"Update"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _actionButton.accessibilityHint = LCLocalized(@"Tap to download first, then confirm before updating this tweak");
        _enableSwitch = [[UISwitch alloc] init];
        [_enableSwitch addTarget:self action:@selector(handleSwitch) forControlEvents:UIControlEventValueChanged];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 5.0;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[_actionButton, _enableSwitch]];
        right.axis = UILayoutConstraintAxisHorizontal;
        right.spacing = 10.0;
        right.alignment = UIStackViewAlignmentCenter;
        right.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:text];
        [self.contentView addSubview:right];
        [NSLayoutConstraint activateConstraints:@[
            [text.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY],
            [text.trailingAnchor constraintEqualToAnchor:right.leadingAnchor constant:-kTextButtonGap],
            [right.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [right.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleSwitch {
    if (self.switchHandler) {
        self.switchHandler(self.enableSwitch.isOn);
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.switchHandler = nil;
    self.actionButton.hidden = NO;
    self.enableSwitch.hidden = NO;
}
@end

/// Every tweak on disk: root tweaks plus every folder's tweaks,
/// regardless of which page asked. "Back Up All" / restore used to
/// only see the current page's rows, so folder tweaks were silently
/// skipped from the root (and root tweaks from inside a folder).
/// Plain directory reads; safe off the main queue.
static NSArray<LCUpdaterTweakItem *> *LCUpdaterAllTweakItemsOnDisk(void) {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in [manager scanRootItems]) {
        if (item.isFolder) {
            [all addObjectsFromArray:[manager scanFolderItems:item.relativePath]];
        } else {
            [all addObject:item];
        }
    }
    return all;
}

/// Long-press copy for a tweak's update source address (Hui
/// 2026-12-18: Tweaks had no way to copy it, unlike the Sources
/// list). GitHub sources copy owner/repo, direct/.deb copy the URL;
/// nil when the tweak has no usable source.
static UIContextMenuConfiguration *LCUpdaterTweakSourceCopyMenu(LCUpdaterTweakSource *source) {
    BOOL github = [source.kind isEqualToString:@"github"];
    NSString *value = github ? source.repo : source.urlString;
    if (!value.length) {
        return nil;
    }
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggestedActions) {
            UIAction *copy = [UIAction actionWithTitle:github ? LCLocalized(@"Copy owner/repo") : LCLocalized(@"Copy URL")
                image:[UIImage systemImageNamed:@"doc.on.doc"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    [UIPasteboard generalPasteboard].string = value;
                    LCUpdaterLightHaptic();
                }];
            return [UIMenu menuWithTitle:@"" children:@[copy]];
        }];
}

@implementation LCUpdaterTweaksViewController {
    NSString *_folder; // nil = Tweaks root
    NSArray<LCUpdaterTweakItem *> *_tweaks;
    NSArray<LCUpdaterTweakItem *> *_folders;
    NSDictionary<NSString *, NSNumber *> *_folderCounts;
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *_updateResults;
    BOOL _checkingAll;
    BOOL _didShowRestartPrompt; // 1.5.15/1.5.16: one restart prompt per page session, even for multi-file picks
    BOOL _didShowNextLaunchNote; // 1.5.16: folder-tweak note, tracked separately from the restart prompt
    UIBarButtonItem *_checkAllItem;
    UIBarButtonItem *_menuItem;
    UIBarButtonItem *_batchEnableItem;
    UIBarButtonItem *_batchDisableItem;
    BOOL _backingUp;
    UIRefreshControl *_refresh;
    NSMutableDictionary<NSString *, NSString *> *_sourceErrors;
    NSMutableArray<NSURL *> *_pendingLocalImports; // serialized multi-file picks
    BOOL _localImportInFlight;
}
- (instancetype)initWithFolder:(NSString *)relativeFolderPath {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _folder = [relativeFolderPath copy];
        // All Tweaks controllers (root + folder drill-downs) share one
        // results cache, so a bulk check from the root is visible inside
        // a folder and vice versa.
        _updateResults = [LCUpdaterTweakManager sharedManager].sharedUpdateResults;
        _sourceErrors = [NSMutableDictionary dictionary];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _folder.length ? [_folder lastPathComponent] : LCLocalized(@"Tweaks");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    // Unify with Installed/Sources (Hui 2026-12-17): inline title.
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (!_folder.length) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.5.1: text button -> arrow.clockwise icon (same action, same
    // enabled/disabled toggling); accessibility label keeps the name.
    _checkAllItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(checkAllTapped)];
    _checkAllItem.accessibilityLabel = LCLocalized(@"Check for Updates");
    __weak typeof(self) weakSelf = self;
    // 1.5.1: "新建文件夹" is root-only — LC has top-level per-app
    // folders only, and nested folders are not a thing there either.
    UIAction *createFolderAction = nil;
    if (!_folder.length) {
        createFolderAction = [UIAction actionWithTitle:LCLocalized(@"New Folder")
                                                 image:[UIImage systemImageNamed:@"folder"]
                                            identifier:nil
                                               handler:^(__kindof UIAction *action) { [weakSelf createFolderTapped]; }];
    }
    NSMutableArray<UIMenuElement *> *menuChildren = [NSMutableArray arrayWithArray:@[
        [UIAction actionWithTitle:LCLocalized(@"Import from Files")
                            image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromFileTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"Import from URL")
                            image:[UIImage systemImageNamed:@"link"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromURLTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"Import Tweak from GitHub Repo")
                            image:[UIImage systemImageNamed:@"arrow.down.app"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromGitHubTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"Select…")
                            image:[UIImage systemImageNamed:@"checkmark.circle"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf beginBatchSelect]; }],
        [UIAction actionWithTitle:LCLocalized(@"Back Up All Tweaks")
                            image:[UIImage systemImageNamed:@"archivebox"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf backupAllTweaks]; }],
        [UIAction actionWithTitle:LCLocalized(@"Restore from Backup…")
                            image:[UIImage systemImageNamed:@"arrow.counterclockwise"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf restoreFromBackup]; }],
        [UIAction actionWithTitle:LCLocalized(@"Sign Current Folder")
                            image:[UIImage systemImageNamed:@"signature"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf signAllTapped]; }]
    ]];
    if (createFolderAction) {
        [menuChildren insertObject:createFolderAction atIndex:0];
    }
    UIMenu *menu = [UIMenu menuWithTitle:@"" children:menuChildren];
    _menuItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] menu:menu];
    self.navigationItem.rightBarButtonItems = @[_checkAllItem, _menuItem];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    // Long-press a folder row for its management page (tap still drills down).
    UILongPressGestureRecognizer *folderLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleFolderLongPress:)];
    [self.tableView addGestureRecognizer:folderLongPress];
    [self.tableView registerClass:[LCUpdaterTweakCell class] forCellReuseIdentifier:@"tweak"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    [self reload];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // The results cache is shared with the other Tweaks controllers; a
    // bulk check that finished elsewhere shows up on appear.
    [self reload];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Leaving the page (drill-down, tab switch, close) ends batch
    // selection: the toolbar belongs to this page's navigation
    // controller and must not linger over the next page.
    if (self.isEditing) {
        [self setEditing:NO animated:NO];
        _batchEnableItem = nil;
        _batchDisableItem = nil;
        if (!_checkingAll) {
            _checkAllItem.enabled = YES;
        }
        _menuItem.enabled = !_backingUp;
    }
    self.navigationController.toolbarHidden = YES;
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)reload {
    // A reload re-reads sources from disk; a stale dead-source warning
    // from an earlier failed check must not survive it (e.g. after the
    // source was fixed on the Manage page). A check that fails after
    // this reload records its error again.
    [_sourceErrors removeAllObjects];
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    if (_folder.length) {
        _tweaks = [manager scanFolderItems:_folder];
        _folders = @[];
        _folderCounts = @{};
    } else {
        NSArray<LCUpdaterTweakItem *> *all = [manager scanRootItems];
        NSMutableArray<LCUpdaterTweakItem *> *tweaks = [NSMutableArray array];
        NSMutableArray<LCUpdaterTweakItem *> *folders = [NSMutableArray array];
        for (LCUpdaterTweakItem *item in all) {
            if (item.isFolder) {
                [folders addObject:item];
            } else {
                [tweaks addObject:item];
            }
        }
        _tweaks = tweaks;
        _folders = folders;
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
        for (LCUpdaterTweakItem *folder in folders) {
            counts[folder.relativePath] = @([[manager scanFolderItems:folder.relativePath] count]);
        }
        _folderCounts = counts;
    }
    [_refresh endRefreshing];
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (_folder.length) {
        return 1;
    }
    return _folders.count > 0 ? 2 : 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return (NSInteger)_folders.count;
    }
    if (_tweaks.count == 0) {
        return 1; // Empty state.
    }
    return (NSInteger)_tweaks.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return LCLocalized(@"Grouped by App");
    }
    if (_folder.length || _tweaks.count > 0) {
        return _folder.length ? nil : LCLocalized(@"Global Tweaks");
    }
    return nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (NSString *)detailTextForItem:(LCUpdaterTweakItem *)item source:(LCUpdaterTweakSource *)source {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSUInteger sameName = 0;
    for (LCUpdaterTweakItem *other in _tweaks) {
        if ([other.displayName caseInsensitiveCompare:item.displayName] == NSOrderedSame) sameName++;
    }
    if (sameName > 1) [parts addObject:LCLocalized(@"⚠ Same-name conflict")];
    BOOL deadSource = source && (([source.kind isEqualToString:@"github"] && !source.repo.length) ||
                                 (![source.kind isEqualToString:@"github"] && !source.urlString.length));
    if (deadSource || _sourceErrors[item.relativePath].length) {
        [parts addObject:LCLocalized(@"⚠ Update source unavailable")];
    }
    if (!item.isEnabled) {
        [parts addObject:LCLocalized(@"Disabled")];
    }
    if (item.isFramework) {
        [parts addObject:LCLocalized(@"Framework")];
    }
    if (item.size) {
        [parts addObject:LCFormatSize(item.size)];
    }
    if (item.modificationDate) {
        [parts addObject:LCFormatDate(item.modificationDate)];
    }
    if (item.isTweakLoader) {
        [parts addObject:LCLocalized(@"Built into LiveContainer")];
    } else if (!item.isFramework) {
        NSString *version = source.installedVersion.length ? source.installedVersion : LCLocalized(@"Unknown Version");
        [parts addObject:LCLocalizedFormat(@"Version: %@", version)];
    }
    LCUpdaterTweakUpdateInfo *info = _updateResults[item.relativePath];
    if (info && info.available) {
        if (info.version.length) {
            [parts addObject:LCLocalizedFormat(@"Update available: %@", info.version)];
        } else {
            [parts addObject:LCLocalized(@"Update available")];
        }
    } else if (!item.isFramework && !item.isTweakLoader && !source) {
        [parts addObject:LCLocalized(@"No update source")];
    }
    return [parts componentsJoinedByString:@" · "];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!_folder.length && indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"folder"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"folder"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        LCUpdaterTweakItem *folder = _folders[indexPath.row];
        cell.textLabel.text = folder.displayName;
        cell.detailTextLabel.text = LCLocalizedFormat(@"Tweaks: %lu", (unsigned long)[_folderCounts[folder.relativePath] unsignedIntegerValue]);
        cell.imageView.image = [UIImage systemImageNamed:@"folder.fill"];
        cell.imageView.tintColor = [UIColor systemBlueColor];
        return cell;
    }
    if (_tweaks.count == 0) {
        LCUpdaterEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        cell.iconView.image = [UIImage systemImageNamed:@"puzzlepiece"];
        cell.titleLabel.text = LCLocalized(@"No Tweaks Yet");
        cell.detailLabel.text = LCLocalized(@"Tap + at the top right to import a .dylib, .deb or .framework from files or a URL.");
        cell.actionButton.hidden = YES;
        return cell;
    }
    LCUpdaterTweakCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak" forIndexPath:indexPath];
    LCUpdaterTweakItem *item = _tweaks[indexPath.row];
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    cell.titleLabel.text = item.displayName;
    cell.detailLabel.text = [self detailTextForItem:item source:source];
    cell.detailLabel.textColor = [cell.detailLabel.text containsString:@"⚠"]
        ? [UIColor systemRedColor] : [UIColor secondaryLabelColor];
    cell.enableSwitch.hidden = item.isTweakLoader;
    cell.enableSwitch.on = item.isEnabled;
    // Batch selection owns the row: the switch / update button must
    // not fire underneath a selection tap.
    cell.enableSwitch.enabled = !tableView.isEditing;
    LCUpdaterTweakUpdateInfo *info = _updateResults[item.relativePath];
    cell.actionButton.hidden = !(info && info.available);
    cell.actionButton.enabled = !tableView.isEditing;
    __weak typeof(self) weakSelf = self;
    cell.actionHandler = ^{
        [weakSelf confirmUpdateForItem:item info:info];
    };
    cell.switchHandler = ^(BOOL enabled) {
        [weakSelf toggleItem:item enabled:enabled];
    };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView.isEditing) {
        [self updateBatchControls];
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!_folder.length && indexPath.section == 1) {
        LCUpdaterTweakItem *folder = _folders[indexPath.row];
        LCUpdaterTweaksViewController *page = [[LCUpdaterTweaksViewController alloc] initWithFolder:folder.relativePath];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (_tweaks.count == 0) {
        return;
    }
    LCUpdaterTweakItem *item = _tweaks[indexPath.row];
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:item onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 0 && _tweaks.count > 0;
}
- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleNone;
}
- (void)tableView:(UITableView *)tableView didDeselectRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    if (self.isEditing) {
        [self updateBatchControls];
    }
}
/// Enable/Disable only make sense with a selection that would
/// actually change state; both start disabled and track selection.
- (void)updateBatchControls {
    BOOL canEnable = NO;
    BOOL canDisable = NO;
    for (NSIndexPath *ip in self.tableView.indexPathsForSelectedRows ?: @[]) {
        if (ip.section != 0 || ip.row >= (NSInteger)_tweaks.count) continue;
        LCUpdaterTweakItem *item = _tweaks[(NSUInteger)ip.row];
        if (item.isTweakLoader) continue;
        if (item.isEnabled) { canDisable = YES; } else { canEnable = YES; }
    }
    _batchEnableItem.enabled = canEnable;
    _batchDisableItem.enabled = canDisable;
}
- (void)handleFolderLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || _folder.length) {
        return;
    }
    NSIndexPath *indexPath = [self.tableView indexPathForRowAtPoint:[gesture locationInView:self.tableView]];
    if (!indexPath || indexPath.section != 1 || indexPath.row >= (NSInteger)_folders.count) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:_folders[indexPath.row] onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    if (tableView.isEditing || indexPath.section != 0 ||
        indexPath.row >= (NSInteger)_tweaks.count) {
        return nil;
    }
    LCUpdaterTweakItem *item = _tweaks[(NSUInteger)indexPath.row];
    LCUpdaterTweakSource *source =
        [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    return LCUpdaterTweakSourceCopyMenu(source);
}
- (void)showErrorMessage:(NSString *)message completion:(nullable void (^)(void))completion {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Operation Failed")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        if (!completion) {
            return;
        }
        // The handler runs while the alert is still on screen; present the
        // follow-up on the next runloop turn so UIKit has finished
        // dismissing it.
        dispatch_async(dispatch_get_main_queue(), ^{
            completion();
        });
    }]];
    LCUpdaterPresentResult(self, alert);
}
- (void)showErrorMessage:(NSString *)message {
    [self showErrorMessage:message completion:nil];
}
- (void)showError:(NSError *)error completion:(nullable void (^)(void))completion {
    [self showErrorMessage:LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Unknown Error") completion:completion];
}
- (void)showError:(NSError *)error {
    [self showError:error completion:nil];
}
- (void)beginBatchSelect {
    if (self.isEditing || _backingUp) {
        return;
    }
    self.tableView.allowsMultipleSelectionDuringEditing = YES;
    [self setEditing:YES animated:YES];
    _batchEnableItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Enable") style:UIBarButtonItemStylePlain target:self action:@selector(batchEnable)];
    _batchDisableItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Disable") style:UIBarButtonItemStylePlain target:self action:@selector(batchDisable)];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Done") style:UIBarButtonItemStyleDone target:self action:@selector(endBatchSelect)];
    UIBarButtonItem *flex = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    self.toolbarItems = @[_batchEnableItem, flex, _batchDisableItem, flex, done];
    self.navigationController.toolbarHidden = NO;
    // While selecting, the other entry points are disabled: check-all
    // / import / backup acting on rows mid-selection (or a switch
    // toggle under the selection) is how state got out of sync.
    _checkAllItem.enabled = NO;
    _menuItem.enabled = NO;
    [self updateBatchControls];
    [self.tableView reloadData];
}
- (void)endBatchSelect {
    [self setEditing:NO animated:YES];
    self.navigationController.toolbarHidden = YES;
    _batchEnableItem = nil;
    _batchDisableItem = nil;
    if (!_checkingAll) {
        _checkAllItem.enabled = YES;
    }
    _menuItem.enabled = !_backingUp;
    [self.tableView reloadData];
}
- (void)batchSetEnabled:(BOOL)enabled {
    NSMutableArray<LCUpdaterTweakItem *> *changedItems = [NSMutableArray array];
    NSUInteger failed = 0;
    for (NSIndexPath *ip in self.tableView.indexPathsForSelectedRows ?: @[]) {
        if (ip.section != 0 || ip.row >= (NSInteger)_tweaks.count) continue;
        LCUpdaterTweakItem *item = _tweaks[(NSUInteger)ip.row];
        if (item.isTweakLoader || item.isEnabled == enabled) continue;
        if (LCUpdaterOperationGuardBusy(
                LCUpdaterFileGuardKey(item.relativePath))) {
            failed++; // install/rollback/sign in flight on this file
            continue;
        }
        if ([[LCUpdaterTweakManager sharedManager] setItem:item enabled:enabled error:nil]) {
            [changedItems addObject:item];
        } else {
            failed++;
        }
    }
    [self endBatchSelect];
    [self reload];
    if (changedItems.count) LCUpdaterNotifyHaptic(YES);
    // Same restart / next-launch prompt as a single toggle: batch
    // enable/disable used to apply silently with no hint that a
    // restart is needed. On partial failure the error shows first,
    // then the restart prompt for the ones that did change.
    void (^restartPrompt)(void) = ^{
        if (changedItems.count == 0) {
            return;
        }
        NSString *title = enabled ? LCLocalized(@"Enabled") : LCLocalized(@"Disabled");
        NSString *line = enabled
            ? LCLocalizedFormat(@"Enabled tweaks: %lu", (unsigned long)changedItems.count)
            : LCLocalizedFormat(@"Disabled tweaks: %lu", (unsigned long)changedItems.count);
        [self showRestartPromptForItems:changedItems title:title line:line];
    };
    if (failed) {
        [self showErrorMessage:LCLocalizedFormat(@"Failed to update %lu tweak(s). %lu succeeded.",
                                                 (unsigned long)failed,
                                                 (unsigned long)changedItems.count)
                    completion:restartPrompt];
    } else {
        restartPrompt();
    }
}
- (void)batchEnable { [self batchSetEnabled:YES]; }
- (void)batchDisable { [self batchSetEnabled:NO]; }
- (void)backupAllTweaks {
    if (_backingUp) {
        return;
    }
    _backingUp = YES;
    _menuItem.enabled = NO;
    __weak typeof(self) weakSelf = self;
    // Off the main queue: scanning every folder plus copying (and
    // dedupe-reading) every dylib froze the UI for large tweaks.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
        NSUInteger count = 0;
        NSUInteger failed = 0;
        // Same-name conflict pairs (Foo.dylib + Foo.dylib.disabled)
        // share one backup key (relativePath with ".disabled"
        // stripped): back up one per base, or the second copy just
        // evicts the first. Enabled copy first, so a conflict pair
        // backs up the live file.
        NSMutableSet<NSString *> *seenBases = [NSMutableSet set];
        NSArray<LCUpdaterTweakItem *> *ordered =
            [LCUpdaterAllTweakItemsOnDisk() sortedArrayUsingComparator:
            ^NSComparisonResult(LCUpdaterTweakItem *a, LCUpdaterTweakItem *b) {
                BOOL aDisabled = [a.relativePath.lowercaseString hasSuffix:@".disabled"];
                BOOL bDisabled = [b.relativePath.lowercaseString hasSuffix:@".disabled"];
                return aDisabled == bDisabled ? NSOrderedSame
                                              : (aDisabled ? NSOrderedDescending : NSOrderedAscending);
            }];
        for (LCUpdaterTweakItem *item in ordered) {
            if (!item.fullPath.length || item.isFramework) continue;
            NSString *base = item.relativePath ?: @"";
            if ([base.lowercaseString hasSuffix:@".disabled"]) {
                base = [base substringToIndex:base.length - @".disabled".length];
            }
            NSString *baseKey = base.lowercaseString;
            if ([seenBases containsObject:baseKey]) continue;
            [seenBases addObject:baseKey];
            if ([manager backupDylibAtDestination:item.fullPath]) {
                count++;
            } else {
                failed++;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                LCUpdaterLog(@"Back Up All finished with no page to report to: %lu ok, %lu failed",
                             (unsigned long)count, (unsigned long)failed);
                return;
            }
            controller->_backingUp = NO;
            controller->_menuItem.enabled = !controller.isEditing;
            NSString *message = failed
                ? LCLocalizedFormat(@"Backed up tweaks: %lu. Failed: %lu",
                                    (unsigned long)count, (unsigned long)failed)
                : LCLocalizedFormat(@"Backed up tweaks: %lu", (unsigned long)count);
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Backup Complete")
                message:message
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(controller, alert);
        });
    });
}
- (void)restoreFromBackup {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSMutableArray<LCUpdaterTweakItem *> *items = [NSMutableArray array];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSArray<LCUpdaterTweakItem *> *all = LCUpdaterAllTweakItemsOnDisk();
    // Same display name in several folders (or an enabled/disabled
    // conflict pair) made identical choice titles; the relative
    // path disambiguates exactly those rows.
    NSMutableDictionary<NSString *, NSNumber *> *nameCounts = [NSMutableDictionary dictionary];
    for (LCUpdaterTweakItem *item in all) {
        NSString *key = item.displayName.lowercaseString ?: @"";
        nameCounts[key] = @(nameCounts[key].unsignedIntegerValue + 1);
    }
    for (LCUpdaterTweakItem *item in all) {
        NSDate *date = [manager latestBackupDateForRelativePath:item.relativePath];
        if (!date) continue;
        [items addObject:item];
        BOOL conflict = nameCounts[item.displayName.lowercaseString].unsignedIntegerValue > 1;
        NSString *label = conflict
            ? [NSString stringWithFormat:@"%@ (%@)", item.displayName, item.relativePath]
            : item.displayName;
        [titles addObject:[NSString stringWithFormat:@"%@ · %@", label, LCFormatDate(date)]];
    }
    if (!items.count) { [self showErrorMessage:LCLocalized(@"No tweak backups yet.")]; return; }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPushChoice(self, LCLocalized(@"Restore from Backup"), titles, ^(NSInteger index) {
        LCUpdaterTweaksViewController *c = weakSelf; if (!c) return;
        LCUpdaterTweakItem *item = items[(NSUInteger)index];
        // Confirm before replacing the current file (same wording as
        // the Manage page rollback), naming the exact path when the
        // display name alone is ambiguous.
        NSDate *date = [manager latestBackupDateForRelativePath:item.relativePath];
        UIAlertController *confirm = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Roll Back Tweak")
                             message:LCLocalizedFormat(@"This will restore the backup from %@. The current version will be backed up first, so you can roll back again afterwards.",
                                                       (LCFormatDateTime(date) ?: @""))
                      preferredStyle:UIAlertControllerStyleAlert];
        [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                                    style:UIAlertActionStyleCancel
                                                  handler:nil]];
        [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Roll Back")
                                                    style:UIAlertActionStyleDefault
                                                  handler:^(__unused UIAlertAction *action) {
            // Same waiting card + in-flight guard as the Manage
            // page rollback (shared key, so the two paths cannot
            // roll the same tweak back concurrently). This path
            // used to run bare: no progress, and re-tapping could
            // start a second rollback over the first.
            LCUpdaterTweaksViewController *host = weakSelf;
            if (!host) return;
            UIViewController *wait = LCUpdaterMakeWaitingCard(
                LCLocalized(@"Rolling Back Tweak"),
                LCLocalized(@"Restoring the backup and re-signing…"));
            if (!LCUpdaterBeginWaitingOperation(
                    LCUpdaterFileGuardKey(item.relativePath), wait)) {
                [host showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
                return;
            }
            LCUpdaterPresentWaitingAlert(host, wait, ^{
                [manager rollbackItem:item completion:^(BOOL success, NSString *message, BOOL needsRestart) {
                    [[LCUpdaterTweakManager sharedManager]
                        discardCachedUpdateResultsForRelativePath:item.relativePath];
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        LCUpdaterTweaksViewController *controller = weakSelf;
                        if (!controller) return;
                        [controller reload];
                        if (!success) {
                            [controller showErrorMessage:message ?: LCLocalized(@"Unknown Error")];
                            return;
                        }
                        if (needsRestart &&
                            LCUpdaterShowRestartPrompt(controller, message)) {
                            return;
                        }
                        UIAlertController *done = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Rollback Complete")
                                             message:message
                                          preferredStyle:UIAlertControllerStyleAlert];
                        [done addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                                 style:UIAlertActionStyleDefault
                                                               handler:nil]];
                        LCUpdaterPresentResult(controller, done);
                    });
                }];
            }, ^{
                // Waiting card never presented: the rollback did
                // not run. Say so instead of failing silently.
                [weakSelf showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
            });
        }]];
        [c presentViewController:confirm animated:YES completion:nil];
    });
}
- (void)toggleItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled {
    if (LCUpdaterOperationGuardBusy(
            LCUpdaterFileGuardKey(item.relativePath))) {
        [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        [self reload];
        return;
    }
    NSError *error = nil;
    if (![[LCUpdaterTweakManager sharedManager] setItem:item enabled:enabled error:&error]) {
        [self showError:error];
        [self reload];
        return;
    }
    LCUpdaterNotifyHaptic(YES);
    [self reload];
    // 1.5.15: enabling/disabling only takes effect after a restart
    // (global) or the app's next launch (folder) — same prompt as imports,
    // and the same once-per-session flag, so toggling several tweaks in a
    // row does not nag.
    NSString *title = enabled ? LCLocalized(@"Enabled") : LCLocalized(@"Disabled");
    NSString *line = enabled
        ? LCLocalizedFormat(@"Enabled %@.", item.displayName)
        : LCLocalizedFormat(@"Disabled %@.", item.displayName);
    [self showRestartPromptForItems:@[item] title:title line:line];
}
/// 1.5.1: create a top-level folder (root only). The manager validates the
/// name and reports the error.
- (void)createFolderTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"New Folder")
                                                                   message:LCLocalized(@"Folder names cannot contain / and cannot start with .")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"Folder Name");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Create") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *name = alert.textFields.firstObject.text;
        NSError *error = nil;
        LCUpdaterTweakItem *created = [[LCUpdaterTweakManager sharedManager] createFolderWithName:name error:&error];
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!created) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller reload];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
/// Drops a cached check result, deleting the temp dir of a .deb
/// extraction it owns. Safe to call when the dir was already removed
/// (e.g. by a completed install). Callers must use this instead of
/// removing the entry directly, or extraction dirs leak. Delegates to
/// the manager so pinned results (#7) and folder prefixes (#6) are
/// handled in one place.
- (void)discardUpdateResultForRelativePath:(NSString *)relativePath {
    [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:relativePath];
}
- (void)discardUpdateResultForItem:(LCUpdaterTweakItem *)item {
    [self discardUpdateResultForRelativePath:item.relativePath];
}
/// Reloads this controller and, if the user has drilled into a folder
/// since a check started, the folder controller that is actually visible
/// (#9). The shared cache already has the new results; both controllers
/// read from it.
- (void)reloadVisibleTweaksController {
    [self reload];
    UIViewController *visible = self.navigationController.topViewController;
    if ([visible isKindOfClass:[LCUpdaterTweaksViewController class]] && visible != self) {
        [(LCUpdaterTweaksViewController *)visible reload];
    } else if ([visible isKindOfClass:[LCUpdaterTweakManageViewController class]]) {
        [(LCUpdaterTweakManageViewController *)visible refreshFromDisk];
    }
}
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        // #8: store the result even if this controller is gone (the user
        // may have popped back from the folder mid-check); the controller
        // is only needed for the UI updates below.
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (error || !info) {
            [controller reloadVisibleTweaksController];
            // Record after the reload (reload clears stale errors), so
            // this failure's dead-source warning actually shows.
            if (error) {
                controller->_sourceErrors[item.relativePath] = LCUpdaterLocalizedErrorMessage(error) ?: @"";
                [controller.tableView reloadData];
            }
            [controller showError:error];
            return;
        }
        [controller->_sourceErrors removeObjectForKey:item.relativePath];
        LCUpdaterNotifyHaptic(info.available);
        [controller reloadVisibleTweaksController];
    }];
}
- (void)checkAllTapped {
    if (_checkingAll || self.isEditing || _backingUp) {
        return;
    }
    _checkingAll = YES;
    _checkAllItem.enabled = NO;
    _menuItem.enabled = NO;
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    [all addObjectsFromArray:_tweaks];
    if (!_folder.length) {
        for (LCUpdaterTweakItem *folder in _folders) {
            [all addObjectsFromArray:[[LCUpdaterTweakManager sharedManager] scanFolderItems:folder.relativePath]];
        }
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkAllUpdatesForItems:all
        completion:^(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results,
                     NSDictionary<NSString *, NSError *> *errors) {
        // #8: store results even if this controller is gone; #9: the
        // visible folder controller (if any) needs the reload, not just
        // the controller that started the check.
        for (NSString *key in results) {
            LCUpdaterTweakUpdateInfo *info = results[key];
            if (info) {
                [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:key];
            }
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            if (errors.count) {
                LCUpdaterLog(@"Check-all finished with %lu failure(s), no page to report to",
                             (unsigned long)errors.count);
            }
            return;
        }
        controller->_checkingAll = NO;
        controller->_checkAllItem.enabled = !controller.isEditing;
        controller->_menuItem.enabled = !controller.isEditing && !controller->_backingUp;
        NSUInteger available = 0;
        for (LCUpdaterTweakUpdateInfo *info in results.allValues) {
            if (info.available) {
                available++;
            }
        }
        LCUpdaterNotifyHaptic(available > 0 && errors.count == 0);
        [controller reloadVisibleTweaksController];
        // Failures were silently dropped before: a dead source looked
        // exactly like "up to date". Record them after the reload
        // (reload clears stale errors) on this page and on the
        // visible folder page, so the dead-source warning shows on
        // the rows, and summarize once.
        if (errors.count == 0) {
            return;
        }
        NSMutableArray<LCUpdaterTweaksViewController *> *pages =
            [NSMutableArray arrayWithObject:controller];
        UIViewController *visible = controller.navigationController.topViewController;
        if ([visible isKindOfClass:[LCUpdaterTweaksViewController class]] &&
            visible != controller) {
            [pages addObject:(LCUpdaterTweaksViewController *)visible];
        }
        for (LCUpdaterTweaksViewController *page in pages) {
            for (NSString *key in errors) {
                page->_sourceErrors[key] =
                    LCUpdaterLocalizedErrorMessage(errors[key]) ?: @"";
            }
            [page.tableView reloadData];
        }
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
            LCLocalizedFormat(@"Update check failed for %lu tweak(s).",
                              (unsigned long)errors.count)];
        NSArray<NSString *> *sortedKeys =
            [errors.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
        for (NSString *key in sortedKeys) {
            if (lines.count > 5) {
                [lines addObject:@"…"];
                break;
            }
            [lines addObject:[NSString stringWithFormat:@"%@: %@",
                              key, LCUpdaterLocalizedErrorMessage(errors[key]) ?: @""]];
        }
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Check for Updates")
                             message:[lines componentsJoinedByString:@"\n"]
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        UIViewController *presenter = LCUpdaterPresentableHost(controller);
        if (presenter && ![presenter isKindOfClass:[UIAlertController class]] &&
            !presenter.presentedViewController) {
            [presenter presentViewController:alert animated:YES completion:nil];
        } else {
            LCUpdaterLog(@"Check-all error summary not shown (host busy): %@",
                         [lines componentsJoinedByString:@"; "]);
        }
    }];
}
- (void)confirmUpdateForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    // Refuse a cached result from a source that has since changed: the
    // bytes it carries belong to the old source.
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [self discardUpdateResultForItem:item];
        [self showErrorMessage:LCLocalized(@"This tweak's update source changed. Please check for updates again.")];
        [self checkUpdateForItem:item];
        return;
    }
    // #7: pin the result while downloading/confirming. A bulk recheck
    // finishing in the meantime may replace the cache entry, but it must
    // not delete this result's .deb extraction dir before the user decides.
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    void (^presentSheet)(void) = ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            return;
        }
        NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"Unknown Version");
        NSString *newLabel = info.version.length ? info.version : LCLocalized(@"new version");
        if (info.sha256.length && !info.version.length) {
            newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
        }
        LCUpdaterConfirmInstallViewController *sheet =
            [[LCUpdaterConfirmInstallViewController alloc] init];
        sheet.appName = item.displayName;
        sheet.subtitle = LCUpdaterTweakSourceDescription(source);
        sheet.fromVersion = oldLabel;
        sheet.toVersion = newLabel;
        sheet.metaLine = info.size
            ? LCLocalizedFormat(@"Size: %@", LCFormatSize(info.size)) : nil;
        sheet.notesText = LCUpdaterConfirmNotesText(info.notes);
        sheet.notesRawText = info.notes;
        sheet.footnote = info.unknownInstalled
            ? LCLocalized(@"Current version is unknown; the latest version will be installed.") : nil;
        sheet.confirmTitle = LCLocalized(@"Update");
        sheet.iconImage = LCUpdaterTweakSymbol(item);
        sheet.placeholderSymbol = @"puzzlepiece";
        sheet.onCancel = ^{
            // Cancel keeps the downloaded payload on the pinned result
            // for the next attempt; only the pin is released.
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        };
        sheet.onConfirm = ^{
            [weakSelf startInstallForItem:item info:info];
        };
        LCUpdaterPresentConfirmSheet(controller, sheet);
    };
    // Hui 2026-12-17: download first, confirm after, then replace.
    // Direct/.deb payloads already arrived with the update check;
    // GitHub downloads now (verified) before the sheet appears.
    if ([source.kind isEqualToString:@"github"] && !info.downloadedData.length) {
        UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Downloading Tweak"), LCLocalized(@"Downloading and verifying…"));
        if (!LCUpdaterBeginWaitingOperation(
                LCUpdaterFileGuardKey(item.relativePath), wait)) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        LCUpdaterPresentWaitingAlert(self, wait, ^{
            [[LCUpdaterTweakManager sharedManager] prepareUpdateForItem:item updateInfo:info
                                                             completion:^(BOOL prepared, NSString *message) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    if (!prepared) {
                        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
                        [weakSelf showErrorMessage:message ?: LCLocalized(@"Download Failed")];
                        return;
                    }
                    presentSheet();
                });
            }];
        }, ^{
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [weakSelf showErrorMessage:LCLocalized(@"Download Failed")];
        });
        return;
    }
    presentSheet();
}
- (void)startInstallForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Updating Tweak"), LCLocalized(@"Downloading, verifying and re-signing…"));
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFileGuardKey(item.relativePath), wait)) {
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            // Release the pin regardless of controller lifetime (#7): the
            // install is done, so the extraction dir may be reclaimed now.
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            [[LCUpdaterUI sharedUI] refreshBadgeAfterInstall];
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCUpdaterLog(@"Restart prompt not shown (host busy) after tweak update: %@", message);
                    }
                    return;
                }
                UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? LCLocalized(@"Update Complete") : LCLocalized(@"Update Failed")
                                                                                message:message
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentResult(controller, result);
            });
        }];
    }, ^{
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [weakSelf showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
- (void)importFromFileTapped {
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    for (NSString *extension in @[@"dylib", @"deb", @"framework"]) {
        UTType *type = [UTType typeWithFilenameExtension:extension];
        if (type) {
            [types addObject:type];
        }
    }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) {
        [self importLocalFile:url];
    }
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
}
// 1.5.15: imports used to finish silently — a freshly imported global
// tweak just sat there until the user happened to restart, with nothing
// saying so. Mirror the update-install result: global tweaks get the
// restart prompt (with a real 立即重启), folder tweaks get a plain note.
- (void)showImportFinishedForItems:(NSArray<LCUpdaterTweakItem *> *)items {
    NSString *line = nil;
    if (items.count == 1) {
        line = LCLocalizedFormat(@"Imported %@ and signed it.", items.firstObject.displayName);
    } else {
        line = LCLocalizedFormat(@"Tweaks imported and signed: %lu", (unsigned long)items.count);
    }
    [self showRestartPromptForItems:items title:LCLocalized(@"Imported") line:line];
}
// 1.5.15: shared by imports and toggles — one prompt per page session.
// A restart pending from the first change covers later ones, and a
// second prompt would stack on the first.
// 1.5.16: "restart needed" and "takes effect next launch" are tracked
// separately. A folder-tweak import used to consume the single restart
// flag even though it needs no restart, so the next global import got no
// prompt at all. Each flag is also only set once its alert was really
// presented. The folder note is NOT suppressed by an earlier restart
// prompt — it is also the "import succeeded" confirmation.
- (void)showRestartPromptForItems:(NSArray<LCUpdaterTweakItem *> *)items title:(NSString *)title line:(NSString *)line {
    if (items.count == 0) {
        return;
    }
    BOOL needsRestart = NO;
    for (LCUpdaterTweakItem *item in items) {
        if (item.isGlobal) {
            needsRestart = YES;
            break;
        }
    }
    if (needsRestart) {
        if (_didShowRestartPrompt) {
            return;
        }
        if (LCUpdaterShowRestartPrompt(self, LCUpdaterJoinSentences(line, LCLocalized(@"Restart LiveContainer to take effect.")))) {
            _didShowRestartPrompt = YES;
        }
        return;
    }
    if (_didShowNextLaunchNote) {
        return;
    }
    UIAlertController *result = [UIAlertController alertControllerWithTitle:title
                                                                    message:LCUpdaterJoinSentences(line, LCLocalized(@"Takes effect the next time the app launches."))
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    // PresentResult queues behind any modal/alert already up
    // (waiting-card cancel case) instead of dropping the note;
    // record it as shown once queued so it cannot stack twice.
    LCUpdaterPresentResult(self, result);
    _didShowNextLaunchNote = YES;
}
- (void)importLocalFile:(NSURL *)url {
    __weak typeof(self) weakSelf = self;
    // No waiting card on this path, but the import still writes
    // into the folder: hold the folder guard on a token holder so
    // a concurrent install/rollback/sign cannot race it (and vice
    // versa). Multi-file picks queue behind our own in-flight
    // import and run one at a time; only a foreign operation
    // holding the destination reports busy.
    if (_localImportInFlight) {
        if (!_pendingLocalImports) {
            _pendingLocalImports = [NSMutableArray array];
        }
        [_pendingLocalImports addObject:url];
        return;
    }
    NSObject *guardHolder = [[NSObject alloc] init];
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(_folder), guardHolder)) {
        [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    _localImportInFlight = YES;
    [[LCUpdaterTweakManager sharedManager] importLocalFileAtURL:url intoFolder:_folder completion:^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        LCUpdaterEndWaitingOperation(guardHolder);
        LCUpdaterTweaksViewController *drainController = weakSelf;
        if (drainController) {
            drainController->_localImportInFlight = NO;
            if (drainController->_pendingLocalImports.count) {
                NSURL *next = drainController->_pendingLocalImports.firstObject;
                [drainController->_pendingLocalImports removeObjectAtIndex:0];
                // Next runloop turn: this completion still has a
                // result to present for the file that just landed.
                dispatch_async(dispatch_get_main_queue(), ^{
                    [drainController importLocalFile:next];
                });
            }
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [controller reload];
        if (items.count == 0) {
            [controller showError:error];
            return;
        }
        if (error) {
            // Imported, but signing failed: surface the warning.
            [controller showError:error];
        } else {
            LCUpdaterNotifyHaptic(YES);
            [controller showImportFinishedForItems:items];
        }
    }];
}
- (void)importFromURLTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Import from URL")
                                                                   message:LCLocalized(@"Paste a download link for a .dylib or .deb.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"https://…/Tweak.dylib";
        textField.keyboardType = UIKeyboardTypeURL;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Import") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        // 1.5.14: a GitHub repo link is not a file link — a direct
        // .dylib/.deb URL still imports as before; anything else that
        // parses as owner/repo goes to the repo import instead of
        // failing with "只支持 .dylib 和 .deb 链接。".
        if (url && ([url.path.lowercaseString hasSuffix:@".dylib"] || [url.path.lowercaseString hasSuffix:@".deb"])) {
            [weakSelf importFromURL:url];
            return;
        }
        NSString *owner = nil, *repo = nil;
        if ([LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
            return;
        }
        if (!url) {
            [weakSelf showErrorMessage:LCLocalized(@"That is not a valid URL.")];
            return;
        }
        [weakSelf importFromURL:url];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromGitHubTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Import Tweak from GitHub Repo")
                                                                   message:LCLocalized(@"Enter the repo (owner/repo) or a GitHub repo link.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"owner/repo";
        textField.keyboardType = UIKeyboardTypeDefault;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Next") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *owner = nil, *repo = nil;
        if (![LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf showErrorMessage:LCLocalized(@"Invalid repository name. Enter owner/repo or a GitHub repository URL.")];
            return;
        }
        [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromGitHubRepo:(NSString *)repo {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Importing"), LCLocalized(@"Fetching releases…"));
    if (!LCUpdaterBeginWaitingOperation(
            [NSString stringWithFormat:@"tweak-import-repo:%@", repo], wait)) {
        [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchDylibAssetNamesForRepo:repo completion:^(NSArray<NSString *> *names, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                LCUpdaterDismissWaitingAlert(wait, nil);
                return;
            }
            LCUpdaterDismissWaitingAlert(wait, ^{
                if (error || !names) {
                    [controller showError:error];
                    return;
                }
                if (names.count == 0) {
                    [controller showErrorMessage:LCLocalized(@"This repository's Release history has no .dylib asset.")];
                    return;
                }
                if (names.count == 1) {
                    [controller importGitHubAsset:names.firstObject repo:repo];
                    return;
                }
                [controller pickGitHubAsset:names repo:repo];
            });
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
- (void)pickGitHubAsset:(NSArray<NSString *> *)names repo:(NSString *)repo {
    __weak typeof(self) weakSelf = self;
    LCUpdaterPushChoiceWhenFree(self, LCLocalized(@"Choose Asset"), names, ^(NSInteger index) {
        [weakSelf importGitHubAsset:names[(NSUInteger)index] repo:repo];
    });
}
- (void)importGitHubAsset:(NSString *)assetName repo:(NSString *)repo {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Importing"), LCLocalized(@"Downloading…"));
    // Capture the folder before the block; do not read _folder
    // through weakSelf inside it. The import writes into this
    // folder, so it takes the folder guard (conflicts with an
    // install/rollback/sign touching the same destination).
    NSString *folder = _folder;
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(folder), wait)) {
        [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchLatestReleaseForRepo:repo
                                                             assetName:assetName
                                                    preferredAssetName:nil
                                                      installedVersion:nil
                                                            completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                LCUpdaterDismissWaitingAlert(wait, nil);
                return;
            }
            if (error || !info) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    [controller showError:error];
                });
                return;
            }
            NSURL *assetURL = info.apiAssetURL ?: info.browserDownloadURL;
            if (!assetURL) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    [controller showErrorMessage:LCLocalized(@"No usable .dylib Release was found.")];
                });
                return;
            }
            // Same URL/Accept choice as the tweak-update install
            // (Tweaks.m): the api.github.com asset URL needs
            // application/octet-stream, the browser download URL does not.
            NSString *accept = info.apiAssetURL ? @"application/octet-stream" : @"*/*";
            [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:assetURL accept:accept completion:^(NSData *data, NSInteger status, NSError *downloadError) {
                // downloadDataFromURL calls back on a background queue.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterTweaksViewController *controller = weakSelf;
                    if (!controller) {
                        LCUpdaterDismissWaitingAlert(wait, nil);
                        return;
                    }
                    if (downloadError) {
                        LCUpdaterDismissWaitingAlert(wait, ^{
                            [controller showError:downloadError];
                        });
                        return;
                    }
                    if (status >= 400 || !data.length) {
                        LCUpdaterDismissWaitingAlert(wait, ^{
                            [controller showErrorMessage:LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status)];
                        });
                        return;
                    }
                    [[LCUpdaterTweakManager sharedManager] importDylibData:data fileName:assetName intoFolder:folder completion:^(LCUpdaterTweakItem *item, NSError *importError) {
                        LCUpdaterDismissWaitingAlert(wait, ^{
                            LCUpdaterTweaksViewController *controller = weakSelf;
                            if (!controller) {
                                return;
                            }
                            [controller reload];
                            if (!item) {
                                [controller showError:importError];
                                return;
                            }
                            // 1.5.15: the restart prompt runs after the
                            // save-source flow, so binding the source is
                            // never lost to an immediate restart.
                            // 1.5.16: a signing failure still offers the
                            // source, but only after the error alert is
                            // dismissed — presenting both in the same
                            // runloop used to drop the offer silently,
                            // since UIKit allows one presented VC at a
                            // time.
                            if (importError) {
                                __weak LCUpdaterTweaksViewController *weakController = controller;
                                [controller showError:importError completion:^{
                                    [weakController offerSaveGitHubSourceForItem:item repo:repo version:info.version completion:nil];
                                }];
                                return;
                            }
                            LCUpdaterNotifyHaptic(YES);
                            __weak LCUpdaterTweaksViewController *weakController = controller;
                            [controller offerSaveGitHubSourceForItem:item repo:repo version:info.version completion:^{
                                [weakController showImportFinishedForItems:@[item]];
                            }];
                        });
                    }];
                });
            }];
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
- (void)offerSaveGitHubSourceForItem:(LCUpdaterTweakItem *)item repo:(NSString *)repo version:(NSString *)version completion:(nullable void (^)(void))completion {
    if ([[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath]) {
        if (completion) {
            completion();
        }
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Save Update Source?")
                                                                   message:LCLocalizedFormat(@"Save an update source for %@? You can then check for updates directly.", item.displayName)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Not Now") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf openSourceEditorForItem:item presetKind:@"github" presetURL:nil presetRepo:repo presetVersion:version afterEditorDismissed:completion];
    }]];
    LCUpdaterPresentResult(self, alert);
}
- (void)importFromURL:(NSURL *)url {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Importing"), LCLocalized(@"Downloading…"));
    // Capture the folder now: _folder must not be read through weakSelf
    // inside the completion block (the compiler forbids dereferencing a
    // __weak pointer's ivar). Folder guard: see importGitHubAsset.
    NSString *folder = _folder;
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(folder), wait)) {
        [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] importFromURL:url intoFolder:folder completion:^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (items.count == 0) {
                    [controller showError:error];
                    return;
                }
                // 1.5.15: same as the GitHub import — the restart prompt
                // runs after the save-source flow.
                // 1.5.16: on a signing failure, show the error first and
                // offer the source from its dismissal; two presentations
                // in one runloop lose the second one.
                __weak LCUpdaterTweaksViewController *weakController = controller;
                if (error) {
                    [controller showError:error completion:^{
                        if (items.count == 1 && kind.length) {
                            [weakController offerSaveSourceForItem:items.firstObject kind:kind urlString:url.absoluteString completion:nil];
                        }
                    }];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                void (^afterOffer)(void) = ^{
                    [weakController showImportFinishedForItems:items];
                };
                if (items.count == 1 && kind.length) {
                    [controller offerSaveSourceForItem:items.firstObject kind:kind urlString:url.absoluteString completion:afterOffer];
                } else {
                    afterOffer();
                }
            });
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
- (void)offerSaveSourceForItem:(LCUpdaterTweakItem *)item kind:(NSString *)kind urlString:(NSString *)urlString completion:(nullable void (^)(void))completion {
    if ([[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath]) {
        if (completion) {
            completion();
        }
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Save Update Source?")
                                                                   message:LCLocalizedFormat(@"Save an update source for %@? You can then check for updates directly.", item.displayName)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Not Now") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf openSourceEditorForItem:item presetKind:kind presetURL:urlString presetRepo:nil presetVersion:nil afterEditorDismissed:completion];
    }]];
    LCUpdaterPresentResult(self, alert);
}
- (void)openSourceEditorForItem:(LCUpdaterTweakItem *)item presetKind:(NSString *)kind presetURL:(NSString *)url presetRepo:(NSString *)repo presetVersion:(NSString *)version afterEditorDismissed:(nullable void (^)(void))afterDismissed {
    LCUpdaterTweakSourceViewController *page = [[LCUpdaterTweakSourceViewController alloc] initWithItem:item presetKind:kind presetURL:url presetRepo:repo];
    page.presetInstalledVersion = version;
    page.onDismissed = afterDismissed;
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        // The cached result belongs to the old source; drop it now (the
        // re-check below replaces it) so the action sheet can never
        // offer the old source's bytes.
        [controller discardUpdateResultForItem:item];
        [controller reload];
        [controller checkUpdateForItem:item];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    LCUpdaterPresentResult(self, nav);
}
- (void)signAllTapped {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Signing"), LCLocalized(@"Signing tweaks in this folder…"));
    NSString *folder = _folder;
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(folder), wait)) {
        [self showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] signAllInFolder:folder completion:^(BOOL success, NSString *message) {
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? LCLocalized(@"Signing Complete") : LCLocalized(@"Signing Failed")
                                                                                message:message
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentResult(controller, result);
            });
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showErrorMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
@end

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSectionKind) {
    LCUpdaterTweakManageSectionUpdates = 0,
    LCUpdaterTweakManageSectionSource,
    LCUpdaterTweakManageSectionInfo,
    LCUpdaterTweakManageSectionActions,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageUpdateRow) {
    LCUpdaterTweakManageUpdateStatus = 0,
    LCUpdaterTweakManageUpdateAction,
    LCUpdaterTweakManageUpdateCheck,
    LCUpdaterTweakManageUpdateRollback,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSourceRow) {
    LCUpdaterTweakManageSourceStatus = 0,
    LCUpdaterTweakManageSourceAction,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageInfoRow) {
    LCUpdaterTweakManageInfoVersion = 0,
    LCUpdaterTweakManageInfoFileName,
    LCUpdaterTweakManageInfoPath,
    LCUpdaterTweakManageInfoSize,
    LCUpdaterTweakManageInfoModified,
    LCUpdaterTweakManageInfoState,
    LCUpdaterTweakManageInfoType,
    LCUpdaterTweakManageInfoFolderCount,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageActionRow) {
    LCUpdaterTweakManageActionRename = 0,
    LCUpdaterTweakManageActionDelete,
};

static NSString *LCUpdaterTweakSourceKindName(LCUpdaterTweakSource *source) {
    if (!source) {
        return nil;
    }
    if ([source.kind isEqualToString:@"github"]) {
        return @"GitHub";
    }
    if ([source.kind isEqualToString:@"direct"]) {
        return LCLocalized(@"Direct URL");
    }
    if ([source.kind isEqualToString:@"deb"]) {
        return @".deb";
    }
    return LCLocalized(@"Unknown update source type.");
}

static NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source) {
    if (!source) {
        return LCLocalized(@"No update source");
    }
    NSString *kind = LCUpdaterTweakSourceKindName(source);
    if ([source.kind isEqualToString:@"github"]) {
        NSString *repo = source.repo.length ? source.repo : LCLocalized(@"Unknown");
        return source.assetName.length
            ? [NSString stringWithFormat:@"%@ · %@ · %@", kind, repo, source.assetName]
            : [NSString stringWithFormat:@"%@ · %@", kind, repo];
    }
    NSString *url = source.urlString.length ? source.urlString : LCLocalized(@"Unknown");
    return [NSString stringWithFormat:@"%@ · %@", kind, url];
}

static UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item) {
    NSString *name = @"puzzlepiece";
    if (item.isFolder) {
        name = @"folder.fill";
    } else if (item.isTweakLoader) {
        name = @"gearshape.2.fill";
    } else if (item.isFramework) {
        name = @"shippingbox.fill";
    }
    UIImage *image = [UIImage systemImageNamed:name];
    return image ?: [UIImage systemImageNamed:@"puzzlepiece"];
}

static UIView *LCMakeTweakSummaryHeader(CGFloat width,
                                        LCUpdaterTweakItem *item,
                                        LCUpdaterTweakSource *source,
                                        LCUpdaterTweakUpdateInfo *updateInfo,
                                        NSUInteger folderCount) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;

    UIImageView *icon = [[UIImageView alloc] initWithImage:LCUpdaterTweakSymbol(item)];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.tintColor = [UIColor systemBlueColor];
    icon.backgroundColor = [UIColor tertiarySystemFillColor];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;

    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = item.displayName;

    UILabel *path = [[UILabel alloc] init];
    path.translatesAutoresizingMaskIntoConstraints = NO;
    path.font = LCScaledMono(12, UIFontWeightRegular);
    path.textColor = [UIColor secondaryLabelColor];
    path.numberOfLines = 2;
    path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    path.adjustsFontForContentSizeCategory = YES;
    path.text = item.relativePath;

    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(13, UIFontWeightSemibold);
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 2;
    if (item.isFolder) {
        status.text = LCLocalizedFormat(@"Tweaks: %lu", (unsigned long)folderCount);
        status.textColor = [UIColor secondaryLabelColor];
    } else if (item.isTweakLoader) {
        status.text = LCLocalized(@"Built into LiveContainer");
        status.textColor = [UIColor secondaryLabelColor];
    } else if (!item.isEnabled) {
        status.text = LCLocalized(@"Disabled");
        status.textColor = [UIColor systemOrangeColor];
    } else if (updateInfo.available) {
        NSString *version = updateInfo.version.length ? updateInfo.version : LCLocalized(@"new version");
        status.text = LCLocalizedFormat(@"Update available: %@", version);
        status.textColor = [UIColor systemBlueColor];
    } else if (updateInfo) {
        status.text = LCLocalized(@"Up to Date");
        status.textColor = [UIColor systemGreenColor];
    } else if (source) {
        status.text = LCLocalized(@"Enabled");
        status.textColor = [UIColor secondaryLabelColor];
    } else if (item.isFramework) {
        status.text = LCLocalized(@"Framework");
        status.textColor = [UIColor secondaryLabelColor];
    } else {
        status.text = LCLocalized(@"No update source");
        status.textColor = [UIColor systemOrangeColor];
    }

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, path, status]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:42],
        [icon.heightAnchor constraintEqualToConstant:42],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

@implementation LCUpdaterTweakManageViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_source;
    LCUpdaterTweakUpdateInfo *_updateInfo;
    NSDate *_latestBackupDate; // 1.5.16: newest update backup, nil when none exists
    NSUInteger _folderCount;
    BOOL _checking;
    BOOL _recheckAfterCurrentCheck;
    void (^_onChange)(void);
}

- (instancetype)initWithItem:(LCUpdaterTweakItem *)item onChange:(void (^)(void))onChange {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _item = item;
        _onChange = [onChange copy];
        _source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _updateInfo = [LCUpdaterTweakManager sharedManager].sharedUpdateResults[item.relativePath];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Manage");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 58;
    [self refreshFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshFromDisk];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeader];
    }
}

- (void)refreshFromDisk {
    if (!_item) {
        return;
    }
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSArray<LCUpdaterTweakItem *> *items = nil;
    if (_item.isFolder) {
        items = [manager scanRootItems];
    } else {
        NSString *parent = [_item.relativePath stringByDeletingLastPathComponent];
        items = parent.length ? [manager scanFolderItems:parent] : [manager scanRootItems];
    }
    LCUpdaterTweakItem *current = nil;
    for (LCUpdaterTweakItem *candidate in items) {
        if ([candidate.relativePath isEqualToString:_item.relativePath]) {
            current = candidate;
            break;
        }
    }
    if (!current) {
        if (self.navigationController.topViewController == self) {
            [self.navigationController popViewControllerAnimated:YES];
        }
        return;
    }
    _item = current;
    _source = [manager sourceForRelativePath:_item.relativePath];
    _updateInfo = manager.sharedUpdateResults[_item.relativePath];
    _latestBackupDate = [manager latestBackupDateForRelativePath:_item.relativePath];
    _folderCount = _item.isFolder
        ? [[manager scanFolderItems:_item.relativePath] count]
        : 0;
    [self refreshHeader];
    [self.tableView reloadData];
}

- (void)refreshHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = LCMakeTweakSummaryHeader(width, _item, _source, _updateInfo, _folderCount);
    LCSizeTableHeader(self.tableView, header);
}

- (BOOL)supportsUpdate {
    return _item && !_item.isFolder && !_item.isFramework && !_item.isTweakLoader;
}

- (NSArray<NSNumber *> *)sections {
    NSMutableArray<NSNumber *> *sections = [NSMutableArray array];
    if ([self supportsUpdate]) {
        [sections addObject:@(LCUpdaterTweakManageSectionUpdates)];
        [sections addObject:@(LCUpdaterTweakManageSectionSource)];
    }
    [sections addObject:@(LCUpdaterTweakManageSectionInfo)];
    if (_item && !_item.isTweakLoader) {
        [sections addObject:@(LCUpdaterTweakManageSectionActions)];
    }
    return sections;
}

- (LCUpdaterTweakManageSectionKind)sectionKind:(NSInteger)section {
    NSArray<NSNumber *> *sections = [self sections];
    if (section < 0 || section >= (NSInteger)sections.count) {
        return LCUpdaterTweakManageSectionInfo;
    }
    return (LCUpdaterTweakManageSectionKind)sections[section].integerValue;
}

- (NSArray<NSNumber *> *)updateRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(LCUpdaterTweakManageUpdateStatus)];
    if (_updateInfo.available) {
        [rows addObject:@(LCUpdaterTweakManageUpdateAction)];
    }
    if (_source) {
        [rows addObject:@(LCUpdaterTweakManageUpdateCheck)];
    }
    // 1.5.16: every update keeps a backup (last 3); offer the newest one
    // here. The row disappears when there is no backup yet.
    if (_latestBackupDate) {
        [rows addObject:@(LCUpdaterTweakManageUpdateRollback)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)infoRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if (_item.isFolder) {
        [rows addObject:@(LCUpdaterTweakManageInfoPath)];
        [rows addObject:@(LCUpdaterTweakManageInfoFolderCount)];
        [rows addObject:@(LCUpdaterTweakManageInfoType)];
        return rows;
    }
    if (!_item.isTweakLoader && !_item.isFramework) {
        [rows addObject:@(LCUpdaterTweakManageInfoVersion)];
    }
    [rows addObject:@(LCUpdaterTweakManageInfoFileName)];
    [rows addObject:@(LCUpdaterTweakManageInfoPath)];
    if (_item.size) {
        [rows addObject:@(LCUpdaterTweakManageInfoSize)];
    }
    if (_item.modificationDate) {
        [rows addObject:@(LCUpdaterTweakManageInfoModified)];
    }
    if (!_item.isTweakLoader) {
        [rows addObject:@(LCUpdaterTweakManageInfoState)];
    }
    [rows addObject:@(LCUpdaterTweakManageInfoType)];
    return rows;
}

- (NSString *)updateStatusText {
    if (!_source) {
        return LCLocalized(@"No update source");
    }
    if (!_updateInfo) {
        return LCLocalized(@"Not checked yet");
    }
    if (_updateInfo.available) {
        NSString *version = _updateInfo.version.length ? _updateInfo.version : LCLocalized(@"new version");
        return LCLocalizedFormat(@"Update available: %@", version);
    }
    return LCLocalized(@"Up to Date");
}

- (NSString *)typeText {
    if (_item.isFolder) {
        return LCLocalized(@"Folder");
    }
    if (_item.isTweakLoader) {
        return @"TweakLoader";
    }
    if (_item.isFramework) {
        return LCLocalized(@"Framework");
    }
    return _item.isGlobal ? LCLocalized(@"Global Tweak") : LCLocalized(@"Folder Tweak");
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)[self sections].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return (NSInteger)[self updateRows].count;
        case LCUpdaterTweakManageSectionSource:
            return 2;
        case LCUpdaterTweakManageSectionInfo:
            return (NSInteger)[self infoRows].count;
        case LCUpdaterTweakManageSectionActions:
            return 2;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return LCLocalized(@"Update");
        case LCUpdaterTweakManageSectionSource:
            return LCLocalized(@"Update Source");
        case LCUpdaterTweakManageSectionInfo:
            return _item.isFolder ? LCLocalized(@"Folder Info") : LCLocalized(@"Tweak Info");
        case LCUpdaterTweakManageSectionActions:
            return LCLocalized(@"Danger Zone");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}

- (UITableViewCell *)updateCellForRow:(LCUpdaterTweakManageUpdateRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-update"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-update"];
    }
    if (row == LCUpdaterTweakManageUpdateStatus) {
        LCUpdaterStyleManageCell(cell, @"arrow.triangle.2.circlepath", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"Update Status");
        cell.detailTextLabel.text = [self updateStatusText];
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateCheck) {
        LCUpdaterStyleManageCell(cell, @"magnifyingglass", [UIColor systemBlueColor], [UIColor systemBlueColor]);
        cell.textLabel.text = LCLocalized(@"Check for Updates");
        if (_checking) {
            UIActivityIndicatorView *spinner =
                [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
            cell.detailTextLabel.text = LCLocalized(@"Checking for Updates");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.accessoryView = nil;
            cell.detailTextLabel.text = nil;
        }
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateRollback) {
        // 1.5.16: roll back to the newest pre-update backup.
        LCUpdaterStyleManageCell(cell, @"arrow.uturn.backward", [UIColor systemBlueColor], [UIColor systemBlueColor]);
        cell.accessoryView = nil;
        cell.textLabel.text = LCLocalized(@"Roll Back to Previous Version");
        cell.detailTextLabel.text = LCLocalizedFormat(@"Backed up on %@", LCFormatDateTime(_latestBackupDate));
        return cell;
    }
    LCUpdaterStyleManageCell(cell, @"arrow.down.circle", [UIColor systemBlueColor], [UIColor systemBlueColor]);
    cell.accessoryView = nil;
    NSString *version = _updateInfo.version.length ? _updateInfo.version : LCLocalized(@"new version");
    cell.textLabel.text = LCLocalizedFormat(@"Update to %@", version);
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(_updateInfo.size);
    if (size.length) {
        [meta addObject:size];
    }
    if (_updateInfo.unknownInstalled) {
        [meta addObject:LCLocalized(@"Current version unknown")];
    }
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    return cell;
}

- (UITableViewCell *)sourceCellForRow:(LCUpdaterTweakManageSourceRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-source"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-source"];
    }
    if (row == LCUpdaterTweakManageSourceStatus) {
        LCUpdaterStyleManageCell(cell, @"link", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"Current Update Source");
        cell.detailTextLabel.text = LCUpdaterTweakSourceDescription(_source);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    LCUpdaterStyleManageCell(cell, _source ? @"pencil" : @"plus.circle",
                             [UIColor systemBlueColor], [UIColor systemBlueColor]);
    cell.textLabel.text = _source ? LCLocalized(@"Edit Update Source") : LCLocalized(@"Set Update Source");
    cell.detailTextLabel.text = nil;
    return cell;
}

- (UITableViewCell *)infoCellForRow:(LCUpdaterTweakManageInfoRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-info"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-info"];
    }
    NSString *symbol = @"info.circle";
    NSString *title = nil;
    NSString *detail = nil;
    switch (row) {
        case LCUpdaterTweakManageInfoVersion:
            symbol = @"tag";
            title = LCLocalized(@"Current Version");
            detail = _source.installedVersion.length ? _source.installedVersion : LCLocalized(@"Unknown Version");
            break;
        case LCUpdaterTweakManageInfoFileName:
            symbol = @"doc";
            title = LCLocalized(@"File Name");
            detail = _item.fileName;
            break;
        case LCUpdaterTweakManageInfoPath:
            symbol = @"folder";
            title = _item.isFolder ? LCLocalized(@"Path") : LCLocalized(@"File Path");
            detail = _item.relativePath;
            break;
        case LCUpdaterTweakManageInfoSize:
            symbol = @"internaldrive";
            title = LCLocalized(@"File Size");
            detail = LCFormatSize(_item.size) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoModified:
            symbol = @"clock";
            title = LCLocalized(@"Modified");
            detail = LCFormatDate(_item.modificationDate) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoState:
            symbol = @"power";
            title = LCLocalized(@"Enabled State");
            detail = _item.isEnabled ? LCLocalized(@"Enabled") : LCLocalized(@"Disabled");
            break;
        case LCUpdaterTweakManageInfoType:
            symbol = @"square.stack.3d.up";
            title = LCLocalized(@"Type");
            detail = [self typeText];
            break;
        case LCUpdaterTweakManageInfoFolderCount:
            symbol = @"square.grid.2x2";
            title = LCLocalized(@"Tweaks Inside");
            detail = LCLocalizedFormat(@"Tweaks: %lu", (unsigned long)_folderCount);
            break;
    }
    LCUpdaterStyleManageCell(cell, symbol, [UIColor secondaryLabelColor], [UIColor labelColor]);
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell *)actionCellForRow:(LCUpdaterTweakManageActionRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-action"];
    }
    BOOL deleteRow = row == LCUpdaterTweakManageActionDelete;
    LCUpdaterStyleManageCell(cell,
                             deleteRow ? @"trash" : @"pencil",
                             deleteRow ? [UIColor systemRedColor] : [UIColor systemBlueColor],
                             deleteRow ? [UIColor systemRedColor] : [UIColor systemBlueColor]);
    cell.textLabel.text = deleteRow ? LCLocalized(@"Delete") : LCLocalized(@"Rename");
    // Warnings live in the confirmation alerts, not repeated here.
    cell.detailTextLabel.text = nil;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            return [self updateCellForRow:(LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue
                               tableView:tableView];
        }
        case LCUpdaterTweakManageSectionSource:
            return [self sourceCellForRow:(LCUpdaterTweakManageSourceRow)indexPath.row tableView:tableView];
        case LCUpdaterTweakManageSectionInfo: {
            NSArray<NSNumber *> *rows = [self infoRows];
            return [self infoCellForRow:(LCUpdaterTweakManageInfoRow)rows[indexPath.row].integerValue
                             tableView:tableView];
        }
        case LCUpdaterTweakManageSectionActions:
            return [self actionCellForRow:(LCUpdaterTweakManageActionRow)indexPath.row tableView:tableView];
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            LCUpdaterTweakManageUpdateRow row =
                (LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterTweakManageUpdateAction) {
                [self confirmUpdate];
            } else if (row == LCUpdaterTweakManageUpdateCheck) {
                [self checkForUpdates];
            } else if (row == LCUpdaterTweakManageUpdateRollback) {
                [self confirmRollback];
            }
            return;
        }
        case LCUpdaterTweakManageSectionSource:
            if (indexPath.row == LCUpdaterTweakManageSourceAction) {
                [self openSourceEditor];
            }
            return;
        case LCUpdaterTweakManageSectionInfo:
            return;
        case LCUpdaterTweakManageSectionActions:
            if (indexPath.row == LCUpdaterTweakManageActionRename) {
                [self renameCurrentItem];
            } else {
                [self deleteCurrentItem];
            }
            return;
    }
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)tableView; (void)point;
    if ([self sectionKind:indexPath.section] != LCUpdaterTweakManageSectionSource ||
        indexPath.row != LCUpdaterTweakManageSourceStatus) {
        return nil;
    }
    return LCUpdaterTweakSourceCopyMenu(_source);
}

- (void)notifyChange {
    if (_onChange) {
        _onChange();
    }
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                             style:UIAlertActionStyleDefault
                                           handler:nil]];
    LCUpdaterPresentResult(self, alert);
}

- (void)showError:(NSError *)error {
    [self showAlertWithTitle:LCLocalized(@"Operation Failed")
                     message:LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Unknown Error")];
}

- (void)checkForUpdates {
    if (!_source) {
        [self showAlertWithTitle:LCLocalized(@"No update source")
                         message:LCLocalized(@"Set an update source first.")];
        return;
    }
    if (_checking) {
        _recheckAfterCurrentCheck = YES;
        return;
    }
    _checking = YES;
    [self.tableView reloadData];
    LCUpdaterTweakItem *item = _item;
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            if (onChange) {
                onChange();
            }
            return;
        }
        controller->_checking = NO;
        [controller refreshFromDisk];
        BOOL recheck = controller->_recheckAfterCurrentCheck;
        controller->_recheckAfterCurrentCheck = NO;
        if (recheck) {
            [controller checkForUpdates];
            return;
        }
        if (error || !info) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(info.available);
        [controller notifyChange];
    }];
}

- (void)confirmUpdate {
    LCUpdaterTweakUpdateInfo *info = _updateInfo;
    if (!info || !info.available) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    LCUpdaterTweakSource *source = _source;
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
        UIAlertController *changed = [UIAlertController alertControllerWithTitle:LCLocalized(@"Operation Failed")
                                                                        message:LCLocalized(@"This tweak's update source changed. Please check for updates again.")
                                                                 preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [changed addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                   style:UIAlertActionStyleDefault
                                                 handler:^(__unused UIAlertAction *action) {
            [weakSelf checkForUpdates];
        }]];
        [self presentViewController:changed animated:YES completion:nil];
        return;
    }
    // Download first, confirm after, then replace — same flow as
    // the Tweaks list. The Manage page used to confirm first with a
    // plain alert and only then download, so cancelling after a
    // long download was impossible and the sheet/notes never showed.
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    void (^presentSheet)(void) = ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            return;
        }
        NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"Unknown Version");
        NSString *newLabel = info.version.length ? info.version : LCLocalized(@"new version");
        if (info.sha256.length && !info.version.length) {
            newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
        }
        LCUpdaterConfirmInstallViewController *sheet =
            [[LCUpdaterConfirmInstallViewController alloc] init];
        sheet.appName = item.displayName;
        sheet.subtitle = LCUpdaterTweakSourceDescription(source);
        sheet.fromVersion = oldLabel;
        sheet.toVersion = newLabel;
        sheet.metaLine = info.size
            ? LCLocalizedFormat(@"Size: %@", LCFormatSize(info.size)) : nil;
        sheet.notesText = LCUpdaterConfirmNotesText(info.notes);
        sheet.notesRawText = info.notes;
        sheet.footnote = info.unknownInstalled
            ? LCLocalized(@"Current version is unknown; the latest version will be installed.") : nil;
        sheet.confirmTitle = LCLocalized(@"Update");
        sheet.iconImage = LCUpdaterTweakSymbol(item);
        sheet.placeholderSymbol = @"puzzlepiece";
        sheet.onCancel = ^{
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        };
        sheet.onConfirm = ^{
            [weakSelf startInstallForItem:item info:info];
        };
        LCUpdaterPresentConfirmSheet(controller, sheet);
    };
    if ([source.kind isEqualToString:@"github"] && !info.downloadedData.length) {
        UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Downloading Tweak"), LCLocalized(@"Downloading and verifying…"));
        if (!LCUpdaterBeginWaitingOperation(
                LCUpdaterFileGuardKey(item.relativePath), wait)) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [self showAlertWithTitle:LCLocalized(@"Operation Failed") message:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        LCUpdaterPresentWaitingAlert(self, wait, ^{
            [[LCUpdaterTweakManager sharedManager] prepareUpdateForItem:item updateInfo:info
                                                             completion:^(BOOL prepared, NSString *message) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    if (!prepared) {
                        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
                        [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                             message:message ?: LCLocalized(@"Download Failed")];
                        return;
                    }
                    presentSheet();
                });
            }];
        }, ^{
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                 message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        });
        return;
    }
    presentSheet();
}

- (void)startInstallForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Updating Tweak"), LCLocalized(@"Downloading, verifying and re-signing…"));
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFileGuardKey(item.relativePath), wait)) {
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [self showAlertWithTitle:LCLocalized(@"Operation Failed") message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweakManageViewController *controller = weakSelf;
                if (!controller) {
                    if (onChange) {
                        onChange();
                    }
                    return;
                }
                [controller notifyChange];
                [controller refreshFromDisk];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCUpdaterLog(@"Restart prompt not shown (host busy) after tweak update: %@", message);
                    }
                    return;
                }
                [controller showAlertWithTitle:success ? LCLocalized(@"Update Complete") : LCLocalized(@"Update Failed")
                                      message:message];
            });
        }];
    }, ^{
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                             message:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}

/// 1.5.16: roll back to the newest pre-update backup. The current file is
/// backed up first by the install itself, so a rollback can itself be
/// rolled back.
- (void)confirmRollback {
    if (!_latestBackupDate) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    NSString *dateLabel = LCFormatDateTime(_latestBackupDate);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Roll Back Tweak")
                                                                   message:LCLocalizedFormat(@"This will restore the backup from %@. The current version will be backed up first, so you can roll back again afterwards.", dateLabel)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Roll Back")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        [weakSelf startRollbackForItem:item];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)startRollbackForItem:(LCUpdaterTweakItem *)item {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Rolling Back Tweak"), LCLocalized(@"Restoring the backup and re-signing…"));
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFileGuardKey(item.relativePath), wait)) {
        [self showAlertWithTitle:LCLocalized(@"Operation Failed") message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] rollbackItem:item completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweakManageViewController *controller = weakSelf;
                if (!controller) {
                    if (onChange) {
                        onChange();
                    }
                    return;
                }
                [controller notifyChange];
                [controller refreshFromDisk];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCUpdaterLog(@"Restart prompt not shown (host busy) after rollback: %@", message);
                    }
                    return;
                }
                [controller showAlertWithTitle:success ? LCLocalized(@"Rollback Complete") : LCLocalized(@"Rollback Failed")
                                      message:message];
            });
        }];
    }, ^{
        // Waiting card never presented: rollback did not run.
        [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                             message:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}

- (void)openSourceEditor {
    LCUpdaterTweakSourceViewController *page =
        [[LCUpdaterTweakSourceViewController alloc] initWithItem:_item
                                                     presetKind:nil
                                                      presetURL:nil
                                                     presetRepo:nil];
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:controller->_item.relativePath];
        [controller notifyChange];
        [controller refreshFromDisk];
        [controller checkForUpdates];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)renameCurrentItem {
    LCUpdaterTweakItem *item = _item;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Rename")
                                                                   message:item.isFolder ? LCLocalized(@"After renaming a folder, apps using it need to pick the folder again.") : nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = item.displayName;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Rename") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *guardKey = item.isFolder
            ? LCUpdaterFolderGuardKey(item.relativePath)
            : LCUpdaterFileGuardKey(item.relativePath);
        if (LCUpdaterOperationGuardBusy(guardKey)) {
            [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                 message:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        NSError *error = nil;
        LCUpdaterTweakItem *renamed = [[LCUpdaterTweakManager sharedManager] renameItem:item
                                                                               toName:alert.textFields.firstObject.text
                                                                                error:&error];
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!renamed) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller notifyChange];
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)deleteCurrentItem {
    LCUpdaterTweakItem *item = _item;
    NSString *message = item.isFolder
        ? LCLocalized(@"This will delete the whole folder and the tweaks inside it.")
        : LCLocalized(@"This will delete the tweak from the Tweaks folder.");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalizedFormat(@"Delete %@?", item.displayName)
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Delete") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        NSString *guardKey = item.isFolder
            ? LCUpdaterFolderGuardKey(item.relativePath)
            : LCUpdaterFileGuardKey(item.relativePath);
        if (LCUpdaterOperationGuardBusy(guardKey)) {
            [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                 message:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        NSError *error = nil;
        if (![[LCUpdaterTweakManager sharedManager] deleteItem:item error:&error]) {
            [weakSelf showError:error];
            return;
        }
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller notifyChange];
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

@implementation LCUpdaterTweakSourceViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_existing;
    NSString *_presetURL;
    NSString *_presetRepo;
    NSInteger _kindIndex; // 0 github, 1 direct, 2 deb
    UITextField *_repoField;
    UITextField *_urlField;
    UITextField *_assetField;
    UILabel *_previewLabel;
    BOOL _previewing;
    BOOL _matchingSHA; // 1.5.11: direct/.deb save is matching the SHA
    // 1.5.16: the editor can go away while an async save step is running —
    // via Cancel or by swiping the sheet down. Both set _cancelled, and
    // every completion checks it before saving/presenting, so a dismissed
    // editor can never write a source or re-present an alert.
    BOOL _cancelled;
    // onDismissed must run exactly once per editor (the import flow chains
    // its restart prompt behind it).
    BOOL _didNotifyDismissed;
}
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item
                  presetKind:(NSString *)kind
                   presetURL:(NSString *)url
                  presetRepo:(NSString *)repo {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _item = item;
        _existing = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _kindIndex = 0;
        if ([kind isEqualToString:@"direct"]) {
            _kindIndex = 1;
        } else if ([kind isEqualToString:@"deb"]) {
            _kindIndex = 2;
        } else if (_existing) {
            _kindIndex = [_existing.kind isEqualToString:@"direct"] ? 1 : ([_existing.kind isEqualToString:@"deb"] ? 2 : 0);
        }
        _presetURL = url;
        _presetRepo = repo;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _item.displayName;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Cancel")
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Save")
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(saveTapped)];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 1.5.16: catch the interactive (swipe-down) dismissal. A pageSheet
    // dismissed by the user never calls any of our code, which used to
    // lose the 1.5.15 restart prompt for an import done right before.
    // The delegate is weak, so the page can point it at itself.
    self.navigationController.presentationController.delegate = self;
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    _cancelled = YES;
    [self notifyDismissedOnce];
}
/// Runs the editor's onDismissed at most once, whatever closed the page.
- (void)notifyDismissedOnce {
    if (_didNotifyDismissed) {
        return;
    }
    _didNotifyDismissed = YES;
    if (self.onDismissed) {
        self.onDismissed();
    }
}
/// Dismisses the whole editor from its presenter. Dismissing from inside
/// the navigation controller would dismiss an alert the page happens to be
/// showing instead of the editor (UIKit dismisses the receiver's presented
/// controller), which used to leave the sheet on screen.
- (void)dismissEditorWithCompletion:(nullable void (^)(void))completion {
    UIViewController *presenter = self.presentingViewController;
    if (!presenter) {
        // Safety net: never leave the editor on screen when UIKit cannot
        // tell us who presented it.
        UIViewController *fallback = self.navigationController ?: self;
        [fallback dismissViewControllerAnimated:YES completion:completion];
        return;
    }
    [presenter dismissViewControllerAnimated:YES completion:completion];
}
- (void)cancel {
    _cancelled = YES;
    // Deliberately retain self in the completion: the callback must still
    // run if UIKit has already released the presented controller by the
    // time the dismissal animation finishes.
    [self dismissEditorWithCompletion:^{
        [self notifyDismissedOnce];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    if (section == 1) {
        return _kindIndex == 0 ? 2 : 1;
    }
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"Update Source Type");
    }
    if (section == 1) {
        return _kindIndex == 0 ? LCLocalized(@"GitHub Repository") : LCLocalized(@"Download URL");
    }
    return LCLocalized(@"Preview");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"kind"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[LCLocalized(@"GitHub"), LCLocalized(@"Direct URL"), @".deb"]];
        control.selectedSegmentIndex = _kindIndex;
        [control addTarget:self action:@selector(kindChanged:) forControlEvents:UIControlEventValueChanged];
        control.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:control];
        [NSLayoutConstraint activateConstraints:@[
            [control.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [control.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [control.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [control.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
        ]];
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"field"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UITextField *field = [[UITextField alloc] init];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:field];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [field.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [field.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [field.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
        ]];
        if (_kindIndex == 0) {
            if (indexPath.row == 0) {
                field.placeholder = @"owner/repo";
                field.keyboardType = UIKeyboardTypeDefault;
                field.text = _repoField ? _repoField.text : (_existing.repo.length ? _existing.repo : _presetRepo);
                _repoField = field;
            } else {
                field.placeholder = LCLocalized(@"Asset name (optional, defaults to .dylib)");
                field.text = _assetField ? _assetField.text : _existing.assetName;
                _assetField = field;
            }
        } else {
            field.placeholder = @"https://…";
            field.keyboardType = UIKeyboardTypeURL;
            field.text = _urlField ? _urlField.text : (_existing.urlString.length ? _existing.urlString : _presetURL);
            _urlField = field;
        }
        return cell;
    }
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"preview"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UILabel *label = [[UILabel alloc] init];
    label.font = LCScaledFont(14, UIFontWeightRegular);
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;
    label.adjustsFontForContentSizeCategory = YES;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    if (_matchingSHA) {
        label.text = LCLocalized(@"Matching SHA…");
    } else if (_kindIndex == 0) {
        label.text = _previewing ? LCLocalized(@"Reading Release history…") : LCLocalized(@"Saving will match the asset across Release history.");
    } else if (_kindIndex == 1) {
        label.text = LCLocalized(@"After saving, the file will be downloaded and its hash compared to check for updates.");
    } else {
        label.text = LCLocalized(@"After saving, the .deb will be downloaded and the hash of its .dylib compared to check for updates.");
    }
    [cell.contentView addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
    ]];
    _previewLabel = label;
    return cell;
}
- (void)kindChanged:(UISegmentedControl *)control {
    _kindIndex = control.selectedSegmentIndex;
    [self.tableView reloadData];
}
- (void)showErrorMessage:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Save Failed")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)saveTapped {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakSource alloc] init];
    source.installedVersion = @"";
    source.installedSHA256 = @"";
    if (_kindIndex == 0) {
        NSString *owner = nil;
        NSString *repo = nil;
        NSString *input = [_repoField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![LCGitHubRepo parseInput:input owner:&owner repo:&repo]) {
            [self showErrorMessage:LCLocalized(@"Invalid repository name. Enter owner/repo or a GitHub repository URL.")];
            return;
        }
        source.kind = @"github";
        source.repo = [NSString stringWithFormat:@"%@/%@", owner, repo];
        NSString *asset = [_assetField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        source.assetName = asset.length ? asset : nil;
    } else {
        NSString *text = [_urlField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        if (!url) {
            [self showErrorMessage:LCLocalized(@"That is not a valid URL.")];
            return;
        }
        NSString *suffix = _kindIndex == 1 ? @"dylib" : @"deb";
        if (![[url.path.pathExtension lowercaseString] isEqualToString:suffix]) {
            [self showErrorMessage:LCLocalizedFormat(@"The link must end with .%@.", suffix)];
            return;
        }
        source.kind = _kindIndex == 1 ? @"direct" : @"deb";
        source.urlString = url.absoluteString;
    }
    if (_kindIndex == 0 && !source.assetName.length) {
        // 1.5.11: no asset name — fetch the Release's .dylib list so the
        // user picks the right one instead of silently taking the first
        // (one repo can hold several tweaks).
        [self resolveGitHubAssetAndSave:source];
        return;
    }
    if (_kindIndex != 0) {
        // 1.5.11: direct/.deb — match the SHA before dismissing, so the
        // list's re-check (onSaved) does not report a phantom update.
        // 1.5.19: only do this for a new or changed target. Re-saving the
        // same source keeps its existing baseline (and must not overwrite
        // the reset state left by a rollback).
        BOOL needsSHAMatch = !_existing || ![_existing hasSameIdentityAsSource:source];
        [self saveConfiguredSource:source presetVersion:nil];
        LCUpdaterNotifyHaptic(YES);
        if (needsSHAMatch) {
            [self matchSHAAndFinishSaving:source];
        } else {
            [self dismissAndNotifySaved];
        }
        return;
    }
    [self finishSavingSource:source];
}
- (void)saveConfiguredSource:(LCUpdaterTweakSource *)source presetVersion:(nullable NSString *)presetVersion {
    // 1.5.19: source identity may only be final after async asset
    // resolution, so reconcile here. Re-saving the same target keeps its
    // installed version/SHA and HEAD baseline; changing the target clears
    // them and must not backfill the SHA from the old target's cached state.
    BOOL allowBackfill = LCUpdaterPrepareTweakSourceForSave(source, _existing);
    if (presetVersion.length && !source.installedVersion.length) {
        source.installedVersion = presetVersion;
    }
    [[LCUpdaterTweakManager sharedManager] saveSource:source
                                      forRelativePath:_item.relativePath
                                       fillMissingSHA:allowBackfill];
}
- (void)finishSavingSource:(LCUpdaterTweakSource *)source {
    // 1.5.14: a GitHub import knows the Release version it came from.
    // Record it, otherwise the first check treats an unknown installed
    // version as newer and offers the same version as an update
    // (infoFromSelection) unless the release happens to carry a digest.
    [self saveConfiguredSource:source presetVersion:self.presetInstalledVersion];
    LCUpdaterNotifyHaptic(YES);
    [self dismissAndNotifySaved];
}
- (void)dismissAndNotifySaved {
    // Same reasoning as -cancel: keep the callbacks alive across the
    // dismissal, they are the only signal that the save finished.
    [self dismissEditorWithCompletion:^{
        if (self.onSaved) {
            self.onSaved();
        }
        [self notifyDismissedOnce];
    }];
}
- (void)resolveGitHubAssetAndSave:(LCUpdaterTweakSource *)source {
    _previewing = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [self.tableView reloadData];
    NSString *preferredName = _item.displayName;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] fetchDylibAssetNamesForRepo:source.repo completion:^(NSArray<NSString *> *names, NSError *error) {
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: the user may have cancelled (or swiped the sheet away)
        // while the Release history was loading. Do not save a source the
        // user no longer wants, and never present an alert on a page that
        // is already gone.
        if (strongSelf->_cancelled) {
            return;
        }
        strongSelf->_previewing = NO;
        strongSelf.navigationItem.rightBarButtonItem.enabled = YES;
        [strongSelf.tableView reloadData];
        if (error || !names) {
            // Listing failed — save as-is. The check resolves by tweak
            // file name, a single asset, or reports ambiguity; the save
            // itself must not be blocked by the listing.
            [strongSelf finishSavingSource:source];
            return;
        }
        NSString *matchingName = nil;
        for (NSString *name in names) {
            if ([name caseInsensitiveCompare:preferredName] == NSOrderedSame) {
                matchingName = name;
                break;
            }
        }
        if (matchingName.length) {
            source.assetName = matchingName;
            strongSelf->_assetField.text = matchingName;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 1) {
            source.assetName = names.firstObject;
            strongSelf->_assetField.text = names.firstObject;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 0) {
            [strongSelf showErrorMessage:LCLocalized(@"This repository's Release history has no .dylib asset.")];
            return;
        }
        LCUpdaterPushChoice(strongSelf, LCLocalized(@"Choose Asset"), names, ^(NSInteger index) {
            LCUpdaterTweakSourceViewController *controller = weakSelf;
            if (!controller || controller->_cancelled) return;
            source.assetName = names[(NSUInteger)index];
            controller->_assetField.text = source.assetName;
            [controller finishSavingSource:source];
        });
    }];
}
- (void)matchSHAAndFinishSaving:(LCUpdaterTweakSource *)source {
    (void)source;
    _matchingSHA = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] autoMatchSHAForItem:_item completion:^(BOOL success, NSString *message) {
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: cancelled/dismissed while the SHA was being matched. The
        // source is already saved at this point, so there is nothing to
        // undo — just do not dismiss again or show an alert over the
        // caller's page.
        if (strongSelf->_cancelled) {
            return;
        }
        strongSelf->_matchingSHA = NO;
        strongSelf.navigationItem.rightBarButtonItem.enabled = YES;
        [strongSelf.tableView reloadData];
        if (!success) {
            // The source is saved; only the SHA match failed. Tell the
            // user, then dismiss — the re-check may still report an
            // update until the file is reinstalled once.
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"SHA Match Failed")
                                                                           message:message
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                [weakSelf dismissAndNotifySaved];
            }]];
            [strongSelf presentViewController:alert animated:YES completion:nil];
            return;
        }
        [strongSelf dismissAndNotifySaved];
    }];
}
@end
