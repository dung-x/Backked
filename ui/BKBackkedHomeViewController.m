#import "BKBackkedHomeViewController.h"
#import "BKBackupViewController.h"
#import "BKArchivesViewController.h"
#import "BKUICommon.h"
#import "BKDaemonClient.h"

static NSString *BKCompiledLayoutName(void) {
#if defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    return @"roothide";
#elif defined(THEOS_PACKAGE_SCHEME_ROOTLESS)
    return @"rootless";
#else
    return @"rootful";
#endif
}

static NSString *const BKHomePrivacyNotice =
    @"Backups created by Backked are plain, unencrypted local files. A backup contains the selected tweak package list, APT sources, and tweak preference property lists. Preferences can include account names, license keys, or other personal data. Backked never uploads backups, but anyone who can read a backup file can read its contents. Store backups somewhere private and delete old ones you no longer need.";

typedef NS_ENUM(NSInteger, BKHomeSection) {
    BKHomeSectionActions = 0,
    BKHomeSectionPrivacy = 1,
    BKHomeSectionHelper = 2,
    BKHomeSectionCount = 3,
};

@interface BKBackkedHomeViewController ()
@property (nonatomic, copy) NSString *helperStatus;
@property (nonatomic, assign) BOOL helperAvailable;
- (void)refreshHelperStatus;
- (void)dismissSelf;
@end

@implementation BKBackkedHomeViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleGrouped];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Backked";
    self.tableView.accessibilityIdentifier = @"com.backked.home.table";
    self.helperStatus = @"Checking…";
    if (self.navigationController.presentingViewController || self.presentingViewController) {
        [self configureAsModalRoot];
    }
}

- (void)configureAsModalRoot {
    if (self.navigationItem.leftBarButtonItem) return;
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissSelf)];
    done.accessibilityIdentifier = @"com.backked.done";
    self.navigationItem.leftBarButtonItem = done;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshHelperStatus];
}

- (void)dismissSelf {
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

- (void)refreshHelperStatus {
    self.helperStatus = @"Checking…";
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:BKHomeSectionHelper] withRowAnimation:UITableViewRowAnimationNone];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __block BOOL available = NO;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [[BKDaemonClient sharedClient] pingWithReply:^(NSDictionary<NSString *, id> * _Nullable info, NSString * _Nullable errorMessage) {
            available = (info != nil && errorMessage == nil);
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)));
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.helperAvailable = available;
            weakSelf.helperStatus = available ? @"Connected" : @"Unavailable";
            if (weakSelf.isViewLoaded) {
                [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:BKHomeSectionHelper] withRowAnimation:UITableViewRowAnimationNone];
            }
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return BKHomeSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case BKHomeSectionActions: return 2;
        case BKHomeSectionPrivacy: return 1;
        case BKHomeSectionHelper: return 1;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case BKHomeSectionActions: return @"Actions";
        case BKHomeSectionPrivacy: return @"Privacy Notice";
        case BKHomeSectionHelper: return @"Helper Service";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == BKHomeSectionHelper) {
        return [NSString stringWithFormat:@"Layout: %@. Restores require the helper service.", BKCompiledLayoutName()];
    }
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == BKHomeSectionPrivacy) {
        CGFloat width = tableView.bounds.size.width - 40.0;
        if (width < 100.0) width = 280.0;
        CGRect rect = [BKHomePrivacyNotice boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                                       options:NSStringDrawingUsesLineFragmentOrigin
                                                    attributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:13.0] }
                                                       context:nil];
        return ceil(rect.size.height) + 24.0;
    }
    return UITableViewAutomaticDimension;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    if (indexPath.section == BKHomeSectionActions) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Create Backup";
            cell.detailTextLabel.text = @"Choose tweaks and preferences to save";
            cell.imageView.image = nil;
            cell.accessibilityIdentifier = @"com.backked.createBackup";
        } else {
            cell.textLabel.text = @"Saved Backups";
            cell.detailTextLabel.text = @"Inspect, restore, or delete backups";
            cell.accessibilityIdentifier = @"com.backked.savedBackups";
        }
    } else if (indexPath.section == BKHomeSectionPrivacy) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = BKHomePrivacyNotice;
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = [UIFont systemFontOfSize:13.0];
        cell.textLabel.textColor = [UIColor darkGrayColor];
        cell.accessibilityIdentifier = @"com.backked.privacyNotice";
    } else if (indexPath.section == BKHomeSectionHelper) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"Status";
        cell.detailTextLabel.text = self.helperStatus;
        cell.detailTextLabel.textColor = self.helperAvailable ? [UIColor colorWithRed:0.0 green:0.55 blue:0.2 alpha:1.0] : [UIColor darkGrayColor];
        if ([self.helperStatus isEqualToString:@"Unavailable"]) {
            cell.detailTextLabel.textColor = [UIColor redColor];
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != BKHomeSectionActions) return;
    if (indexPath.row == 0) {
        BKBackupViewController *vc = [[BKBackupViewController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    } else {
        BKArchivesViewController *vc = [[BKArchivesViewController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    }
}

@end
