#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const BKUIDaemonUnavailableMessage;

void BKUIAlert(UIViewController *from, NSString *title, NSString * _Nullable message);
void BKUIErrorAlert(UIViewController *from, NSString *title, NSError * _Nullable error, NSString * _Nullable fallback);
void BKUIAlertWithMessage(UIViewController *from, NSString *title, NSString *message);

UIView * _Nullable BKUIShowBusy(UIView * _Nullable view, NSString *text);
void BKUIHideBusy(UIView * _Nullable view);

NSString *BKUIFormatBytes(unsigned long long bytes);
NSString *BKUIDaemonUnavailable(void);
NSString *BKUIFormatDateString(NSString *isoString);

NS_ASSUME_NONNULL_END
