#import "BKUICommon.h"

NSString *const BKUIDaemonUnavailableMessage = @"The Backked helper service is not available. Make sure the Backked package is installed and the device has been userspace-rebooted (or the helper restarted).";

static const NSInteger BKUIBusyOverlayTag = 0xB0B0;

void BKUIAlert(UIViewController *from, NSString *title, NSString * _Nullable message) {
    if (!from) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = from;
        while (presenter.presentedViewController && ![presenter.presentedViewController isKindOfClass:[UIAlertController class]]) {
            presenter = presenter.presentedViewController;
        }
        if ([presenter isKindOfClass:[UIAlertController class]] && presenter.presentingViewController) presenter = presenter.presentingViewController;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
    });
}

void BKUIErrorAlert(UIViewController *from, NSString *title, NSError *error, NSString *fallback) {
    NSString *message = error.localizedDescription ?: fallback;
    BKUIAlert(from, title, message);
}

void BKUIAlertWithMessage(UIViewController *from, NSString *title, NSString *message) {
    BKUIAlert(from, title, message);
}

UIView * _Nullable BKUIShowBusy(UIView * _Nullable view, NSString *text) {
    UIView *container = view.window ?: view;
    if (!container) return nil;
    UIView *existing = [container viewWithTag:BKUIBusyOverlayTag];
    if (existing) [existing removeFromSuperview];
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    overlay.tag = BKUIBusyOverlayTag;
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    overlay.userInteractionEnabled = YES;

    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 210, 110)];
    box.center = CGPointMake(CGRectGetMidX(overlay.bounds), CGRectGetMidY(overlay.bounds));
    box.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    box.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.96];
    box.layer.cornerRadius = 12.0;
    box.layer.masksToBounds = YES;

    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    spinner.frame = CGRectMake(0, 0, 37, 37);
    spinner.center = CGPointMake(105, 38);
    [spinner startAnimating];
    [box addSubview:spinner];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(10, 64, 190, 36)];
    label.text = text;
    label.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = [UIColor darkTextColor];
    label.numberOfLines = 2;
    [box addSubview:label];

    [overlay addSubview:box];
    [container addSubview:overlay];
    return overlay;
}

void BKUIHideBusy(UIView * _Nullable view) {
    UIView *container = view.window ?: view;
    if (!container) return;
    [[container viewWithTag:BKUIBusyOverlayTag] removeFromSuperview];
}

NSString *BKUIFormatBytes(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    double value = (double)bytes;
    NSArray *units = @[@"KB", @"MB", @"GB"];
    NSUInteger index = 0;
    value /= 1024.0;
    while (value >= 1024.0 && index + 1 < units.count) { value /= 1024.0; index++; }
    return [NSString stringWithFormat:@"%.1f %@", value, units[index]];
}

NSString *BKUIDaemonUnavailable(void) {
    return BKUIDaemonUnavailableMessage;
}

NSString *BKUIFormatDateString(NSString *isoString) {
    if (![isoString isKindOfClass:[NSString class]] || isoString.length == 0) return @"";
    static NSISO8601DateFormatter *parser;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        parser = [[NSISO8601DateFormatter alloc] init];
        parser.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    NSDate *date = [parser dateFromString:isoString];
    if (!date) return isoString;
    static NSDateFormatter *display;
    static dispatch_once_t onceDisplay;
    dispatch_once(&onceDisplay, ^{
        display = [[NSDateFormatter alloc] init];
        display.dateStyle = NSDateFormatterMediumStyle;
        display.timeStyle = NSDateFormatterShortStyle;
    });
    return [display stringFromDate:date];
}
