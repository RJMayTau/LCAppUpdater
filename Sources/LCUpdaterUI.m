// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"
#import <sys/utsname.h>


// Forward declarations: both helpers are called from pages defined
// earlier in this file than their definitions (LCUpdaterPushChoice
// needs LCUpdaterChoiceViewController, declared further down).
void LCUpdaterPushChoiceSelected(UIViewController *host, NSString *title,
                                        NSArray<NSString *> *options,
                                        NSInteger selectedIndex,
                                        void (^onSelect)(NSInteger index));
void LCUpdaterPushChoice(UIViewController *host, NSString *title,
                                NSArray<NSString *> *options,
                                void (^onSelect)(NSInteger index));
void LCUpdaterArmWaitingAlert(UIViewController *alert);
UIViewController *LCUpdaterMakeWaitingCard(NSString *title, NSString *message);
BOOL LCUpdaterBeginWaitingOperation(NSString *key, id alert);
void LCUpdaterEndWaitingOperation(id alert);
BOOL LCUpdaterOperationGuardBusy(NSString *key);
void LCUpdaterPresentWaitingAlert(UIViewController *host,
                                         UIViewController *alert,
                                         void (^start)(void),
                                         void (^onFailure)(void));
UIViewController *LCUpdaterPresentableHost(UIViewController *host);
void LCUpdaterPresentResult(UIViewController *host,
                                   UIViewController *result);
void LCUpdaterPresentResultWithHandlers(UIViewController *host,
                                               UIViewController *result,
                                               void (^onPresented)(void),
                                               void (^onDrop)(void));
void LCUpdaterPushChoiceWhenFree(UIViewController *host,
                                        NSString *title,
                                        NSArray<NSString *> *options,
                                        void (^onSelect)(NSInteger index));
// Defined with the Tweaks page below; Settings diagnostics counts
// every tweak on disk through it.


/// Keep the compact card sheets opaque. On iOS 26.1+, a small
/// page-sheet detent otherwise gets the system's Liquid Glass
/// material, which washes the card out in Dark Mode and lets the
/// page behind show through even though the card view itself has
/// an opaque grouped-background color. Replace that material with
/// a solid UIColorEffect in the same color. Resolved dynamically:
/// older systems keep the existing opaque view background, and the
/// dylib still builds against older SDKs. Call after the sheet's
/// detents are assigned so per-detent effects are covered too.
void LCUpdaterApplySolidSheetBackground(UIViewController *controller) {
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
static NSString *LCUpdaterEntryModeLabel(LCUpdaterEntryMode mode) {
    return mode == LCUpdaterEntryModeReplaceSources
        ? LCLocalized(@"Replace Sources + Hide Tweaks (Experimental)")
        : LCLocalized(@"Native Tab");
}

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

/// Resolve a caller-supplied host to the controller that can actually
/// present right now: descend tab/navigation containers to their
/// visible page and follow the presented chain. Presenting from a
/// covered page (its view is out of the window hierarchy) silently
/// fails in UIKit, which used to drop confirm sheets / progress
/// alerts and leak the work chained to their presentation. Returns
/// nil when nothing in the chain is in a window.
UIViewController *LCUpdaterPresentableHost(UIViewController *host) {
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
BOOL LCUpdaterOperationGuardBusy(NSString *key) {
    return key.length && LCUpdaterConflictingOperationKey(key) != nil;
}
BOOL LCUpdaterBeginWaitingOperation(NSString *key, id alert) {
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
void LCUpdaterEndWaitingOperation(id alert) {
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
void LCUpdaterPresentResultWithHandlers(UIViewController *host,
                                               UIViewController *result,
                                               void (^onPresented)(void),
                                               void (^onDrop)(void)) {
    LCUpdaterPresentResultAttempt(host, result, 0, onPresented, onDrop);
}
void LCUpdaterPresentResult(UIViewController *host,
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
    // The ring download card sizes to its content (preferred-
    // ContentSize, maintained in its layout pass); the spinner
    // waiting card keeps the fixed height.
    BOOL ringCard = [alert isKindOfClass:
        NSClassFromString(@"LCUpdaterDownloadProgressViewController")];
    if (ringCard) {
        CGFloat width = CGRectGetWidth(presenter.view.bounds);
        if (width > 0) {
            alert.view.frame = CGRectMake(0, 0, width, 220);
            [alert.view layoutIfNeeded];
        }
    }
    if (alert.sheetPresentationController) {
        if (@available(iOS 16.0, *)) {
            __weak UIViewController *weakAlert = alert;
            alert.sheetPresentationController.detents = @[
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:ringCard
                        ? @"LCUpdaterDownloadFit" : @"LCUpdaterWaitingFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        if (ringCard) {
                            CGFloat height =
                                weakAlert.preferredContentSize.height;
                            return MIN(height > 0 ? height : 220,
                                       context.maximumDetentValue);
                        }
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
void LCUpdaterPresentWaitingAlert(UIViewController *host,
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
void LCUpdaterArmWaitingAlert(UIViewController *alert) {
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
void LCUpdaterDismissWaitingAlert(UIViewController *alert,
                                         void (^completion)(void)) {
    // The operation finished (this is its completion path): release
    // the in-flight guard even if the user already cancelled the
    // alert, so the action becomes available again exactly now.
    LCUpdaterEndWaitingOperation(alert);
    // Ring card: stop its timer / block stale re-presentation
    // the moment the work completes, before any dismissal.
    if ([alert respondsToSelector:@selector(markFinished)]) {
        // performSelector: the ring card class is declared
        // further down this file.
        [(id)alert performSelector:@selector(markFinished)];
    }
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


@implementation LCUpdaterDockButton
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
/// 44pt-tall region, matching the dock button's hit expansion.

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
UIView *LCUpdaterPillRowWithControl(UIScrollView *pillScrollView,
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
    CGRect _keyboardFrame; // window coordinates, valid when _keyboardUp
    BOOL _keyboardUp;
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
        // Search keyboard: bottom inset must grow while it is up
        // (last results reachable) and restore when it hides.
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(keyboardWillChangeFrame:)
                name:UIKeyboardWillChangeFrameNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)keyboardWillChangeFrame:(NSNotification *)note {
    CGRect frame =
        [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    _keyboardFrame = frame;
    // A frame starting at/below the screen bottom is the hidden
    // keyboard (hide animates it off-screen).
    _keyboardUp = CGRectGetMinY(frame) <
        CGRectGetHeight(UIScreen.mainScreen.bounds) - 1;
    NSTimeInterval duration =
        [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    if (duration > 0) {
        [UIView animateWithDuration:duration animations:^{
            [self applyInsets];
        }];
    } else {
        [self applyInsets];
    }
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
/// How far the floating tab bar intrudes into the host view from
/// the bottom. Measured from the bar itself (its height/position
/// changes with iOS version and Dynamic Type), not a constant:
/// the host's safe-area inset alone does not always cover a
/// floating bar. 0 when there is no visible tab bar in the window.
- (CGFloat)tabBarOverlap {
    UIWindow *window = _hostView.window;
    if (!window) {
        return 0;
    }
    UITabBar *tabBar = nil;
    NSMutableArray<UIView *> *queue =
        [NSMutableArray arrayWithObject:window];
    while (queue.count && !tabBar) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:[UITabBar class]] &&
            !view.hidden && view.alpha > 0.01) {
            tabBar = (UITabBar *)view;
            break;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    if (!tabBar) {
        return 0;
    }
    CGRect barInHost = [tabBar convertRect:tabBar.bounds
                                    toView:_hostView];
    CGFloat overlap = CGRectGetHeight(_hostView.bounds) -
        CGRectGetMinY(barInHost);
    // A bar mostly off-screen (hidden by a push / sheet) intrudes
    // by at most its own height; clamp nonsense from mid-animation
    // frames.
    return MIN(MAX(overlap, 0), CGRectGetHeight(barInHost) + 40);
}
- (CGFloat)bottomInset {
    CGFloat keyboardOverlap = 0;
    if (_keyboardUp && _hostView.window) {
        CGRect keyboardInHost =
            [_hostView convertRect:_keyboardFrame fromView:nil];
        keyboardOverlap = CGRectGetHeight(_hostView.bounds) -
            CGRectGetMinY(keyboardInHost);
    }
    return LCUpdaterCollapseBottomInset(_hostView.safeAreaInsets.bottom,
                                        [self tabBarOverlap],
                                        keyboardOverlap);
}
- (void)applyInsets {
    CGFloat inset = [self topInset];
    CGFloat bottomInset = [self bottomInset];
    BOOL insetChanged = NO;
    for (UIScrollView *scrollView in _scrollViews) {
        // UIRefreshControl temporarily inflates contentInset.top
        // while refreshing; never clobber it mid-refresh. The next
        // layout pass re-applies. The bottom inset is ours alone
        // and still applies mid-refresh.
        BOOL refreshing = scrollView.refreshControl.isRefreshing;
        if (inset > 0 && !refreshing &&
            fabs(scrollView.contentInset.top - inset) > 0.5) {
            UIEdgeInsets contentInset = scrollView.contentInset;
            contentInset.top = inset;
            scrollView.contentInset = contentInset;
            insetChanged = YES;
        }
        if (fabs(scrollView.contentInset.bottom - bottomInset) > 0.5) {
            UIEdgeInsets contentInset = scrollView.contentInset;
            contentInset.bottom = bottomInset;
            scrollView.contentInset = contentInset;
        }
        UIEdgeInsets indicatorInsets = scrollView.scrollIndicatorInsets;
        BOOL indicatorChanged = NO;
        if (inset > 0 && !refreshing &&
            fabs(indicatorInsets.top - inset) > 0.5) {
            indicatorInsets.top = inset;
            indicatorChanged = YES;
        }
        if (fabs(indicatorInsets.bottom - bottomInset) > 0.5) {
            indicatorInsets.bottom = bottomInset;
            indicatorChanged = YES;
        }
        if (indicatorChanged) {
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

BOOL LCUpdaterHostTitleMatches(NSString *title, NSString *key, NSString *fallback) {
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

BOOL LCUpdaterHostTitleIsAppList(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.appList.myApps", @"My Apps") ||
           LCUpdaterHostTitleMatches(title, @"lc.tabView.apps", @"Apps");
}

BOOL LCUpdaterHostTitleIsSources(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.tabView.sources", @"Sources");
}

BOOL LCUpdaterHostTitleIsTweaks(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.tabView.tweaks", @"Tweaks");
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

UIViewController *LCUpdaterFindSelectedHostingController(UIViewController *controller,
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

/// Native-tab embedded root pages: segmented switcher already
/// names the page, so no X / title / refresh header row
/// (pull-to-refresh stays). Modal sheet keeps them.
BOOL LCUpdaterIsNativeEmbedded(UIViewController *controller) {
    for (UIViewController *current = controller; current;
         current = current.parentViewController) {
        if ([current.restorationIdentifier
                isEqualToString:@"LCUpdaterNativeTab"]) {
            return YES;
        }
    }
    return NO;
}

#pragma mark - Helpers

static const void *kLCVersionAssocKey = &kLCVersionAssocKey;

NSString *LCFormatDate(NSDate *date) {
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

NSString *LCFormatSize(NSNumber *size) {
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
/// Actual size of an archived IPA for exactly this bundle +
/// version (and build, when the source version carries one), or
/// nil. The fallback for versions whose source declares no size:
/// the file already on disk is a fact, never an estimate, so a
/// bundle-less archive, a different build, or two same-version
/// archives with different sizes (source variants) all yield nil
/// rather than a guessed label.
static NSNumber *LCUpdaterArchivedDisplaySize(
    NSArray<LCUpdaterArchivedIPA *> *archives,
    NSString *bundleIdentifier,
    LCSourceVersion *version) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier)
        .lowercaseString;
    NSString *wantedVersion = [version.version
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!bundle.length || !wantedVersion.length) {
        return nil;
    }
    NSNumber *found = nil;
    for (LCUpdaterArchivedIPA *archived in archives ?: @[]) {
        // The archive is this source version's asset under
        // either identity: the source may declare a synthetic
        // bundle (Y) for an IPA whose actual bundle is the
        // installed app (X, #32), and callers pass X. Matching
        // only the declared bundle hid the size fact.
        BOOL bundleMatches =
            [LCTrimmedBundleIdentifier(archived.bundleIdentifier)
                  .lowercaseString isEqualToString:bundle] ||
            [LCTrimmedBundleIdentifier(
                 archived.actualBundleIdentifier)
                  .lowercaseString isEqualToString:bundle];
        if (archived.size <= 0 || !bundleMatches) {
            continue;
        }
        NSString *cleanVersion = nil;
        NSString *suffixBuild = nil;
        LCUpdaterSplitArchiveVersion(archived.version, &cleanVersion,
                                     &suffixBuild);
        if (![cleanVersion isEqualToString:wantedVersion]) {
            continue;
        }
        if (version.buildVersion.length) {
            NSString *archivedBuild = archived.buildVersion.length
                ? archived.buildVersion : suffixBuild;
            if (![archivedBuild isEqualToString:version.buildVersion]) {
                continue;
            }
        }
        if (found && found.longLongValue != archived.size) {
            return nil;
        }
        found = @(archived.size);
    }
    return found;
}
/// Size to label a version with: the source-declared size when it
/// is a valid positive value, else the archived IPA's actual
/// size, else nil (the label is hidden, never fabricated).
NSNumber *LCUpdaterDisplaySizeForVersion(
    LCSourceVersion *version,
    NSString *bundleIdentifier,
    NSArray<LCUpdaterArchivedIPA *> *archives) {
    return LCUpdaterNormalizedDeclaredSize(version.size) ?:
        LCUpdaterNormalizedDeclaredSize(version.displaySize) ?:
        LCUpdaterArchivedDisplaySize(archives, bundleIdentifier, version);
}
NSString *LCUpdaterFileSizeLine(NSNumber *size) {
    NSString *formatted = LCFormatSize(
        LCUpdaterNormalizedDeclaredSize(size));
    return formatted.length
        ? LCLocalizedFormat(@"File Size: %@", formatted) : nil;
}
static NSString *LCUpdaterSpeedETAText(double bps, double eta) {
    NSString *speed = LCFormatSpeed(bps);
    if (!speed) return nil;
    NSString *etaText = LCFormatETA(eta);
    return etaText.length ? [NSString stringWithFormat:@"%@ · %@", speed, etaText] : speed;
}
NSString *LCFormatDateTime(NSDate *date) {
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
NSString *LCFormatRelativeAgo(NSDate *date) {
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
NSString *LCFormatRefreshText(NSDate *date) {
    if (!date) { return nil; }
    NSString *exact = LCFormatRefreshDateTime(date);
    NSString *ago = LCFormatRelativeAgo(date);
    if (exact.length && ago.length) {
        return LCLocalizedFormat(@"%@ (%@)", exact, ago);
    }
    return exact ?: ago;
}

// Haptics: light impact for taps/drag-snaps, notification for completed work.
void LCUpdaterLightHaptic(void) {
    if (@available(iOS 10.0, *)) {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [gen prepare];
        [gen impactOccurred];
    }
}
/// Left/right flicks on the list/grid switch pill selection
/// (Sources: All + each source; Installed: status filters).
/// UISwipeGestureRecognizer only fires on a clear horizontal
/// flick, so vertical scrolling, the collapsing header and
/// search are untouched. On Installed a quick flick switches
/// filter; row swipe actions remain reachable by drag-and-hold.
/// Touches are cancelled on recognition so the flick never
/// also taps a row.
void LCUpdaterInstallSwipeSwitch(UIView *view, id target, SEL action) {
    for (NSNumber *direction in @[@(UISwipeGestureRecognizerDirectionLeft),
                                  @(UISwipeGestureRecognizerDirectionRight)]) {
        UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc]
            initWithTarget:target action:action];
        swipe.direction = (UISwipeGestureRecognizerDirection)direction.unsignedIntegerValue;
        swipe.cancelsTouchesInView = YES;
        [view addGestureRecognizer:swipe];
    }
}
void LCUpdaterNotifyHaptic(BOOL success) {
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



// Fixed sizes (v1.2.1, restored in 1.3.1): action pills are 68x30,
// type badges 54x20, "current" badges 40x20. Do not make these adaptive:
// the fixed column keeps rows aligned and matches the settled design.
const CGFloat kActionPillWidth = 68.0;
const CGFloat kActionPillHeight = 30.0;
static const CGFloat kActionPillRadius = 15.0;
static const CGFloat kTypeBadgeWidth = 54.0;
static const CGFloat kTypeBadgeHeight = 20.0;
static const CGFloat kCurrentBadgeWidth = 40.0;
static const CGFloat kCurrentBadgeHeight = 20.0;
static const CGFloat kAppIconSize = 48.0;
const CGFloat kCellMargin = 16.0;
const CGFloat kCellPaddingY = 12.0;
// 1.5.0: tighter vertical padding for app rows (LCUpdaterAppCell only);
// other cells keep kCellPaddingY.
static const CGFloat kAppCellPaddingY = 10.0;
const CGFloat kIconTextGap = 12.0;
const CGFloat kTextButtonGap = 10.0;
NSString * const LCUpdaterSnapshotDidRefreshNotification = @"LCUpdaterSnapshotDidRefresh";
NSString * const LCUpdaterSourcesDidChangeNotification = @"LCUpdaterSourcesDidChange";

// Tweaks tab view controllers (defined below the tab-wiring function;
// declared up here so presentManager can reference them).


NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source);
UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item);

@interface LCUpdaterIgnoredAppsViewController : UITableViewController
@end

@interface LCUpdaterFollowedAppsViewController : UITableViewController
@end

@interface LCUpdaterInstalledManageViewController : UITableViewController
- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch * _Nullable)match;
@end

@class LCUpdaterAddSourceViewController;
@class LCUpdaterSourceDetailViewController;

void LCUpdaterPresentAddSource(UIViewController *host);
/// Switches to the Tweaks tab root and opens the unified
/// GitHub import there (repo prefilled when given, prompt
/// otherwise). The caller dismisses any sheet covering the
/// tabs first.
void LCUpdaterOpenTweakGitHubImport(UITabBarController *tabs,
                                           NSString * _Nullable repo);
void LCUpdaterCopySourceListToClipboard(UIViewController *host);
void LCUpdaterImportSourcesFromClipboard(UIViewController *host);
void LCUpdaterOpenSourceManagement(UITabBarController *tabs);
void LCUpdaterOpenSourceDetail(UITabBarController *tabs, LCSourceStatus *status);
LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status);
static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query);
static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query);
NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot *snapshot);
static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot *snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets);
static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus *status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map,
    NSString *key,
    NSString *fallbackName,
    NSURL *sourceURL,
    BOOL isGitHub,
    NSString *gitHubFullName);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForVersion(
    LCSourceVersion *version,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp *app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource *source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForVersionWithCurrentSources(LCSourceVersion *version);
static NSString *LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity *identity);

UIFont *LCScaledFont(CGFloat size, UIFontWeight weight) {
    UIFont *font = [UIFont systemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:font];
}

UIFont *LCScaledMono(CGFloat size, UIFontWeight weight) {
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
// highlightKeywords is opt-in for changelog contexts only (release
// notes, confirm sheet, full notes — original and translated alike,
// since both render through here): breaking/security/fix/重要/修复
// and friends get semibold text on a subtle orange tint (never
// color alone), skipping links, code spans and fenced code blocks.
// App descriptions pass NO — marketing copy is not a changelog.
/// Hard bound on Markdown parsing, which runs on the main
/// thread line by line. Notes past this are never truncated:
/// this returns nil and every caller falls back to plain text
/// showing the full notes (the full-notes page included).
/// Detail/description/confirm inputs are already capped far
/// below this; only the full-notes page can reach it.
static const NSUInteger LCMarkdownMaxParseLength = 200000;

static NSAttributedString *LCMarkdownAttributedString(NSString *notes, CGFloat maxFontSize, UIColor *textColor, BOOL highlightKeywords) {
    // The input is never truncated here: callers apply their own
    // bounded caps (detail/description 30k/20k graphemes with an
    // ellipsis, confirm excerpt), and input past
    // LCMarkdownMaxParseLength returns nil for the caller's
    // plain-text fallback instead of parsing unbounded text on
    // the main thread. Only the keyword-highlight scan is
    // cumulatively bounded (highlightBudget below), so long
    // notes render in full and simply stop highlighting past
    // the scan bound.
    if (notes.length > LCMarkdownMaxParseLength) {
        return nil;
    }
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
    BOOL inCodeFence = NO;
    NSMutableArray<NSValue *> *headingRanges = [NSMutableArray array];
    NSMutableArray<NSValue *> *highlightRanges = [NSMutableArray array];
    NSUInteger highlightBudget =
        LCUpdaterChangelogHighlightMaxLength;
    // Batch attribute edits: one editing session for the whole
    // build instead of a change notification per run.
    [out beginEditing];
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
        // Fenced code block (``` / ~~~): rendering is unchanged,
        // but keywords inside code are never highlighted. A fence
        // line is a run of 3+ backticks/tildes whose remainder
        // (info string) contains no more of the fence character,
        // so a one-line ```code``` span does not open a block.
        BOOL isCodeFenceLine = NO;
        if (trimmedLine.length >= 3) {
            unichar fenceChar = [trimmedLine characterAtIndex:0];
            if (fenceChar == '`' || fenceChar == '~') {
                NSUInteger run = 0;
                while (run < trimmedLine.length &&
                       [trimmedLine characterAtIndex:run] == fenceChar) {
                    run++;
                }
                NSString *rest = [trimmedLine substringFromIndex:run];
                NSString *fence = [NSString stringWithCharacters:&fenceChar
                                                          length:1];
                isCodeFenceLine = run >= 3 &&
                    [rest rangeOfString:fence].location == NSNotFound;
            }
        }
        BOOL lineIsCode = inCodeFence || isCodeFenceLine;
        if (isCodeFenceLine) {
            inCodeFence = !inCodeFence;
        }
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
        if (highlightKeywords && !lineIsCode &&
            highlightBudget > 0 &&
            highlightRanges.count <
                LCUpdaterChangelogHighlightMaxRanges) {
            // Exclude what only the parsed line can identify: link
            // runs and code spans (monospaced font, or the Markdown
            // parser's inline-presentation-intent code bit). The
            // policy itself excludes URLs/emails/backtick spans in
            // the rendered text. Ranges are collected now and
            // styled after the final text-color pass below, which
            // would otherwise paint over the highlight.
            NSMutableArray<NSValue *> *excluded = [NSMutableArray array];
            [out enumerateAttribute:NSLinkAttributeName inRange:lineRange
                            options:0
                         usingBlock:^(id value, NSRange range, BOOL *stop) {
                if (value) {
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(range.location - lineRange.location,
                                    range.length)]];
                }
            }];
            [out enumerateAttribute:NSFontAttributeName inRange:lineRange
                            options:0
                         usingBlock:^(id value, NSRange range, BOOL *stop) {
                if ([value isKindOfClass:[UIFont class]] &&
                    (((UIFont *)value).fontDescriptor.symbolicTraits &
                     UIFontDescriptorTraitMonoSpace)) {
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(range.location - lineRange.location,
                                    range.length)]];
                }
            }];
            [out enumerateAttribute:@"NSInlinePresentationIntent"
                            inRange:lineRange options:0
                         usingBlock:^(id value, NSRange range, BOOL *stop) {
                // InlinePresentationIntent.code == 1 << 2.
                if ([value isKindOfClass:[NSNumber class]] &&
                    ([(NSNumber *)value unsignedIntegerValue] & (1 << 2))) {
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(range.location - lineRange.location,
                                    range.length)]];
                }
            }];
            NSString *lineText =
                [out.string substringWithRange:lineRange];
            if (lineText.length > highlightBudget) {
                // Scan only the budgeted prefix, cut grapheme-safe.
                lineText = LCUpdaterBoundedTextPrefix(
                    lineText, highlightBudget, highlightBudget,
                    nil, NULL);
            }
            highlightBudget -= MIN(highlightBudget, lineText.length);
            for (NSValue *value in
                 LCUpdaterChangelogKeywordRanges(lineText, excluded)) {
                if (highlightRanges.count >=
                    LCUpdaterChangelogHighlightMaxRanges) {
                    break;
                }
                NSRange range = value.rangeValue;
                [highlightRanges addObject:[NSValue valueWithRange:
                    NSMakeRange(range.location + lineRange.location,
                                range.length)]];
            }
        }
    }
    NSRange full = NSMakeRange(0, out.length);
    if (full.length == 0) {
        [out endEditing];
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
    // Changelog keyword highlight: semibold/bold weight on a subtle
    // orange tint (the card badges' 0.14-alpha tint, a touch
    // stronger so it reads at body size), text kept label-colored
    // for contrast in both appearances. Weight + background means
    // the emphasis never relies on color alone. Font size and
    // italic traits are preserved, so headings stay heading-sized.
    UIColor *highlightBackground =
        [[UIColor systemOrangeColor] colorWithAlphaComponent:0.18];
    for (NSValue *value in highlightRanges) {
        NSRange range = value.rangeValue;
        if (NSMaxRange(range) > out.length) {
            continue;
        }
        NSMutableArray<NSDictionary *> *runs = [NSMutableArray array];
        [out enumerateAttribute:NSFontAttributeName inRange:range
                        options:0
                     usingBlock:^(id fontValue, NSRange runRange,
                                  BOOL *stop) {
            [runs addObject:@{
                @"range": [NSValue valueWithRange:runRange],
                @"font": fontValue ?: [NSNull null],
            }];
        }];
        for (NSDictionary *run in runs) {
            NSRange runRange = [run[@"range"] rangeValue];
            id fontValue = run[@"font"];
            UIFont *font = nil;
            if ([fontValue isKindOfClass:[UIFont class]]) {
                UIFont *base = (UIFont *)fontValue;
                UIFontDescriptor *descriptor =
                    [base.fontDescriptor fontDescriptorWithSymbolicTraits:
                        base.fontDescriptor.symbolicTraits |
                        UIFontDescriptorTraitBold];
                font = descriptor
                    ? [UIFont fontWithDescriptor:descriptor
                                            size:base.pointSize]
                    : [UIFont systemFontOfSize:base.pointSize
                                        weight:UIFontWeightSemibold];
            }
            if (font) {
                [out addAttribute:NSFontAttributeName value:font
                            range:runRange];
            }
        }
        [out addAttribute:NSBackgroundColorAttributeName
                    value:highlightBackground range:range];
        [out addAttribute:NSForegroundColorAttributeName
                    value:[UIColor labelColor] range:range];
    }
    [out endEditing];
    // Immutable copy: callers cache and share the result, so it
    // must not be the mutable string still being built here.
    return [out copy];
}

static NSAttributedString *LCNotesAttributedStringUncached(NSString *notes) {
    // Full notes: the row collapses to 3 lines with Expand, so
    // the text itself must not be pre-truncated (a 480-char cap
    // made expanded/translated notes incomplete). Generous cap
    // only as a safety valve, same as the description section.
    NSString *text = LCUpdaterBoundedTextPrefix(notes, 30000, 20000, @"…", NULL);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedString *parsed = LCMarkdownAttributedString(text, 14.0, [UIColor labelColor], YES);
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

/// Detail cells re-render the same notes on every reload/scroll
/// pass; cache the rendered string (bounded, keyed by the notes
/// plus the Dynamic Type category the fonts were scaled for).
static NSAttributedString *LCNotesAttributedString(NSString *notes) {
    if (!notes.length ||
        notes.length > LCUpdaterChangelogHighlightMaxLength) {
        return LCNotesAttributedStringUncached(notes);
    }
    static NSCache<NSString *, NSAttributedString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 24;
    });
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    NSString *key = [NSString stringWithFormat:@"%@\n%@",
                     category, notes];
    NSAttributedString *cached = [cache objectForKey:key];
    if (cached) {
        return cached;
    }
    NSAttributedString *rendered =
        LCNotesAttributedStringUncached(notes);
    if (rendered) {
        [cache setObject:rendered forKey:key];
    }
    return rendered;
}

// 1.5.20: full app description for the version page's 简介 section. Unlike
// release notes (a 480-char preview in 13pt secondary), the description is
// where users read the whole introduction, so it renders untruncated at
// the cell's own 14pt primary styling. The generous cap is only a safety
// valve against pathological source metadata.
NSAttributedString *LCDescriptionAttributedString(NSString *description) {
    NSString *text = LCUpdaterBoundedTextPrefix(description, 30000, 20000, @"…", NULL);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedString *parsed = LCMarkdownAttributedString(text, 14.0, [UIColor labelColor], NO);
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

UIButton *LCMakePillButton(NSString *title, LCPillStyle style) {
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

UIBarButtonItem *LCSymbolBarItem(NSString *symbol, NSString *fallbackTitle, id target, SEL action) {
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
/// Drop in-memory icons (storage page Icon Cache clean; the disk
/// files are deleted by the page, next display re-fetches).
- (void)clearMemoryCache;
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

- (void)clearMemoryCache {
    [_memory removeAllObjects];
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
    if (!from) {
        // Host page is gone (backgrounded download, UI rebuilt):
        // dismissing from nil never runs its completion, so the
        // Install tap silently did nothing. Hand off directly.
        [[LCUpdaterUI sharedUI] noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                                        targetVersion:targetVersion
                                                   targetBuildVersion:targetBuildVersion];
        [[LCUpdaterService sharedService] triggerInstallOfURL:url
                                              preferURLScheme:YES];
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
    [[LCUpdaterUI sharedUI] noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                                    targetVersion:targetVersion
                                               targetBuildVersion:targetBuildVersion];
    void (^trigger)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LCUpdaterService sharedService] triggerInstallOfURL:url preferURLScheme:YES];
        });
    };
    if (modal.presentingViewController) {
        // Inside the floating-entry sheet (or a sheet above it):
        // dismiss first, then hand off.
        [modal dismissViewControllerAnimated:YES completion:trigger];
        return;
    }
    // No modal above us. A sheet we presented ourselves (confirm /
    // picker) still has to go first; dismissing that ancestor runs
    // its completion.
    for (UIViewController *ancestor = from; ancestor;
         ancestor = ancestor.parentViewController) {
        if (ancestor.presentedViewController) {
            [ancestor dismissViewControllerAnimated:YES completion:trigger];
            return;
        }
    }
    // Native tab (or a plain host page): nothing is presented, so
    // dismissViewControllerAnimated: on a non-presented controller
    // may never run its completion and the install would silently
    // not happen. Switch the host tab away from ours and trigger
    // directly instead.
    [[LCUpdaterUI sharedUI] switchHostTabAwayFromNativeTabForInstall];
    trigger();
}

/// Redesigned install-confirmation sheet shared by app installs,
/// tweak updates and plugin self-update: icon + name/source header,
/// old -> new version chips,
/// meta line, notes card, footnote, Cancel/Confirm buttons. Medium
/// detent with grabber. onCancel fires on Cancel tap and on swipe-down
/// dismissal (tweak pin release depends on it); onConfirm fires after
/// dismissal so callers can present progress / hand off.
#pragma mark - First-use onboarding

NSString * const kOnboardingSeenKey = @"LCAppUpdaterOnboardingSeen";

/// Three steps (add source / link apps / update), skippable, shown
/// once on the first manager presentation. Existing users (bindings,
/// GitHub repos, search history, or a saved layout from a previous
/// version) are marked seen silently instead of being onboarded.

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

NSAttributedString *LCUpdaterConfirmNotesText(NSString *rawNotes);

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
    if (self.backupStatus.length) {
        UIImageView *backupIcon = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:self.backupStatusWarning
                ? @"exclamationmark.triangle" : @"arrow.uturn.backward.circle"
                    withConfiguration:[UIImageSymbolConfiguration
                        configurationWithPointSize:13
                                            weight:UIImageSymbolWeightRegular]]];
        backupIcon.tintColor = self.backupStatusWarning
            ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
        backupIcon.contentMode = UIViewContentModeScaleAspectFit;
        backupIcon.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *backup = [[UILabel alloc] init];
        backup.translatesAutoresizingMaskIntoConstraints = NO;
        backup.font = LCScaledFont(13, UIFontWeightRegular);
        backup.textColor = self.backupStatusWarning
            ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
        backup.numberOfLines = 0;
        backup.adjustsFontForContentSizeCategory = YES;
        backup.text = self.backupStatus;
        UIStackView *backupRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[backupIcon, backup]];
        backupRow.axis = UILayoutConstraintAxisHorizontal;
        backupRow.spacing = 6;
        backupRow.alignment = UIStackViewAlignmentTop;
        backupRow.translatesAutoresizingMaskIntoConstraints = NO;
        backupRow.isAccessibilityElement = YES;
        backupRow.accessibilityLabel = self.backupStatus;
        [rows addObject:backupRow];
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
    confirm.enabled = !self.confirmBlocked;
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
    if (self.confirmBlocked) {
        return;
    }
    [self resolveWithConfirm:YES];
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Programmatic dismissal (host teardown, another flow
    // dismissing the sheet) never reaches the swipe handler:
    // resolve as cancel so the confirm pin and any backup
    // designation are released instead of leaking. Being
    // covered by another presentation is not a dismissal.
    if (!_resolved && (self.isBeingDismissed ||
                       !self.presentingViewController)) {
        [self resolveAsCancelledWithoutPresentation];
    }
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
NSAttributedString *LCUpdaterConfirmNotesText(NSString *rawNotes) {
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
        LCMarkdownAttributedString(notes, 14.0, [UIColor labelColor], YES);
    return rendered.length > 3 ? rendered : nil;
}

static void LCUpdaterPresentConfirmSheetAttempt(UIViewController *host,
                                                LCUpdaterConfirmInstallViewController *sheet,
                                                NSUInteger attempt,
                                                BOOL queued) {
    if (!sheet || sheet.presentingViewController) {
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host) ?:
        (queued ? LCUpdaterPresentableHost(nil) : nil);
    // A confirm sheet is already up (double-tap): never stack a
    // second one; resolve this one as cancelled so its pin releases.
    // A queued (download-completion) confirm instead waits its turn:
    // the download already finished and notified, so cancelling it
    // would strand the install with no card waiting on return.
    if ([presenter isKindOfClass:[LCUpdaterConfirmInstallViewController class]] &&
        !queued) {
        [sheet resolveAsCancelledWithoutPresentation];
        return;
    }
    if (!presenter || [presenter isKindOfClass:[UIAlertController class]] ||
        presenter.presentedViewController ||
        [presenter isKindOfClass:NSClassFromString(@"LCUpdaterDownloadProgressViewController")] ||
        [presenter isKindOfClass:NSClassFromString(@"LCUpdaterWaitingViewController")] ||
        [presenter isKindOfClass:[LCUpdaterConfirmInstallViewController class]]) {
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
        if (queued && attempt < 2000) {
            // Queue like LCUpdaterPresentResult (~10 minutes):
            // host gone, another card/alert up, or mid-dismissal
            // all resolve by waiting, re-resolving the top host
            // each attempt. Only the full window drops it (as a
            // cancel, releasing the backup pin).
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentConfirmSheetAttempt(host, sheet,
                                                    attempt + 1, queued);
            });
            return;
        }
        if ((dismissing ||
             [presenter isKindOfClass:[UIAlertController class]]) &&
            attempt < 100) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentConfirmSheetAttempt(host, sheet,
                                                    attempt + 1, queued);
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
        if (weakPresenter.presentedViewController != sheet &&
            !sheet.presentingViewController) {
            if (queued && attempt < 2000) {
                LCUpdaterPresentConfirmSheetAttempt(host, sheet,
                                                    attempt + 1, queued);
            } else {
                [sheet resolveAsCancelledWithoutPresentation];
            }
        }
    }];
}
void LCUpdaterPresentConfirmSheet(UIViewController *host,
                                         LCUpdaterConfirmInstallViewController *sheet) {
    LCUpdaterPresentConfirmSheetAttempt(host, sheet, 0, NO);
}
static void LCUpdaterPresentConfirmSheetQueued(UIViewController *host,
                                               LCUpdaterConfirmInstallViewController *sheet) {
    LCUpdaterPresentConfirmSheetAttempt(host, sheet, 0, YES);
}

/// Backup-status line for the confirm sheet. A protected exact
/// copy of the installed version is kept for rollback; an existing
/// but unprotectable copy is named as such; otherwise the sheet
/// says plainly that no backup exists — the installed app cannot
/// be extracted into an IPA, so none is fabricated.
static NSString *LCUpdaterBackupStatusText(
    LCUpdaterArchivedIPA * _Nullable backup, BOOL protectedFlag,
    NSString * _Nullable currentVersion, BOOL * _Nullable outWarning) {
    if (outWarning) {
        *outWarning = NO;
    }
    // Name the version the backup actually restores, not its
    // declared tag when the two differ (#32).
    NSString *backupVersion = backup.actualVersion.length
        ? backup.actualVersion : backup.version;
    if (backup && protectedFlag) {
        return LCLocalizedFormat(
            @"Backup: %@ kept for rollback", backupVersion);
    }
    if (backup) {
        if (outWarning) {
            *outWarning = YES;
        }
        return LCLocalizedFormat(
            @"Backup: %@ in Downloads, not protected from cleanup",
            backupVersion);
    }
    if (outWarning) {
        *outWarning = YES;
    }
    return LCLocalizedFormat(
        @"No backup of %@ in Downloads; the installed app cannot be extracted.",
        currentVersion.length ? currentVersion : @"?");
}

// Pre-install confirmation for apps: name/source header, version
// chips, size/date meta, backup status, notes excerpt. Nothing
// installs without this tap; the handoff itself is unchanged.
// onCancel releases the prepared pre-update backup protection.
static void LCUpdaterConfirmInstallQueued(UIViewController *host, BOOL queued,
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
                                    NSString * _Nullable backupStatus,
                                    BOOL backupStatusWarning,
                                    NSString * _Nullable declaredVersion,
                                    NSString * _Nullable declaredBuild,
                                    NSNumber * _Nullable declaredSize,
                                    BOOL strictIdentity,
                                    NSString * _Nullable installedBuild,
                                    NSString * _Nullable footnote,
                                    void (^onConfirm)(NSString * _Nullable actualBundleIdentifier),
                                    void (^ _Nullable onCancel)(void)) {
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(
        LCUpdaterNormalizedDeclaredSize(version.size) ?:
        LCUpdaterNormalizedDeclaredSize(version.displaySize));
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
    // Keep 0 deletes uninstalled archives too: the footnote
    // must not promise Cancel keeps the IPA in that mode.
    sheet.footnote = footnote.length ? footnote
        : (LCUpdaterAppArchiveKeepCount() == 0
            ? LCLocalized(@"Download complete. Confirm to hand off to LiveContainer; the result is up to LiveContainer. Keep IPAs is 0, so this archive is deleted whether or not you install it.")
            : LCLocalized(@"Download complete. Confirm to hand off to LiveContainer; the result is up to LiveContainer. Cancel to keep it in Settings > Download Manager."));
    sheet.confirmTitle = confirmTitle.length ? confirmTitle : LCLocalized(@"Update");
    sheet.backupStatus = backupStatus;
    sheet.backupStatusWarning = backupStatusWarning;
    sheet.iconURL = iconURL;
    sheet.iconImage = iconImage;
    // The handoff uses the IPA's actual bundle ID (encrypted
    // sources declare synthetic ones); filled in below before
    // the sheet is presented, nil when unreadable.
    __block NSString *actualBundleIdentifier = nil;
    // Pin the archive while the confirm card is queued/on
    // screen: keep-0 prune (launch/foreground/Download
    // Manager) must not delete the IPA before the user
    // answers. Released exactly once, after the handler
    // runs (confirm hands off first, so handoff protection
    // takes over without a gap).
    if (ipaPath.length) {
        [[LCUpdaterAppDownloadManager sharedManager]
            beginConfirmPresentingForArchiveAtPath:ipaPath];
    }
    __block BOOL confirmPinReleased = NO;
    void (^releaseConfirmPin)(void) = ^{
        if (confirmPinReleased || !ipaPath.length) { return; }
        confirmPinReleased = YES;
        [[LCUpdaterAppDownloadManager sharedManager]
            endConfirmPresentingForArchiveAtPath:ipaPath];
    };
    sheet.onConfirm = ^{
        if (onConfirm) {
            onConfirm(actualBundleIdentifier);
        }
        releaseConfirmPin();
    };
    sheet.onCancel = ^{
        if (onCancel) {
            onCancel();
        }
        releaseConfirmPin();
    };
    if (!ipaPath.length) {
        if (queued) {
            LCUpdaterPresentConfirmSheetQueued(host, sheet);
        } else {
            LCUpdaterPresentConfirmSheet(host, sheet);
        }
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
                // Clean version/build compared separately: a
                // build-carrying install no longer false-warns.
                // A version/build mismatch against the declared
                // tag warns here (declared vs actual) and
                // proceeds on confirm, even rollback/backup-
                // guarded; strict blocks only a bundle mismatch,
                // an unreadable IPA, or a direction inversion
                // against the installed version.
                LCUpdaterIPAIdentityVerdict verdict =
                    LCUpdaterIPAIdentityCheckWithInstalled(
                        info, expectedBundleIdentifier,
                        declaredVersion.length ? declaredVersion
                                               : toVersion,
                        declaredBuild, strictIdentity,
                        fromVersion, installedBuild);
                actualBundleIdentifier =
                    info.bundleIdentifier.length
                        ? info.bundleIdentifier : nil;
                NSNumber *normalizedDeclaredSize =
                    LCUpdaterNormalizedDeclaredSize(declaredSize);
                BOOL sizeMismatch = info &&
                    LCUpdaterDeclaredSizeMismatch(
                        normalizedDeclaredSize, info.fileSize);
                BOOL warning =
                    verdict != LCUpdaterIPAIdentityOK ||
                    sizeMismatch;
                sheet.confirmBlocked =
                    verdict == LCUpdaterIPAIdentityBlocked;
                if (!info || (expectedBundleIdentifier.length && !info.bundleIdentifier.length) ||
                    (toVersion.length && !info.version.length)) {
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
                    [lines addObject:LCLocalizedFormat(@"Warning: IPA bundle ID %@ differs from the source listing %@.", info.bundleIdentifier, expectedBundleIdentifier)];
                }
                // Compare clean versions: a GitHub tag's v
                // prefix or a " (build)" suffix is not a
                // version mismatch and must not warn.
                NSString *declaredClean = nil;
                LCUpdaterSplitArchiveVersion(declaredVersion,
                                             &declaredClean, NULL);
                NSString *declaredBare = declaredClean;
                if (declaredBare.length > 1 &&
                    ([declaredBare hasPrefix:@"v"] ||
                     [declaredBare hasPrefix:@"V"]) &&
                    [declaredBare characterAtIndex:1] >= '0' &&
                    [declaredBare characterAtIndex:1] <= '9') {
                    declaredBare =
                        [declaredBare substringFromIndex:1];
                }
                if (verdict != LCUpdaterIPAIdentityOK &&
                    info.version.length &&
                    declaredBare.length &&
                    [info.version caseInsensitiveCompare:declaredBare] != NSOrderedSame) {
                    [lines addObject:LCLocalizedFormat(@"Warning: IPA version %@ differs from the source listing %@.", info.version, declaredVersion)];
                }
                if (sizeMismatch) {
                    [lines addObject:LCLocalizedFormat(@"Warning: IPA size %@ differs from the source listing %@.",
                        LCFormatSize(@(info.fileSize)) ?: @"?",
                        LCFormatSize(normalizedDeclaredSize) ?: @"?")];
                }
                }
                if (sheet.confirmBlocked) {
                    [lines addObject:LCLocalized(@"Install is blocked because this IPA does not match the listing.")];
                }
                sheet.ipaInfoLine = [lines componentsJoinedByString:@"\n"];
                sheet.ipaInfoWarning = warning;
            }
            if (queued) {
                LCUpdaterPresentConfirmSheetQueued(host, sheet);
            } else {
                LCUpdaterPresentConfirmSheet(host, sheet);
            }
        });
    });
}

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
                                    NSString * _Nullable backupStatus,
                                    BOOL backupStatusWarning,
                                    NSString * _Nullable declaredVersion,
                                    NSString * _Nullable declaredBuild,
                                    NSNumber * _Nullable declaredSize,
                                    BOOL strictIdentity,
                                    NSString * _Nullable installedBuild,
                                    void (^onConfirm)(NSString * _Nullable actualBundleIdentifier),
                                    void (^ _Nullable onCancel)(void)) {
    LCUpdaterConfirmInstallQueued(host, NO, appName, fromVersion, toVersion,
        version, sourceIdentity, confirmTitle, iconURL, iconImage, ipaPath,
        expectedBundleIdentifier, backupStatus, backupStatusWarning,
        declaredVersion, declaredBuild, declaredSize, strictIdentity,
        installedBuild, nil, onConfirm, onCancel);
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
void LCUpdaterDownloadThenInstallWithSourceIdentity(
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
    // Archive index records the source-declared bundle, not
    // the effective installed bundle above: stamping the
    // installed bundle made a declared-nil source look
    // declared-correct and broke auto-binding on repack.
    // @"" = source declared none.
    request.declaredBundleIdentifier =
        version.declaredBundleIdentifier ?: @"";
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

UIViewController *LCUpdaterMakeWaitingCard(NSString *title, NSString *message) {
    LCUpdaterWaitingViewController *card =
        [[LCUpdaterWaitingViewController alloc] init];
    card.cardTitle = title;
    card.cardMessage = message;
    return card;
}


#pragma mark - Tweak enable-conflict precheck

static LCUpdaterTweakConflictDescriptor *
LCUpdaterConflictDescriptorForItem(LCUpdaterTweakItem *item) {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager]
        sourceForRelativePath:item.relativePath];
    LCUpdaterTweakConflictDescriptor *descriptor =
        [LCUpdaterTweakConflictDescriptor
        descriptorWithRelativePath:item.relativePath
                       displayName:item.displayName
                         isEnabled:item.isEnabled
                          isFolder:item.isFolder
                     isTweakLoader:item.isTweakLoader
                    sourceIdentity:source
                        ? LCUpdaterTweakConflictSourceIdentity(
                              source.kind, source.repo, source.urlString)
                        : nil];
    descriptor.sourceAssetName = source.assetName;
    descriptor.sourceIsDebPackage =
        [source.kind.lowercaseString isEqualToString:@"deb"] ||
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    return descriptor;
}

/// Conflicts for enabling `items` against every enabled tweak
/// in every scope (global + all folders), wherever the caller
/// page sits.
NSArray<LCUpdaterTweakConflict *> *
LCUpdaterConflictsForEnablingItems(NSArray<LCUpdaterTweakItem *> *items) {
    NSMutableArray<LCUpdaterTweakConflictDescriptor *> *all =
        [NSMutableArray array];
    for (LCUpdaterTweakItem *item in LCUpdaterAllTweakItemsOnDisk()) {
        [all addObject:LCUpdaterConflictDescriptorForItem(item)];
    }
    NSMutableArray<LCUpdaterTweakConflictDescriptor *> *candidates =
        [NSMutableArray array];
    for (LCUpdaterTweakItem *item in items) {
        [candidates addObject:LCUpdaterConflictDescriptorForItem(item)];
    }
    return LCUpdaterTweakConflictsForCandidates(candidates, all);
}

/// Enable Anyway / Cancel card listing the conflicts. Cancel
/// runs `onCancel` (switch revert / batch abort); nothing is
/// enabled unless the user confirms.
void LCUpdaterConfirmEnableDespiteConflicts(
    UIViewController *host,
    NSArray<LCUpdaterTweakConflict *> *conflicts,
    void (^proceed)(void), void (^onCancel)(void)) {
    BOOL anyBatchInternal = NO;
    for (LCUpdaterTweakConflict *c in conflicts) {
        if (!c.existingIsEnabled) { anyBatchInternal = YES; break; }
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
        anyBatchInternal ? LCLocalized(@"Enabling may conflict:")
        : LCLocalized(@"Enabling may conflict with already-enabled tweaks:")];
    for (LCUpdaterTweakConflict *conflict in conflicts) {
        if (lines.count > 8) {
            [lines addObject:@"…"];
            break;
        }
        BOOL dup = conflict.kind == LCUpdaterTweakConflictDuplicateName;
        [lines addObject:conflict.existingIsEnabled
            ? LCLocalizedFormat(dup ? @"%@: same name as enabled %@ (%@)"
                                    : @"%@: same update source as enabled %@ (%@)",
                  conflict.candidateName, conflict.existingName,
                  conflict.existingPath)
            : LCLocalizedFormat(dup ? @"%@: same name as %@ (%@), also being enabled"
                                    : @"%@: same update source as %@ (%@), also being enabled",
                  conflict.candidateName, conflict.existingName,
                  conflict.existingPath)];
    }
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Tweak Conflict")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *action) {
        if (onCancel) { onCancel(); }
    }]];
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Enable Anyway")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        if (proceed) { proceed(); }
    }]];
    LCUpdaterPresentResult(host, card);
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
/// Tweak/self-update cards: button only closes card, work continues.
@property (nonatomic, assign) BOOL cancelDismissesCardOnly;
/// Background: dismiss the card only; the download keeps
/// running and its completion still reaches confirm/alert
/// (plus a notification). Distinct from Pause/Cancel, which
/// abandon the install flow.
@property (nonatomic, copy) void (^onBackground)(void);
@property (nonatomic, assign, readonly) BOOL backgrounded;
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
    /// Container spun for the indeterminate arc; holds the
    /// progress arc and its leading-end dot so both rotate
    /// together around the ring centre.
    CALayer *_ringSpinLayer;
    /// Round dot centred on the arc end. The arc itself uses a
    /// butt cap (see viewDidLoad), so this dot is the only
    /// roundness and it can never shift the 12-o'clock start.
    CAShapeLayer *_ringEndDotLayer;
    CGFloat _ringFraction;
    /// Last ring bounds the layer paths were built for; layout
    /// passes with unchanged bounds must not rebuild them (see
    /// viewDidLayoutSubviews).
    CGRect _ringLayoutBounds;
    UILabel *_percentLabel;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    NSTimer *_timer;
    BOOL _userDismissed;
    BOOL _backgrounded;
    BOOL _finished;
    BOOL _indeterminate;
    /// NO until the first determinate value is on the ring: that
    /// first set must land exactly (arc from 12 o'clock to the
    /// value), never sweep in from the layer's default
    /// strokeEnd of 1 or from 0.
    BOOL _ringHasDeterminateValue;
    int64_t _manualReceived;
    double _manualSpeed; NSTimeInterval _manualSampleTime; int64_t _manualSampleBytes;
    int64_t _manualExpected;
    NSString *_manualStatus;
    UIButton *_pauseButton;
}
- (BOOL)userDismissed { return _userDismissed; }
- (BOOL)backgrounded { return _backgrounded; }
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
    // Butt cap on the progress arc: a round cap extends half
    // the line width before the path start, so the arc tail
    // poked counterclockwise past 12 o'clock and the ring
    // never read as starting at zero (still reported on
    // beta.6). The leading end gets its roundness from
    // _ringEndDotLayer. The track is a full circle, so its
    // round cap only fills the seam where the path ends meet
    // at the top — butt caps there can antialias into a
    // hairline notch at exactly 12 o'clock, and the cap disk
    // lies inside the track band, so it adds no bulge.
    _ringTrackLayer.lineCap = kCALineCapRound;
    [ring.layer addSublayer:_ringTrackLayer];
    _ringLayer = [CAShapeLayer layer];
    _ringLayer.fillColor = [UIColor clearColor].CGColor;
    _ringLayer.strokeColor = [UIColor systemBlueColor].CGColor;
    _ringLayer.lineWidth = 6;
    _ringLayer.lineCap = kCALineCapButt;
    // CAShapeLayer defaults strokeEnd to 1: setting 0 bare would
    // implicitly animate a full ring shrinking to nothing on
    // presentation. Land empty with actions disabled, and stay
    // hidden at 0 — a round cap at strokeEnd 0 still paints a
    // dot at the start point, so 0% would not read as empty.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ringLayer.strokeEnd = 0;
    _ringLayer.hidden = YES;
    [CATransaction commit];
    _ringEndDotLayer = [CAShapeLayer layer];
    _ringEndDotLayer.fillColor = [UIColor systemBlueColor].CGColor;
    _ringEndDotLayer.strokeColor = [UIColor clearColor].CGColor;
    _ringEndDotLayer.hidden = YES;
    _ringSpinLayer = [CALayer layer];
    [_ringSpinLayer addSublayer:_ringLayer];
    [_ringSpinLayer addSublayer:_ringEndDotLayer];
    [ring.layer addSublayer:_ringSpinLayer];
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
    cancelConfig.title = LCLocalized(self.cancelDismissesCardOnly ? @"Close" : @"Cancel");
    if (!self.cancelDismissesCardOnly) {
        cancelConfig.baseForegroundColor = [UIColor systemRedColor];
    }
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(self.cancelDismissesCardOnly ? @"Close" : @"Cancel Download");
    [cancel addTarget:self action:@selector(cancelTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc]
        initWithArrangedSubviews:@[pause, cancel]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 10;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [buttons.heightAnchor constraintEqualToConstant:44].active = YES;
    // App downloads only (not plugin self-update): send the
    // download to the background; progress stays in Downloads
    // and completion posts a notification.
    UIButton *background = [UIButton buttonWithType:UIButtonTypeSystem];
    background.hidden = !self.download;
    background.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *backgroundConfig =
        [UIButtonConfiguration grayButtonConfiguration];
    backgroundConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    backgroundConfig.background.cornerRadius = 12;
    backgroundConfig.title = LCLocalized(@"Download in Background");
    backgroundConfig.image =
        [UIImage systemImageNamed:@"arrow.down.circle"];
    backgroundConfig.imagePadding = 6;
    background.configuration = backgroundConfig;
    background.titleLabel.font = LCScaledFont(15, UIFontWeightSemibold);
    background.accessibilityLabel =
        LCLocalized(@"Download in Background");
    [background addTarget:self action:@selector(backgroundTapped)
        forControlEvents:UIControlEventTouchUpInside];
    [background.heightAnchor constraintEqualToConstant:44].active = YES;

    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[header, buttons, background]];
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
    CGPoint center = CGPointMake(CGRectGetMidX(ring.bounds),
                                 CGRectGetMidY(ring.bounds));
    UIBezierPath *path = [UIBezierPath
        bezierPathWithArcCenter:center
                         radius:radius
                     startAngle:LCUpdaterRingStartAngle
                       endAngle:LCUpdaterRingEndAngle(1)
                      clockwise:YES];
    // Path/frame changes are implicitly animated by default;
    // a layout pass must never morph the arc away from its
    // 12-o'clock start. The path starts at the policy start
    // angle (top) and sweeps clockwise a full turn; the butt
    // cap keeps the visible tail exactly at the top. Only
    // rebuild when the ring bounds actually changed: layout
    // passes also run on every detail-label update, and
    // re-setting the dot path with actions disabled would
    // snap the dot to its end point mid-animation while the
    // arc is still sweeping to meet it.
    if (!CGRectEqualToRect(ring.bounds, _ringLayoutBounds)) {
        _ringLayoutBounds = ring.bounds;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _ringTrackLayer.frame = ring.bounds;
        _ringTrackLayer.path = path.CGPath;
        _ringSpinLayer.frame = ring.bounds;
        _ringLayer.frame = _ringSpinLayer.bounds;
        _ringLayer.path = path.CGPath;
        _ringEndDotLayer.frame = _ringSpinLayer.bounds;
        [self updateRingEndDotWithCenter:center radius:radius];
        [CATransaction commit];
    }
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
/// Place the leading-end dot for _ringFraction. Caller wraps
/// in a CATransaction (disabled actions for layout/first value,
/// timed for progress updates so dot and arc move together).
- (void)updateRingEndDotWithCenter:(CGPoint)center radius:(CGFloat)radius {
    if (_ringFraction <= 0 || radius <= 0) {
        _ringEndDotLayer.hidden = YES;
        _ringEndDotLayer.path = nil;
        return;
    }
    CGPoint end = LCUpdaterRingEndPoint(center, radius, _ringFraction);
    CGFloat dotRadius = _ringLayer.lineWidth / 2.0;
    _ringEndDotLayer.hidden = NO;
    _ringEndDotLayer.path = [UIBezierPath
        bezierPathWithArcCenter:end
                         radius:dotRadius
                     startAngle:0
                       endAngle:2 * M_PI
                      clockwise:YES].CGPath;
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
    int64_t receivedBytes = download ? download.receivedBytes
                                     : _manualReceived;
    if (progress >= 0 && received.length && expected.length) {
        [parts addObject:[NSString stringWithFormat:@"%@ / %@", received, expected]];
    } else if (received.length && receivedBytes > 0) {
        // Indeterminate with nothing received yet (tweak
        // downloads have no byte counts): "0 bytes" is noise
        // next to the status text.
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
            [_ringSpinLayer removeAnimationForKey:@"spin"];
        }
        CGFloat value = (CGFloat)MIN(MAX(progress, 0), 1);
        BOOL firstValue = !_ringHasDeterminateValue;
        _ringHasDeterminateValue = YES;
        [CATransaction begin];
        if (firstValue || value <= 0 || _ringFraction <= 0) {
            // First value lands exactly (no sweep from full/0);
            // 0% is an empty ring immediately, round-cap dot
            // included in the hiding. Leaving 0 also snaps:
            // the dot was hidden with no path, so it cannot
            // animate in step with the arc and would sit
            // detached at the end point while the arc grows
            // to meet it.
            [CATransaction setDisableActions:YES];
        } else {
            [CATransaction setAnimationDuration:0.3];
            [CATransaction setAnimationTimingFunction:
                [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        }
        _ringLayer.hidden = value <= 0;
        _ringLayer.strokeEnd = value;
        _ringFraction = value;
        UIView *ring = _percentLabel.superview;
        CGFloat radius = (MIN(CGRectGetWidth(ring.bounds),
                              CGRectGetHeight(ring.bounds)) -
                          _ringLayer.lineWidth) / 2.0;
        [self updateRingEndDotWithCenter:
            CGPointMake(CGRectGetMidX(ring.bounds),
                        CGRectGetMidY(ring.bounds))
                                  radius:radius];
        [CATransaction commit];
        _percentLabel.text = [NSString stringWithFormat:@"%ld%%",
            (long)lround(progress * 100)];
        _percentLabel.superview.accessibilityValue = _percentLabel.text;
    } else {
        _percentLabel.text = @"…";
        _percentLabel.superview.accessibilityValue = received;
        if (!_indeterminate) {
            _indeterminate = YES;
            // The next determinate value is a fresh start again:
            // it must snap from the spinning arc, not sweep.
            _ringHasDeterminateValue = NO;
            // Quarter arc starting exactly at 12 o'clock, set
            // without implicit animation, then spun from 0.
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _ringLayer.hidden = NO;
            _ringLayer.strokeEnd = 0.25;
            _ringFraction = 0.25;
            UIView *ring = _percentLabel.superview;
            CGFloat radius = (MIN(CGRectGetWidth(ring.bounds),
                                  CGRectGetHeight(ring.bounds)) -
                              _ringLayer.lineWidth) / 2.0;
            [self updateRingEndDotWithCenter:
                CGPointMake(CGRectGetMidX(ring.bounds),
                            CGRectGetMidY(ring.bounds))
                                      radius:radius];
            [CATransaction commit];
            CABasicAnimation *spin =
                [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
            spin.fromValue = @0;
            spin.toValue = @(2 * M_PI);
            spin.duration = 1.0;
            spin.repeatCount = HUGE_VALF;
            [_ringSpinLayer addAnimation:spin forKey:@"spin"];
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
- (void)backgroundTapped {
    if (_backgrounded || _userDismissed) { return; }
    _backgrounded = YES;
    [_timer invalidate];
    _timer = nil;
    // Run onBackground synchronously, before the dismissal
    // animation: it flips the flow state to backgrounded, and a
    // completion/fallback landing during the animation must
    // already see it (no re-presented progress card, no lost
    // notification). As a dismiss completion it raced both.
    void (^block)(void) = self.onBackground;
    if (block) { block(); }
    [self dismissViewControllerAnimated:YES completion:nil];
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

/// Ring download card in manual/indeterminate mode for tweak
/// download/update/import work, which has no byte counts: the
/// quarter arc starts at 12 o'clock and spins (same ring as app
/// downloads and plugin self-update; Hui 2026-12-20: the tweak
/// path still showed the spinner waiting card). No pause /
/// background buttons; Cancel dismisses the card only and the
/// work's completion still reports, exactly like the waiting
/// card it replaces. Presentation, guard and dismissal stay
/// with LCUpdaterPresentWaitingAlert / LCUpdaterDismissWaitingAlert.
UIViewController *LCUpdaterMakeTweakDownloadCard(
    NSString *title, NSString *version, NSString *status) {
    LCUpdaterDownloadProgressViewController *card =
        [[LCUpdaterDownloadProgressViewController alloc] init];
    card.manualTitle = title;
    card.manualVersion = version;
    card.cancelDismissesCardOnly = YES;
    [card updateManualReceived:0 expected:0 status:status];
    return card;
}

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

void LCUpdaterDownloadThenInstallWithSourceIdentity(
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

/// Stable source identity of one version listing, in the same key
/// space as LCUpdaterTargetSourceKeyForSourceApp / source statuses
/// (canonical JSON source URL, or the GitHub repo key), so a tried
/// source can be excluded from fallback candidates.
static NSString *LCUpdaterFallbackSourceKeyForVersion(LCSourceVersion *version) {
    NSString *key = LCUpdaterNormalizedSourceKey(version.sourceKey);
    if (!key.length) {
        key = LCUpdaterCanonicalArchiveURLString(version.sourceURL);
    }
    // Candidates key by LCUpdaterTargetSourceKeyForSourceApp,
    // which alias-normalizes (http/https/www/proxy/raw-mirror
    // spellings are one source). The tried key must live in
    // that same space or fallback repeats the failed source.
    return LCUpdaterReleaseAliasNormalizedSourceKey(key) ?: @"";
}

/// Canonical download identity of one version listing: the URL the
/// download would actually fetch (policy-resolved), canonicalized
/// so mirror listings of the same file dedupe.
static NSString *LCUpdaterFallbackDownloadKeyForVersion(
    LCSourceVersion *version, LCUpdaterDownloadURLPolicyResult *policy) {
    NSURL *url = policy.resolvedURL ?: version.downloadURL;
    return LCUpdaterCanonicalArchiveURLString(url)
        ?: url.absoluteString ?: @"";
}

/// Asset identity for release-alias recording: the canonical
/// download URL only (credential/query text hashed by the
/// canonical form). Nil when the URL cannot be canonicalized —
/// alias recording then fails closed instead of persisting a
/// raw, possibly signed, URL.
static NSString *LCUpdaterAliasAssetKeyForVersion(
    LCSourceVersion *version, LCUpdaterDownloadURLPolicyResult *policy) {
    NSURL *url = policy.resolvedURL ?: version.downloadURL;
    return LCUpdaterCanonicalArchiveURLString(url);
}

/// Next fallback listing for a failed download, or nil. Candidates
/// come from the CURRENT snapshot's library at failure time (not
/// captured when the download started), so a source disabled, or
/// the app ignored, while the download ran is respected. The
/// library already contains enabled sources only; the live
/// disabled set is still checked per candidate, and the policy
/// (LCUpdaterFallbackPolicy) applies the locked/ignored/bound
/// rules. Source-load failure needs no work here: a source that
/// failed to load simply contributes no (or cached) apps to the
/// library, and aggregate matching/badge already use whichever
/// other enabled source lists the app.
static LCUpdaterFallbackCandidate *LCUpdaterNextFallbackCandidate(
    NSString *bundleIdentifier, NSString *version, NSString *buildVersion,
    NSSet<NSString *> *triedSourceKeys, NSSet<NSString *> *triedDownloadKeys,
    NSUInteger fallbacksAlreadyUsed) {
    if (!LCUpdaterFallbackSourceEnabled()) {
        return nil;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    LCUpdaterSnapshot *snapshot = service.latestSnapshot;
    if (!snapshot) {
        return nil;
    }
    NSMutableSet<NSString *> *disabledKeys = [NSMutableSet set];
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        if (![service isSourceEnabled:status]) {
            NSString *key = LCUpdaterReleaseAliasNormalizedSourceKey(
                LCUpdaterSourceKeyForStatus(status));
            if (key.length) { [disabledKeys addObject:key]; }
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        if (![service isSourceEnabled:status]) {
            NSString *key = LCUpdaterReleaseAliasNormalizedSourceKey(
                LCUpdaterSourceKeyForStatus(status));
            if (key.length) { [disabledKeys addObject:key]; }
        }
    }
    NSString *targetBundle =
        LCTrimmedBundleIdentifier(bundleIdentifier).lowercaseString;
    NSMutableArray<LCUpdaterFallbackCandidate *> *entries =
        [NSMutableArray array];
    for (LCSourceApp *app in snapshot.library) {
        // Pre-filter by bundle ID so download-policy evaluation
        // only runs for listings of this app; the policy re-checks
        // every rule, this is purely to keep it cheap.
        if (!targetBundle.length ||
            ![LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString
                isEqualToString:targetBundle]) {
            continue;
        }
        NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(app);
        for (LCSourceVersion *candidate in app.versions ?: @[]) {
            LCUpdaterDownloadURLPolicyResult *policy = candidate.downloadURL
                ? LCUpdaterEvaluateArchiveDownloadURL(candidate.downloadURL,
                                                      candidate.sourceURL,
                                                      candidate.isGitHub)
                : nil;
            LCUpdaterFallbackCandidate *entry =
                [[LCUpdaterFallbackCandidate alloc] init];
            entry.bundleIdentifier = app.bundleIdentifier ?: @"";
            entry.version = candidate.version ?: @"";
            entry.buildVersion = candidate.buildVersion;
            entry.sourceKey = sourceKey.length ? sourceKey
                : LCUpdaterFallbackSourceKeyForVersion(candidate);
            entry.downloadKey =
                LCUpdaterFallbackDownloadKeyForVersion(candidate, policy);
            entry.sourceEnabled =
                ![disabledKeys containsObject:entry.sourceKey];
            entry.locked = app.locked;
            entry.downloadAllowed = policy.allowed;
            entry.hasSHA256 = candidate.assetSHA256.length > 0;
            entry.originalVersion = candidate;
            entry.sourceName = app.sourceName ?: candidate.sourceName;
            [entries addObject:entry];
        }
    }
    BOOL ignored =
        [service ignoredEntryForBundleIdentifier:bundleIdentifier] != nil;
    return LCUpdaterFallbackCandidates(entries, bundleIdentifier, version,
                                       buildVersion, triedSourceKeys,
                                       triedDownloadKeys, YES, ignored,
                                       fallbacksAlreadyUsed).firstObject;
}

/// State of one download-then-install flow across its attempts:
/// the original request, the listing currently being tried, and
/// the fallback bookkeeping (tried sources/downloads, attempts
/// used). The in-flight guard is registered once for the whole
/// flow and released only at a terminal outcome, so a fallback
/// attempt never looks like a duplicate tap and a duplicate tap
/// during fallback is still ignored.
@interface LCUpdaterDownloadFallbackState : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *fromVersion;
@property (nonatomic, copy) NSString *confirmTitle;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, strong, nullable) UIImage *iconImage;
@property (nonatomic, assign) BOOL requiresConfirmation;
/// Clean version/build the user asked for; fallback candidates
/// must match these, however many attempts have run.
@property (nonatomic, copy, nullable) NSString *originalVersion;
@property (nonatomic, copy, nullable) NSString *originalBuildVersion;
/// Listing currently being tried (the original, then each
/// fallback candidate), with its display version and source
/// identity for the confirm sheet.
@property (nonatomic, strong, nullable) LCSourceVersion *attemptVersion;
@property (nonatomic, copy, nullable) NSString *attemptToVersion;
@property (nonatomic, strong, nullable)
    LCUpdaterSourceDisplayIdentity *attemptIdentity;
@property (nonatomic, assign) NSUInteger fallbacksUsed;
@property (nonatomic, strong) NSMutableSet<NSString *> *triedSourceKeys;
@property (nonatomic, strong) NSMutableSet<NSString *> *triedDownloadKeys;
@property (nonatomic, copy) NSString *flowKey;
@property (nonatomic, copy) NSString *flowToken;
@property (nonatomic, assign) BOOL flowEnded;
/// User sent the download to the background: no progress card
/// for later fallback attempts, completion/failure notify.
@property (nonatomic, assign) BOOL backgrounded;
/// Pre-update backup prepared before the first attempt downloads
/// (so the download's commit prune cannot delete it), held across
/// fallback attempts, released if the flow ends before handoff,
/// and handed to reconciliation once the install is confirmed.
/// backupStatus is nil when this install replaces nothing
/// (fresh install / reinstall).
@property (nonatomic, copy, nullable) NSString *backupPath;
@property (nonatomic, copy, nullable) NSString *backupDesignation;
@property (nonatomic, copy, nullable) NSString *fromBuildVersion;
@property (nonatomic, copy, nullable) NSString *backupStatus;
@property (nonatomic, assign) BOOL backupStatusWarning;
@property (nonatomic, assign) BOOL backupHandedOff;
/// Designation held only until the downloaded IPA's actual
/// identity is known (declared version equalled installed):
/// it protects the installed copy from commit pruning, but
/// does not make identity strict or claim a backup status
/// unless the actual IPA replaces the installed version.
@property (nonatomic, assign) BOOL backupSpeculative;
/// Downloading an older version than installed (rollback by
/// download): identity checks are strict, like archived
/// rollback, even when no backup archive exists.
@property (nonatomic, assign) BOOL isRollbackDownload;
/// Background task held across lookup/download/verify/identity.
@property (nonatomic, assign) BOOL backgroundWorkHeld;
@end

@implementation LCUpdaterDownloadFallbackState
@end

static void LCUpdaterDownloadThenInstallAttempt(
    UIViewController *host, LCUpdaterDownloadFallbackState *state);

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
    if (!host) {
        return;
    }
    LCUpdaterDownloadFallbackState *state =
        [[LCUpdaterDownloadFallbackState alloc] init];
    state.appName = appName;
    state.fromVersion = fromVersion;
    state.confirmTitle = confirmTitle;
    state.bundleIdentifier = bundleIdentifier;
    state.iconURL = iconURL;
    state.iconImage = iconImage;
    state.requiresConfirmation = requiresConfirmation;
    state.originalVersion = version.version;
    state.originalBuildVersion = version.buildVersion;
    state.attemptVersion = version;
    state.attemptToVersion = toVersion;
    state.attemptIdentity = sourceIdentity;
    state.triedSourceKeys = [NSMutableSet set];
    state.triedDownloadKeys = [NSMutableSet set];
    // Re-entry guard BEFORE the async archive lookup: a second tap
    // while the first flow is looking up / downloading / verifying
    // (including its fallback attempts) is ignored instead of
    // stacking a duplicate progress card (cancelling the top card
    // used to strand the one beneath). Keyed by bundle + version,
    // not by source/URL: the same app version tapped from another
    // source mid-flow is the same install, however it would fetch.
    state.flowKey = [NSString stringWithFormat:@"%@\n%@",
        LCTrimmedBundleIdentifier(bundleIdentifier).lowercaseString ?: @"",
        version.version ?: toVersion ?: @""];
    state.flowToken = [NSUUID UUID].UUIDString;
    NSMutableDictionary<NSString *, NSString *> *inFlight =
        LCUpdaterDownloadInstallInFlight();
    if (inFlight[state.flowKey]) {
        LCUpdaterLog(@"Download install already in flight, ignoring "
                     @"duplicate: %@ %@", appName ?: @"", toVersion ?: @"");
        return;
    }
    inFlight[state.flowKey] = state.flowToken;
    // Keep the current version for rollback before anything
    // downloads: designate its archived copy (when Downloads has
    // one) as the protected pre-update backup. No exact copy means
    // no backup — the confirm sheet says so honestly.
    for (LCInstalledApp *installed in
         [LCUpdaterService sharedService].latestSnapshot.installedApps
             ?: @[]) {
        if ([installed.bundleIdentifier
                caseInsensitiveCompare:bundleIdentifier ?: @""] ==
            NSOrderedSame) {
            state.fromBuildVersion = installed.buildVersion;
            break;
        }
    }
    state.isRollbackDownload =
        LCUpdaterArchiveVersionBuildIsRollback(
            version.version, version.buildVersion,
            fromVersion, state.fromBuildVersion);
    if (LCUpdaterInstallReplacesInstalledVersionBuild(
            fromVersion, state.fromBuildVersion,
            version.version, version.buildVersion)) {
        BOOL backupProtected = NO;
        NSString *backupDesignation = nil;
        LCUpdaterArchivedIPA *backup =
            [[LCUpdaterAppDownloadManager sharedManager]
                preparePreUpdateBackupForBundleIdentifier:bundleIdentifier
                                           currentVersion:fromVersion
                                             currentBuild:state.fromBuildVersion
                                            targetVersion:version.version
                                              targetBuild:version.buildVersion
                                            excludingPath:nil
                                             outProtected:&backupProtected
                                         outDesignation:&backupDesignation];
        state.backupPath = backupProtected ? backup.filePath : nil;
        state.backupDesignation =
            backupProtected ? backupDesignation : nil;
        BOOL warning = NO;
        state.backupStatus = LCUpdaterBackupStatusText(
            backup, backupProtected, fromVersion, &warning);
        state.backupStatusWarning = warning;
    }
    LCUpdaterDownloadThenInstallAttempt(host, state);
}

/// Release a flow's prepared backup when the install never reaches
/// the handoff. After handoff, reconciliation owns the protection
/// until the install is confirmed successful.
static void LCUpdaterReleaseFlowBackup(
    LCUpdaterDownloadFallbackState *state) {
    if (!state.backupPath.length || state.backupHandedOff) {
        return;
    }
    [[LCUpdaterAppDownloadManager sharedManager]
        releasePreUpdateBackupAtPath:state.backupPath
                         designation:state.backupDesignation];
    state.backupPath = nil;
    state.backupDesignation = nil;
    state.backupSpeculative = NO;
}

/// The backup was prepared before the download; if it was deleted
/// or superseded meanwhile, the confirm sheet must not still claim
/// it is kept. Re-check the flag right before presenting.
static void LCUpdaterRefreshFlowBackupStatus(
    LCUpdaterDownloadFallbackState *state) {
    if (!state.backupPath.length) {
        return;
    }
    for (LCUpdaterArchivedIPA *item in
         [[LCUpdaterAppDownloadManager sharedManager] archivedIPAs]) {
        if (item.preUpdateBackup &&
            [item.filePath isEqualToString:state.backupPath]) {
            return;
        }
    }
    state.backupPath = nil;
    state.backupDesignation = nil;
    BOOL warning = NO;
    state.backupStatus = LCUpdaterBackupStatusText(
        nil, NO, state.fromVersion, &warning);
    state.backupStatusWarning = warning;
}

/// Post-download backup designation (#32): the declared tag
/// may equal the installed version while the IPA's actual
/// internal version replaces it (older = rollback, newer =
/// update). Once the actual identity is known, keep the
/// speculative designation as the real backup (strict from
/// here, status shown), designate the installed copy now if
/// none is held, or release the speculative hold when the
/// actual IPA does not replace the installed copy (same
/// version, different bundle, unreadable) so ordinary
/// warn-and-allow identity rules are unchanged.
static void LCUpdaterApplyPostDownloadBackup(
    LCUpdaterDownloadFallbackState *state,
    LCUpdaterIPAInfo *info, NSString *bundleIdentifier,
    NSString *excludingPath) {
    BOOL sameBundle = info.bundleIdentifier.length &&
        bundleIdentifier.length &&
        [info.bundleIdentifier
            caseInsensitiveCompare:bundleIdentifier] ==
            NSOrderedSame;
    BOOL actualReplaces = sameBundle &&
        LCUpdaterInstallReplacesInstalledVersionBuild(
            state.fromVersion, state.fromBuildVersion,
            info.version, info.buildVersion);
    if (actualReplaces &&
        LCUpdaterArchiveVersionBuildIsRollback(
            info.version, info.buildVersion,
            state.fromVersion, state.fromBuildVersion)) {
        state.isRollbackDownload = YES;
    }
    LCUpdaterPostDownloadBackupAction action =
        LCUpdaterPostDownloadBackupActionFor(
            state.fromVersion.length > 0, actualReplaces,
            state.backupPath.length > 0, state.backupSpeculative);
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    switch (action) {
        case LCUpdaterPostDownloadBackupKeepSpeculative: {
            state.backupSpeculative = NO;
            LCUpdaterArchivedIPA *backup = nil;
            for (LCUpdaterArchivedIPA *item in
                 [manager archivedIPAs]) {
                if (item.preUpdateBackup &&
                    [item.filePath
                        isEqualToString:state.backupPath]) {
                    backup = item;
                    break;
                }
            }
            if (!backup) {
                state.backupPath = nil;
                state.backupDesignation = nil;
            }
            BOOL warning = NO;
            state.backupStatus = LCUpdaterBackupStatusText(
                backup, backup != nil, state.fromVersion,
                &warning);
            state.backupStatusWarning = warning;
            break;
        }
        case LCUpdaterPostDownloadBackupReleaseSpeculative:
            LCUpdaterReleaseFlowBackup(state);
            state.backupStatus = nil;
            state.backupStatusWarning = NO;
            break;
        case LCUpdaterPostDownloadBackupPrepare: {
            BOOL backupProtected = NO;
            NSString *backupDesignation = nil;
            LCUpdaterArchivedIPA *backup = [manager
                preparePreUpdateBackupForBundleIdentifier:
                    bundleIdentifier
                                           currentVersion:
                                               state.fromVersion
                                             currentBuild:
                                                 state.fromBuildVersion
                                            targetVersion:info.version
                                              targetBuild:
                                                  info.buildVersion
                                            excludingPath:excludingPath
                                             outProtected:
                                                 &backupProtected
                                         outDesignation:
                                             &backupDesignation];
            state.backupPath =
                backupProtected ? backup.filePath : nil;
            state.backupDesignation =
                backupProtected ? backupDesignation : nil;
            state.backupSpeculative = NO;
            BOOL warning = NO;
            state.backupStatus = LCUpdaterBackupStatusText(
                backup, backupProtected, state.fromVersion,
                &warning);
            state.backupStatusWarning = warning;
            break;
        }
        case LCUpdaterPostDownloadBackupNone:
        default:
            break;
    }
}

/// Current installed app for a bundle, re-scanned from disk
/// (not the possibly stale snapshot): a background outcome can
/// present up to 24h after the flow captured its from-version.
static LCInstalledApp *LCUpdaterCurrentInstalledApp(
    NSString *bundleIdentifier) {
    if (!bundleIdentifier.length) {
        return nil;
    }
    for (LCInstalledApp *installed in
         [[LCUpdaterService sharedService] scanInstalledApps]) {
        if ([installed.bundleIdentifier
                caseInsensitiveCompare:bundleIdentifier] ==
            NSOrderedSame) {
            return installed;
        }
    }
    return nil;
}
static NSString *LCUpdaterCurrentInstalledVersion(
    LCInstalledApp *installed) {
    NSString *version = installed.version;
    return version.length &&
            ![version isEqualToString:@"Unknown"]
        ? version : nil;
}

/// Re-judge a flow against the CURRENT installed version/build
/// at confirm presentation (#32): the captured from-version
/// may be up to 24h stale (background outcome), and the
/// direction-crossing strict check, rollback judgement and
/// backup relevance must use what is installed now. Unchanged
/// installed state keeps the existing backup handling; a
/// changed one releases the now-irrelevant backup, prepares a
/// fresh one for the current version when the actual IPA
/// replaces it, and recomputes rollback/strict inputs.
static void LCUpdaterRefreshFlowInstalledState(
    LCUpdaterDownloadFallbackState *state,
    NSString *bundleIdentifier,
    NSString *actualVersion, NSString *actualBuild,
    NSString *excludingPath) {
    if (!bundleIdentifier.length) {
        LCUpdaterRefreshFlowBackupStatus(state);
        return;
    }
    LCInstalledApp *installed =
        LCUpdaterCurrentInstalledApp(bundleIdentifier);
    NSString *currentVersion =
        LCUpdaterCurrentInstalledVersion(installed);
    if (installed && !currentVersion.length) {
        // Installed but version unreadable: cannot re-judge,
        // keep the captured facts rather than treating the
        // app as uninstalled and dropping strictness/backup.
        LCUpdaterRefreshFlowBackupStatus(state);
        return;
    }
    NSString *currentBuild = installed.buildVersion.length
        ? installed.buildVersion : nil;
    BOOL sameVersion =
        (currentVersion == state.fromVersion) ||
        [currentVersion isEqualToString:state.fromVersion ?: @""];
    BOOL sameBuild =
        (currentBuild == state.fromBuildVersion) ||
        [currentBuild isEqualToString:
            state.fromBuildVersion ?: @""];
    if (sameVersion && sameBuild) {
        LCUpdaterRefreshFlowBackupStatus(state);
        return;
    }
    LCUpdaterLog(@"Installed version changed before confirm "
                 @"(%@ %@ -> %@ %@); re-judging direction/backup",
                 bundleIdentifier,
                 state.fromVersion ?: @"none",
                 currentVersion ?: @"none",
                 currentBuild ?: @"");
    if (state.backupPath.length && !state.backupHandedOff) {
        LCUpdaterReleaseFlowBackup(state);
    }
    state.fromVersion = currentVersion;
    state.fromBuildVersion = currentBuild;
    state.backupPath = nil;
    state.backupDesignation = nil;
    state.backupSpeculative = NO;
    state.backupStatus = nil;
    state.backupStatusWarning = NO;
    NSString *targetVersion = actualVersion.length
        ? actualVersion : state.originalVersion;
    NSString *targetBuild = actualVersion.length
        ? actualBuild : state.originalBuildVersion;
    state.isRollbackDownload = currentVersion.length &&
        targetVersion.length &&
        LCUpdaterArchiveVersionBuildIsRollback(
            targetVersion, targetBuild,
            currentVersion, currentBuild);
    if (currentVersion.length && targetVersion.length &&
        LCUpdaterInstallReplacesInstalledVersionBuild(
            currentVersion, currentBuild,
            targetVersion, targetBuild)) {
        BOOL backupProtected = NO;
        NSString *backupDesignation = nil;
        LCUpdaterArchivedIPA *backup =
            [[LCUpdaterAppDownloadManager sharedManager]
                preparePreUpdateBackupForBundleIdentifier:
                    bundleIdentifier
                                           currentVersion:
                                               currentVersion
                                             currentBuild:
                                                 currentBuild
                                            targetVersion:
                                                targetVersion
                                              targetBuild:
                                                  targetBuild
                                            excludingPath:
                                                excludingPath
                                             outProtected:
                                                 &backupProtected
                                         outDesignation:
                                             &backupDesignation];
        state.backupPath =
            backupProtected ? backup.filePath : nil;
        state.backupDesignation =
            backupProtected ? backupDesignation : nil;
        BOOL warning = NO;
        state.backupStatus = LCUpdaterBackupStatusText(
            backup, backupProtected, currentVersion, &warning);
        state.backupStatusWarning = warning;
    }
}

/// Pending background-download outcomes, keyed by notification
/// identifier: [presentBlock, discardBlock, token, createdAt].
/// A backgrounded download's confirm/error card presents only on
/// notification tap (Hui 2026-12-20), fresh against the current
/// host. Records also persist (defaults, not config backup) so a
/// tap after process death reconstructs the outcome from the
/// archive instead of doing nothing. Pending expires after
/// LCUpdaterPendingDownloadOutcomeLifetime: a dismissed
/// notification must not leak backup protection or pop stale.
static NSString * const kPendingDownloadOutcomesKey =
    @"LCAppUpdaterPendingDownloadOutcomes";

static NSMutableDictionary<NSString *, NSDictionary *> *
LCUpdaterPersistedPendingOutcomes(void) {
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kPendingDownloadOutcomesKey];
    return stored ? [stored mutableCopy] : [NSMutableDictionary dictionary];
}
static void LCUpdaterSavePersistedPendingOutcomes(
    NSDictionary *records) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (records.count) {
        [defaults setObject:records forKey:kPendingDownloadOutcomesKey];
    } else {
        [defaults removeObjectForKey:kPendingDownloadOutcomesKey];
    }
    [defaults synchronize];
}
static void LCUpdaterReleasePersistedBackup(NSDictionary *record) {
    NSString *backupPath = record[@"backupPath"];
    if ([backupPath isKindOfClass:[NSString class]] &&
        backupPath.length) {
        [[LCUpdaterAppDownloadManager sharedManager]
            releasePreUpdateBackupAtPath:backupPath
                             designation:record[@"backupDesignation"]];
    }
}
static NSMutableDictionary<NSString *, NSArray *> *
LCUpdaterPendingDownloadOutcomes(void);
/// A discarded/expired pending outcome ends its archive's
/// prune exemption: reconcile now (decision-gated prune at
/// keep 0, timer re-armed for any remaining exemption)
/// instead of stranding the archive until the next
/// foreground. Queued after the discard's backup release, so
/// the release lands first on the manager queue.
static void LCUpdaterReconcileAfterPendingDiscard(void) {
    [[LCUpdaterAppDownloadManager sharedManager]
        reconcileInstallHandoffs];
}
static void LCUpdaterSweepExpiredPendingOutcomes(void) {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSMutableDictionary *pending = LCUpdaterPendingDownloadOutcomes();
    BOOL discarded = NO;
    for (NSString *identifier in [pending.allKeys copy]) {
        NSArray *entry = pending[identifier];
        NSTimeInterval created = entry.count > 3
            ? [entry[3] doubleValue] : 0;
        if (LCUpdaterPendingDownloadOutcomeExpired(created, now)) {
            [pending removeObjectForKey:identifier];
            discarded = YES;
            void (^discard)(void) = entry.count > 1 ? entry[1] : nil;
            if (discard) { discard(); }
        }
    }
    NSMutableDictionary *records = LCUpdaterPersistedPendingOutcomes();
    BOOL changed = NO;
    for (NSString *identifier in [records.allKeys copy]) {
        NSDictionary *record = records[identifier];
        if (pending[identifier]) { continue; }
        if (LCUpdaterPendingDownloadOutcomeExpired(
                [record[@"createdAt"] doubleValue], now)) {
            [records removeObjectForKey:identifier];
            changed = YES;
            discarded = YES;
            LCUpdaterReleasePersistedBackup(record);
        }
    }
    if (changed) { LCUpdaterSavePersistedPendingOutcomes(records); }
    if (discarded) { LCUpdaterReconcileAfterPendingDiscard(); }
}
/// Reconstruct an outcome after process death from its record.
static void LCUpdaterPresentPersistedPendingOutcome(
    NSDictionary *record) {
    NSString *appName = record[@"appName"];
    // Display version (absoluteVersion/asset suffix) for the
    // card only; the handoff's declared version is the true
    // source-declared one persisted in the record. Legacy
    // records without it hand off with no declared version
    // (alias recording fails closed) instead of recording the
    // display string as declared.
    NSString *version = record[@"version"];
    NSString *declaredVersion =
        LCUpdaterPendingOutcomeDeclaredVersion(record);
    NSString *bundleIdentifier = record[@"bundleIdentifier"];
    NSString *archivePath = record[@"archivePath"];
    BOOL success = [record[@"success"] boolValue];
    UIViewController *host = LCUpdaterHostTopViewController();
    if (success && [archivePath isKindOfClass:[NSString class]] &&
        [[NSFileManager defaultManager] fileExistsAtPath:archivePath]) {
        // Reconstructed confirm: declared version/build (not
        // the display string) for the mismatch verdict, and
        // backup/rollback strictness re-judged against the
        // CURRENT installed version/build (#32) — the record
        // may be up to 24h old, so its persisted from-version
        // must not drive the direction-crossing strict check
        // or claim a backup of a version no longer installed.
        // Process death must not downgrade a strict install
        // to warn-and-allow either: with no actual identity
        // to re-judge from, persisted strictness stands.
        NSString *fromVersion =
            LCUpdaterPendingOutcomeFromVersion(record);
        NSString *fromBuild =
            LCUpdaterPendingOutcomeFromBuild(record);
        BOOL strictIdentity =
            LCUpdaterPendingOutcomeStrictIdentity(record);
        NSDictionary *archiveEntry =
            [[LCUpdaterAppDownloadManager sharedManager]
                archiveIndexEntryForFileName:
                    archivePath.lastPathComponent];
        NSString *actualVersion =
            LCUpdaterPendingOutcomeActualVersion(record) ?:
                LCSafeString(archiveEntry[@"actualVersion"]);
        NSString *actualBuild =
            LCUpdaterPendingOutcomeActualVersion(record)
                ? LCUpdaterPendingOutcomeActualBuild(record)
                : LCSafeString(archiveEntry[@"actualBuild"]);
        // Legacy records lacking alias facts fill from the
        // archive index instead of failing alias recording
        // forever. Display version is never declared version.
        if (!declaredVersion.length) {
            declaredVersion =
                LCSafeString(archiveEntry[@"declaredVersion"]);
        }
        NSString *declaredBuild =
            LCUpdaterPendingOutcomeDeclaredBuild(record) ?:
                LCSafeString(archiveEntry[@"declaredBuild"]);
        NSString *sourceKey =
            LCUpdaterPendingOutcomeSourceKey(record);
        if (!sourceKey.length) {
            sourceKey = LCSafeString(archiveEntry[@"sourceKey"]);
        }
        if (!sourceKey.length) {
            sourceKey = LCUpdaterSourceKeyFromCanonicalSourceURL(
                LCSafeString(archiveEntry[@"canonicalSourceURL"]));
        }
        NSString *assetKey =
            LCUpdaterPendingOutcomeAssetKey(record);
        if (!assetKey.length) {
            assetKey = LCSafeString(archiveEntry[@"assetKey"]);
        }
        if (!assetKey.length) {
            assetKey = LCSafeString(
                archiveEntry[@"canonicalDownloadURL"]);
        }
        BOOL installedKnown = NO;
        if ([bundleIdentifier isKindOfClass:[NSString class]] &&
            bundleIdentifier.length) {
            LCInstalledApp *installed =
                LCUpdaterCurrentInstalledApp(bundleIdentifier);
            NSString *currentVersion =
                LCUpdaterCurrentInstalledVersion(installed);
            if (!installed) {
                fromVersion = nil;
                fromBuild = nil;
                installedKnown = YES;
            } else if (currentVersion.length) {
                fromVersion = currentVersion;
                fromBuild = installed.buildVersion.length
                    ? installed.buildVersion : nil;
                installedKnown = YES;
            }
        }
        BOOL actualReplaces = installedKnown &&
            fromVersion.length && actualVersion.length &&
            LCUpdaterInstallReplacesInstalledVersionBuild(
                fromVersion, fromBuild,
                actualVersion, actualBuild);
        NSString *backupStatus = nil;
        BOOL backupWarning = NO;
        NSString *recordBackupPath = record[@"backupPath"];
        NSString *effectiveBackupPath = nil;
        NSString *effectiveBackupDesignation = nil;
        LCUpdaterArchivedIPA *backup = nil;
        if ([recordBackupPath isKindOfClass:[NSString class]] &&
            recordBackupPath.length) {
            // Same honesty rule as the in-memory confirm: only
            // claim the backup while its flag still stands —
            // and only while it still copies the version
            // installed now.
            for (LCUpdaterArchivedIPA *item in
                 [[LCUpdaterAppDownloadManager sharedManager]
                     archivedIPAs]) {
                if (item.preUpdateBackup &&
                    [item.filePath
                        isEqualToString:recordBackupPath]) {
                    backup = item;
                    break;
                }
            }
            NSString *backupVersion = backup.actualVersion.length
                ? backup.actualVersion : backup.version;
            NSString *backupBuild = backup.actualVersion.length
                ? backup.actualBuild : backup.buildVersion;
            BOOL backupMatchesCurrent = backup &&
                fromVersion.length &&
                [backupVersion caseInsensitiveCompare:
                    fromVersion] == NSOrderedSame &&
                (!fromBuild.length || !backupBuild.length ||
                 [backupBuild isEqualToString:fromBuild]);
            if ((backupMatchesCurrent && actualReplaces) ||
                (backup && !installedKnown)) {
                // !installedKnown: current version unreadable,
                // keep the recorded backup claim as before.
                effectiveBackupPath = recordBackupPath;
                effectiveBackupDesignation =
                    record[@"backupDesignation"];
                backupStatus = LCUpdaterBackupStatusText(
                    backup, YES, fromVersion, &backupWarning);
            } else if (backup) {
                // Designated for a version no longer
                // installed (or no longer replaced): release
                // it instead of handing off a stale link.
                LCUpdaterReleasePersistedBackup(record);
                backup = nil;
            }
        }
        if (!effectiveBackupPath.length && actualReplaces) {
            // No relevant backup held: designate the current
            // installed copy now if Downloads has one, and
            // say so honestly when it does not.
            BOOL backupProtected = NO;
            NSString *designation = nil;
            LCUpdaterArchivedIPA *prepared =
                [[LCUpdaterAppDownloadManager sharedManager]
                    preparePreUpdateBackupForBundleIdentifier:
                        bundleIdentifier
                                               currentVersion:
                                                   fromVersion
                                                 currentBuild:
                                                     fromBuild
                                                targetVersion:
                                                    actualVersion
                                                  targetBuild:
                                                      actualBuild
                                                excludingPath:
                                                    archivePath
                                                 outProtected:
                                                     &backupProtected
                                             outDesignation:
                                                 &designation];
            if (backupProtected && prepared.filePath.length) {
                effectiveBackupPath = prepared.filePath;
                effectiveBackupDesignation = designation;
            }
            backupStatus = LCUpdaterBackupStatusText(
                prepared, backupProtected, fromVersion,
                &backupWarning);
        }
        if (installedKnown && actualVersion.length) {
            strictIdentity = fromVersion.length &&
                (LCUpdaterArchiveVersionBuildIsRollback(
                     actualVersion, actualBuild,
                     fromVersion, fromBuild) ||
                 effectiveBackupPath.length > 0);
        }
        // Badge poll waits for the IPA's actual version, not
        // the declared tag/display string (#32).
        NSString *pollVersion = nil;
        NSString *pollBuild = nil;
        LCUpdaterBadgePollTargetIdentity(
            actualVersion, actualBuild,
            declaredVersion.length ? declaredVersion : version,
            declaredBuild,
            &pollVersion, &pollBuild);
        LCUpdaterConfirmInstallQueued(host, YES, appName,
            fromVersion,
            version, nil, nil,
            LCLocalized(@"Install"), nil, nil, archivePath,
            bundleIdentifier, backupStatus, backupWarning,
            declaredVersion.length ? declaredVersion : version,
            declaredBuild, nil,
            strictIdentity,
            fromBuild, nil,
            ^(NSString *actualBundleIdentifier) {
                NSString *handoffBundle =
                    actualBundleIdentifier.length
                        ? actualBundleIdentifier : bundleIdentifier;
                [[LCUpdaterAppDownloadManager sharedManager]
                    beginInstallHandoffForPath:archivePath
                              bundleIdentifier:handoffBundle
                                 targetVersion:declaredVersion
                                   targetBuild:declaredBuild
                                     sourceKey:sourceKey
                                      assetKey:assetKey
                                    backupPath:effectiveBackupPath
                             backupDesignation:
                                 effectiveBackupDesignation];
                LCDismissAndInstall(
                    LCUpdaterHostTopViewController() ?: host,
                    [NSURL fileURLWithPath:archivePath],
                    handoffBundle, pollVersion, pollBuild);
            }, ^{
                if (effectiveBackupPath.length) {
                    [[LCUpdaterAppDownloadManager sharedManager]
                        releasePreUpdateBackupAtPath:
                            effectiveBackupPath
                                         designation:
                            effectiveBackupDesignation];
                } else {
                    LCUpdaterReleasePersistedBackup(record);
                }
            });
        return;
    }
    NSString *message = record[@"message"];
    if (![message isKindOfClass:[NSString class]] ||
        !message.length) {
        message = success
            ? LCLocalized(@"The downloaded file is no longer available. It may have been cleaned up in Settings > Download Manager.")
            : LCLocalized(@"Download Failed");
    }
    LCUpdaterReleasePersistedBackup(record);
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:success
            ? LCLocalized(@"Download Failed")
            : LCLocalizedFormat(@"%@ Download Failed",
                                appName ?: @"")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"OK")
                  style:UIAlertActionStyleDefault handler:nil]];
    LCUpdaterPresentResult(host, card);
}
static NSMutableDictionary<NSString *, NSArray *> *
LCUpdaterPendingDownloadOutcomes(void) {
    static NSMutableDictionary<NSString *, NSArray *> *pending;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pending = [NSMutableDictionary dictionary];
        LCUpdaterSetDownloadNotificationTapHandler(
            ^(NSString *identifier, NSString *token) {
            LCUpdaterSweepExpiredPendingOutcomes();
            NSArray *entry =
                LCUpdaterPendingDownloadOutcomes()[identifier];
            NSMutableDictionary *records =
                LCUpdaterPersistedPendingOutcomes();
            NSDictionary *record = records[identifier];
            // Stale notification (superseded outcome): token
            // mismatch must not present the newer confirm.
            NSString *entryToken = entry.count > 2 ? entry[2] : nil;
            NSString *recordToken = record[@"token"];
            if (token.length &&
                ((entryToken.length &&
                  ![entryToken isEqualToString:token]) ||
                 (!entry && recordToken.length &&
                  ![recordToken isEqualToString:token]))) {
                LCUpdaterLog(@"Stale download notification tap: %@",
                             identifier);
                return;
            }
            // Pin before deleting the pending record: between
            // record removal and the confirm card's own pin, a
            // keep-0 prune could delete the IPA. The transfer
            // pin is released after present() returns — by then
            // the confirm has taken its own pin synchronously.
            NSString *tapArchivePath =
                [record[@"archivePath"] isKindOfClass:[NSString class]]
                    ? record[@"archivePath"] : nil;
            if (tapArchivePath.length) {
                [[LCUpdaterAppDownloadManager sharedManager]
                    beginConfirmPresentingForArchiveAtPath:
                        tapArchivePath];
            }
            if (record) {
                [records removeObjectForKey:identifier];
                LCUpdaterSavePersistedPendingOutcomes(records);
            }
            if (entry) {
                [LCUpdaterPendingDownloadOutcomes()
                    removeObjectForKey:identifier];
                void (^present)(void) = entry[0];
                if (present) { present(); }
                if (tapArchivePath.length) {
                    [[LCUpdaterAppDownloadManager sharedManager]
                        endConfirmPresentingForArchiveAtPath:
                            tapArchivePath];
                }
                return;
            }
            if (record &&
                !LCUpdaterPendingDownloadOutcomeExpired(
                    [record[@"createdAt"] doubleValue],
                    [NSDate date].timeIntervalSince1970)) {
                LCUpdaterPresentPersistedPendingOutcome(record);
                if (tapArchivePath.length) {
                    [[LCUpdaterAppDownloadManager sharedManager]
                        endConfirmPresentingForArchiveAtPath:
                            tapArchivePath];
                }
                return;
            }
            if (tapArchivePath.length) {
                [[LCUpdaterAppDownloadManager sharedManager]
                    endConfirmPresentingForArchiveAtPath:
                        tapArchivePath];
            }
            if (record) { LCUpdaterReleasePersistedBackup(record); }
            LCUpdaterLog(@"Download notification tap with no "
                         @"pending outcome: %@", identifier);
        });
    });
    return pending;
}
/// Register the tap handler + sweep at overlay install, so a
/// notification tap after relaunch is handled even before any
/// new download flow runs.
void LCUpdaterRegisterPendingDownloadOutcomes(void) {
    (void)LCUpdaterPendingDownloadOutcomes();
    LCUpdaterSweepExpiredPendingOutcomes();
}

/// Present now (foreground), or park behind the completion
/// notification (backgrounded). Unpostable notification falls
/// back to in-app presentation. `record` carries archive/backup
/// facts for post-relaunch reconstruction.
static void LCUpdaterGateDownloadOutcome(
    BOOL backgrounded, NSString *appName, NSString *version,
    NSString *bundleIdentifier, BOOL success, NSString *message,
    NSDictionary *record,
    void (^present)(void), void (^discard)(void)) {
    if (!backgrounded ||
        !LCUpdaterShouldNotifyDownloadOutcome(
            backgrounded,
            success ? LCUpdaterDownloadOutcomeSucceeded
                    : LCUpdaterDownloadOutcomeFailed)) {
        if (present) { present(); }
        return;
    }
    LCUpdaterSweepExpiredPendingOutcomes();
    NSString *identifier = LCUpdaterDownloadNotificationIdentifier(
        bundleIdentifier, appName, version);
    NSMutableDictionary<NSString *, NSArray *> *pending =
        LCUpdaterPendingDownloadOutcomes();
    NSArray *replaced = pending[identifier];
    if (replaced) {
        void (^oldDiscard)(void) = replaced.count > 1
            ? replaced[1] : nil;
        if (oldDiscard) { oldDiscard(); }
    }
    NSString *token = [NSUUID UUID].UUIDString;
    NSTimeInterval created = [NSDate date].timeIntervalSince1970;
    pending[identifier] = @[present ?: ^{}, discard ?: ^{}, token,
                            @(created)];
    NSDictionary *fullRecord =
        LCUpdaterPendingDownloadOutcomeRecord(
            record, appName, version, bundleIdentifier, success,
            message, created, token);
    NSMutableDictionary *records = LCUpdaterPersistedPendingOutcomes();
    records[identifier] = fullRecord;
    LCUpdaterSavePersistedPendingOutcomes(records);
    // Arm reconcile for the pending exemption's expiry (and
    // prune a replaced outcome's archive at keep 0 now that
    // its exemption is gone; the new record above protects
    // its own archive first).
    LCUpdaterReconcileAfterPendingDiscard();
    LCUpdaterPostDownloadNotification(appName, version,
        bundleIdentifier, success, message, token, ^(BOOL posted) {
        if (posted) {
            return; // presents on notification tap
        }
        NSArray *entry = pending[identifier];
        if (entry.count > 2 && [entry[2] isEqualToString:token]) {
            [pending removeObjectForKey:identifier];
            NSMutableDictionary *current =
                LCUpdaterPersistedPendingOutcomes();
            [current removeObjectForKey:identifier];
            LCUpdaterSavePersistedPendingOutcomes(current);
            LCUpdaterRemoveDeliveredDownloadNotification(identifier);
            if (present) { present(); }
        }
    });
}

/// One attempt of a download-then-install flow: archive lookup,
/// download, verify, then the post-download confirm sheet. A
/// failure that is not the user's own pause/cancel first tries a
/// fallback listing of the same bundle ID + version from another
/// configured source (bounded, see LCUpdaterFallbackPolicy); only
/// when no fallback remains does the user see an error, noting
/// that fallback sources were tried when they were. A fallback
/// attempt runs this same function, so it gets the same archive
/// lookup, progress card, verify, and confirm sheet — with the
/// fallback listing's own version/build and source attribution.
static void LCUpdaterDownloadThenInstallAttempt(
    UIViewController *host, LCUpdaterDownloadFallbackState *state) {
    NSString *appName = state.appName;
    NSString *fromVersion = state.fromVersion;
    NSString *toVersion = state.attemptToVersion;
    LCSourceVersion *version = state.attemptVersion;
    NSString *bundleIdentifier = state.bundleIdentifier;
    NSString *confirmTitle = state.confirmTitle;
    LCUpdaterSourceDisplayIdentity *sourceIdentity = state.attemptIdentity;
    NSURL *iconURL = state.iconURL;
    UIImage *iconImage = state.iconImage;
    BOOL requiresConfirmation = state.requiresConfirmation;
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    __weak typeof(host) weakHost = host;
    if (!state.backgroundWorkHeld) {
        state.backgroundWorkHeld = YES;
        [manager beginBackgroundWork];
    }
    // Declared version equals installed: the actual IPA may
    // still replace it (#32), and the download's commit prune
    // could delete the installed copy before the confirm.
    // Hold it speculatively (not strict, no status claim)
    // until the actual identity decides; re-held per fallback
    // attempt after a mismatch released it.
    if (!state.backupPath.length && fromVersion.length &&
        bundleIdentifier.length &&
        !LCUpdaterInstallReplacesInstalledVersionBuild(
            fromVersion, state.fromBuildVersion,
            state.originalVersion, state.originalBuildVersion)) {
        BOOL backupProtected = NO;
        NSString *backupDesignation = nil;
        LCUpdaterArchivedIPA *backup = [manager
            prepareSpeculativePreUpdateBackupForBundleIdentifier:
                bundleIdentifier
                                                   currentVersion:
                                                       fromVersion
                                                     currentBuild:
                                                         state.fromBuildVersion
                                                    targetVersion:
                                                        state.originalVersion
                                                      targetBuild:
                                                          state.originalBuildVersion
                                                    excludingPath:nil
                                                     outProtected:
                                                         &backupProtected
                                                 outDesignation:
                                                     &backupDesignation];
        if (backupProtected && backup.filePath.length) {
            state.backupPath = backup.filePath;
            state.backupDesignation = backupDesignation;
            state.backupSpeculative = YES;
        }
    }
    void (^endFlow)(void) = ^{
        if (state.backgroundWorkHeld) {
            state.backgroundWorkHeld = NO;
            [manager endBackgroundWork];
        }
        if (state.flowEnded) {
            return;
        }
        state.flowEnded = YES;
        NSMutableDictionary<NSString *, NSString *> *flows =
            LCUpdaterDownloadInstallInFlight();
        if ([flows[state.flowKey] isEqualToString:state.flowToken]) {
            [flows removeObjectForKey:state.flowKey];
        }
    };
    BOOL (^tryFallback)(void) = ^BOOL {
        // Host gone (backgrounded, page rebuilt) must not skip
        // fallback: the attempt runs host-less in background.
        UIViewController *controller =
            weakHost ?: LCUpdaterHostTopViewController();
        if (state.flowEnded) {
            return NO;
        }
        LCUpdaterFallbackCandidate *candidate =
            LCUpdaterNextFallbackCandidate(bundleIdentifier,
                                           state.originalVersion,
                                           state.originalBuildVersion,
                                           state.triedSourceKeys,
                                           state.triedDownloadKeys,
                                           state.fallbacksUsed);
        LCSourceVersion *fallbackVersion =
            [candidate.originalVersion isKindOfClass:[LCSourceVersion class]]
                ? candidate.originalVersion : nil;
        if (!fallbackVersion) {
            return NO;
        }
        state.fallbacksUsed++;
        state.attemptVersion = fallbackVersion;
        state.attemptToVersion = fallbackVersion.displayVersion;
        state.attemptIdentity =
            LCUpdaterDisplayIdentityForVersionWithCurrentSources(
                fallbackVersion);
        LCUpdaterLog(@"Download fallback %lu/%lu: %@ %@ from %@",
                     (unsigned long)state.fallbacksUsed,
                     (unsigned long)LCUpdaterFallbackMaxAttempts,
                     appName ?: @"", state.attemptToVersion ?: @"",
                     candidate.sourceName ?: candidate.sourceKey ?: @"");
        LCUpdaterDownloadThenInstallAttempt(controller, state);
        return YES;
    };
    // Terminal failure presentation, after fallback is exhausted.
    // A nil message keeps the previous silent outcome (download
    // finished with neither file nor error).
    void (^failWithTitle)(NSString *, NSString *) =
        ^(NSString *title, NSString *message) {
        if (tryFallback()) {
            return;
        }
        endFlow();
        LCUpdaterReleaseFlowBackup(state);
        if (!message.length && !state.fallbacksUsed) {
            return;
        }
        NSString *shown = !message.length
            ? LCLocalized(@"Fallback sources were also tried.")
            : (state.fallbacksUsed
                ? [NSString stringWithFormat:@"%@\n%@", message,
                      LCLocalized(@"Fallback sources were also tried.")]
                : message);
        if (!title.length) {
            title = LCLocalized(@"Download Failed");
        }
        // Backgrounded: error card on notification tap, not
        // auto-popped on return. Foreground: immediate, as
        // before. Built inside the block so a tapped card is
        // fresh against the then-current host.
        LCUpdaterGateDownloadOutcome(state.backgrounded, appName,
            state.attemptToVersion, bundleIdentifier, NO, shown, nil, ^{
            UIAlertController *failed = [UIAlertController
                alertControllerWithTitle:title
                                 message:shown
                          preferredStyle:UIAlertControllerStyleAlert];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(
                LCUpdaterHostTopViewController() ?: weakHost, failed);
        }, nil);
    };
    // Strict identity when a backup guards this install or the
    // download itself is a rollback: a bundle mismatch or an
    // unreadable IPA blocks, on both the confirm sheet and the
    // no-confirmation check, fresh and archived alike. A
    // version/build mismatch against the declared tag only
    // warns (direction inversion against the installed version
    // aside), so a mis-tagged release can still install or
    // roll back after the user confirms the actual version.
    BOOL (^strictIdentity)(void) = ^BOOL {
        return (state.backupPath.length > 0 &&
                !state.backupSpeculative) ||
            state.isRollbackDownload;
    };
    // Strict (rollback/backup-guarded) bundle mismatch only:
    // this source served another app's package for an install
    // where identity must hold, so delete the archive (never
    // reuse it in a loop) and let failWithTitle try the next
    // source. An ordinary install never reaches here: encrypted
    // sources declare synthetic bundle IDs, so it warns on the
    // confirm card and keeps the archive. Returns YES when it
    // handled the file.
    BOOL (^handleBundleMismatch)(NSString *, LCUpdaterIPAInfo *) =
        ^BOOL(NSString *path, LCUpdaterIPAInfo *info) {
        if (!strictIdentity() ||
            !info.bundleIdentifier.length ||
            !bundleIdentifier.length ||
            [info.bundleIdentifier
                caseInsensitiveCompare:bundleIdentifier] ==
                NSOrderedSame) {
            return NO;
        }
        LCUpdaterLog(@"Downloaded IPA bundle mismatch (%@ != %@), "
                     @"deleting archive and trying fallback: %@",
                     info.bundleIdentifier, bundleIdentifier,
                     path.lastPathComponent);
        void (^fail)(void) = ^{
            failWithTitle(LCLocalized(@"Download Failed"),
                LCLocalized(@"The downloaded content does not match its source. It was not handed to LiveContainer."));
        };
        // Never auto-delete a designated pre-update backup —
        // this flow's own, or another flow's (the index flag is
        // the designation record; a second install flow may be
        // relying on this exact file for rollback).
        NSDictionary *indexEntry = path.length
            ? [manager archiveIndexEntryForFileName:path.lastPathComponent]
            : nil;
        BOOL designatedBackup =
            [path isEqualToString:state.backupPath] ||
            LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
                indexEntry, NULL, NULL, NULL, NULL);
        if (designatedBackup) {
            fail();
        } else {
            [manager deleteArchivedFileAtPath:path
                                  completion:^(__unused NSError *e) {
                fail();
            }];
        }
        return YES;
    };
    LCUpdaterDownloadURLPolicyResult *policy = version.downloadURL
        ? LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL, version.sourceURL, version.isGitHub)
        : nil;
    // Record this attempt's source/download before anything can
    // fail, so fallback selection never repeats either.
    NSString *triedSourceKey = LCUpdaterFallbackSourceKeyForVersion(version);
    if (triedSourceKey.length) {
        [state.triedSourceKeys addObject:triedSourceKey];
    }
    NSString *triedDownloadKey =
        LCUpdaterFallbackDownloadKeyForVersion(version, policy);
    if (triedDownloadKey.length) {
        [state.triedDownloadKeys addObject:triedDownloadKey];
    }
    LCUpdaterAppDownloadRequest *request = policy.allowed
        ? LCUpdaterDownloadRequestForVersion(appName, bundleIdentifier, version)
        : nil;
    if (!policy.allowed || !request) {
        LCUpdaterLog(@"Install rejected by download policy: %@ %@ (%@, %@)",
                     appName ?: @"", toVersion ?: @"",
                     policy.reason ?: @"missing",
                     LCUpdaterDiagnosticSourceOrigin(version.downloadURL));
        failWithTitle(LCLocalized(@"Download unavailable"),
                      LCLocalized(@"This download link is not supported, so the download did not start. Check the source and try again."));
        return;
    }
    // The download-then-install flow, shared by the fresh-download path
    // and the archived-verify-failure path (S1: a corrupt archive is
    // deleted and re-downloaded instead of installed).
    void (^startDownload)(void) = ^{
        UIViewController *controller =
            weakHost ?: LCUpdaterHostTopViewController();
        if (!controller && !state.backgrounded) {
            endFlow();
            LCUpdaterReleaseFlowBackup(state);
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
                LCUpdaterReleaseFlowBackup(state);
                return;
            }
            if (error) {
                if (error.code == -999 && [error.domain isEqualToString:@"LCAppUpdater.AppDownloads"]) {
                    // Cancelled (e.g. from Downloads): dismiss the
                    // card instead of stranding it, say nothing
                    // (N7: domain-checked).
                    endFlow();
                    LCUpdaterReleaseFlowBackup(state);
                    LCUpdaterDismissWaitingAlert(alert, nil);
                    return;
                }
                // Not the user's cancel: try a fallback source
                // before showing any error (failWithTitle presents
                // only once fallback is exhausted).
                LCUpdaterDismissWaitingAlert(alert, ^{
                    failWithTitle(LCLocalized(@"Download Failed"),
                                  LCUpdaterLocalizedErrorMessage(error));
                });
                return;
            }
            if (!fileURL) {
                LCUpdaterDismissWaitingAlert(alert, ^{
                    failWithTitle(nil, nil);
                });
                return;
            }
            [manager verifyArchiveForRequest:request filePath:fileURL.path completion:^(BOOL valid, __unused BOOL provenanceMiss) {
                if (!valid) {
                    // Content from this source does not match its
                    // listing; another source may serve the real
                    // file, so this is a fallback-eligible failure.
                    LCUpdaterDismissWaitingAlert(alert, ^{
                        failWithTitle(LCLocalized(@"Download Failed"),
                                      LCLocalized(@"The downloaded content does not match its source. It was not handed to LiveContainer."));
                    });
                    return;
                }
                // Success notification is posted only after the
                // IPA identity check below: a strict bundle
                // mismatch deletes the archive and falls back, and
                // the user must not be told "ready to install"
                // for a package that is about to be rejected.
                // Hui 2026-12-17: confirm after the download, right
                // before the jump to LiveContainer's install flow.
                // Cancel keeps the downloaded archive (Downloads page)
                // and does not jump. This replaces the old
                // pre-download confirm, so there is exactly one.
                // The flow stays open until identity is checked: a
                // strict bundle mismatch deletes the archive and
                // tries a fallback source; an ordinary mismatch
                // warns on the confirm card below.
                // Actual internal version/build, filled in by
                // the identity read below before any handoff:
                // the badge poll waits for these, not the
                // declared tag (#32).
                __block NSString *actualVersion = nil;
                __block NSString *actualBuild = nil;
                void (^handoff)(NSString *) =
                    ^(NSString *actualBundleIdentifier) {
                    NSString *handoffBundle =
                        actualBundleIdentifier.length
                            ? actualBundleIdentifier
                            : (LCSafeString(finished.bundleIdentifier)
                                   ?: bundleIdentifier);
                    state.backupHandedOff = YES;
                    [manager beginInstallHandoffForPath:fileURL.path
                                       bundleIdentifier:handoffBundle
                                          targetVersion:version.version
                                            targetBuild:version.buildVersion
                                              sourceKey:LCUpdaterFallbackSourceKeyForVersion(version)
                                               assetKey:LCUpdaterAliasAssetKeyForVersion(version, policy)
                                             backupPath:state.backupPath
                                      backupDesignation:state.backupDesignation];
                    LCUpdaterLog(@"Install handoff (downloaded): %@ %@ -> %@", finished.appName, finished.version, fileURL.lastPathComponent);
                    NSString *pollVersion = nil;
                    NSString *pollBuild = nil;
                    LCUpdaterBadgePollTargetIdentity(
                        actualVersion, actualBuild,
                        version.version, version.buildVersion,
                        &pollVersion, &pollBuild);
                    // Fresh host at confirm time: the page that
                    // started the download may be gone after
                    // backgrounding (Install then did nothing).
                    LCDismissAndInstall(
                        LCUpdaterHostTopViewController() ?: weakHost,
                        fileURL, handoffBundle,
                        pollVersion, pollBuild);
                };
                void (^presentConfirm)(void) = ^{
                    // Queued presentation: host may be gone or
                    // another card up when a background download
                    // finishes; the confirm waits (re-resolving
                    // the top host) instead of being dropped.
                    // Re-read the installed version now: this
                    // presentation may be up to 24h after the
                    // flow captured fromVersion (#32).
                    LCUpdaterRefreshFlowInstalledState(
                        state, bundleIdentifier,
                        actualVersion, actualBuild, fileURL.path);
                    LCUpdaterConfirmInstallQueued(
                        LCUpdaterHostTopViewController() ?: weakHost,
                        YES, appName, state.fromVersion,
                                            toVersion, version, sourceIdentity,
                                            confirmTitle, iconURL, iconImage, fileURL.path, bundleIdentifier,
                                            state.backupStatus, state.backupStatusWarning,
                                            version.version, version.buildVersion, version.size, strictIdentity(),
                                    state.fromBuildVersion, nil,
                                            ^(NSString *actualBundleIdentifier) {
                                                handoff(actualBundleIdentifier);
                                            }, ^{
                        LCUpdaterReleaseFlowBackup(state);
                    });
                };
                LCUpdaterDismissWaitingAlert(alert, ^{
                    dispatch_async(dispatch_get_global_queue(
                                       QOS_CLASS_USER_INITIATED, 0), ^{
                        LCUpdaterIPAInfo *info =
                            LCUpdaterReadIPAInfo(fileURL.path);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            actualVersion = info.version;
                            actualBuild = info.buildVersion;
                            LCUpdaterApplyPostDownloadBackup(
                                state, info, bundleIdentifier,
                                fileURL.path);
                            if (handleBundleMismatch(fileURL.path,
                                                     info)) {
                                return;
                            }
                            LCUpdaterIPAIdentityVerdict verdict =
                                LCUpdaterIPAIdentityCheckWithInstalled(
                                    info, bundleIdentifier,
                                    version.version,
                                    version.buildVersion,
                                    strictIdentity(),
                                    fromVersion,
                                    state.fromBuildVersion);
                            BOOL sizeMismatch = info &&
                                LCUpdaterDeclaredSizeMismatch(
                                    LCUpdaterNormalizedDeclaredSize(version.size),
                                    info.fileSize);
                            endFlow();
                            // No-confirmation path: a clean IPA
                            // hands off directly; any mismatch
                            // (bundle/version/size, or a strict
                            // block) presents the confirm card
                            // instead of silently allowing or
                            // blocking, so the user sees the
                            // actual bundle ID that would install.
                            // A backgrounded download always
                            // confirms, even when clean: the
                            // handoff must wait for the
                            // notification tap, not jump
                            // LiveContainer's install flow while
                            // the user is elsewhere.
                            if (!requiresConfirmation &&
                                !state.backgrounded &&
                                verdict == LCUpdaterIPAIdentityOK &&
                                !sizeMismatch) {
                                handoff(info.bundleIdentifier);
                                return;
                            }
                            if (verdict != LCUpdaterIPAIdentityOK ||
                                sizeMismatch) {
                                LCUpdaterLog(@"Install identity/size mismatch for %@, presenting confirm",
                                             bundleIdentifier ?: @"");
                            }
                            // Backgrounded: park the confirm
                            // behind the completion notification
                            // (tap presents it fresh; foreground
                            // banner tap likewise). A blocked
                            // identity notifies as failure, not
                            // "ready to install".
                            BOOL blocked =
                                verdict == LCUpdaterIPAIdentityBlocked;
                            LCUpdaterGateDownloadOutcome(
                                state.backgrounded, appName, toVersion,
                                bundleIdentifier, !blocked,
                                blocked ? LCLocalized(@"Install is blocked because this IPA does not match the listing.") : nil,
                                @{@"archivePath": fileURL.path ?: @"",
                                  @"backupPath": state.backupPath ?: @"",
                                  @"backupDesignation":
                                      state.backupDesignation ?: @"",
                                  @"sourceKey":
                                      LCUpdaterFallbackSourceKeyForVersion(version),
                                  @"declaredVersion":
                                      version.version ?: @"",
                                  @"declaredBuild":
                                      version.buildVersion ?: @"",
                                  @"actualVersion":
                                      actualVersion ?: @"",
                                  @"actualBuild":
                                      actualBuild ?: @"",
                                  @"assetKey":
                                      LCUpdaterAliasAssetKeyForVersion(version, policy) ?: @"",
                                  @"fromVersion": fromVersion ?: @"",
                                  @"fromBuild":
                                      state.fromBuildVersion ?: @"",
                                  @"strictIdentity": @(strictIdentity())},
                                presentConfirm, ^{
                                LCUpdaterReleaseFlowBackup(state);
                            });
                        });
                    });
                });
            }];
        }];
        if (!state.backgrounded && controller) {
            progressAlert = LCUpdaterPresentDownloadProgressAlert(controller, download);
        }
        progressAlert.onBackground = ^{
            state.backgrounded = YES;
            // Permission only on this opt-in tap, and only when
            // undetermined (follow-alert pattern); denied still
            // backgrounds — Downloads/confirm remain in-app.
            LCUpdaterUpdateNotificationAuthorization(
                ^(BOOL authorized, BOOL determined) {
                if (!determined) {
                    LCUpdaterRequestUpdateNotificationPermission(
                        ^(__unused BOOL granted) {});
                }
            });
        };
        // Pause/Cancel abandons this flow now (a paused download's
        // completion may not fire until a later resume): release
        // the guard so the app can be tapped again.
        void (^originalPause)(void) = progressAlert.onPause;
        progressAlert.onPause = ^{
            endFlow();
            LCUpdaterReleaseFlowBackup(state);
            if (originalPause) { originalPause(); }
        };
        void (^originalCancel)(void) = progressAlert.onCancel;
        progressAlert.onCancel = ^{
            endFlow();
            LCUpdaterReleaseFlowBackup(state);
            if (originalCancel) { originalCancel(); }
        };
    };
    [manager lookupReusableArchiveForRequest:request completion:^(NSURL *archived, __unused BOOL contentConflict, __unused NSError *lookupError) {
        // Actual internal version/build from the identity
        // read in proceed below, for the badge poll target.
        __block NSString *actualVersion = nil;
        __block NSString *actualBuild = nil;
        void (^installArchived)(NSString *) =
            ^(NSString *actualBundleIdentifier) {
            NSString *handoffBundle =
                actualBundleIdentifier.length
                    ? actualBundleIdentifier : bundleIdentifier;
            state.backupHandedOff = YES;
            [manager beginInstallHandoffForPath:archived.path
                               bundleIdentifier:handoffBundle
                                  targetVersion:version.version
                                    targetBuild:version.buildVersion
                                      sourceKey:LCUpdaterFallbackSourceKeyForVersion(version)
                                       assetKey:LCUpdaterAliasAssetKeyForVersion(version, policy)
                                     backupPath:state.backupPath
                              backupDesignation:state.backupDesignation];
            LCUpdaterLog(@"Install handoff (archived): %@ %@ -> %@", appName, toVersion, archived.lastPathComponent);
            NSString *pollVersion = nil;
            NSString *pollBuild = nil;
            LCUpdaterBadgePollTargetIdentity(
                actualVersion, actualBuild,
                version.version, version.buildVersion,
                &pollVersion, &pollBuild);
            // Like every other handoff path: a gone weak host
            // must not strand the recorded handoff with no
            // install — fresh top host, and LCDismissAndInstall
            // itself triggers directly when even that is nil.
            LCDismissAndInstall(
                LCUpdaterHostTopViewController() ?: weakHost,
                archived, handoffBundle,
                pollVersion, pollBuild);
        };
        void (^presentArchivedConfirm)(void) = ^{
            // Re-read the installed version at presentation
            // (background outcome may be up to 24h old, #32).
            LCUpdaterRefreshFlowInstalledState(
                state, bundleIdentifier,
                actualVersion, actualBuild, archived.path);
            LCUpdaterConfirmInstallQueued(
                LCUpdaterHostTopViewController() ?: weakHost,
                YES, appName, state.fromVersion,
                                    toVersion, version, sourceIdentity,
                                    confirmTitle, iconURL, iconImage, archived.path, bundleIdentifier,
                                    state.backupStatus, state.backupStatusWarning,
                                    version.version, version.buildVersion, version.size, strictIdentity(),
                                    state.fromBuildVersion, nil,
                                    ^(NSString *actualBundleIdentifier) {
                                        installArchived(actualBundleIdentifier);
                                    }, ^{
                LCUpdaterReleaseFlowBackup(state);
            });
        };
        void (^proceed)(void) = ^{
            if (!archived) {
                startDownload();
                return;
            }
            [manager verifyArchiveForRequest:request filePath:archived.path completion:^(BOOL valid, BOOL provenanceMiss) {
                if (valid) {
                    // Identity first, flow still open: a strict
                    // bundle mismatch deletes the reused archive
                    // and tries a fallback source; an ordinary
                    // mismatch keeps it and warns at confirm.
                    dispatch_async(dispatch_get_global_queue(
                                       QOS_CLASS_USER_INITIATED, 0), ^{
                        LCUpdaterIPAInfo *info =
                            LCUpdaterReadIPAInfo(archived.path);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            actualVersion = info.version;
                            actualBuild = info.buildVersion;
                            LCUpdaterApplyPostDownloadBackup(
                                state, info, bundleIdentifier,
                                archived.path);
                            if (handleBundleMismatch(archived.path,
                                                     info)) {
                                return;
                            }
                            endFlow();
                            // Already downloaded: this confirm is
                            // the post-download one; cancel keeps
                            // the archive. No-confirmation installs
                            // hand off only when clean; any
                            // mismatch presents the confirm card.
                            if (requiresConfirmation ||
                                state.backgrounded) {
                                // Backgrounded fallback reuse must
                                // not bypass the notification gate.
                                LCUpdaterGateDownloadOutcome(
                                    state.backgrounded, appName,
                                    toVersion, bundleIdentifier, YES,
                                    nil,
                                    @{@"archivePath":
                                          archived.path ?: @"",
                                      @"backupPath":
                                          state.backupPath ?: @"",
                                      @"backupDesignation":
                                          state.backupDesignation
                                              ?: @"",
                                      @"sourceKey":
                                          LCUpdaterFallbackSourceKeyForVersion(version),
                                      @"declaredVersion":
                                          version.version ?: @"",
                                      @"declaredBuild":
                                          version.buildVersion ?: @"",
                                      @"actualVersion":
                                          actualVersion ?: @"",
                                      @"actualBuild":
                                          actualBuild ?: @"",
                                      @"assetKey":
                                          LCUpdaterAliasAssetKeyForVersion(version, policy) ?: @"",
                                      @"fromVersion": fromVersion ?: @"",
                                      @"fromBuild":
                                          state.fromBuildVersion ?: @"",
                                      @"strictIdentity": @(strictIdentity())},
                                    presentArchivedConfirm, ^{
                                    LCUpdaterReleaseFlowBackup(state);
                                });
                                return;
                            }
                            LCUpdaterIPAIdentityVerdict verdict =
                                LCUpdaterIPAIdentityCheckWithInstalled(
                                    info, bundleIdentifier,
                                    version.version,
                                    version.buildVersion,
                                    strictIdentity(),
                                    fromVersion,
                                    state.fromBuildVersion);
                            BOOL sizeMismatch = info &&
                                LCUpdaterDeclaredSizeMismatch(
                                    LCUpdaterNormalizedDeclaredSize(version.size),
                                    info.fileSize);
                            if (verdict == LCUpdaterIPAIdentityOK &&
                                !sizeMismatch) {
                                installArchived(info.bundleIdentifier);
                                return;
                            }
                            LCUpdaterLog(@"Install identity/size mismatch for %@, presenting confirm",
                                         bundleIdentifier ?: @"");
                            LCUpdaterGateDownloadOutcome(
                                state.backgrounded, appName, toVersion,
                                bundleIdentifier, YES, nil,
                                @{@"archivePath": archived.path ?: @"",
                                  @"backupPath": state.backupPath ?: @"",
                                  @"backupDesignation":
                                      state.backupDesignation ?: @"",
                                  @"sourceKey":
                                      LCUpdaterFallbackSourceKeyForVersion(version),
                                  @"declaredVersion":
                                      version.version ?: @"",
                                  @"declaredBuild":
                                      version.buildVersion ?: @"",
                                  @"actualVersion":
                                      actualVersion ?: @"",
                                  @"actualBuild":
                                      actualBuild ?: @"",
                                  @"assetKey":
                                      LCUpdaterAliasAssetKeyForVersion(version, policy) ?: @"",
                                  @"fromVersion": fromVersion ?: @"",
                                  @"fromBuild":
                                      state.fromBuildVersion ?: @"",
                                  @"strictIdentity": @(strictIdentity())},
                                presentArchivedConfirm, ^{
                                LCUpdaterReleaseFlowBackup(state);
                            });
                        });
                    });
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
/// NO when the source has no usable HTTPS unlock address:
/// fields still show for the blank-code UDID recovery check,
/// but a non-blank code cannot be redeemed (Unlock stays
/// disabled until the code is cleared).
@property (nonatomic, assign) BOOL redeemAvailable;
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
    // Code may stay blank: Unlock then runs the UDID-only
    // recovery check instead of redeeming. Without an HTTPS
    // unlock address only that blank-code check is available,
    // so a typed code disables Unlock until cleared.
    BOOL hasUDID =
        [_udidField.text stringByTrimmingCharactersInSet:space].length > 0;
    BOOL hasCode =
        [_codeField.text stringByTrimmingCharactersInSet:space].length > 0;
    _unlockButton.enabled = hasUDID &&
        (self.redeemAvailable || !hasCode);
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

static BOOL LCUpdaterAppNeedsUnlock(LCSourceApp *app);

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
    LCSourceApp *capturedApp = app;
    LCSourceVersion *capturedPreferred = preferredVersion;
    // Known pre-state for the recovery verdict: Unlock is
    // only offered for a locked, undownloadable target, and
    // that is what lets a lock-flag-dropped blank-bundle
    // listing in the UDID fetch prove recovery.
    BOOL capturedTargetWasLockedUndownloadable =
        LCUpdaterAppNeedsUnlock(app);
    // Resolve the exact configured source status up front: the
    // authorization must bind to the configured URL that will be
    // refreshed (exact spelling first, canonical variant as
    // fallback), not merely to the app entry's sourceURL — a
    // spelling mismatch there left the refresh carrying no UDID
    // after a successful redeem.
    LCSourceStatus *configuredStatus = nil;
    NSString *canonicalKey = LCUpdaterCanonicalJSONSourceKey(
        app.sourceURL.absoluteString);
    for (LCSourceStatus *item in
         [LCUpdaterService sharedService].latestSnapshot.jsonStatuses) {
        if ([item.url.absoluteString
                isEqualToString:app.sourceURL.absoluteString ?: @""]) {
            configuredStatus = item;
            break;
        }
    }
    if (!configuredStatus) {
        for (LCSourceStatus *item in
             [LCUpdaterService sharedService].latestSnapshot.jsonStatuses) {
            NSString *itemKey = LCUpdaterCanonicalJSONSourceKey(
                item.url.absoluteString);
            if (canonicalKey.length &&
                [canonicalKey isEqualToString:itemKey ?: @""]) {
                configuredStatus = item;
                break;
            }
        }
    }
    NSURL *configuredURL = configuredStatus.url ?: app.sourceURL;
    // Blank-code recovery only needs the source's https
    // variant + UDID, so the fields show whenever the
    // configured source can be authorized — even with a
    // missing/http unlockURL. Only redeeming a non-blank code
    // requires the https unlockURL. With no authorization key
    // at all (userinfo / non-http(s) source) neither path can
    // persist an unlock, so no fields.
    BOOL redeemAvailable = LCUpdaterURLIsHTTPS(app.unlockURL);
    if (!LCUpdaterUnlockAuthorizationKeyForSourceURL(configuredURL)) {
        LCUpdaterUnlockViewController *card =
            [[LCUpdaterUnlockViewController alloc] init];
        card.appName = app.name;
        card.cardMessage =
            LCLocalized(@"Unlock requires an HTTPS address.");
        card.payURL = payURL;
        card.showsFields = NO;
        LCUpdaterPresentUnlockCardAttempt(host, card, 0);
        return;
    }
    // Disclose exactly which hosts receive the UDID: redeem
    // sends UDID + code to the unlock host, and the refresh
    // after redeem (or the blank-code recovery check) sends
    // the UDID to the source host. Name both, deduped when
    // they are the same host.
    NSString *sourceHost =
        LCUpdaterUnlockHTTPSVariantURL(configuredURL).host
            ?: configuredURL.host ?: @"";
    NSString *disclosure = nil;
    if (redeemAvailable) {
        NSString *unlockHost = app.unlockURL.host ?: @"";
        NSString *hosts = [unlockHost
                caseInsensitiveCompare:sourceHost] == NSOrderedSame
            ? LCLocalizedFormat(
                  @"Your UDID and unlock code will be sent to %@, and your UDID will be sent there again to refresh the source.",
                  unlockHost)
            : LCLocalizedFormat(
                  @"Your UDID and unlock code will be sent to %@. Your UDID will also be sent to %@ to refresh the source.",
                  unlockHost, sourceHost);
        disclosure = [NSString stringWithFormat:@"%@ %@",
            hosts,
            LCLocalized(@"Already unlocked for this UDID? Leave the code blank and tap Unlock to check without using a code.")];
    } else {
        disclosure = LCLocalizedFormat(
            @"Your UDID will be sent to %@ to check whether it is already unlocked and to refresh the source. This source did not provide an HTTPS unlock address, so leave the code blank: a code cannot be redeemed here.",
            sourceHost);
    }
    LCUpdaterUnlockViewController *card =
        [[LCUpdaterUnlockViewController alloc] init];
    card.appName = app.name;
    card.cardMessage = disclosure;
    card.storedUDID = [[LCUpdaterService sharedService] unlockDialogUDID];
    card.payURL = payURL;
    card.showsFields = YES;
    card.redeemAvailable = redeemAvailable;
    card.onUnlock = ^(NSString *udid, NSString *code) {
        UIViewController *controller = weakHost;
        if (!controller) { return; }
        if (!LCUpdaterUDIDIsValid(udid)) {
            // Refuse before anything is stored or sent, with
            // the reason — a mistyped UDID must not overwrite
            // the working one or consume the code.
            UIAlertController *invalid = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                 message:LCLocalized(
                    @"That UDID does not look valid. Check it and try again.")
                          preferredStyle:UIAlertControllerStyleAlert];
            [invalid addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(controller, invalid);
            return;
        }
        // Blank code is the UDID-only recovery check, not a
        // code redemption; the waiting card says which.
        UIViewController *wait = LCUpdaterMakeWaitingCard(
            LCLocalized(@"Unlocking"),
            code.length
                ? LCLocalized(@"Checking unlock code…")
                : LCLocalized(@"Checking whether this UDID is already unlocked…"));
        LCUpdaterPresentWaitingAlert(controller, wait, ^{
            // Shared post-unlock continuation (redeem or UDID-only
            // recovery): refresh only this source; the fetch now
            // carries ?udid= so downloadURLs are filled in, then
            // continue into the download below.
            void (^proceedAfterUnlock)(NSString *) =
                ^(NSString *message) {
                LCSourceStatus *status = configuredStatus;
                NSString *key = canonicalKey;
                if (!status) {
                    status = [[LCSourceStatus alloc] init];
                    status.url = configuredURL;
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
                    NSMutableArray<NSNumber *> *exactSources =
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
                            [candidates addObject:candidate];
                            [exactSources addObject:@(exactSource)];
                        }
                    }
                    // Continue with the version the user tapped (or
                    // the aggregate target the caller resolved), not
                    // merely the first URL-bearing row: match its
                    // identity in the refreshed app and require the
                    // download policy to allow it. Only with no
                    // preferred version does a policy-allowed
                    // version make a candidate usable. Which
                    // usable candidate is installed is the
                    // rebind policy's call: with a blank bundle
                    // ID the match is name-only, and a free
                    // downloadable same-name twin must never be
                    // installed in place of the locked-flagged
                    // target — the locked candidate wins, and
                    // an ambiguous name match installs nothing.
                    NSMutableArray *usableVersions =
                        [NSMutableArray array];
                    NSMutableArray<NSDictionary *> *candidateFacts =
                        [NSMutableArray array];
                    for (NSUInteger i = 0; i < candidates.count; i++) {
                        LCSourceApp *candidate = candidates[i];
                        LCSourceVersion *usable = nil;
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
                            usable = item;
                            break;
                        }
                        [usableVersions addObject:
                            usable ?: (id)[NSNull null]];
                        [candidateFacts addObject:@{
                            @"locked": @(candidate.locked),
                            @"exactSource": exactSources[i],
                            @"usable": @(usable != nil),
                        }];
                    }
                    NSInteger rebindIndex =
                        LCUpdaterUnlockRebindCandidateIndex(
                            candidateFacts,
                            bundleIdentifier.length == 0);
                    LCSourceApp *unlocked = nil;
                    LCSourceVersion *version = nil;
                    if (rebindIndex >= 0) {
                        unlocked = candidates[(NSUInteger)rebindIndex];
                        version = usableVersions[(NSUInteger)rebindIndex];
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
            };
            if (code.length == 0) {
                // UDID-only recovery: the server may already have
                // authorized this UDID (a code redeemed earlier
                // whose authorization was not applied). Check
                // without consuming a code.
                [[LCUpdaterService sharedService]
                    recoverUnlockForSourceURL:configuredURL
                                         udid:udid
                             bundleIdentifier:bundleIdentifier
                                      appName:capturedApp.name
               targetWasLockedUndownloadable:
                   capturedTargetWasLockedUndownloadable
                                   completion:^(BOOL recovered) {
                    if (recovered) {
                        proceedAfterUnlock(nil);
                        return;
                    }
                    UIViewController *host2 = weakHost;
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        UIAlertController *failed = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                             message:redeemAvailable
                                                 ? LCLocalized(@"Could not confirm this UDID is unlocked for this source. Enter an unlock code to continue, or try again.")
                                                 : LCLocalized(@"Could not confirm this UDID is unlocked for this source. Try again later.")
                                      preferredStyle:UIAlertControllerStyleAlert];
                        [failed addAction:[UIAlertAction
                            actionWithTitle:LCLocalized(@"OK")
                                      style:UIAlertActionStyleDefault handler:nil]];
                        LCUpdaterPresentResult(host2, failed);
                    });
                }];
                return;
            }
            [[LCUpdaterService sharedService]
                redeemUnlockCode:code udid:udid
                       unlockURL:capturedApp.unlockURL
                       sourceURL:configuredURL
                bundleIdentifier:bundleIdentifier
                         appName:capturedApp.name
  targetWasLockedUndownloadable:
      capturedTargetWasLockedUndownloadable
                      completion:^(BOOL success, NSString *message) {
                if (!success) {
                    UIViewController *host2 = weakHost;
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        // A code already redeemed for this UDID
                        // fails here; point at the blank-code
                        // recovery check instead of a dead end.
                        NSString *failure = [NSString
                            stringWithFormat:@"%@ %@",
                                message.length ? message
                                    : LCLocalized(@"Unlock failed. Check the code and try again."),
                                LCLocalized(@"If this UDID was already unlocked, leave the code blank and tap Unlock to check without using a code.")];
                        UIAlertController *failed = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                             message:failure
                                      preferredStyle:UIAlertControllerStyleAlert];
                        [failed addAction:[UIAlertAction
                            actionWithTitle:LCLocalized(@"OK")
                                      style:UIAlertActionStyleDefault handler:nil]];
                        LCUpdaterPresentResult(host2, failed);
                    });
                    return;
                }
                proceedAfterUnlock(message);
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
                // Async completion: a dialog may be open by now;
                // queue instead of dropping the failure.
                LCUpdaterPresentResult(host, alert);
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
        // Past LCMarkdownMaxParseLength this is nil and the
        // full notes show as plain text, never truncated.
        NSAttributedString *parsed = LCMarkdownAttributedString(plain, 0, [UIColor labelColor], YES);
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
                LCMarkdownAttributedString(text, 0, [UIColor labelColor], YES);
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
                    LCUpdaterPresentResult(weakPage, alert);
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

BOOL LCTableHeaderNeedsRefresh(UITableView *tableView, CGFloat width) {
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

void LCSizeTableHeader(UITableView *tableView, UIView *header) {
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

void LCUpdaterRefreshAfterSourceChange(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
}

/// Ignore/restore only changes match classification, so a cache-only
/// rebuild (no network) is enough to update badge and filters.
void LCUpdaterRefreshAfterIgnoreChange(void) {
    [[LCUpdaterService sharedService] refreshCacheOnlyWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
}

BOOL LCUpdaterIgnoreApp(NSString *appName, NSString *bundleIdentifier) {
    if (!bundleIdentifier.length) {
        return NO;
    }
    [[LCUpdaterService sharedService] ignoreAppName:appName
                                  forBundleIdentifier:bundleIdentifier];
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterRefreshAfterIgnoreChange();
    return YES;
}

BOOL LCUpdaterIgnoreMatch(LCAppUpdateMatch *match) {
    return LCUpdaterIgnoreApp(match.installed.displayName,
                              match.installed.bundleIdentifier);
}

void LCUpdaterRestoreIgnoredBundle(NSString *bundleIdentifier) {
    [[LCUpdaterService sharedService]
        removeIgnoredAppForBundleIdentifier:bundleIdentifier];
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterRefreshAfterIgnoreChange();
}

/// Every source identity behind an aggregate match (display/
/// metadata source, locked source, resolution target/metadata,
/// each version's source, and every library source carrying the
/// bundle), plus any extra source apps the page holds. Follow
/// entries gate on ANY of them being LCAppUpdater's own repo:
/// the aggregate metadata source alone let a mirror defeat the
/// self-plugin exclusion.
BOOL LCUpdaterMatchOrSourcesAreSelfPlugin(
    LCAppUpdateMatch *match,
    NSArray<LCSourceApp *> *extraSourceApps,
    LCUpdaterSnapshot *snapshot,
    NSString *bundleIdentifier) {
    NSMutableArray<LCUpdaterSourceIdentity *> *identities =
        [NSMutableArray array];
    void (^add)(NSString *, NSString *) =
        ^(NSString *gitHubFullName, NSString *sourceURLString) {
        [identities addObject:
            [LCUpdaterSourceIdentity
                identityWithGitHubFullName:gitHubFullName
                         sourceURLString:sourceURLString]];
    };
    for (LCSourceApp *app in extraSourceApps ?: @[]) {
        add(app.gitHubFullName, app.sourceURL.absoluteString);
    }
    add(match.sourceApp.gitHubFullName,
        match.sourceApp.sourceURL.absoluteString);
    add(match.lockedSourceApp.gitHubFullName,
        match.lockedSourceApp.sourceURL.absoluteString);
    LCUpdaterTargetResolution *resolution = match.targetResolution;
    add(resolution.targetSource.gitHubFullName,
        resolution.targetSource.sourceURL.absoluteString);
    add(resolution.metadataSource.gitHubFullName,
        resolution.metadataSource.sourceURL.absoluteString);
    add(resolution.metadataGitHubFullName,
        resolution.metadataSourceURL.absoluteString);
    for (LCSourceVersion *version in match.allVersions ?: @[]) {
        add(nil, version.sourceURL.absoluteString);
    }
    NSMutableSet<NSString *> *bundleKeys = [NSMutableSet set];
    for (NSString *bundle in @[bundleIdentifier ?: @"",
                               match.installed.bundleIdentifier ?: @"",
                               match.sourceApp.bundleIdentifier ?: @""]) {
        NSString *key = LCUpdaterFollowBundleKey(bundle);
        if (key) {
            [bundleKeys addObject:key];
        }
    }
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key && [bundleKeys containsObject:key]) {
            add(app.gitHubFullName, app.sourceURL.absoluteString);
        }
    }
    return LCUpdaterAnySourceIdentityIsSelfPlugin(identities);
}

/// Bundle keys naming the same app as `bundleIdentifier`
/// through manual source bindings: installed X bound to a
/// source listing bundle Y is one app under both IDs, so the
/// Follow state on Y's page (and X's Manage page) must reflect
/// a follow recorded under either identity instead of offering
/// a second Follow. Delegates to the service's shared
/// builder, symmetric from either identity — including
/// after X is uninstalled and no match remains.
NSArray<NSString *> *LCUpdaterFollowEquivalentKeysForBundle(
    NSString *bundleIdentifier, LCUpdaterSnapshot *snapshot) {
    return [[LCUpdaterService sharedService]
        followEquivalentBundleKeysForBundleIdentifier:bundleIdentifier
                                           inSnapshot:snapshot];
}

/// The followed identity for this app, if any: its own key
/// first, then binding equivalents. Toggling must unfollow
/// this identity, not record a second follow under the page's
/// spelling.
NSString *LCUpdaterFollowedKeyForBundle(
    NSString *bundleIdentifier, LCUpdaterSnapshot *snapshot) {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (key && [service followedEntryForBundleIdentifier:key]) {
        return key;
    }
    for (NSString *equivalent in
         LCUpdaterFollowEquivalentKeysForBundle(bundleIdentifier,
                                                snapshot)) {
        if ([service followedEntryForBundleIdentifier:equivalent]) {
            return equivalent;
        }
    }
    return nil;
}

/// Follow/unfollow one app by bundle ID (1.5.24-beta.4). Following
/// is the priority-alert opt-in, independent of the ordinary
/// Update Alerts toggle: the follow is saved first, then — only
/// here, from the user's tap — notification permission is
/// requested when it is still undetermined. Denied permission
/// keeps the follow (alerts start once the user allows
/// notifications in system Settings) and says so on a card;
/// background checks never prompt. `refresh` re-renders the
/// calling page and runs on the main queue.
void LCUpdaterToggleFollowApp(UIViewController *host,
                                     NSString *appName,
                                     NSString *bundleIdentifier,
                                     NSArray<NSString *> *equivalentKeys,
                                     void (^refresh)(void)) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key.length) {
        return;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    // Binding equivalents are one app: if any identity is
    // followed, unfollow removes EVERY equivalent identity
    // (a dual follow recorded under both X and Y must not
    // leave the other still following), baselines included.
    NSMutableArray<NSString *> *allKeys =
        [NSMutableArray arrayWithObject:key];
    for (NSString *equivalent in equivalentKeys ?: @[]) {
        NSString *equivalentKey =
            LCUpdaterFollowBundleKey(equivalent);
        if (equivalentKey &&
            ![allKeys containsObject:equivalentKey]) {
            [allKeys addObject:equivalentKey];
        }
    }
    BOOL followed = NO;
    for (NSString *candidateKey in allKeys) {
        if ([service followedEntryForBundleIdentifier:candidateKey]) {
            followed = YES;
            break;
        }
    }
    if (followed) {
        [service removeFollowedAppsForBundleIdentifiers:allKeys];
        LCUpdaterNotifyHaptic(YES);
        if (refresh) {
            refresh();
        }
        return;
    }
    NSString *name = appName.length ? appName : bundleIdentifier;
    [service followAppName:name forBundleIdentifier:key];
    // Baseline at the current source version (source-only alerts
    // only; an installed pending update still announces below).
    LCUpdaterSeedFollowBaselineForBundleIdentifier(key);
    LCUpdaterNotifyHaptic(YES);
    if (refresh) {
        refresh();
    }
    __weak UIViewController *weakHost = host;
    // The authorization round-trips are async: if the user
    // unfollows meanwhile, no permission prompt, denied card or
    // evaluation may follow for a follow that no longer exists.
    BOOL (^stillFollowed)(void) = ^BOOL {
        return [service followedEntryForBundleIdentifier:key] != nil;
    };
    void (^denied)(void) = ^{
        if (!stillFollowed()) {
            return;
        }
        LCUpdaterNotifyHaptic(NO);
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Notifications Are Off")
            message:LCLocalizedFormat(
                @"Following %@. Allow notifications for LiveContainer in system Settings to receive its update alerts.",
                name)
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"OK")
                      style:UIAlertActionStyleCancel handler:nil]];
        UIAlertAction *openSettings = [UIAlertAction
            actionWithTitle:LCLocalized(@"Open Settings")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            NSURL *url = [NSURL URLWithString:
                UIApplicationOpenSettingsURLString];
            if (url) {
                [[UIApplication sharedApplication] openURL:url
                    options:@{} completionHandler:nil];
            }
        }];
        [alert addAction:openSettings];
        alert.preferredAction = openSettings;
        UIViewController *presenter = weakHost;
        if (presenter) {
            LCUpdaterPresentResult(presenter, alert);
        }
    };
    LCUpdaterUpdateNotificationAuthorization(
        ^(BOOL authorized, BOOL determined) {
        if (!stillFollowed()) {
            return;
        }
        if (authorized) {
            LCUpdaterEvaluateUpdateNotification();
        } else if (!determined) {
            LCUpdaterRequestUpdateNotificationPermission(
                ^(BOOL granted) {
                if (!stillFollowed()) {
                    return;
                }
                if (!granted) {
                    denied();
                    return;
                }
                // Granted authorization with every presentation
                // surface off still cannot show the alert:
                // recheck presentability before evaluating.
                LCUpdaterUpdateNotificationAuthorization(
                    ^(BOOL presentable, BOOL determined) {
                    (void)determined;
                    if (!stillFollowed()) {
                        return;
                    }
                    if (presentable) {
                        LCUpdaterEvaluateUpdateNotification();
                    } else {
                        denied();
                    }
                });
            });
        } else {
            denied();
        }
    });
}

/// Per-snapshot match index. Cell rendering calls
/// MatchForSourceApp per listing; the linear form rebuilt the
/// matches array and rescanned every bound match (recomputing
/// both source keys per SameListing) for every listing —
/// O(listings x matches) with heavy constants on each tab
/// switch / scroll through a large source.
///
/// Two cache layers with different invalidation:
/// - Snapshot layer (library candidates, first app per source
///   key, first match / installed app per bundle): depends
///   only on the snapshot's immutable library/matches, keyed
///   by snapshot identity.
/// - Claims layer (which listing each bound match attributes
///   to, via binding + alias winner): depends on stored
///   bindings/aliases, which change under a live snapshot
///   during refresh (auto-bind, alias record, unlink, config
///   restore). Keyed by snapshot identity AND the service
///   state generation, which bumps on every such mutation;
///   keying by snapshot alone kept attributing from stale
///   state until the next snapshot published. The generation
///   is captured before building, so a mutation mid-build
///   leaves the stored generation behind the current one and
///   the next lookup rebuilds instead of caching mixed state.
@interface LCUpdaterMatchIndexEntry : NSObject
@property (nonatomic, weak) LCUpdaterSnapshot *snapshot;
@property (nonatomic, strong) NSArray<NSDictionary *> *candidates;
@property (nonatomic, strong) NSArray<LCSourceApp *> *candidateApps;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCSourceApp *> *firstAppBySourceKey;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCAppUpdateMatch *> *matchByBundle;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCInstalledApp *> *installedByBundle;
@property (nonatomic, strong) NSArray<LCAppUpdateMatch *> *boundMatches;
@property (nonatomic, assign) NSUInteger claimsGeneration;
@property (nonatomic, strong)
    NSDictionary<NSString *, NSArray<NSDictionary *> *>
        *claimsBySourceKey;
/// Exact-object claims (bound/winner listing pointer -> claim),
/// preserving SameListing's pointer-identity shortcut for a
/// listing whose source key is empty and so has no bucket.
@property (nonatomic, strong)
    NSMapTable<LCSourceApp *, NSDictionary *> *claimsByListing;
@property (nonatomic, strong)
    NSMutableDictionary<NSString *, NSDictionary *> *boundCache;
@property (nonatomic, strong)
    NSMutableDictionary<NSString *, NSDictionary *> *winnerCache;
@property (nonatomic, assign) NSUInteger cacheAliasGeneration;
@property (nonatomic, copy) NSString *displaySignature;
@end

@implementation LCUpdaterMatchIndexEntry
@end

/// Multi-slot LRU: Installed and Sources (and a detail display
/// copy) alternate between snapshots on every tab switch; the
/// old single slot rebuilt candidates/claims each time, which
/// was the tab-switch hitch on a large library. Entries hold
/// the snapshot weakly; a dead entry's snapshot is nil and
/// never matches a live snapshot, so a recycled address
/// never hits stale data.
static NSMutableArray<LCUpdaterMatchIndexEntry *>
    *LCUpdaterMatchIndexEntries;
static NSArray<NSNumber *> *LCUpdaterMatchIndexOrder;
static const NSUInteger kLCUpdaterMatchIndexCapacity = 4;

static void LCUpdaterMatchIndexPruneDead(void) {
    NSMutableArray<LCUpdaterMatchIndexEntry *> *alive =
        [NSMutableArray array];
    NSMutableArray<NSNumber *> *order = [NSMutableArray array];
    for (LCUpdaterMatchIndexEntry *entry in
             LCUpdaterMatchIndexEntries ?: @[]) {
        if (entry.snapshot) {
            [alive addObject:entry];
            [order addObject:@((uintptr_t)entry.snapshot)];
        }
    }
    LCUpdaterMatchIndexEntries = alive;
    LCUpdaterMatchIndexOrder = order;
}

static void LCUpdaterMatchIndexApplyOrder(void) {
    NSMutableArray<LCUpdaterMatchIndexEntry *> *sorted =
        [NSMutableArray array];
    for (NSNumber *key in LCUpdaterMatchIndexOrder) {
        for (LCUpdaterMatchIndexEntry *candidate in
                 LCUpdaterMatchIndexEntries) {
            if ((uintptr_t)candidate.snapshot ==
                (uintptr_t)key.unsignedLongLongValue) {
                [sorted addObject:candidate];
                break;
            }
        }
    }
    LCUpdaterMatchIndexEntries = sorted;
}

static LCUpdaterMatchIndexEntry *
LCUpdaterMatchIndexEntryForSnapshot(LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return nil;
    }
    // Prune dead entries (weak snapshot nil) so their strong
    // candidate/match payloads do not linger until next store;
    // capacity is 4, so this scan is trivial per cell.
    for (LCUpdaterMatchIndexEntry *entry in
             LCUpdaterMatchIndexEntries ?: @[]) {
        if (!entry.snapshot) {
            LCUpdaterMatchIndexPruneDead();
            break;
        }
    }
    // Already-MRU is the common case.
    if (LCUpdaterMatchIndexEntries.firstObject.snapshot ==
        snapshot) {
        return LCUpdaterMatchIndexEntries.firstObject;
    }
    for (LCUpdaterMatchIndexEntry *entry in
             LCUpdaterMatchIndexEntries) {
        if (entry.snapshot == snapshot) {
            LCUpdaterMatchIndexOrder = LCUpdaterLRUTouchedOrder(
                LCUpdaterMatchIndexOrder,
                @((uintptr_t)snapshot),
                kLCUpdaterMatchIndexCapacity);
            LCUpdaterMatchIndexApplyOrder();
            return entry;
        }
    }
    return nil;
}

static void LCUpdaterMatchIndexStoreEntry(
    LCUpdaterMatchIndexEntry *entry) {
    LCUpdaterMatchIndexPruneDead();
    [LCUpdaterMatchIndexEntries insertObject:entry atIndex:0];
    LCUpdaterMatchIndexOrder = LCUpdaterLRUTouchedOrder(
        LCUpdaterMatchIndexOrder,
        @((uintptr_t)entry.snapshot),
        kLCUpdaterMatchIndexCapacity);
    LCUpdaterMatchIndexApplyOrder();
}

static LCUpdaterMatchIndexEntry *LCUpdaterMatchIndexEnsure(LCUpdaterSnapshot *snapshot) {
    LCUpdaterMatchIndexEntry *cached =
        LCUpdaterMatchIndexEntryForSnapshot(snapshot);
    if (cached.candidates) {
        return cached;
    }
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    NSMutableArray<LCSourceApp *> *candidateApps = [NSMutableArray array];
    NSMutableDictionary<NSString *, LCSourceApp *> *firstByKey =
        [NSMutableDictionary dictionary];
    for (LCSourceApp *sourceApp in snapshot.library ?: @[]) {
        NSString *sourceKey =
            LCUpdaterTargetSourceKeyForSourceApp(sourceApp);
        if (sourceKey.length && !firstByKey[sourceKey]) {
            firstByKey[sourceKey] = sourceApp;
        }
        if (sourceApp.isGitHub) continue;
        for (LCSourceVersion *version in sourceApp.versions ?: @[]) {
            if (!version.downloadURL || !version.version.length) continue;
            LCUpdaterDownloadURLPolicyResult *policy =
                LCUpdaterEvaluateArchiveDownloadURL(
                    version.downloadURL,
                    version.sourceURL ?: sourceApp.sourceURL,
                    sourceApp.isGitHub);
            NSString *assetKey = LCUpdaterCanonicalArchiveURLString(
                policy.resolvedURL ?: version.downloadURL);
            if (!assetKey.length) continue;
            [candidates addObject:@{
                @"sourceKey": sourceKey,
                @"declaredVersion": version.version,
                @"declaredBuild": version.buildVersion ?: @"",
                @"assetKey": assetKey,
            }];
            [candidateApps addObject:sourceApp];
        }
    }
    // First match per installed bundle, updates before
    // up-to-date — the order the linear scan returned.
    NSMutableDictionary<NSString *, LCAppUpdateMatch *> *matchByBundle =
        [NSMutableDictionary dictionary];
    NSMutableArray<LCAppUpdateMatch *> *boundMatches =
        [NSMutableArray array];
    for (NSArray<LCAppUpdateMatch *> *group in
             @[snapshot.updates ?: @[], snapshot.upToDate ?: @[]]) {
        for (LCAppUpdateMatch *match in group) {
            NSString *bundle = LCTrimmedBundleIdentifier(
                match.installed.bundleIdentifier).lowercaseString;
            if (bundle.length && !matchByBundle[bundle]) {
                matchByBundle[bundle] = match;
            }
            if (match.bound && match.installed) {
                [boundMatches addObject:match];
            }
        }
    }
    NSMutableDictionary<NSString *, LCInstalledApp *>
        *installedByBundle = [NSMutableDictionary dictionary];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        NSString *bundle = LCTrimmedBundleIdentifier(
            app.bundleIdentifier).lowercaseString;
        if (bundle.length && !installedByBundle[bundle]) {
            installedByBundle[bundle] = app;
        }
    }
    LCUpdaterMatchIndexEntry *entry = cached ?:
        [[LCUpdaterMatchIndexEntry alloc] init];
    entry.snapshot = snapshot;
    entry.candidates = candidates;
    entry.candidateApps = candidateApps;
    entry.firstAppBySourceKey = firstByKey;
    entry.matchByBundle = matchByBundle;
    entry.installedByBundle = installedByBundle;
    entry.boundMatches = boundMatches;
    if (!entry.boundCache) {
        entry.boundCache = [NSMutableDictionary dictionary];
    }
    if (!entry.winnerCache) {
        entry.winnerCache = [NSMutableDictionary dictionary];
    }
    if (!cached) {
        LCUpdaterMatchIndexStoreEntry(entry);
    }
    return entry;
}

static LCAppUpdateMatch *LCUpdaterMatchForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier);
    if (!snapshot || bundle.length == 0) {
        return nil;
    }
    return LCUpdaterMatchIndexEnsure(snapshot)
        .matchByBundle[bundle.lowercaseString];
}

static LCInstalledApp *LCUpdaterInstalledAppForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier);
    if (!snapshot || bundle.length == 0) {
        return nil;
    }
    return LCUpdaterMatchIndexEnsure(snapshot)
        .installedByBundle[bundle.lowercaseString];
}

/// Same source listing? Pointer identity first, then stable
/// source key + app name + declared bundle (a status-page copy
/// of a library app is the same listing, not a different app
/// from the same source).
static BOOL LCUpdaterSourceAppsSameListing(LCSourceApp *a,
                                           LCSourceApp *b) {
    if (!a || !b) {
        return NO;
    }
    if (a == b) {
        return YES;
    }
    return LCUpdaterListingIdentityMatches(
        LCUpdaterTargetSourceKeyForSourceApp(a), a.name,
        a.bundleIdentifier,
        LCUpdaterTargetSourceKeyForSourceApp(b), b.name,
        b.bundleIdentifier);
}

/// One claim entry: @{match, name, bundle} for a listing the
/// match attributes to, bucketed under that listing's source
/// key. A bound match claims its bound listing, and — when
/// alias attribution wins — its alias-winner listing; entries
/// stay in match order within each bucket, so the first
/// claiming match for a listing is the one the linear scan
/// returned.
static void LCUpdaterClaimsAdd(
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *claims,
    NSMapTable<LCSourceApp *, NSDictionary *> *byListing,
    LCAppUpdateMatch *match, NSUInteger order, LCSourceApp *listing) {
    if (!listing) {
        return;
    }
    NSDictionary *claim = @{
        @"match": match,
        @"order": @(order),
        @"name": listing.name ?: @"",
        @"bundle": listing.bundleIdentifier ?: @"",
    };
    if (![byListing objectForKey:listing]) {
        [byListing setObject:claim forKey:listing];
    }
    NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(listing);
    if (!sourceKey.length) {
        return; // No bucket: SameListing matches empty keys
                // only by pointer identity, handled above.
    }
    NSMutableArray<NSDictionary *> *bucket = claims[sourceKey];
    if (!bucket) {
        bucket = [NSMutableArray array];
        claims[sourceKey] = bucket;
    }
    [bucket addObject:claim];
}

static LCUpdaterMatchIndexEntry *LCUpdaterClaimsEnsure(LCUpdaterSnapshot *snapshot) {
    LCUpdaterMatchIndexEntry *entry =
        LCUpdaterMatchIndexEnsure(snapshot);
    NSUInteger generation =
        [[LCUpdaterService sharedService] stateGeneration];
    if (entry.claimsGeneration == generation &&
        entry.claimsBySourceKey) {
        return entry;
    }
    // Resolution caches surviving claims rebuilds: the state
    // generation also bumps for changes that cannot move
    // attribution (ignore/follow/unlock), and rescanning the
    // library + evidence candidates for every bound match on
    // each such bump would reintroduce the hitch. Bound apps
    // are reused while the stored binding is unchanged;
    // alias winners while the alias generation is unchanged.
    // Both are snapshot-scoped (listings come from its
    // library) and captured before building, like the claims
    // generation, so a mid-build mutation rebuilds next time.
    NSMutableDictionary<NSString *, NSDictionary *> *boundCache =
        entry.boundCache;
    NSMutableDictionary<NSString *, NSDictionary *> *winnerCache =
        entry.winnerCache;
    NSUInteger aliasGeneration =
        LCUpdaterInstalledReleaseAliasGeneration();
    if (entry.cacheAliasGeneration != aliasGeneration) {
        [winnerCache removeAllObjects];
        entry.cacheAliasGeneration = aliasGeneration;
    }
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *claims = [NSMutableDictionary dictionary];
    NSMapTable<LCSourceApp *, NSDictionary *> *byListing =
        [NSMapTable weakToStrongObjectsMapTable];
    NSUInteger order = 0;
    for (LCAppUpdateMatch *match in entry.boundMatches) {
        order++;
        NSString *bundleKey = match.installed.bundleIdentifier ?: @"";
        NSDictionary *binding = [[LCUpdaterService sharedService]
            appBindingForBundleIdentifier:
                match.installed.bundleIdentifier];
        NSDictionary *cachedBound = boundCache[bundleKey];
        LCSourceApp *bound = nil;
        id cachedBinding = cachedBound[@"binding"];
        if (cachedBound &&
            ((cachedBinding == [NSNull null] && !binding) ||
             [cachedBinding isEqual:binding])) {
            bound = cachedBound[@"app"] == [NSNull null]
                ? nil : cachedBound[@"app"];
        } else {
            bound = [[LCUpdaterService sharedService]
                boundSourceAppForInstalledApp:match.installed
                                    inLibrary:snapshot.library ?: @[]];
            boundCache[bundleKey] = @{
                @"binding": binding ?: [NSNull null],
                @"app": bound ?: [NSNull null],
            };
        }
        LCUpdaterClaimsAdd(claims, byListing, match, order, bound);
        // Alias-derived match: the single freshest proven
        // origin wins — most-recent GitHub alias vs freshest
        // JSON exact-asset evidence across the whole library,
        // ranked exactly as Service matching. An older fork
        // alias (GitHub or JSON) must not claim the app, and
        // a JSON source key shared by every listing never
        // reverse-matches without the exact proven asset. A
        // manual binding, or a fresher auto binding to
        // another source, outranks alias evidence.
        NSDictionary *cachedWinner = winnerCache[bundleKey];
        LCSourceApp *winnerApp = nil;
        NSString *winnerSourceKey = nil;
        NSTimeInterval winnerAt = 0;
        if (cachedWinner) {
            winnerApp = cachedWinner[@"app"] == [NSNull null]
                ? nil : cachedWinner[@"app"];
            winnerSourceKey = cachedWinner[@"sourceKey"] == [NSNull null]
                ? nil : cachedWinner[@"sourceKey"];
            winnerAt = [cachedWinner[@"at"] doubleValue];
        } else {
            winnerSourceKey =
                LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
                    match.installed.bundleIdentifier, &winnerAt);
            if (winnerSourceKey.length) {
                winnerApp = entry.firstAppBySourceKey[winnerSourceKey];
                if (!winnerApp) {
                    winnerSourceKey = nil;
                    winnerAt = 0;
                }
            }
            NSDictionary *evidence =
                LCUpdaterInstalledReleaseAliasExactAssetEvidence(
                    match.installed.bundleIdentifier,
                    entry.candidates);
            if (evidence) {
                NSTimeInterval at =
                    [evidence[@"recordedAt"] doubleValue];
                NSString *sourceKey = evidence[@"sourceKey"];
                if (!winnerApp || at > winnerAt ||
                    (at == winnerAt &&
                     [sourceKey compare:winnerSourceKey] ==
                         NSOrderedAscending)) {
                    winnerApp = entry.candidateApps[
                        [evidence[@"index"] unsignedIntegerValue]];
                    winnerSourceKey = sourceKey;
                    winnerAt = at;
                }
            }
            winnerCache[bundleKey] = @{
                @"app": winnerApp ?: [NSNull null],
                @"sourceKey": winnerSourceKey ?: [NSNull null],
                @"at": @(winnerAt),
            };
        }
        BOOL winnerClaims = winnerApp &&
            ([LCUpdaterBindingSourceKey(binding)
                 isEqualToString:winnerSourceKey] ||
             LCUpdaterAttributionPrefersAlias(
                 binding, winnerSourceKey, winnerAt));
        if (winnerClaims && winnerApp != bound) {
            LCUpdaterClaimsAdd(claims, byListing, match, order, winnerApp);
        }
    }
    entry.claimsGeneration = generation;
    entry.claimsBySourceKey = claims;
    entry.claimsByListing = byListing;
    return entry;
}

/// Match for a source app (#32): binding/alias attribution
/// first, declared bundle-ID last — mirroring Service
/// matching. A fork declaring the correct bundle must not
/// claim an app bound/aliased to the official source, and a
/// JSON listing attributes by exact proven asset, never by
/// its shared source key alone.
LCAppUpdateMatch *LCUpdaterMatchForSourceApp(
    LCUpdaterSnapshot *snapshot, LCSourceApp *app) {
    if (!snapshot || !app) {
        return nil;
    }
    LCUpdaterMatchIndexEntry *entry =
        LCUpdaterClaimsEnsure(snapshot);
    NSDictionary *pointerClaim =
        [entry.claimsByListing objectForKey:app];
    NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(app);
    if (sourceKey.length) {
        for (NSDictionary *claim in
                 entry.claimsBySourceKey[sourceKey] ?: @[]) {
            // Bucket already pins the source key; name/bundle
            // decide, exactly as SameListing did. Bucket order
            // is match order, but an exact-object claim from
            // an earlier match outranks a later bucket claim.
            if (pointerClaim &&
                [pointerClaim[@"order"] unsignedIntegerValue] <
                    [claim[@"order"] unsignedIntegerValue]) {
                return pointerClaim[@"match"];
            }
            if (LCUpdaterListingIdentityMatches(
                    sourceKey, claim[@"name"], claim[@"bundle"],
                    sourceKey, app.name, app.bundleIdentifier)) {
                return claim[@"match"];
            }
        }
    }
    if (pointerClaim) {
        return pointerClaim[@"match"];
    }
    LCAppUpdateMatch *declared =
        LCUpdaterMatchForBundleIdentifier(snapshot,
                                          app.bundleIdentifier);
    // The installed app is attributed to another source
    // (binding/alias above did not claim this listing): a
    // correct declared bundle alone must not claim it.
    return declared.bound ? nil : declared;
}

LCInstalledApp *LCUpdaterInstalledAppForSourceApp(
    LCUpdaterSnapshot *snapshot, LCSourceApp *app) {
    LCAppUpdateMatch *match =
        LCUpdaterMatchForSourceApp(snapshot, app);
    if (match.installed) {
        return match.installed;
    }
    // No match for this listing: fall back to the declared
    // bundle only when that installed app is not attributed
    // to another source, or every source declaring the
    // bundle would claim it on its detail page.
    LCAppUpdateMatch *declared =
        LCUpdaterMatchForBundleIdentifier(snapshot,
                                          app.bundleIdentifier);
    if (declared.bound) {
        return nil;
    }
    return LCUpdaterInstalledAppForBundleIdentifier(
        snapshot, app.bundleIdentifier);
}

/// Bundle identity to key an install/detail flow by for a
/// source app: the installed app's bundle when one is matched
/// (bound X over declared Y/nil), else the declared bundle.
NSString *LCUpdaterEffectiveBundleForSourceApp(
    LCSourceApp *app, LCInstalledApp *installed) {
    return installed.bundleIdentifier.length
        ? installed.bundleIdentifier : app.bundleIdentifier;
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
UIView *LCMakeTabHeader(CGFloat width,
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
            // Centered on the full row content (title + detail),
            // not the title's first line, which sat visibly high.
            [_statusDot.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_statusDot.widthAnchor constraintEqualToConstant:8],
            [_statusDot.heightAnchor constraintEqualToConstant:8],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:10],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.leadingAnchor constant:-8],
            [_badgeLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-4],
            [_badgeLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_detailLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            // Trailing stops at the badge's leading edge: the badge
            // is centered on the full row now, so detail text
            // extending under it would overprint the badge.
            [_detailLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.leadingAnchor constant:-8],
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
CGFloat LCUpdaterGridCellHeight(void) {
    CGFloat height = 8 + 48 + 4 + 8;
    height += ceil(LCScaledFont(13, UIFontWeightSemibold).lineHeight);
    height += 2 + ceil(LCScaledMono(12, UIFontWeightMedium).lineHeight);
    height += 2 + ceil(LCScaledFont(11, UIFontWeightSemibold).lineHeight);
    return height;
}

/// Grid cell for the browse page: icon, name, version, status. No
/// source line and no install pill — 68x30 does not fit a grid cell;
/// tapping opens the version-history page like a list row does.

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

NSArray<LCSourceStatus *> *LCUpdaterAllSourceStatuses(LCUpdaterSnapshot *snapshot) {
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

NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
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
    LCUpdaterSigNumber(sig, version.displaySize);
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

/// Signature cached on the snapshot's LRU entry: both tab
/// controllers compute it for every broadcast snapshot, and
/// hashing a 512-app library twice per tick is pure waste
/// when the snapshot object is unchanged.
NSString *LCUpdaterSnapshotDisplaySignatureCached(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot) { return nil; }
    LCUpdaterMatchIndexEntry *entry =
        LCUpdaterMatchIndexEntryForSnapshot(snapshot);
    if (entry.displaySignature) {
        return entry.displaySignature;
    }
    NSString *signature = LCUpdaterSnapshotDisplaySignature(snapshot);
    if (!entry) {
        entry = [[LCUpdaterMatchIndexEntry alloc] init];
        entry.snapshot = snapshot;
        entry.boundCache = [NSMutableDictionary dictionary];
        entry.winnerCache = [NSMutableDictionary dictionary];
        LCUpdaterMatchIndexStoreEntry(entry);
    }
    entry.displaySignature = signature;
    return signature;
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

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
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

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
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

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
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

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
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
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(snapshot, app);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForSourceApp(snapshot, app);
    return LCUpdaterResolveSourceTargetForInstalledBundle(
        LCUpdaterTargetSourceFromSourceApp(app),
        installed.bundleIdentifier,
        installed.version, installed.buildVersion);
}

LCUpdaterTargetResolution *LCUpdaterResolutionForMatch(LCAppUpdateMatch *match) {
    if (match.targetResolution) {
        return match.targetResolution;
    }
    return LCUpdaterResolveAggregateTarget(@[], match.installed.version, match.installed.buildVersion);
}

static LCInstalledApp *LCUpdaterInstalledForResolution(LCAppUpdateMatch *match,
                                                       LCInstalledApp *installed) {
    return match.installed ?: installed;
}

LCSourceVersion *LCUpdaterTargetVersionForResolution(LCUpdaterTargetResolution *resolution) {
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
    return LCUpdaterResolveSourceTargetForInstalledBundle(source, installed.bundleIdentifier, installed.version, installed.buildVersion);
}

/// Current-state version text for a resolution: actual
/// installed version/build with the plain declared tag when
/// they differ (release alias), declared display otherwise.
/// Every surface that would otherwise print the tag alone for
/// a Current target goes through here.
NSString *LCUpdaterResolutionCurrentVersionString(
    LCUpdaterTargetResolution *resolution,
    LCInstalledApp *installed) {
    LCSourceVersion *target =
        LCUpdaterTargetVersionForResolution(resolution);
    return LCUpdaterCurrentVersionDisplay(
        installed.version, installed.buildVersion,
        resolution.targetCandidate.version,
        resolution.targetCandidate.buildVersion,
        target.displayVersion ?:
            resolution.targetCandidate.version);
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
            return LCLocalizedFormat(@"Up to date: %@",
                LCUpdaterResolutionCurrentVersionString(resolution,
                                                        installed));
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
NSString *LCUpdaterGridPlainVersion(LCUpdaterTargetResolution *resolution,
                                           LCInstalledApp * _Nullable installed,
                                           NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    // Current grid cells pair this with "Up to date": the tag
    // alone would read as the installed version under an
    // alias, and the full actual (tag) form is too wide for
    // the fixed grid label, so show the actual plain version.
    if (resolution.state == LCUpdaterTargetStateCurrent) {
        NSString *actual = [installed.version
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (actual.length) {
            return actual;
        }
    }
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
    NSString *version = LCUpdaterGridPlainVersion(resolution, installed, nil);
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

NSString *LCUpdaterResolutionActionTitle(LCUpdaterTargetResolution *resolution) {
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

NSString *LCUpdaterResolutionVersionString(LCUpdaterTargetResolution *resolution,
                                                  NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.displayVersion ?: resolution.targetCandidate.version;
    if (version.length == 0) {
        version = fallback;
    }
    return version.length ? version : LCLocalized(@"No Version Available");
}

/// Version text for list rows: Current rows show actual (tag)
/// under an alias instead of the tag alone; every other state
/// keeps the target displayVersion (update/install rows name
/// what would be installed, where the tag is correct).
NSString *LCUpdaterResolutionListVersionString(
    LCUpdaterTargetResolution *resolution,
    LCInstalledApp *installed,
    NSString * _Nullable fallback) {
    if (resolution.state == LCUpdaterTargetStateCurrent) {
        return LCUpdaterResolutionCurrentVersionString(resolution,
                                                       installed);
    }
    return LCUpdaterResolutionVersionString(resolution, fallback);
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


@interface LCUpdaterAddSourceViewController : UIViewController <UITextViewDelegate>
/// Tabs the sheet was presented from, captured at presentation
/// time: routing a tweak repo dismisses the sheet and opens
/// the unified import on the Tweaks tab, and a dismissed sheet
/// can no longer reach the tabs through its presenter chain.
@property (nonatomic, weak, nullable) UITabBarController *hostTabs;
@end


/// 1.5.21: Settings-style single-choice list (checkmark on the current
/// value, explanation as the section footer). Replaces action sheets
/// whose long message iOS 26 renders as oversized capsules that clip
/// the explanation and the last option.
@interface LCUpdaterChoiceViewController : UITableViewController
/// Modal fallback (no navigation controller to pop): show a Cancel
/// button so the page is never a dead end.
@property (nonatomic) BOOL showsCancelButton;
/// Push-style choice: tapping the already-checked row still
/// fires onSelect (which pops/dismisses) instead of doing
/// nothing. Settings-style pages leave this off.
@property (nonatomic) BOOL allowsReselect;
/// Clears the selection (a cancelled pop must leave the page usable).
- (void)resetSelection;
- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect;
@end


/// Action-style choice list (link source / choose asset / restore):
/// pushes LCUpdaterChoiceViewController with nothing pre-selected,
/// pops it on selection, and only then runs the handler, so handlers
/// that present alerts or dismiss their own page act on the host page
/// again instead of underneath the choice list. Falls back to a
/// modal presentation when the host has no navigation controller.
static void LCUpdaterPushChoiceAttempt(UIViewController *host, NSString *title,
                                       NSArray<NSString *> *options,
                                       NSInteger selectedIndex,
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
                LCUpdaterPushChoiceAttempt(host, title, options,
                                           selectedIndex, onSelect,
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
        selectedIndex:selectedIndex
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
    choice.allowsReselect = YES;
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
void LCUpdaterPushChoice(UIViewController *host, NSString *title,
                                NSArray<NSString *> *options,
                                void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, -1, onSelect, 0, 3);
}
/// Choice page with a current value: checkmark on
/// `selectedIndex` (Language / Provider / Model / bound
/// source). Action-only choices keep the -1 variant.
void LCUpdaterPushChoiceSelected(UIViewController *host, NSString *title,
                                        NSArray<NSString *> *options,
                                        NSInteger selectedIndex,
                                        void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, selectedIndex,
                               onSelect, 0, 3);
}
void LCUpdaterPushChoiceWhenFree(UIViewController *host,
                                        NSString *title,
                                        NSArray<NSString *> *options,
                                        void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, -1, onSelect, 0, 100);
}


UIView *LCMakeAppSummaryHeader(CGFloat width,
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
                                      NSString *latestLine,
                                      NSString *fileSizeLine) {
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
    UILabel *fileSize = [[UILabel alloc] init];
    fileSize.translatesAutoresizingMaskIntoConstraints = NO;
    fileSize.font = LCScaledFont(13, UIFontWeightRegular);
    fileSize.textColor = [UIColor secondaryLabelColor];
    fileSize.numberOfLines = 0;
    fileSize.adjustsFontForContentSizeCategory = YES;
    [fileSize setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    fileSize.text = fileSizeLine;
    fileSize.hidden = fileSizeLine.length == 0;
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
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, tagline, bundle, version, status, latest, fileSize, sources]];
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
    /// Archived IPAs scanned once per page load/reload, only when
    /// a version actually needs the actual-size fallback (every
    /// declared size present = no scan at all). Invalidated on
    /// snapshot refresh and on return to the page.
    NSArray<LCUpdaterArchivedIPA *> *_archivedIPAsCache;
    BOOL _archivedIPAsLoaded;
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
        // Installed identity wins over the source-declared
        // bundle: a bound source declaring nil/Y for installed
        // X must key install/ignore/follow/alias flows by X.
        _bundleIdentifier = [LCTrimmedBundleIdentifier(
            installed.bundleIdentifier.length
                ? installed.bundleIdentifier : bundleIdentifier) copy];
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
    // Discoverable Manage entry (grid only had long-press);
    // shown for unmatched apps too so they can link a source.
    // Sources detail (no installed app) still gets the Follow
    // menu when the source app carries a bundle ID.
    [self refreshDetailNavigationButtons];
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
        _resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
            LCUpdaterTargetSourceFromSourceApp(self.selectedSourceApp),
            _installed.bundleIdentifier,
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
        _installed.bundleIdentifier.length
            ? _installed.bundleIdentifier
            : (_bundleIdentifier.length ? _bundleIdentifier
                : self.selectedSourceApp.bundleIdentifier)).lowercaseString;
    LCAppUpdateMatch *newMatch = bundle.length
        ? LCUpdaterMatchForBundleIdentifier(snapshot, bundle) : nil;
    if (!newMatch && self.selectedSourceApp) {
        // Bound source declaring nil/Y: resolve through the
        // binding to installed X instead of losing the match.
        newMatch = LCUpdaterMatchForSourceApp(
            snapshot, self.selectedSourceApp);
    }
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
        NSString *groupBundle = LCTrimmedBundleIdentifier(
            self.selectedSourceApp.bundleIdentifier.length
                ? self.selectedSourceApp.bundleIdentifier
                : bundle).lowercaseString;
        if (hadPicker && groupBundle.length) {
            for (LCSourceApp *candidate in snapshot.library) {
                if ([LCTrimmedBundleIdentifier(candidate.bundleIdentifier)
                        .lowercaseString isEqualToString:groupBundle]) {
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
                BOOL sameApp = LCUpdaterSourceAppsSameListing(
                        candidate, old) ||
                    (bundle.length
                    ? [LCTrimmedBundleIdentifier(candidate.bundleIdentifier)
                          .lowercaseString isEqualToString:bundle]
                    : [candidate.name isEqualToString:old.name ?: @""]);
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
            _resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
                LCUpdaterTargetSourceFromSourceApp(rebound),
                _installed.bundleIdentifier,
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
    _archivedIPAsCache = nil;
    _archivedIPAsLoaded = NO;
    [self refreshDetailNavigationButtons];
    [self reloadAppHeader];
    [self.tableView reloadData];
}
/// Bundle ID this detail page can follow by, or nil when there is
/// no stable identity: a source app without a bundle ID can be
/// browsed/installed but never matched to an installed app or a
/// later source version, so it gets no Follow entry instead of a
/// dead one. LCAppUpdater itself (bound/added as an app source)
/// is announced by the plugin update check, so it gets none
/// either.
- (NSString *)followBundleIdentifier {
    LCSourceApp *sourceApp = self.selectedSourceApp
        ?: _sourceApps.firstObject ?: _match.sourceApp;
    NSString *bundle = _installed.bundleIdentifier.length
        ? _installed.bundleIdentifier
        : (sourceApp.bundleIdentifier.length
            ? sourceApp.bundleIdentifier : _bundleIdentifier);
    NSMutableArray<LCSourceApp *> *pageSources = [NSMutableArray array];
    if (self.selectedSourceApp) {
        [pageSources addObject:self.selectedSourceApp];
    }
    [pageSources addObjectsFromArray:_sourceApps ?: @[]];
    BOOL selfPlugin = LCUpdaterMatchOrSourcesAreSelfPlugin(
        _match, pageSources,
        [LCUpdaterService sharedService].latestSnapshot, bundle);
    return LCUpdaterFollowEntryVisible(bundle, selfPlugin)
        ? bundle : nil;
}
- (NSString *)followAppName {
    if (_installed.displayName.length) {
        return _installed.displayName;
    }
    LCSourceApp *sourceApp = self.selectedSourceApp
        ?: _sourceApps.firstObject ?: _match.sourceApp;
    return sourceApp.name.length ? sourceApp.name : _pageTitle;
}
- (void)refreshDetailNavigationButtons {
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray array];
    if (_installed) {
        [items addObject:LCSymbolBarItem(@"gearshape",
            LCLocalized(@"Manage"), self, @selector(openManage))];
    }
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
    NSString *followBundle = [self followBundleIdentifier];
    if (followBundle.length) {
        // Binding equivalents: following installed X shows
        // Unfollow on source bundle Y's page, and vice versa.
        BOOL followed = LCUpdaterFollowedKeyForBundle(
            followBundle,
            [LCUpdaterService sharedService].latestSnapshot) != nil;
        [actions addObject:[UIAction
            actionWithTitle:followed ? LCLocalized(@"Unfollow")
                                     : LCLocalized(@"Follow")
                      image:[UIImage systemImageNamed:
                          followed ? @"star.fill" : @"star"]
                 identifier:nil
                    handler:^(__unused UIAction *action) {
                        LCUpdaterVersionsViewController *controller =
                            weakSelf;
                        if (!controller) {
                            return;
                        }
                        NSString *bundle =
                            [controller followBundleIdentifier];
                        // Equivalents travel with the toggle:
                        // unfollow removes every identity of
                        // the app, never just the followed one,
                        // and follow never records a second
                        // identity beside an existing one.
                        LCUpdaterToggleFollowApp(controller,
                            [controller followAppName],
                            bundle,
                            LCUpdaterFollowEquivalentKeysForBundle(
                                bundle,
                                [LCUpdaterService sharedService]
                                    .latestSnapshot), ^{
                            [controller
                                refreshDetailNavigationButtons];
                        });
                    }]];
    }
    if (_installed.bundleIdentifier.length) {
        NSDictionary *ignoredEntry = [[LCUpdaterService sharedService]
            ignoredEntryForBundleIdentifier:_bundleIdentifier];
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
    }
    if (actions.count) {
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
    [self refreshDetailNavigationButtons];
    // Returning from translation settings may have added a key or
    // changed the UI language: re-sync and auto-translate now.
    // A download may also have archived an IPA meanwhile, which
    // can newly provide an actual-size fallback: rescan lazily.
    _archivedIPAsCache = nil;
    _archivedIPAsLoaded = NO;
    // A release alias may have been recorded while this page
    // was off-screen (install confirmed in LiveContainer):
    // recompute the direct resolution so it stops showing
    // "Update available" for the release just installed.
    if (_directSource && self.selectedSourceApp) {
        _resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
            LCUpdaterTargetSourceFromSourceApp(self.selectedSourceApp),
            _installed.bundleIdentifier,
            _installed.version, _installed.buildVersion);
    }
    [self reloadAppHeader];
    [self.tableView reloadData];
}
/// Declared size if valid, else the archived IPA's actual size
/// for this page's bundle (scanned once, then cached for the
/// header and every version row).
- (NSNumber *)displaySizeForVersion:(LCSourceVersion *)version {
    if (!version) {
        return nil;
    }
    NSNumber *declared = LCUpdaterNormalizedDeclaredSize(version.size) ?:
        LCUpdaterNormalizedDeclaredSize(version.displaySize);
    if (declared) {
        return declared;
    }
    if (!_archivedIPAsLoaded) {
        _archivedIPAsLoaded = YES;
        _archivedIPAsCache = [[LCUpdaterAppDownloadManager sharedManager]
            archivedIPAs];
    }
    NSString *bundle = _bundleIdentifier.length
        ? _bundleIdentifier
        : (_installed.bundleIdentifier.length
            ? _installed.bundleIdentifier
            : self.selectedSourceApp.bundleIdentifier);
    return LCUpdaterDisplaySizeForVersion(version, bundle,
                                          _archivedIPAsCache);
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
    _resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
        LCUpdaterTargetSourceFromSourceApp(app),
        _installed.bundleIdentifier,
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
    // The Follow menu gates on the picked source (self-plugin /
    // blank bundle): refresh it, or it stays stale across the
    // source switch.
    [self refreshDetailNavigationButtons];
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
    // Sources detail also pins a Latest line (version/date);
    // every detail header pins the labeled file-size line below.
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
        latestLine = [parts componentsJoinedByString:@" · "];
    }
    // Labeled file size on every detail header (Installed
    // aggregate and Sources direct alike): the target/latest
    // downloadable version's size, falling back to the latest
    // version when nothing is downloadable (e.g. locked).
    LCSourceVersion *sizeVersion = target ?: _versions.firstObject;
    NSString *fileSizeLine = LCUpdaterFileSizeLine(
        [self displaySizeForVersion:sizeVersion]);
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
                                             latestLine,
                                             fileSizeLine));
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
    NSString *size = LCFormatSize([self displaySizeForVersion:version]);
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
            LCUpdaterPresentResult(controller, alert);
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
    if (!sameDownload) {
        // A different download in this cell (reuse without
        // prepareForReuse, or an in-place swap) must never
        // inherit the previous bar value or its animation.
        [self.progressView.layer removeAllAnimations];
        [self.progressView setProgress:0 animated:NO];
        _shownProgress = 0;
    }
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
            [self.progressView.layer removeAllAnimations];
            [self.progressView setProgress:0 animated:NO];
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
            [self.progressView.layer removeAllAnimations];
            [self.progressView setProgress:0 animated:NO];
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


/// Install (or roll back to) an archived IPA through the existing
/// confirm flow: backup status first, verify, then the same
/// file:// handoff as a fresh download. LiveContainer does the
/// replace and shows its own replace dialog; the plugin never
/// swaps .app folders itself. A rollback is an explicit older
/// install only — it never touches the update badge or the app's
/// ignore state. Before the confirm sheet, the archived copy of
/// the currently installed version (when one exists, and is not
/// the file being installed) is designated the protected
/// pre-update backup, so rolling back can itself be undone;
/// cancelling releases that protection.
void LCUpdaterInstallArchivedIPA(
    UIViewController *host, LCUpdaterArchivedIPA *archived,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    UIImage * _Nullable installedIcon,
    void (^ _Nullable onArchivesChanged)(void)) {
    if (!host || !archived.filePath.length) {
        return;
    }
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    BOOL rollback = [manager isRollbackArchive:archived
                              installedVersion:installedVersion
                                installedBuild:installedBuild];
    NSString *backupPath = nil;
    NSString *backupDesignation = nil;
    NSString *backupStatus = nil;
    BOOL backupWarning = NO;
    NSString *archivedCleanVersion = nil;
    LCUpdaterSplitArchiveVersion(archived.version,
                                 &archivedCleanVersion, NULL);
    // Whether this install replaces the installed version is
    // judged by the IPA's actual internal version when known,
    // not its declared tag (#32): a tag equal to the installed
    // version can still carry an older IPA whose install needs
    // the backup guard. The declared version still rides the
    // confirm/handoff for alias recording below.
    NSString *effectiveTargetVersion =
        archived.actualVersion.length
            ? archived.actualVersion
            : (archivedCleanVersion ?: archived.version);
    NSString *effectiveTargetBuild =
        archived.actualVersion.length
            ? archived.actualBuild : archived.buildVersion;
    if (LCUpdaterInstallReplacesInstalledVersionBuild(
            installedVersion, installedBuild,
            effectiveTargetVersion,
            effectiveTargetBuild)) {
        BOOL backupProtected = NO;
        LCUpdaterArchivedIPA *backup =
            [manager preparePreUpdateBackupForBundleIdentifier:
                         archived.actualBundleIdentifier.length
                             ? archived.actualBundleIdentifier
                             : archived.bundleIdentifier
                                                currentVersion:
                                                    installedVersion
                                                  currentBuild:
                                                    installedBuild
                                                 targetVersion:
                                                     effectiveTargetVersion
                                                   targetBuild:
                                                     effectiveTargetBuild
                                                 excludingPath:
                                                     archived.filePath
                                                  outProtected:
                                                      &backupProtected
                                              outDesignation:
                                                  &backupDesignation];
        backupPath = backupProtected ? backup.filePath : nil;
        if (!backupProtected) {
            backupDesignation = nil;
        }
        backupStatus = LCUpdaterBackupStatusText(
            backup, backupProtected, installedVersion, &backupWarning);
    }
    NSURL *fileURL = [NSURL fileURLWithPath:archived.filePath];
    __weak UIViewController *weakHost = host;
    NSDictionary *archiveEntry =
        [manager archiveIndexEntryForFileName:archived.fileName];
    // Ordinary Downloads install warns on bundle/version/size
    // mismatch (declared vs actual on the card) and hands off
    // with the actual bundle ID; rollback/backup-guarded stays
    // strict for bundle/unreadable/direction inversion, while
    // a version tag mismatch only warns. Recorded actual
    // size/SHA verification below is integrity and stays
    // strict.
    // Archived-path intent is the IPA's ACTUAL identity: the
    // expected bundle and the confirm's declared version/build
    // are the actual ones, so a tag crossing the installed
    // version cannot direction-invert-block a rollback/
    // reinstall whose actual direction was already judged
    // above, and a declared nil/synthetic bundle cannot
    // strict-block the legit actual bundle. The declared tag
    // still rides the handoff below for alias recording, and
    // the sheet still shows it as the target version.
    LCUpdaterConfirmInstall(host, archived.appName, installedVersion,
        archived.version, nil, nil,
        rollback ? LCLocalized(@"Roll Back") : LCLocalized(@"Install"),
        nil, installedIcon, archived.filePath,
        LCUpdaterEffectiveArchiveBundleIdentifier(
            archived.actualBundleIdentifier,
            archived.bundleIdentifier),
        backupStatus, backupWarning,
        effectiveTargetVersion, effectiveTargetBuild,
        LCSafeNumber(archiveEntry[@"declaredSize"]),
        rollback || backupPath.length > 0, installedBuild,
        ^(NSString *actualBundleIdentifier) {
        // Hold our own pin through the async SHA verify: the
        // confirm sheet releases its pin as soon as this
        // handler returns, and no handoff exists yet — a
        // keep-0 prune in that window deleted the IPA being
        // verified. Released once the handoff is registered
        // (synchronous) or verification fails.
        [manager beginConfirmPresentingForArchiveAtPath:
            archived.filePath];
        void (^releaseVerifyPin)(void) = ^{
            [manager endConfirmPresentingForArchiveAtPath:
                archived.filePath];
        };
        UIViewController *controller = weakHost;
        if (!controller) {
            releaseVerifyPin();
            [manager releasePreUpdateBackupAtPath:backupPath designation:backupDesignation];
            return;
        }
        NSDictionary *entry = archiveEntry;
        NSString *handoffBundle = actualBundleIdentifier.length
            ? actualBundleIdentifier
            : (LCUpdaterEffectiveArchiveBundleIdentifier(
                   archived.actualBundleIdentifier,
                   archived.bundleIdentifier).length
                   ? LCUpdaterEffectiveArchiveBundleIdentifier(
                         archived.actualBundleIdentifier,
                         archived.bundleIdentifier)
                   : LCSafeString(entry[@"bundleIdentifier"]));
        NSNumber *expectedSize = LCSafeNumber(entry[@"actualSize"])
            ?: LCSafeNumber(entry[@"size"]);
        NSString *expectedSHA = LCSafeString(entry[@"actualSHA256"])
            ?: LCSafeString(entry[@"sha256"]);
        [manager verifyArchivedFileAtPath:archived.filePath
                             expectedSize:expectedSize
                           expectedSHA256:expectedSHA
                               completion:^(BOOL valid) {
            UIViewController *strongController = weakHost;
            if (!strongController) {
                releaseVerifyPin();
                [manager releasePreUpdateBackupAtPath:backupPath designation:backupDesignation];
                return;
            }
            if (valid) {
                // Alias facts from the archive index: source
                // key + declared version/build + asset identity
                // persisted at commit. Archives committed before
                // that derive the source key from the canonical
                // source URL and the asset from the canonical
                // download URL, so a Downloads reinstall still
                // records the alias.
                NSString *entryDeclaredVersion =
                    LCSafeString(entry[@"declaredVersion"]);
                NSString *entryDeclaredBuild =
                    LCSafeString(entry[@"declaredBuild"]);
                [manager beginInstallHandoffForPath:archived.filePath
                                   bundleIdentifier:handoffBundle
                                      targetVersion:
                                          entryDeclaredVersion.length
                                              ? entryDeclaredVersion
                                              : (archivedCleanVersion
                                                     ?: archived.version)
                                        targetBuild:
                                          entryDeclaredBuild.length
                                              ? entryDeclaredBuild
                                              : archived.buildVersion
                                          sourceKey:
                                              LCSafeString(entry[@"sourceKey"])
                                                  ?: LCUpdaterSourceKeyFromCanonicalSourceURL(
                                                         LCSafeString(entry[@"canonicalSourceURL"]))
                                           assetKey:
                                              LCSafeString(entry[@"assetKey"])
                                                  ?: LCSafeString(entry[@"canonicalDownloadURL"])
                                         backupPath:backupPath
                                  backupDesignation:backupDesignation];
                releaseVerifyPin();
                LCUpdaterLog(@"Install handoff (archived%@): %@ %@ -> %@",
                             rollback ? @", rollback" : @"",
                             archived.appName, archived.version,
                             archived.filePath);
                // Badge poll target is the actual internal
                // version (effectiveTargetVersion), never the
                // declared tag it may differ from (#32).
                LCDismissAndInstall(strongController, fileURL,
                                    handoffBundle,
                                    effectiveTargetVersion,
                                    effectiveTargetBuild);
                return;
            }
            // S1: the archived file no longer matches its download
            // record — delete it and say so instead of installing it.
            releaseVerifyPin();
            [manager releasePreUpdateBackupAtPath:backupPath designation:backupDesignation];
            LCUpdaterLog(@"Archived IPA failed verification, deleting: %@",
                         archived.filePath);
            [manager deleteArchivedFileAtPath:archived.filePath
                                  completion:^(NSError *deleteError) {
                UIViewController *reloadController = weakHost;
                if (onArchivesChanged) {
                    onArchivesChanged();
                }
                if (reloadController) {
                    NSString *message = deleteError
                        ? LCLocalizedFormat(@"This IPA no longer matches its download record, and it could not be deleted: %@", LCUpdaterLocalizedErrorMessage(deleteError))
                        : LCLocalized(@"This IPA file no longer matches its download record. It has been deleted; please download it again.");
                    UIAlertController *damaged = [UIAlertController
                        alertControllerWithTitle:LCLocalized(@"Downloaded File Damaged")
                                         message:message
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [damaged addAction:[UIAlertAction
                        actionWithTitle:LCLocalized(@"OK")
                                  style:UIAlertActionStyleDefault
                                handler:nil]];
                    LCUpdaterPresentAlertFromController(reloadController,
                                                        damaged);
                }
            }];
        }];
    }, ^{
        [manager releasePreUpdateBackupAtPath:backupPath designation:backupDesignation];
    });
}

@interface LCUpdaterDownloadsViewController : UITableViewController
@end

@implementation LCUpdaterDownloadsViewController {
    NSArray<LCUpdaterAppDownload *> *_downloads;
    NSArray<LCUpdaterArchivedIPA *> *_archives;
    NSMutableSet<NSString *> *_deletingPaths;
    /// Structural change arrived while reload was blocked
    /// (modal presented / delete in flight): reload trailing
    /// once unblocked instead of dropping it.
    BOOL _downloadsDirty;
    BOOL _trailingReloadScheduled;
    NSDictionary<NSString *, NSString *> *_installedVersionsByBundle;
    NSDictionary<NSString *, NSString *> *_installedBuildsByBundle;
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
    _downloadsDirty = NO;
    [[LCUpdaterAppDownloadManager sharedManager] reconcileInstallHandoffs];
    [self reloadFromManager];
}
- (BOOL)downloadsReloadBlocked {
    return self.presentedViewController != nil ||
        _deletingPaths.count > 0;
}
- (void)scheduleTrailingDownloadsReload {
    if (_trailingReloadScheduled) return;
    _trailingReloadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) return;
        controller->_trailingReloadScheduled = NO;
        if (!controller->_downloadsDirty) return;
        if ([controller downloadsReloadBlocked]) {
            [controller scheduleTrailingDownloadsReload];
            return;
        }
        controller->_downloadsDirty = NO;
        [controller reloadFromManager];
    });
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
- (void)downloadsDidChange:(NSNotification *)note {
    if (!self.isViewLoaded) return;
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    NSArray<LCUpdaterAppDownload *> *downloads = [manager allDownloads];
    // Progress ticks only: update visible cells in place, no
    // reload churn. A structural post (archive auto-deleted
    // after a keep-0 install, pruned, backup flag changed)
    // must reload archives even when the downloads list is
    // unchanged — an unrelated paused/failed download still
    // listed otherwise kept the deleted IPA's row on screen.
    BOOL progressOnly =
        [note.userInfo[LCUpdaterAppDownloadsProgressKey] boolValue];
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
    LCUpdaterDownloadsReloadDecision decision =
        LCUpdaterDownloadsReloadDecisionFor(
            progressOnly && sameIdentityAndOrder,
            [self downloadsReloadBlocked]);
    if (decision == LCUpdaterDownloadsReloadIgnoreProgress &&
        downloads.count > 0) {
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
    if (decision == LCUpdaterDownloadsReloadMarkDirty) {
        _downloadsDirty = YES;
        [self scheduleTrailingDownloadsReload];
        return;
    }
    _downloadsDirty = NO;
    [self reloadFromManager];
}
- (void)reloadFromManager {
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    _downloads = [manager allDownloads];
    _archives = [manager archivedIPAs];
    NSMutableDictionary<NSString *, NSString *> *installed =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *installedBuilds =
        [NSMutableDictionary dictionary];
    for (LCInstalledApp *app in
         [LCUpdaterService sharedService].latestSnapshot.installedApps
             ?: @[]) {
        if (app.bundleIdentifier.length && app.version.length) {
            installed[app.bundleIdentifier.lowercaseString] = app.version;
            if (app.buildVersion.length) {
                installedBuilds[app.bundleIdentifier.lowercaseString] =
                    app.buildVersion;
            }
        }
    }
    _installedVersionsByBundle = installed;
    _installedBuildsByBundle = installedBuilds;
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
        NSString *effectiveBundle =
            LCUpdaterEffectiveArchiveBundleIdentifier(
                archived.actualBundleIdentifier,
                archived.bundleIdentifier);
        NSString *installedVersion = effectiveBundle.length
            ? _installedVersionsByBundle[
                  effectiveBundle.lowercaseString] : nil;
        NSString *installedBuild = effectiveBundle.length
            ? _installedBuildsByBundle[
                  effectiveBundle.lowercaseString] : nil;
        BOOL rollback = [[LCUpdaterAppDownloadManager sharedManager]
            isRollbackArchive:archived
             installedVersion:installedVersion
               installedBuild:installedBuild];
        NSString *displayVersion = archived.actualVersion.length
            ? archived.actualVersion : archived.version;
        [cell configureTitle:archived.appName
                 versionFrom:nil
                   versionTo:displayVersion
               emphasizeNew:NO
                  secondary:nil
                     source:nil
                actionTitle:rollback ? LCLocalized(@"Roll Back")
                                     : LCLocalized(@"Install")
                actionStyle:LCPillStylePrimary];
        NSMutableArray<NSString *> *meta = [NSMutableArray array];
        if (archived.preUpdateBackup) {
            [meta addObject:LCLocalized(@"Pre-update backup")];
        }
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
        [cell setActionAccessibilityLabel:rollback
            ? (archived.sourceLabel.length
                ? LCLocalizedFormat(@"Roll back %@ to %@ from %@",
                                   archived.appName, displayVersion,
                                   archived.sourceLabel)
                : LCLocalizedFormat(@"Roll back %@ to %@",
                                   archived.appName, displayVersion))
            : (archived.sourceLabel.length
                ? LCLocalizedFormat(@"Install %@ %@ from %@",
                                   archived.appName, displayVersion,
                                   archived.sourceLabel)
                : LCLocalizedFormat(@"Install %@ %@", archived.appName,
                                    archived.version))];
        NSMutableArray<NSString *> *accessible =
            [NSMutableArray arrayWithObject:
                [NSString stringWithFormat:@"%@ %@", archived.appName,
                                           displayVersion]];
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
- (void)installArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    NSString *installedVersion = nil;
    NSString *installedBuild = nil;
    UIImage *installedIcon = nil;
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    NSString *effectiveBundle =
        LCUpdaterEffectiveArchiveBundleIdentifier(
            archived.actualBundleIdentifier,
            archived.bundleIdentifier);
    if (effectiveBundle.length) {
        for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
            if ([app.bundleIdentifier
                    caseInsensitiveCompare:effectiveBundle] ==
                NSOrderedSame) {
                installedVersion = app.version;
                installedBuild = app.buildVersion;
                installedIcon = app.icon;
                break;
            }
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterInstallArchivedIPA(self, archived, installedVersion,
                                installedBuild, installedIcon, ^{
        [weakSelf reloadFromManager];
    });
}
- (void)confirmClearAll {
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear All Downloads?")
                                                                   message:LCLocalized(@"Deletes all deletable downloaded IPAs. Install- and backup-protected files are kept, with an explanation.")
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


#pragma mark - Storage page (Settings > Data > Storage)

/// Bounded recursive scan of regular files under `roots` for the
/// storage page. Symlinks are never followed or counted (lstat):
/// a planted link must not pull outside files into a clean. Runs
/// on a background queue; `protectedNames` (file names, resume
/// data) marks matching files in-use. Depth and entry count are
/// capped so a pathological tree cannot stall the page.
static NSArray<LCUpdaterStorageItem *> *
LCUpdaterStorageScanRootsProtected(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames,
    NSSet<NSString *> *protectedDirectories);
static NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageScanRoots(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames) {
    return LCUpdaterStorageScanRootsProtected(roots, recursive,
                                              protectedNames, nil);
}

static NSArray<LCUpdaterStorageItem *> *
LCUpdaterStorageScanRootsProtected(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames,
    NSSet<NSString *> *protectedDirectories) {
    NSMutableArray<LCUpdaterStorageItem *> *items = [NSMutableArray array];
    NSUInteger visited = 0;
    for (NSString *root in roots) {
        if (!root.length) {
            continue;
        }
        NSMutableArray<NSArray *> *stack =
            [NSMutableArray arrayWithObject:@[root, @0]];
        while (stack.count && visited < 100000) {
            NSArray *entry = stack.lastObject;
            [stack removeLastObject];
            NSString *path = entry[0];
            NSUInteger depth = [entry[1] unsignedIntegerValue];
            struct stat fileStat;
            if (lstat(path.fileSystemRepresentation, &fileStat) != 0) {
                continue;
            }
            visited++;
            if (S_ISREG(fileStat.st_mode)) {
                // Atomic-write temp files are never counted or
                // cleaned: a writer may still own them.
                if (LCUpdaterStorageIsAtomicTempFileName(
                        path.lastPathComponent)) {
                    continue;
                }
                BOOL protectedName = protectedNames &&
                    [protectedNames containsObject:path.lastPathComponent];
                if (!protectedName && protectedDirectories.count) {
                    NSString *standard =
                        path.stringByStandardizingPath;
                    for (NSString *directory in
                         protectedDirectories) {
                        if ([standard hasPrefix:
                                [directory stringByAppendingString:
                                    @"/"]]) {
                            protectedName = YES;
                            break;
                        }
                    }
                }
                LCUpdaterStorageItem *item = [LCUpdaterStorageItem
                    itemWithPath:path
                            size:(int64_t)fileStat.st_size
                    modifiedDate:[NSDate
                        dateWithTimeIntervalSince1970:
                            (NSTimeInterval)fileStat.st_mtimespec.tv_sec]
                bundleIdentifier:nil
                         version:nil
                      protection:protectedName
                          ? LCUpdaterStorageProtectionInUse
                          : LCUpdaterStorageProtectionNone];
                item.inode = (uint64_t)fileStat.st_ino;
                item.mtimeSec =
                    (int64_t)fileStat.st_mtimespec.tv_sec;
                item.mtimeNsec =
                    (int64_t)fileStat.st_mtimespec.tv_nsec;
                [items addObject:item];
                continue;
            }
            if (!S_ISDIR(fileStat.st_mode) || depth >= 16 ||
                (!recursive && depth > 0)) {
                continue;
            }
            NSArray<NSString *> *names = [[NSFileManager defaultManager]
                contentsOfDirectoryAtPath:path error:nil];
            for (NSString *name in names ?: @[]) {
                [stack addObject:@[
                    [path stringByAppendingPathComponent:name],
                    @(depth + 1)
                ]];
            }
        }
    }
    return items;
}

/// Delete enumerated storage files, re-checking each path at
/// deletion time: it must still be a regular file (not a symlink
/// swapped in since the snapshot) inside one of `roots` (a root
/// may be a single file path, for the translation cache). Returns
/// the bytes actually freed; files created after the snapshot are
/// never touched. Background queue only.
static void LCUpdaterStorageDeleteItems(
    NSArray<LCUpdaterStorageItem *> *items, NSArray<NSString *> *roots,
    NSUInteger *outDeleted, int64_t *outFreed, NSUInteger *outFailed,
    NSUInteger *outKept) {
    NSUInteger deleted = 0;
    NSUInteger failed = 0;
    NSUInteger kept = 0;
    int64_t freed = 0;
    for (LCUpdaterStorageItem *item in items) {
        if (!item.path.length) {
            continue;
        }
        // Re-check in-use protection at deletion: a tweak update
        // or rollback that started after the snapshot keeps its
        // backups; atomic temp files are never deleted.
        if (item.isProtected ||
            LCUpdaterTweakBackupPathIsInUse(item.path) ||
            LCUpdaterStorageIsAtomicTempFileName(
                item.path.lastPathComponent)) {
            kept++;
            continue;
        }
        BOOL removed = NO;
        BOOL gone = NO;
        for (NSString *root in roots) {
            if (!root.length) {
                continue;
            }
            NSError *error = nil;
            // fd-based contained unlink of exactly the snapshotted
            // file (inode+size+mtime): a swapped symlink, a
            // replaced file, or a file changed since the snapshot
            // is kept, never followed outside the root.
            if (LCUpdaterRemoveContainedRegularFileIfUnchanged(
                    item.path, root, item.inode, item.size,
                    item.mtimeSec, item.mtimeNsec, &error)) {
                removed = YES;
                break;
            }
            if (LCUpdaterClassifyArchiveDeleteError(error) ==
                LCUpdaterArchiveDeleteFailureNotFound) {
                gone = YES;
            }
        }
        if (removed) {
            deleted++;
            freed += item.size > 0 ? item.size : 0;
        } else if (!gone) {
            kept++;
        }
    }
    if (outDeleted) { *outDeleted = deleted; }
    if (outFreed) { *outFreed = freed; }
    if (outFailed) { *outFailed = failed; }
    if (outKept) { *outKept = kept; }
}

/// Storage cleanup page: sizes by category (downloaded IPAs,
/// duplicate IPAs, tweak backups, source/icon/translation/other
/// caches), one-tap clean per category behind a confirm card with
/// count + size, protected items always kept (see
/// LCUpdaterStoragePolicy). Sizes are computed off the main
/// thread; the page reloads after every clean and when downloads
/// change.
@interface LCUpdaterStorageViewController : UITableViewController
@end

@implementation LCUpdaterStorageViewController {
    NSDictionary<NSNumber *, NSArray<LCUpdaterStorageItem *> *> *_items;
    NSDictionary<NSNumber *, LCUpdaterStorageSummary *> *_summaries;
    NSDictionary<NSNumber *, NSArray<NSString *> *> *_roots;
    BOOL _loaded;
    BOOL _cleaning;
    NSUInteger _generation;
    NSDate *_lastReload;
    /// Structural change arrived while reload was blocked
    /// (clean/modal/throttle/active download): reload
    /// trailing once unblocked instead of dropping it.
    BOOL _storageDirty;
    BOOL _trailingReloadScheduled;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Storage");
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(downloadsDidChange:)
               name:LCUpdaterAppDownloadsDidChangeNotification
             object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _storageDirty = NO;
    [self reloadSnapshot];
}

- (BOOL)storageReloadBlocked {
    if (_cleaning || self.presentedViewController ||
        (_lastReload &&
         [[NSDate date] timeIntervalSinceDate:_lastReload] < 3.0)) {
        return YES;
    }
    for (LCUpdaterAppDownload *download in
         [[LCUpdaterAppDownloadManager sharedManager] allDownloads]) {
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            return YES;
        }
    }
    return NO;
}

- (void)scheduleTrailingStorageReload {
    if (_trailingReloadScheduled) return;
    _trailingReloadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterStorageViewController *controller = weakSelf;
        if (!controller) return;
        controller->_trailingReloadScheduled = NO;
        if (!controller->_storageDirty) return;
        if ([controller storageReloadBlocked]) {
            [controller scheduleTrailingStorageReload];
            return;
        }
        controller->_storageDirty = NO;
        [controller reloadSnapshot];
    });
}

- (void)downloadsDidChange:(NSNotification *)note {
    // Progress ticks post several times a second while a
    // download runs; archive sizes do not change until it
    // finishes, and that transition posts structurally.
    // Ignore progress outright; a structural post reloads
    // now or, while blocked (clean/modal/throttle/active
    // download), marks dirty and reloads trailing.
    BOOL progressOnly =
        [note.userInfo[LCUpdaterAppDownloadsProgressKey] boolValue];
    LCUpdaterDownloadsReloadDecision decision =
        LCUpdaterDownloadsReloadDecisionFor(
            progressOnly, [self storageReloadBlocked]);
    if (decision == LCUpdaterDownloadsReloadIgnoreProgress) {
        return;
    }
    if (decision == LCUpdaterDownloadsReloadMarkDirty) {
        _storageDirty = YES;
        [self scheduleTrailingStorageReload];
        return;
    }
    _storageDirty = NO;
    [self reloadSnapshot];
}

- (NSArray<NSNumber *> *)categoryOrder {
    return @[
        @(LCUpdaterStorageCategoryDownloadedIPAs),
        @(LCUpdaterStorageCategoryDuplicateIPAs),
        @(LCUpdaterStorageCategoryTweakBackups),
        @(LCUpdaterStorageCategorySourceCache),
        @(LCUpdaterStorageCategoryIconCache),
        @(LCUpdaterStorageCategoryTranslationCache),
        @(LCUpdaterStorageCategoryOtherCaches),
    ];
}

- (NSString *)titleForCategory:(LCUpdaterStorageCategory)category {
    switch (category) {
        case LCUpdaterStorageCategoryDownloadedIPAs:
            return LCLocalized(@"Downloaded IPAs");
        case LCUpdaterStorageCategoryDuplicateIPAs:
            return LCLocalized(@"Duplicate IPAs");
        case LCUpdaterStorageCategoryTweakBackups:
            return LCLocalized(@"Tweak Backups");
        case LCUpdaterStorageCategorySourceCache:
            return LCLocalized(@"Source Cache");
        case LCUpdaterStorageCategoryIconCache:
            return LCLocalized(@"Icon Cache");
        case LCUpdaterStorageCategoryTranslationCache:
            return LCLocalized(@"Translation Cache");
        case LCUpdaterStorageCategoryOtherCaches:
            return LCLocalized(@"Other Caches");
    }
    return LCLocalized(@"Storage");
}

- (NSString *)symbolForCategory:(LCUpdaterStorageCategory)category {
    switch (category) {
        case LCUpdaterStorageCategoryDownloadedIPAs:
            return @"arrow.down.circle";
        case LCUpdaterStorageCategoryDuplicateIPAs:
            return @"doc.on.doc";
        case LCUpdaterStorageCategoryTweakBackups:
            return @"clock.arrow.circlepath";
        case LCUpdaterStorageCategorySourceCache:
            return @"tray.full";
        case LCUpdaterStorageCategoryIconCache:
            return @"photo";
        case LCUpdaterStorageCategoryTranslationCache:
            return @"character.bubble";
        case LCUpdaterStorageCategoryOtherCaches:
            return @"archivebox";
    }
    return @"internaldrive";
}

/// Snapshot every category off the main thread: archives and
/// resume-data protection from the download manager's queue, the
/// file categories by scanning their known roots. Cache roots are
/// exactly the directories the plugin itself writes (source JSON +
/// GitHub releases, icons, translation files, resume data and
/// stray files under Caches/LCAppUpdater); the diagnostics log is
/// not a cache and keeps its own clear action.
- (void)reloadSnapshot {
    NSUInteger generation = ++_generation;
    _lastReload = [NSDate date];
    __weak typeof(self) weakSelf = self;
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    [manager storageArchiveItemsWithCompletion:
        ^(NSArray<LCUpdaterStorageItem *> *archiveItems) {
        [manager storageResumeDataWithCompletion:
            ^(NSString *resumeDirectory,
              NSSet<NSString *> *protectedResumeNames) {
            dispatch_async(
                dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                NSArray<NSString *> *caches =
                    NSSearchPathForDirectoriesInDomains(
                        NSCachesDirectory, NSUserDomainMask, YES);
                NSString *cacheRoot = caches.firstObject ?: @"";
                NSString *pluginCache =
                    [cacheRoot stringByAppendingPathComponent:
                        @"LCAppUpdater"];
                NSArray<NSString *> *sourceRoots = @[
                    [cacheRoot stringByAppendingPathComponent:
                        LCUpdaterJSONCacheDirectoryName],
                    [pluginCache stringByAppendingPathComponent:@"github"],
                ];
                NSArray<NSString *> *iconRoots = @[
                    [pluginCache stringByAppendingPathComponent:@"icons"],
                ];
                NSArray<NSString *> *translationRoots = @[
                    [cacheRoot stringByAppendingPathComponent:
                        @"LCAppUpdaterTranslationCache.v2.json"],
                    [cacheRoot stringByAppendingPathComponent:
                        @"LCAppUpdaterTranslationCache.json"],
                ];
                NSString *tweakBackupsRoot =
                    [[LCUpdaterTweakManager sharedManager]
                        tweakBackupsRootPath];
                NSArray<NSString *> *tweakRoots =
                    tweakBackupsRoot.length ? @[tweakBackupsRoot] : @[];
                // Other caches: resume data (protected while a
                // download still needs it) plus stray regular
                // files directly under Caches/LCAppUpdater.
                NSMutableArray<LCUpdaterStorageItem *> *otherItems =
                    [LCUpdaterStorageScanRoots(
                        resumeDirectory.length ? @[resumeDirectory] : @[],
                        NO, protectedResumeNames) mutableCopy];
                for (LCUpdaterStorageItem *item in
                     LCUpdaterStorageScanRoots(@[pluginCache], NO, nil)) {
                    [otherItems addObject:item];
                }
                NSDictionary<NSNumber *, NSArray<LCUpdaterStorageItem *> *>
                    *items = @{
                    @(LCUpdaterStorageCategoryDownloadedIPAs): archiveItems,
                    @(LCUpdaterStorageCategoryDuplicateIPAs):
                        LCUpdaterStorageDuplicateItems(archiveItems),
                    @(LCUpdaterStorageCategoryTweakBackups):
                        LCUpdaterStorageScanRootsProtected(
                            tweakRoots, YES, nil,
                            LCUpdaterTweakBackupInUseDirectories()),
                    @(LCUpdaterStorageCategorySourceCache):
                        LCUpdaterStorageScanRoots(sourceRoots, NO, nil),
                    @(LCUpdaterStorageCategoryIconCache):
                        LCUpdaterStorageScanRoots(iconRoots, NO, nil),
                    @(LCUpdaterStorageCategoryTranslationCache):
                        LCUpdaterStorageScanRoots(translationRoots, NO, nil),
                    @(LCUpdaterStorageCategoryOtherCaches): otherItems,
                };
                NSMutableDictionary<NSNumber *, LCUpdaterStorageSummary *>
                    *summaries = [NSMutableDictionary dictionary];
                for (NSNumber *key in items) {
                    summaries[key] =
                        LCUpdaterStorageCategorySummary(items[key]);
                }
                NSDictionary<NSNumber *, NSArray<NSString *> *> *roots = @{
                    @(LCUpdaterStorageCategoryTweakBackups): tweakRoots,
                    @(LCUpdaterStorageCategorySourceCache): sourceRoots,
                    @(LCUpdaterStorageCategoryIconCache): iconRoots,
                    @(LCUpdaterStorageCategoryTranslationCache):
                        translationRoots,
                    @(LCUpdaterStorageCategoryOtherCaches):
                        resumeDirectory.length
                            ? @[resumeDirectory, pluginCache]
                            : @[pluginCache],
                };
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterStorageViewController *controller = weakSelf;
                    if (!controller ||
                        generation != controller->_generation) {
                        return;
                    }
                    controller->_items = items;
                    controller->_summaries = summaries;
                    controller->_roots = roots;
                    controller->_loaded = YES;
                    [controller.tableView reloadData];
                });
            });
        }];
    }];
}

- (int64_t)grandTotalBytes {
    // Duplicates are a subset of downloaded IPAs: excluded so the
    // total never counts the same bytes twice.
    NSMutableArray<LCUpdaterStorageSummary *> *summaries =
        [NSMutableArray array];
    for (NSNumber *key in [self categoryOrder]) {
        if (key.integerValue == LCUpdaterStorageCategoryDuplicateIPAs) {
            continue;
        }
        LCUpdaterStorageSummary *summary = _summaries[key];
        if (summary) {
            [summaries addObject:summary];
        }
    }
    return LCUpdaterStorageGrandTotalBytes(summaries);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)[self categoryOrder].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell =
            [tableView dequeueReusableCellWithIdentifier:@"total"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleValue1
              reuseIdentifier:@"total"];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = LCLocalized(@"Total");
        cell.textLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.text = _loaded
            ? LCFormatSize(@([self grandTotalBytes])) : @"…";
        cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
        cell.accessoryType = UITableViewCellAccessoryNone;
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration
                configurationWithPointSize:17
                                    weight:UIImageSymbolWeightMedium];
        cell.imageView.image = [UIImage systemImageNamed:@"internaldrive"
                                       withConfiguration:config];
        cell.imageView.contentMode = UIViewContentModeCenter;
        cell.imageView.tintColor = [UIColor systemBlueColor];
        return cell;
    }
    LCUpdaterStorageCategory category =
        (LCUpdaterStorageCategory)[self categoryOrder]
            [(NSUInteger)indexPath.row].integerValue;
    LCUpdaterStorageSummary *summary = _summaries[@(category)];
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"category"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:@"category"];
    }
    BOOL cleanable = _loaded && !_cleaning && summary.eligibleCount > 0;
    cell.selectionStyle = cleanable
        ? UITableViewCellSelectionStyleDefault
        : UITableViewCellSelectionStyleNone;
    cell.textLabel.text = [self titleForCategory:category];
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.textColor = cleanable
        ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    if (!_loaded || !summary) {
        cell.detailTextLabel.text = @"…";
    } else {
        NSString *detail = LCLocalizedFormat(
            @"%lu items · %@", (unsigned long)summary.totalCount,
            LCFormatSize(@(summary.totalBytes)) ?: @"0");
        if (summary.protectedCount > 0) {
            detail = [detail stringByAppendingFormat:@" · %@",
                LCLocalizedFormat(
                    @"Protected: %lu · %@",
                    (unsigned long)summary.protectedCount,
                    LCFormatSize(@(summary.protectedBytes)) ?: @"0")];
        }
        cell.detailTextLabel.text = detail;
    }
    cell.accessoryType = cleanable
        ? UITableViewCellAccessoryDisclosureIndicator
        : UITableViewCellAccessoryNone;
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration
            configurationWithPointSize:17
                                weight:UIImageSymbolWeightMedium];
    cell.imageView.image =
        [UIImage systemImageNamed:[self symbolForCategory:category]
                withConfiguration:config];
    cell.imageView.contentMode = UIViewContentModeCenter;
    cell.imageView.tintColor = cleanable
        ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1 || !_loaded || _cleaning) {
        return;
    }
    LCUpdaterStorageCategory category =
        (LCUpdaterStorageCategory)[self categoryOrder]
            [(NSUInteger)indexPath.row].integerValue;
    [self confirmCleanCategory:category];
}

/// Confirm card with the exact count + size a clean would delete
/// and what stays protected; the deletion itself re-validates, so
/// these numbers are an upper bound, never a promise to delete a
/// file that has since become protected.
- (void)confirmCleanCategory:(LCUpdaterStorageCategory)category {
    LCUpdaterStorageSummary *summary = _summaries[@(category)];
    if (!summary || summary.eligibleCount == 0) {
        return;
    }
    NSMutableString *message = [NSMutableString stringWithFormat:@"%@",
        LCLocalizedFormat(@"Delete %lu items (%@)?",
                          (unsigned long)summary.eligibleCount,
                          LCFormatSize(@(summary.eligibleBytes)) ?: @"0")];
    if (summary.protectedCount > 0) {
        [message appendFormat:@"\n%@",
            LCLocalizedFormat(@"%lu protected items (%@) will be kept.",
                              (unsigned long)summary.protectedCount,
                              LCFormatSize(@(summary.protectedBytes))
                                  ?: @"0")];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalizedFormat(
            @"Clean %@?", [self titleForCategory:category])
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Clean")
                  style:UIAlertActionStyleDestructive
                handler:^(__unused UIAlertAction *action) {
                    [weakSelf cleanCategory:category];
                }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)cleanCategory:(LCUpdaterStorageCategory)category {
    NSArray<LCUpdaterStorageItem *> *eligible =
        LCUpdaterStorageEligibleItems(_items[@(category)]);
    if (!eligible.count || _cleaning) {
        return;
    }
    _cleaning = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    void (^finish)(int64_t, NSUInteger, NSUInteger) =
        ^(int64_t freed, NSUInteger keptProtected, NSUInteger failed) {
            LCUpdaterStorageViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_cleaning = NO;
            if (category == LCUpdaterStorageCategoryIconCache) {
                // Disk icons are gone; drop the in-memory copies
                // too so the freed space matches what is shown.
                [[LCUpdaterIconLoader sharedLoader] clearMemoryCache];
            }
            LCUpdaterLog(@"Storage clean (%@): %lld bytes freed",
                         [controller titleForCategory:category],
                         (long long)freed);
            NSMutableString *message = [NSMutableString stringWithFormat:
                @"%@", LCLocalizedFormat(
                    @"Freed %@.", LCFormatSize(@(freed)) ?: @"0")];
            if (keptProtected > 0) {
                [message appendFormat:@"\n%@",
                    LCLocalizedFormat(@"%lu protected items were kept.",
                                      (unsigned long)keptProtected)];
            }
            if (failed > 0) {
                [message appendFormat:@"\n%@",
                    LCLocalizedFormat(
                        @"%lu items could not be deleted.",
                        (unsigned long)failed)];
            }
            UIAlertController *done = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Storage")
                                 message:message
                          preferredStyle:UIAlertControllerStyleAlert];
            [done addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault
                        handler:nil]];
            [controller presentViewController:done
                                     animated:YES
                                   completion:nil];
            [controller reloadSnapshot];
        };
    if (category == LCUpdaterStorageCategoryDownloadedIPAs ||
        category == LCUpdaterStorageCategoryDuplicateIPAs) {
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (LCUpdaterStorageItem *item in eligible) {
            [paths addObject:item.path];
        }
        LCUpdaterAppDownloadManager *manager =
            [LCUpdaterAppDownloadManager sharedManager];
        void (^archiveCompletion)(NSUInteger, int64_t, NSUInteger,
                                  NSUInteger) =
            ^(NSUInteger deletedCount,
                                          int64_t freedBytes,
                                          NSUInteger keptProtectedCount,
                                          NSUInteger failedCount) {
                                 (void)deletedCount;
                                 finish(freedBytes, keptProtectedCount,
                                        failedCount);
                             };
        if (category == LCUpdaterStorageCategoryDuplicateIPAs) {
            // Fresh duplicate eligibility is re-run on the
            // manager queue at deletion (keeper race).
            [manager cleanStorageDuplicateArchivesAtPaths:paths
                                               completion:
                                                   archiveCompletion];
        } else {
            [manager cleanStorageArchivesAtPaths:paths
                                      completion:archiveCompletion];
        }
        return;
    }
    NSArray<NSString *> *roots = _roots[@(category)] ?: @[];
    void (^deleteEligible)(NSArray<LCUpdaterStorageItem *> *,
                           NSUInteger) =
        ^(NSArray<LCUpdaterStorageItem *> *items,
          NSUInteger keptProtected) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSUInteger deleted = 0;
            NSUInteger failed = 0;
            NSUInteger kept = 0;
            int64_t freed = 0;
            LCUpdaterStorageDeleteItems(items, roots, &deleted, &freed,
                                        &failed, &kept);
            (void)deleted;
            dispatch_async(dispatch_get_main_queue(), ^{
                finish(freed, keptProtected + kept, failed);
            });
        });
    };
    if (category == LCUpdaterStorageCategoryOtherCaches) {
        // Resume-data recheck + delete are one manager-queue
        // turn, so a download paused after the snapshot keeps
        // its resume file.
        [[LCUpdaterAppDownloadManager sharedManager]
            cleanStorageOtherCacheItems:eligible
                                  roots:roots
                             completion:^(NSUInteger deletedCount,
                                          int64_t freedBytes,
                                          NSUInteger keptProtectedCount,
                                          NSUInteger failedCount) {
                                 (void)deletedCount;
                                 finish(freedBytes, keptProtectedCount,
                                        failedCount);
                             }];
        return;
    }
    deleteEligible(eligible, 0);
}

@end

#pragma mark - Browse tab

static void LCUpdaterConfigureSourceAppCellWithSourceLabel(
    LCUpdaterAppCell *cell, LCSourceApp *app, LCUpdaterSnapshot *snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
    UIViewController *controller, BOOL showSourceName,
    LCUpdaterTargetResolution *cachedResolution,
    NSString * _Nullable sourceLabelOverride);
void LCUpdaterConfigureSourceAppCell(LCUpdaterAppCell *cell,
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
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(snapshot, app);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForSourceApp(snapshot, app);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, displayMap);
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *versionTo = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"No Version Available"));
    // Row label only: Current rows name the actual version
    // with its tag; accessibility/action text keep versionTo
    // (the reinstall target) plus the header status, which
    // already carries the actual (tag) form.
    NSString *listVersion = LCUpdaterResolutionListVersionString(
        resolution, installed,
        app.latestVersion.displayVersion ?:
            LCLocalized(@"No Version Available"));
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
               versionTo:listVersion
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
    NSString *capturedBundle =
        LCUpdaterEffectiveBundleForSourceApp(app, installed);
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
void LCApplyBrowseButtonFont(UIButtonConfiguration *config) {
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
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Sources");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    if (!LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.5.1: "+" shortcut for adding a source (same flow as 源管理);
    // the refresh after adding reaches this tab via the snapshot
    // notification, so no extra wiring is needed.
    self.navigationItem.rightBarButtonItems =
        LCUpdaterIsNativeEmbedded(self)
        ? @[LCSymbolBarItem(@"plus", LCLocalized(@"Add"), self, @selector(addSource))]
        : @[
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
    [_errorLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                   forAxis:UILayoutConstraintAxisHorizontal];
    [_errorLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisVertical];
    // Expanded hit button: the pill is 36pt tall visually, but
    // touches land in the 44pt region like the other compact
    // controls (the root view reroutes plain-area touches).
    _errorRetryButton =
        [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    _errorRetryButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *retryConfig = [UIButtonConfiguration grayButtonConfiguration];
    retryConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    retryConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    retryConfig.title = LCLocalized(@"Retry");
    retryConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            updated[NSFontAttributeName] =
                [UIFont systemFontOfSize:13
                                  weight:UIFontWeightSemibold];
            return updated;
        };
    _errorRetryButton.configuration = retryConfig;
    [_errorRetryButton addTarget:self
                          action:@selector(retrySelectedSource)
                forControlEvents:UIControlEventTouchUpInside];
    // Compact content-sized pill pinned right: the button hugs
    // its title and the error text takes the remaining width.
    // Without required hugging, the horizontal stack stretched
    // Retry into a half-screen capsule beside a squeezed label.
    [_errorRetryButton setContentHuggingPriority:UILayoutPriorityRequired
                                         forAxis:UILayoutConstraintAxisHorizontal];
    [_errorRetryButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                       forAxis:UILayoutConstraintAxisHorizontal];
    [_errorRetryButton setContentHuggingPriority:UILayoutPriorityRequired
                                         forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [_errorRetryButton.widthAnchor constraintGreaterThanOrEqualToConstant:64],
        // Pinned, not a range: the 44pt hit expansion math
        // (LCUpdaterHitPolicy) assumes exactly this height.
        [_errorRetryButton.heightAnchor
            constraintEqualToConstant:
                LCUpdaterSourcesErrorRetryHeight]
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
        // Padding sized so Retry's expanded 44pt hit region
        // lands in plain area clear of the sort segment's
        // expansion above and the scrollable list below
        // (geometry in LCUpdaterHitPolicy).
        [errorRow.topAnchor constraintEqualToAnchor:_errorContainer.topAnchor
                                           constant:LCUpdaterSourcesErrorTopPadding],
        [errorRow.bottomAnchor constraintEqualToAnchor:_errorContainer.bottomAnchor
                                              constant:-LCUpdaterSourcesErrorBottomPadding]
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
    LCUpdaterInstallSwipeSwitch(_tableView, self, @selector(handleSwipeSwitch:));
    LCUpdaterInstallSwipeSwitch(_collectionView, self, @selector(handleSwipeSwitch:));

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
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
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
    NSString *signature = LCUpdaterSnapshotDisplaySignatureCached(snapshot);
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
            LCUpdaterMatchForSourceApp(_snapshot, app);
        LCInstalledApp *installed = match.installed ?:
            LCUpdaterInstalledAppForSourceApp(_snapshot, app);
        NSMutableArray<LCUpdaterTargetSource *> *sources = [NSMutableArray array];
        for (LCSourceApp *member in group) {
            [sources addObject:LCUpdaterTargetSourceFromSourceApp(member)];
        }
        resolution = LCUpdaterResolveAggregateTargetForInstalledBundle(
            sources, installed.bundleIdentifier,
            installed.version, installed.buildVersion);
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

- (void)handleSwipeSwitch:(UISwipeGestureRecognizer *)swipe {
    NSMutableArray<NSString *> *rawKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [rawKeys addObject:LCUpdaterSourceKeyForStatus(status) ?: @""];
    }
    // All (nil) plus unique non-empty source keys; duplicates or
    // unkeyable sources are skipped so cycling can never trap.
    NSArray<NSString *> *sourceKeys = LCUpdaterSwipeSwitchUniqueKeys(rawKeys);
    NSInteger count = (NSInteger)sourceKeys.count + 1;
    NSInteger found = _selectedSourceKey.length
        ? (NSInteger)[sourceKeys indexOfObject:_selectedSourceKey] : NSNotFound;
    NSInteger current = found == NSNotFound ? 0 : found + 1;
    NSInteger step = swipe.direction == UISwipeGestureRecognizerDirectionLeft ? 1 : -1;
    NSInteger next = LCUpdaterSwipeSwitchNextIndex(current, count, step);
    if (next == current) {
        return;
    }
    NSString *key = next == 0 ? nil : sourceKeys[next - 1];
    [_topCollapser expandAnimated:YES];
    [UIView transitionWithView:_tableView.hidden ? _collectionView : _tableView
                      duration:0.2
                       options:UIViewAnimationOptionTransitionCrossDissolve
                    animations:^{ [self selectSourceKey:key scrollToButton:nil]; }
                    completion:nil];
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
                LCUpdaterMatchForSourceApp(_snapshot, app);
            LCInstalledApp *installed = match.installed ?:
                LCUpdaterInstalledAppForSourceApp(_snapshot, app);
            NSMutableArray<LCUpdaterTargetSource *> *sources = [NSMutableArray array];
            for (LCSourceApp *member in group) {
                [sources addObject:LCUpdaterTargetSourceFromSourceApp(member)];
            }
            LCUpdaterTargetResolution *aggregate =
                LCUpdaterResolveAggregateTargetForInstalledBundle(
                    sources, installed.bundleIdentifier,
                    installed.version, installed.buildVersion);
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
    // Any retry in flight disables the capsule, not only a
    // retry of the selected source: the handler refuses while
    // _retrying, so an enabled Retry for a different source
    // was a dead button.
    NSString *retryTitle = _retrying ? LCLocalized(@"Retrying…") : LCLocalized(@"Retry");
    UIButtonConfiguration *retryConfig = _errorRetryButton.configuration;
    retryConfig.title = retryTitle;
    _errorRetryButton.configuration = retryConfig;
    _errorRetryButton.enabled = !_retrying;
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
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(_snapshot, app);
    LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForSourceApp(_snapshot, app);
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                        installed:installed
                                                                                         versions:app.versions
                                                                                            match:match
                                                                                 bundleIdentifier:LCUpdaterEffectiveBundleForSourceApp(app, installed)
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
    if (_retrying) {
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
        // Disabled whenever any retry is in flight (the
        // handler refuses), not only this source's retry.
        BOOL retryInFlight = _retrying;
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
                        actionTitle:retryInFlight ? LCLocalized(@"Retrying…") : LCLocalized(@"Retry")];
            empty.actionButton.enabled = !retryInFlight;
            empty.actionButton.accessibilityLabel =
                [self retryControlTitleForSelectedSource:selected];
            empty.actionHandler = ^{
                LCUpdaterBrowseViewController *controller = weakSelf;
                if (controller) {
                    LCUpdaterLightHaptic();
                    [controller retrySelectedSource];
                }
            };
            // A tweak repo added as an app source (batch add,
            // clipboard, older version) lands here with the
            // no-.ipa error: offer the unified import route
            // instead of leaving Retry as the only action.
            if (selected.isGitHub && selected.hasTweakReleaseAssets &&
                selected.gitHubFullName.length) {
                NSString *repo = selected.gitHubFullName;
                [empty setSecondaryActionTitle:LCLocalized(@"Import as Tweak")
                    handler:^{
                        LCUpdaterBrowseViewController *controller = weakSelf;
                        if (controller) {
                            LCUpdaterLightHaptic();
                            LCUpdaterOpenTweakGitHubImport(
                                controller.tabBarController, repo);
                        }
                    }];
            }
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
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(_snapshot, app);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForSourceApp(_snapshot, app);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, _displayMap);
    NSString *version = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"No Version Available"));
    __weak typeof(self) weakSelf = self;
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid"
                                                                              forIndexPath:indexPath];
    [cell configureName:app.name
                version:LCUpdaterGridPlainVersion(resolution, installed, version)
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
/// This sheet is also the unified GitHub import entry (Issue
/// #30): a single GitHub repo is asset-detected on Add and
/// routed to app source / tweak import / choice, so tweak repos
/// no longer need the Tweaks menu to be found.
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
    /// Single entered repo that is already configured: Add stays
    /// enabled so re-entering a mis-added tweak repo offers
    /// Import as Tweak instead of a disabled-button dead end.
    NSString *_duplicateGitHubRepo;
    BOOL _checkingRepo; // unified-import detection in flight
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
    _duplicateGitHubRepo = nil;
    if (parsed.entries.count == 1 && _newEntries.count == 0 &&
        classified.duplicateCount == 1) {
        NSDictionary *only = parsed.entries.firstObject;
        if ([only[LCUpdaterSourceEntryKindKey]
                isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
            _duplicateGitHubRepo = only[LCUpdaterSourceEntryValueKey];
        }
    }
    _addItem.enabled = _newEntries.count > 0 ||
        _duplicateGitHubRepo.length > 0;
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
/// Unified GitHub import (Issue #30): a single new GitHub repo
/// is detected before adding — .ipa adds as an app source as
/// before, tweak-only / both / neither offer the route card
/// instead of landing as a no-.ipa error the user has to decode.
/// Batch adds (several entries, or JSON mixed in) keep the
/// previous behaviour with no detection requests; a tweak repo
/// added that way offers Import as Tweak on its source detail
/// page after the refresh. Detection failure also adds
/// normally: the refresh guidance is the fallback, never a
/// blocked import.
- (void)confirm {
    if (_checkingRepo) {
        return;
    }
    if (_newEntries.count == 0) {
        if (_duplicateGitHubRepo.length) {
            [self checkDuplicateRepoForTweakImport:_duplicateGitHubRepo];
        }
        return;
    }
    NSDictionary *only = _newEntries.count == 1 ? _newEntries.firstObject : nil;
    if (only && [only[LCUpdaterSourceEntryKindKey]
                     isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
        [self checkRepoForUnifiedImport:only];
        return;
    }
    [self addEntries:_newEntries];
}
- (void)setCheckingRepo:(BOOL)checking {
    _checkingRepo = checking;
    _segmented.enabled = !checking;
    _textView.editable = !checking;
    _recommendedView.userInteractionEnabled = !checking;
    if (checking) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.accessibilityLabel = LCLocalized(@"Checking repository…");
        [spinner startAnimating];
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithCustomView:spinner];
    } else {
        self.navigationItem.rightBarButtonItem = _addItem;
        [self updatePreview];
    }
}
- (void)checkRepoForUnifiedImport:(NSDictionary *)entry {
    NSString *repo = entry[LCUpdaterSourceEntryValueKey];
    [self setCheckingRepo:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubRepoAssets:repo
        completion:^(LCUpdaterRepoAssetOptions assets, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller || !controller.view.window ||
            controller.isBeingDismissed ||
            controller.navigationController.isBeingDismissed) {
            // Sheet cancelled while checking: nothing was added,
            // and presenting a route card on a dismissed sheet
            // would lose it (or resurrect the sheet).
            return;
        }
        [controller setCheckingRepo:NO];
        if (error) {
            [controller addEntries:@[entry]];
            return;
        }
        switch (LCUpdaterRepoImportRouteForAssets(assets)) {
            case LCUpdaterRepoImportRouteAppSource:
                [controller addEntries:@[entry]];
                break;
            case LCUpdaterRepoImportRouteTweak:
            case LCUpdaterRepoImportRouteChoice:
            case LCUpdaterRepoImportRouteGuidance:
                [controller showRepoRouteCardForEntry:entry assets:assets];
                break;
        }
    }];
}
/// Re-entering an already-configured repo: a mis-added tweak
/// repo must not dead-end on "already added". Detect assets;
/// tweak assets offer Import as Tweak, and a detection failure
/// still offers it (the import flow re-detects and guides) —
/// never a blocked path.
- (void)checkDuplicateRepoForTweakImport:(NSString *)repo {
    [self setCheckingRepo:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubRepoAssets:repo
        completion:^(LCUpdaterRepoAssetOptions assets, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller || !controller.view.window ||
            controller.isBeingDismissed ||
            controller.navigationController.isBeingDismissed) {
            return;
        }
        [controller setCheckingRepo:NO];
        BOOL hasTweak = error != nil ||
            (assets & LCUpdaterRepoAssetTweak) != 0;
        NSString *message = hasTweak
            ? LCLocalizedFormat(
                @"%@ has already been added as an app source. Import it as a tweak instead?", repo)
            : LCLocalizedFormat(
                @"%@ has already been added as an app source.", repo);
        UIAlertController *card = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Already Added")
                             message:message
                      preferredStyle:UIAlertControllerStyleAlert];
        if (hasTweak) {
            [card addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Import as Tweak")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                LCUpdaterAddSourceViewController *host = weakSelf;
                UITabBarController *tabs = host.hostTabs;
                [host dismissViewControllerAnimated:YES completion:^{
                    LCUpdaterOpenTweakGitHubImport(tabs, repo);
                }];
            }]];
        }
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"OK")
                      style:UIAlertActionStyleCancel
                    handler:nil]];
        [controller presentViewController:card animated:YES completion:nil];
    }];
}
/// Route card for a repo that is not (only) an app source.
/// Import as Tweak is the primary action when tweak assets
/// exist; adding as an app source anyway stays available so a
/// repo expected to publish .ipa later can still be pre-added.
- (void)showRepoRouteCardForEntry:(NSDictionary *)entry
                           assets:(LCUpdaterRepoAssetOptions)assets {
    NSString *repo = entry[LCUpdaterSourceEntryValueKey];
    BOOL hasIPA = (assets & LCUpdaterRepoAssetIPA) != 0;
    BOOL hasTweak = (assets & LCUpdaterRepoAssetTweak) != 0;
    NSString *message = nil;
    if (hasIPA && hasTweak) {
        message = LCLocalizedFormat(
            @"%@ has both .ipa and tweak (.dylib/.deb) files in its releases. Add it as an app source, or import the tweak?", repo);
    } else if (hasTweak) {
        message = LCLocalizedFormat(
            @"%@ has tweak (.dylib/.deb) files but no .ipa in its recent releases. Import it as a tweak?", repo);
    } else {
        message = LCLocalizedFormat(
            @"%@ has no .ipa, .dylib, or .deb files in its recent releases, so there is nothing to import yet.", repo);
    }
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Import from GitHub Repo")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (hasTweak) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Import as Tweak")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            LCUpdaterAddSourceViewController *controller = weakSelf;
            UITabBarController *tabs = controller.hostTabs;
            [controller dismissViewControllerAnimated:YES completion:^{
                LCUpdaterOpenTweakGitHubImport(tabs, repo);
            }];
        }]];
    }
    [card addAction:[UIAlertAction
        actionWithTitle:hasTweak || hasIPA
            ? LCLocalized(@"Add as App Source")
            : LCLocalized(@"Add as App Source Anyway")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        [weakSelf addEntries:@[entry]];
    }]];
    [card addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    [self presentViewController:card animated:YES completion:nil];
}
- (void)addEntries:(NSArray<NSDictionary *> *)entries {
    NSUInteger added = 0;
    NSMutableArray<NSString *> *errors = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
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

void LCUpdaterPresentAddSource(UIViewController *host) {
    if (!host) {
        return;
    }
    LCUpdaterAddSourceViewController *page =
        [[LCUpdaterAddSourceViewController alloc] init];
    page.hostTabs = host.tabBarController ?:
        ([host isKindOfClass:[UITabBarController class]]
             ? (UITabBarController *)host : nil);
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
    LCUpdaterPresentResult(host, alert);
}

/// Export is clipboard-only: a JSON array of the JSON source URLs
/// followed by owner/repo strings, copied as configured.
void LCUpdaterCopySourceListToClipboard(UIViewController *host) {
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
void LCUpdaterImportSourcesFromClipboard(UIViewController *host) {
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
NSString *LCUpdaterJoinSentences(NSString *first, NSString *second) {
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
BOOL LCUpdaterShowRestartPrompt(UIViewController *host, NSString *message) {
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
    card.cancelDismissesCardOnly = YES;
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
    sheet.backupStatus = LCLocalized(
        @"Backup: current version will be backed up before updating");
    sheet.footnote = notesTruncated
        ? LCLocalized(@"Notes truncated; see Settings for the full text.") : nil;
    sheet.confirmTitle = LCLocalized(@"Update Now");
    sheet.placeholderSymbol = @"arrow.down.app";
    sheet.onConfirm = ^{
        LCUpdaterStartPluginInstall(presenter, info);
    };
    LCUpdaterPresentConfirmSheet(presenter, sheet);
}

UIView *LCUpdaterMakeSelfUpdateBanner(UIViewController *host, CGFloat width) {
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
            // Followed apps and their follow baselines are user
            // configuration; the priority dedupe store is transient
            // state and stays out (a restored backup must not
            // suppress alerts this device never announced).
            LCUpdaterFollowedAppsDefaultsKey: [NSDictionary class],
            @"LCAppUpdaterInstalledReleaseAliases": [NSDictionary class],
            @"LCAppUpdaterReleaseAliasUnlinked": [NSDictionary class],
            LCUpdaterFollowBaselinesDefaultsKey: [NSDictionary class],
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
            // Tweak-asset repo markers: without them a restored
            // disabled tweak repo loses its Import-as-Tweak row
            // until its next successful fetch.
            @"LCAppUpdaterTweakAssetRepos": [NSArray class],
            LCUpdaterSourceRefreshIntervalDefaultsKey: [NSNumber class],
            LCUpdaterAutoCheckIntervalDefaultsKey: [NSNumber class],
            // 1.5.17: per-app archive keep count (NSNumber, 0-3).
            LCUpdaterAppArchiveKeepCountDefaultsKey: [NSNumber class],
            LCUpdaterNativeTabDefaultsKey: [NSNumber class],
            LCUpdaterReplaceSourcesTabDefaultsKey: [NSNumber class],
            LCUpdaterEntryModeDefaultsKey: [NSString class],
            // 1.5.20: browse-page layout and sort preferences.
            LCUpdaterBrowseLayoutDefaultsKey: [NSString class],
            LCUpdaterBrowseSortDefaultsKey: [NSString class],
            kLCUpdaterSourceDetailSortKey: [NSString class],
            LCUpdaterBetaChannelDefaultsKey: [NSNumber class],
            // Fallback-source toggle (default on).
            LCUpdaterFallbackSourceDefaultsKey: [NSNumber class],
            // Multi-thread download toggle (default on).
            LCUpdaterMultiThreadDownloadDefaultsKey: [NSNumber class],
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
        };
    });
    return map;
}

/// Whitelisted keys whose value is a Boolean toggle. They are
/// stored as CFBoolean (@YES/@NO via setBool:) and JSON true/false
/// decode the same way, so export/restore must normalize them via
/// LCUpdaterConfigNormalizedBool — the numeric validator rejects
/// CFBoolean and would silently drop every one of these keys.
static NSSet<NSString *> *LCConfigBackupBoolKeys(void) {
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[
            LCUpdaterNativeTabDefaultsKey,
            LCUpdaterReplaceSourcesTabDefaultsKey,
            LCUpdaterBetaChannelDefaultsKey,
            LCUpdaterFallbackSourceDefaultsKey,
            LCUpdaterMultiThreadDownloadDefaultsKey,
            LCUpdaterNotifyUpdatesDefaultsKey,
        ]];
    });
    return keys;
}

/// Every exact secret value diagnostics redaction must remove:
/// both stored GitHub token copies (Keychain + fallback), every
/// translation provider's key (Keychain + fallback, plus legacy),
/// and the device UDID under every defaults key it may live in.
/// Removal only; never rendered or logged.
static NSArray<NSString *> *LCUpdaterDiagnosticsExactSecrets(void) {
    NSMutableArray<NSString *> *secrets = [NSMutableArray array];
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    [candidates addObjectsFromArray:
        LCUpdaterGitHubTokenAllStoredCopies() ?: @[]];
    [candidates addObjectsFromArray:
        LCUpdaterTranslationAllStoredAPIKeys() ?: @[]];
    if ([service gitHubToken].length) {
        [candidates addObject:[service gitHubToken]];
    }
    if ([service deviceUDID].length) {
        [candidates addObject:[service deviceUDID]];
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *key in @[@"LCAppUpdaterDeviceUDID",
                            @"LCAppUpdaterPendingDeviceUDID", @"LCUDID",
                            @"UDID", @"DeviceUDID", @"deviceUDID"]) {
        NSString *value = [defaults stringForKey:key];
        if (value.length) {
            [candidates addObject:value];
        }
    }
    for (NSString *candidate in candidates) {
        if (candidate.length &&
            ![secrets containsObject:candidate]) {
            [secrets addObject:candidate];
        }
    }
    return secrets;
}

/// 1.5.16: diagnostics log viewer (Livebox idea). Read-only text view
/// over Caches/LCAppUpdater.log; share exports a scrubbed copy
/// (never the raw file), "清空" truncates it. Viewing stays raw:
/// it is the user's own log on their own device.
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
    // Share a scrubbed copy, never the raw log file: credentials,
    // UDIDs and unlock codes are redacted exactly as in Export
    // Diagnostics.
    NSString *scrubbed = LCUpdaterDiagnosticsScrubbedTextWithSecrets(
        LCUpdaterLogContents(), LCUpdaterDiagnosticsExactSecrets());
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"LCAppUpdater-Log.txt"];
    if (![scrubbed writeToFile:path atomically:YES
                      encoding:NSUTF8StringEncoding error:nil]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Log Empty")
                                                                       message:LCLocalized(@"There is no log to export yet.")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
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
    NSInteger _initialSelectedIndex;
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
        _initialSelectedIndex = selectedIndex;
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
    // Back to the current value's checkmark, not blank.
    _selectedIndex = _initialSelectedIndex;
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
        if (_allowsReselect && _onSelect) {
            _onSelect(indexPath.row);
        }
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
        BOOL keyFallback = LCUpdaterTranslationAPIKeyRead() &&
            LCUpdaterTranslationAPIKeyStoredInFallback();
        cell.detailTextLabel.text = keyFallback
            ? LCLocalized(@"Saved (not in Keychain)")
            : (LCUpdaterTranslationAPIKeyRead()
                   ? LCLocalized(@"Saved")
                   : LCLocalized(@"Not configured"));
        if (keyFallback) {
            cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
        }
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
            LCUpdaterPresentResult(controller, alert);
            return;
        }
        NSMutableArray<NSString *> *options = [models mutableCopy];
        [options addObject:LCLocalized(@"Custom…")];
        NSUInteger modelIndex = [models
            indexOfObject:LCUpdaterTranslationModel() ?: @""];
        LCUpdaterPushChoiceSelected(controller, LCLocalized(@"Model"),
            options,
            modelIndex == NSNotFound ? -1 : (NSInteger)modelIndex,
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
        NSInteger current = (NSInteger)[providers
            indexOfObject:LCUpdaterTranslationProvider()];
        LCUpdaterPushChoiceSelected(self, LCLocalized(@"Provider"),
            names, current, ^(NSInteger index) {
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
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Settings");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (!LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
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
        // Update Alerts is logical section 7, displayed as
        // section 0 row 1 (see settingsLogicalIndexPath:) —
        // reloading logical coordinates never matched a real
        // display row, so the toggle never refreshed.
        NSIndexPath *alertsPath =
            [NSIndexPath indexPathForRow:1 inSection:0];
        if (controller.isViewLoaded &&
            alertsPath.section <
                [controller.tableView numberOfSections] &&
            alertsPath.row <
                [controller.tableView
                    numberOfRowsInSection:alertsPath.section]) {
            [controller.tableView reloadRowsAtIndexPaths:
                @[alertsPath]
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
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
}
/// Display sections (logical grouping, clean inset grouped):
/// 0 Update Checks (interval / alerts / followed / ignored),
/// 1 Sources,
/// 2 Downloads, 3 Interface, 4 LCAppUpdater, 5 GitHub, 6 Data.
/// Row rendering/selection key off original logical section numbers
/// via settingsLogicalIndexPath:.
- (NSIndexPath *)settingsLogicalIndexPath:(NSIndexPath *)display {
    NSInteger section = display.section, row = display.row;
    switch (section) {
        case 0: { NSInteger logical[] = {9, 7, 12, 8}; section = logical[MIN(row, 3)]; row = 0; break; }
        case 1: section = 0; break;
        case 2: section = 3; break;
        case 3: { NSInteger logical[] = {13, 10, 11}; section = logical[MIN(row, 2)]; row = 0; break; }
        case 4: section = 1; break;
        case 5: section = 2; break;
        default: if (row < 2) { section = 5; } else { section = 6; row -= 2; } break;
    }
    return [NSIndexPath indexPathForRow:row inSection:section];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 7; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 4;
        case 1: return 5;
        case 2: return 3;
        case 3: return 3;
        case 4: {
            LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
            return ((info.isNewer && info.notes.length) ? 2 : 1) + 1;
        }
        case 5: return 6;
        // Data: config backup/import + log/diagnostics/storage.
        default: return 5;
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
    if (indexPath.section == 0 && indexPath.row == 4) {
        // Fallback source: a failed app download retries the same
        // bundle ID + version from another configured source.
        // Default ON (see LCUpdaterFallbackPolicy).
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"fallbacksource"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"fallbacksource"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"arrow.left.arrow.right" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Fallback Source");
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = LCUpdaterFallbackSourceEnabled();
        toggle.accessibilityLabel = LCLocalized(@"Fallback Source");
        [toggle addTarget:self action:@selector(fallbackSourceToggled:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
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
            BOOL tokenFallback = hasToken && LCUpdaterGitHubTokenStoredInFallback();
            cell.detailTextLabel.text = tokenFallback
                ? LCLocalized(@"Saved (not in Keychain)")
                : (hasToken ? LCLocalized(@"Saved") : LCLocalized(@"Not configured"));
            cell.detailTextLabel.textColor = tokenFallback
                ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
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
        if (indexPath.row == 2) {
            // Multi-thread range download for large IPAs (default
            // ON; servers that reject ranges fall back to the
            // single connection automatically).
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"multithread"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"multithread"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.triangle.branch" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Multi-Thread Download");
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = LCUpdaterMultiThreadDownloadEnabled();
            toggle.accessibilityLabel = LCLocalized(@"Multi-Thread Download");
            [toggle addTarget:self action:@selector(multiThreadDownloadToggled:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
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
            ? LCLocalized(@"Delete All")
            : [NSString stringWithFormat:@"%lu", (unsigned long)keep];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 13) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"entrymode"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"entrymode"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"arrow.down.circle.fill" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Entry Mode");
        NSString *entryLabel =
            LCUpdaterEntryModeLabel(LCUpdaterEntryModeGet());
        if ([[LCUpdaterUI sharedUI] entryFallbackActive]) {
            entryLabel = [NSString stringWithFormat:@"%@ (%@)",
                entryLabel, LCLocalized(@"Fallback")];
            cell.detailTextLabel.textColor =
                [UIColor systemOrangeColor];
        }
        cell.detailTextLabel.text = entryLabel;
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
    if (indexPath.section == 12) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"followed"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"followed"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"star.fill" tint:[UIColor systemYellowColor]];
        cell.textLabel.text = LCLocalized(@"Followed Apps");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)[[LCUpdaterService sharedService] followedApps].count];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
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
        // Row 0: diagnostics log viewer (1.5.16). Row 1: one-tap
        // sanitized diagnostics bundle export, preview first.
        // Row 2: storage cleanup page (sizes by category).
        BOOL isLog = (indexPath.row == 0);
        BOOL isStorage = (indexPath.row == 2);
        NSString *identifier = isLog ? @"log"
            : (isStorage ? @"storage" : @"diagnostics");
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:isLog ? @"doc.text.magnifyingglass"
                              : (isStorage ? @"internaldrive" : @"stethoscope")
                            tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(isLog ? @"View Log"
            : (isStorage ? @"Storage" : @"Export Diagnostics"));
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = (isLog || isStorage)
            ? UITableViewCellAccessoryDisclosureIndicator
            : UITableViewCellAccessoryNone;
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
    if (indexPath.section == 0 && indexPath.row == 4) {
        // Fallback Source toggle row: the switch handles it.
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
    if (indexPath.section == 3 && indexPath.row == 2) {
        // Multi-thread toggle row: the switch handles it.
        return;
    }
    if (indexPath.section == 13) {
        [self pickEntryMode];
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
    if (indexPath.section == 6 && indexPath.row == 0) {
        [self openLogViewer];
        return;
    }
    if (indexPath.section == 6 && indexPath.row == 1) {
        [self confirmExportDiagnostics];
        return;
    }
    if (indexPath.section == 6 && indexPath.row == 2) {
        LCUpdaterStorageViewController *page =
            [[LCUpdaterStorageViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 12) {
        LCUpdaterFollowedAppsViewController *page =
            [[LCUpdaterFollowedAppsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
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
            ? LCLocalized(@"0 (delete all, installed or not)")
            : [NSString stringWithFormat:@"%lu", (unsigned long)value]];
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Keep IPAs")
               footer:nil
              options:labels
        selectedIndex:(NSInteger)MIN(current, 3)
             onSelect:^(NSInteger index) {
                 NSUserDefaults *defaults =
                     [NSUserDefaults standardUserDefaults];
                 [defaults setObject:@(index)
                              forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
                 [defaults synchronize];
                 [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
- (void)pickLanguage {
    NSArray<NSString *> *options = @[LCLocalized(@"System"), @"English", @"中文"];
    NSString *override = [[NSUserDefaults standardUserDefaults]
        stringForKey:LCUpdaterLanguageDefaultsKey];
    NSInteger current = !override.length ? 0
        : ([override.lowercaseString hasPrefix:@"en"] ? 1 : 2);
    __weak typeof(self) weakSelf = self;
    LCUpdaterPushChoiceSelected(self, LCLocalized(@"Language"),
        options, current, ^(NSInteger index) {
        if (index == current) {
            return; // reselect: no rebuild
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (index == 0) {
            [defaults removeObjectForKey:LCUpdaterLanguageDefaultsKey];
        } else {
            [defaults setObject:index == 1 ? @"en" : @"zh-CN"
                         forKey:LCUpdaterLanguageDefaultsKey];
        }
        // In-memory state outlives the rebuilt UI: re-render its
        // frozen error strings in the new language first.
        [[LCUpdaterService sharedService] relocalizeSnapshotErrorMessages];
        [[LCUpdaterAppDownloadManager sharedManager]
            relocalizeDownloadErrorMessages];
        // Rebuild the manager so every tab/page re-renders in the
        // chosen language (translation target follows it too).
        [[LCUpdaterUI sharedUI]
            rebuildManagerForLanguageFromController:weakSelf];
    });
}

- (void)pickEntryMode {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    LCUpdaterEntryMode current = LCUpdaterEntryModeGet();
    NSArray<NSNumber *> *modes = @[
        @(LCUpdaterEntryModeNativeTab),
        @(LCUpdaterEntryModeReplaceSources)
    ];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < modes.count; i++) {
        LCUpdaterEntryMode mode =
            (LCUpdaterEntryMode)modes[i].integerValue;
        [labels addObject:LCUpdaterEntryModeLabel(mode)];
        if (mode == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice =
        [[LCUpdaterChoiceViewController alloc]
            initWithTitle:LCLocalized(@"Entry Mode")
                   footer:nil
                  options:labels
            selectedIndex:selected
                 onSelect:^(NSInteger index) {
                     LCUpdaterEntryModeSet(
                         (LCUpdaterEntryMode)
                             modes[(NSUInteger)index].integerValue);
                     // Fresh attempt: forget breaker /
                     // replace-ineffective latch.
                     [[LCUpdaterUI sharedUI]
                         resetNativeTabCircuitBreaker];
                     LCUpdaterLightHaptic();
                     [weakSelf.tableView reloadData];
                     // Deferred: leaving a native mode from
                     // inside it removes this very page.
                     dispatch_async(dispatch_get_main_queue(), ^{
                         [[LCUpdaterUI sharedUI]
                             reloadOverlayPreference];
                     });
                 }];
    [self.navigationController pushViewController:choice
                                         animated:YES];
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
        if (!granted) {
            LCUpdaterSetNotifyUpdatesEnabled(NO);
            LCUpdaterTokenViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_notifyAuthorizationKnown = YES;
            controller->_notifyAuthorized = NO;
            [controller.tableView reloadData];
            LCUpdaterNotifyHaptic(NO);
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Notifications Are Off")
                message:LCLocalized(@"Allow notifications for LiveContainer in system Settings to receive update alerts.")
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(controller, alert);
            return;
        }
        // Granted authorization with every presentation surface
        // off (banner, Notification Center and lock screen all
        // disabled) still cannot show an alert: recheck
        // presentability before leaving the toggle ON, or it
        // sits dead-ON while nothing can ever appear. The
        // denied card is the honest result, like a refusal.
        LCUpdaterUpdateNotificationAuthorization(
            ^(BOOL presentable, BOOL determined) {
            (void)determined;
            LCUpdaterSetNotifyUpdatesEnabled(presentable);
            if (presentable) {
                // Enabling evaluates the current update set now
                // instead of waiting for the next background wave.
                LCUpdaterEvaluateUpdateNotification();
            }
            LCUpdaterTokenViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_notifyAuthorizationKnown = YES;
            controller->_notifyAuthorized = presentable;
            [controller.tableView reloadData];
            if (!presentable) {
                LCUpdaterNotifyHaptic(NO);
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:LCLocalized(@"Notifications Are Off")
                    message:LCLocalized(@"Allow notifications for LiveContainer in system Settings to receive update alerts.")
                    preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                    style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentResult(controller, alert);
            }
        });
    });
}
- (void)fallbackSourceToggled:(UISwitch *)toggle {
    LCUpdaterSetFallbackSourceEnabled(toggle.on);
    LCUpdaterLightHaptic();
}
- (void)multiThreadDownloadToggled:(UISwitch *)toggle {
    LCUpdaterSetMultiThreadDownloadEnabled(toggle.on);
    LCUpdaterLightHaptic();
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
            LCUpdaterPresentResult(controller, alert);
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
/// Diagnostics bundle: preview what is included first (card sheet,
/// Export/Cancel), then share a sanitized .txt. Redaction itself is
/// LCUpdaterDiagnosticsPolicy — host-only source URLs, whitelist
/// settings scrubbed recursively, log scrubbed for credential
/// shapes, and the exact saved token / translation key / UDID
/// removed verbatim. Those values are read here for removal only;
/// they never enter the bundle.
- (void)confirmExportDiagnostics {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Export Diagnostics")
                         message:LCLocalized(@"Includes:\n• Plugin, iOS and LiveContainer versions\n• Settings (whitelisted)\n• Sources (hosts only; GitHub owner/repo)\n• Counts of sources, apps, tweaks and downloads\n• Recent log (last 300 lines)\n\nNever includes tokens, API keys, UDID or unlock codes.")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *export = [UIAlertAction
        actionWithTitle:LCLocalized(@"Export")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
                    [weakSelf exportDiagnostics];
                }];
    [alert addAction:export];
    alert.preferredAction = export;
    LCUpdaterPresentResult(self, alert);
}
- (void)exportDiagnostics {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSArray<NSURL *> *jsonURLs = [service jsonSourceURLs];
    NSArray<LCGitHubRepo *> *repos = [service gitHubRepos];
    NSMutableArray<NSString *> *sources = [NSMutableArray array];
    for (NSURL *url in jsonURLs) {
        if (url.absoluteString.length) {
            [sources addObject:url.absoluteString];
        }
    }
    for (LCGitHubRepo *repo in repos) {
        if (repo.fullName.length) {
            [sources addObject:
                [@"github.com/" stringByAppendingString:repo.fullName]];
        }
    }
    // Settings: the config-backup whitelist, raw values; the policy
    // filters by class, drops credential-looking keys and scrubs
    // every value (source URLs become host-only there).
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary<NSString *, Class> *whitelist = LCConfigBackupWhitelist();
    NSMutableDictionary *rawSettings = [NSMutableDictionary dictionary];
    (void)[service ignoredApps]; // migrate legacy ignores first
    (void)LCUpdaterEntryModeGet(); // migrate entry mode first
    for (NSString *key in whitelist) {
        if ([key isEqualToString:LCUpdaterLegacyIgnoredVersionsDefaultsKey]) {
            continue;
        }
        id value = [defaults objectForKey:key];
        if (value) {
            rawSettings[key] = value;
        }
    }
    NSArray<NSString *> *secrets =
        LCUpdaterDiagnosticsExactSecrets();
    NSDictionary *settings =
        LCUpdaterDiagnosticsSanitizedSettingsWithSecrets(
            rawSettings, whitelist, secrets);
    LCUpdaterSnapshot *snapshot = service.latestSnapshot;
    NSUInteger appCount = snapshot
        ? snapshot.installedApps.count
        : [service scanInstalledApps].count;
    LCUpdaterAppDownloadManager *downloads =
        [LCUpdaterAppDownloadManager sharedManager];
    struct utsname systemInfo;
    NSString *deviceModel = uname(&systemInfo) == 0
        ? [NSString stringWithUTF8String:systemInfo.machine] : nil;
    NSDictionary *hostInfo = [NSBundle mainBundle].infoDictionary;
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    NSString *bundle = LCUpdaterDiagnosticsBundleText(@{
        @"pluginVersion": LCUpdaterVersion ?: @"",
        @"exportedAt": [iso stringFromDate:[NSDate date]],
        @"iosVersion": [UIDevice currentDevice].systemVersion ?: @"",
        @"deviceModel": deviceModel ?: @"",
        @"hostBundleIdentifier":
            [NSBundle mainBundle].bundleIdentifier ?: @"",
        @"hostVersion":
            hostInfo[@"CFBundleShortVersionString"] ?: @"",
        @"hostBuild": hostInfo[@"CFBundleVersion"] ?: @"",
        @"counts": @{
            @"sources": @(jsonURLs.count + repos.count),
            @"jsonSources": @(jsonURLs.count),
            @"gitHubSources": @(repos.count),
            @"installedApps": @(appCount),
            @"tweaks": @(LCUpdaterAllTweakItemsOnDisk().count),
            @"downloads": @([downloads allDownloads].count),
            @"archivedIPAs": @([downloads archivedIPAs].count),
        },
        @"sources": sources,
        @"settings": settings,
        @"log": LCUpdaterLogContents(),
        @"secrets": secrets,
    });
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"LCAppUpdater-Diagnostics.txt"];
    NSError *error = nil;
    if (![bundle writeToFile:path
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:&error]) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Export Failed")
                                     message:LCLocalized(@"Could not create the diagnostics file.")
                                     success:NO];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]]
        applicationActivities:nil];
    // iPad popover anchor: the Export Diagnostics row (Data, row 3).
    NSIndexPath *rowPath = [NSIndexPath indexPathForRow:3 inSection:6];
    share.popoverPresentationController.sourceView = self.tableView;
    share.popoverPresentationController.sourceRect =
        [self.tableView rectForRowAtIndexPath:rowPath];
    [self presentViewController:share animated:YES completion:nil];
}
/// Config backup (1.5.6): explain first, then pick a file. The old
/// subtitles said the same thing on every visit; now the explanation
/// only appears when the row is tapped, and the file picker follows
/// the Export tap.
- (void)confirmExportConfigBackup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Back Up")
                                                                   message:LCLocalized(@"Exports sources, tweak update sources, links, ignored apps and followed apps to a JSON file. The token is never included in backups.")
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
                                                                   message:LCLocalized(@"Restores sources, tweak update sources, links, ignored apps and followed apps from a backup JSON file. Backups never include the token, so your token stays unchanged.")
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
    // Migrate entry mode first so legacy bools collected below
    // already match it.
    (void)LCUpdaterEntryModeGet();
    for (NSString *key in allowed) {
        if ([key isEqualToString:LCUpdaterLegacyIgnoredVersionsDefaultsKey]) {
            continue;
        }
        id value = [defaults objectForKey:key];
        Class expected = allowed[key];
        if (!value && [LCConfigBackupBoolKeys() containsObject:key]) {
            // Materialize defaults: an untouched toggle has no
            // defaults entry, and restore is merge-semantics —
            // without this, restoring a default-OFF backup onto
            // an ON device (or default-ON Fallback/MultiThread
            // onto OFF) silently keeps the device value.
            BOOL defaultOn =
                [key isEqualToString:
                    LCUpdaterFallbackSourceDefaultsKey] ||
                [key isEqualToString:
                    LCUpdaterMultiThreadDownloadDefaultsKey];
            prefs[key] = @(defaultOn);
            continue;
        }
        if (!value || ![value isKindOfClass:expected]) { continue; }
        if ([LCConfigBackupBoolKeys() containsObject:key]) {
            value = LCUpdaterConfigNormalizedBool(value);
            if (!value) { continue; }
        } else if (expected == [NSNumber class] &&
                   !LCUpdaterConfigNumberIsValid(value)) {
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
        if ([key isEqualToString:LCUpdaterFollowedAppsDefaultsKey]) {
            value = LCUpdaterSanitizedFollowedApps(value);
        }
        if ([key isEqualToString:LCUpdaterFollowBaselinesDefaultsKey]) {
            value = LCUpdaterSanitizedFollowBaselines(value);
        }
        prefs[key] = value;
    }
    // Entry mode always materialized (migration included) so
    // restore never falls back to stale legacy bools.
    prefs[LCUpdaterEntryModeDefaultsKey] =
        LCUpdaterEntryModeStoredValue(LCUpdaterEntryModeGet());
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
    BOOL languageRestored = NO;
    BOOL nativeTabRestored = NO;
    NSString *restoredEntryMode = nil;
    BOOL archiveKeepChanged = NO;
    // Follows + baselines restore as one reconciled pair, not
    // two independent keys (see LCUpdaterApplyRestoredFollowState).
    NSDictionary *restoredFollows = nil;
    NSDictionary *restoredBaselines = nil;
    // Sources/bindings in the backup make the current snapshot
    // stale for seeding/evaluation until the refresh below.
    BOOL sourcesOrBindingsRestored = NO;
    BOOL aliasesRestored = NO;
    // Ignored apps (including the legacy per-version store)
    // and follows/baselines are classification state a
    // snapshot build reads: restoring them must bump the
    // state generation like the in-app ignore/follow
    // mutations do, or an in-flight build (or a
    // single-source merge into the pre-restore snapshot)
    // classified from the old sets could still publish.
    BOOL classificationRestored = NO;
    for (NSString *key in prefs) {
        Class expected = allowed[key];
        if (!expected) { continue; } // never write arbitrary keys; the token is not whitelisted
        id value = prefs[key];
        if (![value isKindOfClass:expected]) { continue; }
        if (expected == [NSNumber class]) {
            if ([LCConfigBackupBoolKeys() containsObject:key]) {
                // Bool toggles (incl. Native Tab) normalize to a
                // real BOOL; JSON true/false arrive as CFBoolean,
                // which the numeric validator below would reject.
                // Restoring notify=ON never requests permission
                // here; the evaluator simply stays silent until
                // the user grants it via the Settings toggle.
                value = LCUpdaterConfigNormalizedBool(value);
                if (!value) { continue; }
            } else if (!LCUpdaterConfigNumberIsValid(value)) {
                continue;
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
        // Followed apps/baselines are collected and applied
        // as a reconciled pair below: writing each key as it
        // comes would leave orphan baselines suppressing
        // restored follows, or restored follows with no
        // baseline alerting for the version already current.
        if ([key isEqualToString:LCUpdaterFollowedAppsDefaultsKey]) {
            restoredFollows = value;
            classificationRestored = YES;
            restored++;
            continue;
        }
        if ([key isEqualToString:LCUpdaterFollowBaselinesDefaultsKey]) {
            restoredBaselines = value;
            classificationRestored = YES;
            restored++;
            continue;
        }
        [defaults setObject:value forKey:key];
        restored++;
        if ([key isEqualToString:LCUpdaterJSONSourceDefaultsKey] ||
            [key isEqualToString:LCUpdaterGitHubReposDefaultsKey] ||
            [key isEqualToString:LCUpdaterAppBindingsDefaultsKey] ||
            // Alias/tombstone stores drive attribution exactly
            // like bindings: restoring them alone must bump the
            // state generation (deferred evaluation below), or
            // classification and the match-claims cache keep
            // attributing from the pre-restore aliases.
            [key isEqualToString:@"LCAppUpdaterInstalledReleaseAliases"] ||
            [key isEqualToString:@"LCAppUpdaterReleaseAliasUnlinked"] ||
            [key isEqualToString:@"LCAppUpdaterDisabledSources"]) {
            sourcesOrBindingsRestored = YES;
        }
        if ([key isEqualToString:@"LCAppUpdaterInstalledReleaseAliases"] ||
            [key isEqualToString:@"LCAppUpdaterReleaseAliasUnlinked"]) {
            aliasesRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterIgnoredAppsDefaultsKey] ||
            [key isEqualToString:LCUpdaterLegacyIgnoredVersionsDefaultsKey]) {
            classificationRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterAppArchiveKeepCountDefaultsKey]) {
            archiveKeepChanged = YES;
        }
        if ([key isEqualToString:LCUpdaterLanguageDefaultsKey]) {
            needsRelaunchNote = YES;
        }
        if ([key isEqualToString:LCUpdaterLanguageDefaultsKey]) {
            languageRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterNativeTabDefaultsKey] ||
            [key isEqualToString:
                LCUpdaterReplaceSourcesTabDefaultsKey]) {
            nativeTabRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterEntryModeDefaultsKey]) {
            restoredEntryMode = value;
            nativeTabRestored = YES;
        }
    }
    if (restored == 0) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(@"Not a valid LCAppUpdater backup file") success:NO];
        return;
    }
    if (nativeTabRestored) {
        // Entry mode in the backup wins over legacy bools
        // (order-independent); a legacy-only backup derives
        // the mode from its bools. Either way legacy keys are
        // re-synced from the resulting mode.
        // Derive from the backup itself, never local defaults:
        // a legacy backup without Replace must not inherit a
        // Replace value left on this device.
        BOOL legacyNative = LCUpdaterNativeTabEnabledFromStoredValue(
            LCUpdaterConfigNormalizedBool(
                prefs[LCUpdaterNativeTabDefaultsKey]));
        BOOL legacyReplace =
            LCUpdaterReplaceSourcesTabEnabledFromStoredValue(
                LCUpdaterConfigNormalizedBool(prefs[
                    LCUpdaterReplaceSourcesTabDefaultsKey]));
        LCUpdaterEntryModeSet(LCUpdaterEntryModeFromStoredValue(
            restoredEntryMode, legacyNative, legacyReplace));
    }
    if (aliasesRestored) {
        // Direct defaults writes bypass alias recording: post
        // the change so alias-generation caches invalidate
        // (the service observer also bumps state generation).
        LCUpdaterPostInstalledReleaseAliasDidChange();
    }
    if (sourcesOrBindingsRestored) {
        // The snapshot still describes the pre-restore
        // sources/bindings: defer baseline seeding and
        // notification evaluation until the refresh below
        // publishes a snapshot built from the restored
        // configuration (missing baselines stay seed-pending
        // meanwhile, and a background wave landing in the
        // window cannot seed or alert from the stale one).
        // The deferral bumps the state generation, which
        // also covers any classification state restored
        // alongside the sources/bindings.
        LCUpdaterDeferUpdateEvaluationUntilRefreshedSnapshot();
    } else if (classificationRestored) {
        // Ignored/follows/baselines only: a plain generation
        // bump, NOT the deferred gate. Sources/bindings are
        // unchanged, so the current snapshot still describes
        // them and baseline seeding plus the evaluation
        // below proceed exactly as before — the snapshot's
        // stamped match.ignored may predate a restored
        // ignored/legacy store, but evaluation recomputes
        // each candidate's ignored flag from the current
        // store, so it cannot alert from the pre-restore
        // set; deferring instead would also defer follow
        // seeding that is still valid from this snapshot.
        // The bump only invalidates an in-flight build /
        // single-source merge classified from the
        // pre-restore ignored or follow sets, forcing it to
        // rebuild instead of publishing over the restored
        // state.
        (void)[[LCUpdaterService sharedService]
            noteRestoredConfiguration];
    }
    // A restored legacy per-version ignore store migrates to
    // per-app ignores now (merged with any restored per-app store).
    (void)[[LCUpdaterService sharedService] ignoredApps];
    // Apply the follows+baselines pair reconciled (orphan
    // baselines dropped, missing baselines seeded from the
    // current source version or remembered for seeding when
    // the source appears) before evaluating or refreshing, so
    // no wave can alert a restored follow for the version
    // that was already current.
    if (restoredFollows || restoredBaselines) {
        LCUpdaterApplyRestoredFollowState(restoredFollows,
                                          restoredBaselines);
    }
    // Sources, tweak sources and bindings are read from defaults on
    // demand, so they take effect as soon as the snapshot refreshes.
    // Entry mode applies now; language and the saved
    // position apply on next launch. The native tab is the exception:
    // unless this restore is running inside it, its container is
    // replaced now so its title/pages do not stay in the old language.
    if (languageRestored) {
        [[LCUpdaterUI sharedUI]
            invalidateNativeTabContainerForLanguageChangeReplacingSelected:NO];
    }
    if (nativeTabRestored) {
        // A restored ON is a fresh attempt, like flipping the
        // toggle: sync never saw an OFF state to reset the
        // strip breaker from a previous give-up.
        [[LCUpdaterUI sharedUI] resetNativeTabCircuitBreaker];
    }
    // Deferred like the manual toggle: restoring NativeTab=OFF
    // from inside the native tab must not tear down this page
    // synchronously before the success alert presents.
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCUpdaterUI sharedUI] reloadOverlayPreference];
    });
    // Restored tweak sources may re-identify cached check results.
    [[LCUpdaterTweakManager sharedManager] pruneStaleUpdateResults];
    if (archiveKeepChanged) {
        [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    // A restored notify=ON reflects system authorization in the
    // toggle (re-request on tap when unauthorized); restored
    // follows are their own opt-in. Evaluating now announces
    // pending alerts when already authorized and never prompts
    // from restore.
    [self refreshNotifyAuthorization];
    if (!sourcesOrBindingsRestored) {
        LCUpdaterEvaluateUpdateNotification();
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (controller) { [controller.tableView reloadData]; }
        if (sourcesOrBindingsRestored) {
            // Post-refresh snapshot: seed pending baselines and
            // evaluate against the restored configuration.
            LCUpdaterEvaluateUpdateNotification();
        }
    }];
    [self.tableView reloadData];
    NSString *message = LCLocalizedFormat(@"Items restored: %lu.", (unsigned long)restored);
    if (needsRelaunchNote) {
        message = LCUpdaterJoinSentences(message, LCLocalized(@"Language applies the next time the plugin is opened."));
    }
    [self showConfigBackupAlertWithTitle:LCLocalized(@"Config Restored") message:message success:YES];
}

- (void)showConfigBackupAlertWithTitle:(NSString *)title message:(NSString *)message success:(BOOL)success {
    LCUpdaterNotifyHaptic(success);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                     message:message
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    LCUpdaterPresentResult(self, alert);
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
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"GitHub Access")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    // Token verification completes async; queue behind any dialog
    // instead of silently dropping the result.
    LCUpdaterPresentResult(self, alert);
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

