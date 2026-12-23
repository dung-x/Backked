#import "BKHostInstaller.h"
#import "BKBackkedHomeViewController.h"

static NSString *const BKHostTabIdentifier = @"com.backked.hostTab";
static NSString *const BKHostButtonIdentifier = @"com.backked.hostButton";
static const NSInteger BKHostFloatingButtonTag = 0xBACC;

@interface BKHostInstaller ()
+ (void)hostDidChange:(NSNotification *)notification;
+ (UIWindow *)activeWindow;
+ (UIImage *)tabIcon;
+ (UINavigationController *)firstNavigationControllerIn:(UIViewController *)controller depth:(NSUInteger)depth;
+ (void)tryInstall;
+ (void)addBackkedTabToTabController:(UITabBarController *)tab;
+ (void)attachBarButtonToNavigationController:(UINavigationController *)nav;
+ (void)attachFloatingButtonToWindow:(UIWindow *)window;
+ (void)openBackked;
@end

@implementation BKHostInstaller

+ (void)install {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self install];
        });
        return;
    }
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(hostDidChange:) name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(hostDidChange:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(hostDidChange:) name:UIApplicationDidFinishLaunchingNotification object:nil];

    const NSTimeInterval delays[] = { 0.4, 1.0, 2.0, 3.5, 6.0 };
    for (size_t i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self tryInstall];
        });
    }
    /* Hosts rebuild navigation items dynamically; re-check periodically while the app is alive. */
    __weak typeof(self) weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf tryInstall];
    }];
    [self tryInstall];
}

+ (void)hostDidChange:(NSNotification *)notification {
    (void)notification;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self tryInstall];
        });
        return;
    }
    [self tryInstall];
}

+ (nullable UIWindow *)activeWindow {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray<UIWindow *> *windows = [UIApplication sharedApplication].windows;
#pragma clang diagnostic pop
    UIWindow *fallback = nil;
    for (UIWindow *window in windows) {
        if (window.isKeyWindow) return window;
        if (!fallback && !window.hidden) fallback = window;
    }
    return fallback ?: windows.firstObject;
}

+ (UIImage *)tabIcon {
    static UIImage *icon;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(25.0, 25.0), NO, 0.0);
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(1.5, 1.5, 22.0, 22.0) cornerRadius:5.5];
        [[UIColor colorWithRed:0.16 green:0.44 blue:0.86 alpha:1.0] setFill];
        [path fill];
        NSDictionary *attributes = @{
            NSFontAttributeName: [UIFont boldSystemFontOfSize:16.0],
            NSForegroundColorAttributeName: [UIColor whiteColor],
        };
        CGSize textSize = [@"B" sizeWithAttributes:attributes];
        [@"B" drawAtPoint:CGPointMake((25.0 - textSize.width) / 2.0, (25.0 - textSize.height) / 2.0) withAttributes:attributes];
        icon = [UIGraphicsGetImageFromCurrentImageContext() imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        UIGraphicsEndImageContext();
    });
    return icon;
}

+ (nullable UINavigationController *)firstNavigationControllerIn:(UIViewController *)controller depth:(NSUInteger)depth {
    if (depth > 6 || !controller) return nil;
    if ([controller isKindOfClass:[UINavigationController class]]) return (UINavigationController *)controller;
    for (UIViewController *child in controller.childViewControllers) {
        UINavigationController *found = [self firstNavigationControllerIn:child depth:depth + 1];
        if (found) return found;
    }
    return nil;
}

+ (void)tryInstall {
    if (![NSThread isMainThread]) return;
    UIWindow *window = [self activeWindow];
    UIViewController *root = window.rootViewController;
    if (!root || !window) return;

    if ([root isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)root;
        for (UIViewController *vc in tab.viewControllers) {
            if ([vc.tabBarItem.accessibilityIdentifier isEqualToString:BKHostTabIdentifier]) return;
            if ([vc isKindOfClass:[UINavigationController class]] &&
                [((UINavigationController *)vc).viewControllers.firstObject isKindOfClass:[BKBackkedHomeViewController class]]) return;
        }
        if (tab.viewControllers.count < 5) {
            [self addBackkedTabToTabController:tab];
            return;
        }
        UINavigationController *nav = nil;
        if ([tab.selectedViewController isKindOfClass:[UINavigationController class]]) nav = (UINavigationController *)tab.selectedViewController;
        else nav = [self firstNavigationControllerIn:tab depth:0];
        if (nav) {
            [self attachBarButtonToNavigationController:nav];
            return;
        }
        [self attachFloatingButtonToWindow:window];
        return;
    }

    UINavigationController *nav = [self firstNavigationControllerIn:root depth:0];
    if (nav) {
        [self attachBarButtonToNavigationController:nav];
        return;
    }
    [self attachFloatingButtonToWindow:window];
}

+ (void)addBackkedTabToTabController:(UITabBarController *)tab {
    BKBackkedHomeViewController *home = [[BKBackkedHomeViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:home];
    nav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Backked" image:[self tabIcon] selectedImage:nil];
    nav.tabBarItem.accessibilityIdentifier = BKHostTabIdentifier;
    NSMutableArray *controllers = [tab.viewControllers mutableCopy] ?: [NSMutableArray array];
    [controllers addObject:nav];
    tab.viewControllers = controllers;
}

+ (void)attachBarButtonToNavigationController:(UINavigationController *)nav {
    UIViewController *top = nav.topViewController;
    if (!top || [top isKindOfClass:[BKBackkedHomeViewController class]]) return;
    if (!top.isViewLoaded) return;
    for (UIBarButtonItem *item in top.navigationItem.rightBarButtonItems) {
        if ([item.accessibilityIdentifier isEqualToString:BKHostButtonIdentifier]) return;
    }
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:@"Backked" style:UIBarButtonItemStylePlain target:self action:@selector(openBackked)];
    item.accessibilityIdentifier = BKHostButtonIdentifier;
    item.accessibilityLabel = @"Backked backup and restore";
    NSMutableArray<UIBarButtonItem *> *items = [top.navigationItem.rightBarButtonItems mutableCopy] ?: [NSMutableArray array];
    [items insertObject:item atIndex:0];
    top.navigationItem.rightBarButtonItems = items;
}

+ (void)attachFloatingButtonToWindow:(UIWindow *)window {
    if ([window viewWithTag:BKHostFloatingButtonTag]) return;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tag = BKHostFloatingButtonTag;
    button.accessibilityIdentifier = BKHostButtonIdentifier;
    [button setTitle:@"Backked" forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    button.backgroundColor = [UIColor colorWithRed:0.16 green:0.44 blue:0.86 alpha:0.94];
    button.layer.cornerRadius = 18.0;
    button.layer.shadowColor = [UIColor blackColor].CGColor;
    button.layer.shadowOpacity = 0.25;
    button.layer.shadowOffset = CGSizeMake(0, 2);
    button.layer.shadowRadius = 4.0;
    button.frame = CGRectMake(window.bounds.size.width - 104.0, window.bounds.size.height - 168.0, 92.0, 36.0);
    button.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
    [button addTarget:self action:@selector(openBackked) forControlEvents:UIControlEventTouchUpInside];
    [window addSubview:button];
}

+ (void)openBackked {
    UIWindow *window = [self activeWindow];
    UIViewController *presenter = window.rootViewController;
    if (!presenter) return;
    while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) {
        presenter = presenter.presentedViewController;
    }
    if ([presenter isKindOfClass:[UINavigationController class]]) {
        UIViewController *first = ((UINavigationController *)presenter).viewControllers.firstObject;
        if ([first isKindOfClass:[BKBackkedHomeViewController class]]) return;
    }
    if ([presenter isKindOfClass:[BKBackkedHomeViewController class]]) return;

    BKBackkedHomeViewController *home = [[BKBackkedHomeViewController alloc] init];
    [home configureAsModalRoot];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:home];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [presenter presentViewController:nav animated:YES completion:nil];
}

@end

void BKInstallIntoHostApplication(void) {
    [BKHostInstaller install];
}
