#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface BKRestorePreviewViewController : UITableViewController

- (instancetype)initWithArchiveData:(NSData *)archiveData
                           fileName:(NSString *)fileName
                         planReport:(NSDictionary<NSString *, id> *)planReport NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
