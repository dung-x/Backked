#import "BKArchivesViewController.h"
#import "BKRestorePreviewViewController.h"
#import "BKUICommon.h"
#import "BKDaemonClient.h"

@interface BKArchivesViewController ()
@property (nonatomic, copy) NSArray<NSDictionary *> *items;
@property (nonatomic, assign) BOOL loading;
@property (nonatomic, copy, nullable) NSString *errorMessage;
- (void)refreshPulled;
- (void)updateBackgroundView;
- (void)reloadList;
@end

@implementation BKArchivesViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleGrouped];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Saved Backups";
    self.tableView.accessibilityIdentifier = @"com.backked.archives.table";
    self.tableView.estimatedRowHeight = 64.0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshPulled) forControlEvents:UIControlEventValueChanged];
    [self.tableView addSubview:self.refreshControl];
    self.items = @[];
    self.loading = YES;
    [self reloadList];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadList];
}

- (void)refreshPulled {
    [self reloadList];
}

- (void)updateBackgroundView {
    if (self.items.count > 0) {
        self.tableView.backgroundView = nil;
        return;
    }
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.font = [UIFont systemFontOfSize:15.0];
    label.textColor = [UIColor grayColor];
    if (self.loading) {
        label.text = @"Loading saved backups…";
    } else if (self.errorMessage.length) {
        label.text = [NSString stringWithFormat:@"%@\n\nPull down to try again.", self.errorMessage];
    } else {
        label.text = @"No saved backups yet.\nCreate one from the Create Backup screen.";
    }
    label.frame = self.tableView.bounds;
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.tableView.backgroundView = label;
}

- (void)reloadList {
    self.loading = YES;
    [self updateBackgroundView];
    __weak typeof(self) weakSelf = self;
    [[BKDaemonClient sharedClient] listArchivesWithReply:^(NSArray<NSDictionary<NSString *, id> *> * _Nullable items, NSString * _Nullable errorMessage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.loading = NO;
            [weakSelf.refreshControl endRefreshing];
            if (!items) {
                weakSelf.errorMessage = errorMessage ?: BKUIDaemonUnavailable();
                weakSelf.items = @[];
            } else {
                weakSelf.errorMessage = nil;
                weakSelf.items = items;
            }
            [weakSelf updateBackgroundView];
            [weakSelf.tableView reloadData];
        });
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.items.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.items.count ? @"Backups" : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.items.count == 0) return nil;
    return @"Backups are stored as unencrypted local files by the Backked helper. Swipe left on a backup to delete it. Pull down to refresh.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = indexPath.row < (NSInteger)self.items.count ? self.items[indexPath.row] : @{};
    BOOL valid = [item[@"valid"] isKindOfClass:[NSNumber class]] && [item[@"valid"] boolValue];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSString *fileName = [item[@"fileName"] isKindOfClass:[NSString class]] ? item[@"fileName"] : @"Backup";
    NSString *label = [item[@"label"] isKindOfClass:[NSString class]] ? item[@"label"] : @"";
    cell.textLabel.text = valid && label.length ? label : fileName;
    cell.textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    if (!valid) {
        cell.textLabel.textColor = [UIColor redColor];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ • Invalid archive: %@", fileName, [item[@"error"] isKindOfClass:[NSString class]] ? item[@"error"] : @"unknown error"];
        cell.detailTextLabel.textColor = [UIColor redColor];
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        NSString *created = [item[@"createdAt"] isKindOfClass:[NSString class]] ? BKUIFormatDateString(item[@"createdAt"]) : @"";
        NSUInteger packages = [item[@"packageCount"] isKindOfClass:[NSNumber class]] ? [item[@"packageCount"] unsignedIntegerValue] : 0;
        NSUInteger settings = [item[@"settingCount"] isKindOfClass:[NSNumber class]] ? [item[@"settingCount"] unsignedIntegerValue] : 0;
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        [parts addObject:fileName];
        if (created.length) [parts addObject:created];
        [parts addObject:[NSString stringWithFormat:@"%lu tweak(s)", (unsigned long)packages]];
        [parts addObject:[NSString stringWithFormat:@"%lu pref(s)", (unsigned long)settings]];
        NSString *layout = [item[@"layout"] isKindOfClass:[NSString class]] ? item[@"layout"] : @"";
        if (layout.length) [parts addObject:layout];
        cell.detailTextLabel.text = [parts componentsJoinedByString:@" • "];
        cell.detailTextLabel.numberOfLines = 2;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.accessibilityIdentifier = [@"com.backked.archive." stringByAppendingString:fileName];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)self.items.count) return;
    NSDictionary *item = self.items[indexPath.row];
    NSString *fileName = [item[@"fileName"] isKindOfClass:[NSString class]] ? item[@"fileName"] : nil;
    if (!fileName) return;
    BOOL valid = [item[@"valid"] isKindOfClass:[NSNumber class]] && [item[@"valid"] boolValue];
    if (!valid) {
        BKUIAlert(self, @"Invalid Backup", [item[@"error"] isKindOfClass:[NSString class]] ? item[@"error"] : @"This file is not a valid Backked archive.");
        return;
    }
    BKUIShowBusy(self.view, @"Inspecting backup…");
    __weak typeof(self) weakSelf = self;
    [[BKDaemonClient sharedClient] loadArchiveNamed:fileName reply:^(NSData * _Nullable data, NSString * _Nullable errorMessage) {
        if (!data) {
            dispatch_async(dispatch_get_main_queue(), ^{
                BKUIHideBusy(weakSelf.view);
                BKUIAlert(weakSelf, @"Could Not Load Backup", errorMessage ?: BKUIDaemonUnavailable());
            });
            return;
        }
        [[BKDaemonClient sharedClient] restoreArchiveData:data options:@{ @"dryRun": @YES } reply:^(NSDictionary<NSString *, id> * _Nullable report, NSString * _Nullable planError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                BKUIHideBusy(weakSelf.view);
                if (!report) {
                    BKUIAlert(weakSelf, @"Could Not Inspect Backup", planError ?: BKUIDaemonUnavailable());
                    return;
                }
                BOOL ok = [report[@"ok"] isKindOfClass:[NSNumber class]] && [report[@"ok"] boolValue];
                if (!ok) {
                    NSString *message = [report[@"error"] isKindOfClass:[NSString class]] ? report[@"error"] : (planError ?: @"The backup could not be inspected.");
                    BKUIAlert(weakSelf, @"Cannot Restore Backup", message);
                    return;
                }
                BKRestorePreviewViewController *preview = [[BKRestorePreviewViewController alloc] initWithArchiveData:data fileName:fileName planReport:report];
                [weakSelf.navigationController pushViewController:preview animated:YES];
            });
        }];
    }];
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    if (indexPath.row >= (NSInteger)self.items.count) return;
    NSString *fileName = [self.items[indexPath.row][@"fileName"] isKindOfClass:[NSString class]] ? self.items[indexPath.row][@"fileName"] : nil;
    if (!fileName) return;
    __weak typeof(self) weakSelf = self;
    [[BKDaemonClient sharedClient] deleteArchiveNamed:fileName reply:^(BOOL ok, NSString * _Nullable errorMessage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!ok) {
                BKUIAlert(weakSelf, @"Could Not Delete Backup", errorMessage ?: @"The helper could not delete this backup.");
                return;
            }
            NSMutableArray *mutable = [weakSelf.items mutableCopy];
            if (indexPath.row < (NSInteger)mutable.count) [mutable removeObjectAtIndex:indexPath.row];
            weakSelf.items = mutable;
            [weakSelf.tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
            [weakSelf updateBackgroundView];
        });
    }];
}

@end
