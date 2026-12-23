#import "BKBackupViewController.h"
#import "BKUICommon.h"
#import "BKDaemonClient.h"

static NSString *const BKBackupShortPrivacyNotice = @"Backups are plain local files. Tweak preferences may contain account names, license keys, or other sensitive data. Unmatched and sensitive preference files start deselected.";

typedef NS_ENUM(NSInteger, BKBackupSection) {
    BKBackupSectionLabel = 0,
    BKBackupSectionPackages = 1,
    BKBackupSectionMatchedSettings = 2,
    BKBackupSectionUnmatchedSettings = 3,
    BKBackupSectionSources = 4,
    BKBackupSectionWarnings = 5,
};

@interface BKBackupViewController ()
@property (nonatomic, strong, nullable) NSDictionary<NSString *, id> *scan;
@property (nonatomic, copy) NSArray<NSDictionary *> *packages;
@property (nonatomic, copy) NSArray<NSDictionary *> *matchedSettings;
@property (nonatomic, copy) NSArray<NSDictionary *> *unmatchedSettings;
@property (nonatomic, copy) NSArray<NSDictionary *> *sources;
@property (nonatomic, copy) NSArray<NSString *> *warnings;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedPackages;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedSettings;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, assign) BOOL loading;
@property (nonatomic, assign) BOOL saving;
@property (nonatomic, strong, nullable) NSError *scanError;
@property (nonatomic, strong) UIBarButtonItem *saveItem;
- (void)updateSaveButton;
- (void)startScan;
- (NSInteger)activeSectionCount;
- (CGFloat)heightForMultilineText:(NSString *)text font:(UIFont *)font width:(CGFloat)width extra:(CGFloat)extra;
- (UITableViewCell *)loadingCell;
- (UITableViewCell *)emptyCellWithText:(NSString *)text;
- (UITableViewCell *)cellForSetting:(NSDictionary *)setting;
- (void)promptForLabel;
- (void)saveTapped;
@end

@implementation BKBackupViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleGrouped];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"New Backup";
    self.tableView.accessibilityIdentifier = @"com.backked.backup.table";
    self.tableView.estimatedRowHeight = 60.0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.packages = @[];
    self.matchedSettings = @[];
    self.unmatchedSettings = @[];
    self.sources = @[];
    self.warnings = @[];
    self.selectedPackages = [NSMutableSet set];
    self.selectedSettings = [NSMutableSet set];
    self.label = @"";
    self.saveItem = [[UIBarButtonItem alloc] initWithTitle:@"Save" style:UIBarButtonItemStyleDone target:self action:@selector(saveTapped)];
    self.saveItem.accessibilityIdentifier = @"com.backked.backup.save";
    self.navigationItem.rightBarButtonItem = self.saveItem;
    [self updateSaveButton];
    [self startScan];
}

- (void)updateSaveButton {
    self.saveItem.enabled = (!self.loading && !self.saving && self.scan != nil);
}

- (void)startScan {
    self.loading = YES;
    self.saving = NO;
    self.scanError = nil;
    self.scan = nil;
    [self updateSaveButton];
    if (self.isViewLoaded) [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[BKDaemonClient sharedClient] scanBackupWithReply:^(NSDictionary<NSString *, id> * _Nullable scan, NSString * _Nullable errorMessage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.loading = NO;
            if (!scan) {
                NSString *message = errorMessage ?: BKUIDaemonUnavailable();
                weakSelf.scanError = [NSError errorWithDomain:@"com.backked.error" code:1 userInfo:@{ NSLocalizedDescriptionKey: message }];
            } else {
                weakSelf.scan = scan;
                weakSelf.packages = [scan[@"packages"] isKindOfClass:[NSArray class]] ? scan[@"packages"] : @[];
                NSArray *allSettings = [scan[@"settings"] isKindOfClass:[NSArray class]] ? scan[@"settings"] : @[];
                weakSelf.sources = [scan[@"sources"] isKindOfClass:[NSArray class]] ? scan[@"sources"] : @[];
                weakSelf.warnings = [scan[@"warnings"] isKindOfClass:[NSArray class]] ? scan[@"warnings"] : @[];
                NSMutableArray *matched = [NSMutableArray array];
                NSMutableArray *unmatched = [NSMutableArray array];
                [weakSelf.selectedPackages removeAllObjects];
                [weakSelf.selectedSettings removeAllObjects];
                for (NSDictionary *pkg in weakSelf.packages) {
                    if ([pkg isKindOfClass:[NSDictionary class]] && [pkg[@"id"] isKindOfClass:[NSString class]]) {
                        if (![pkg[@"selected"] isKindOfClass:[NSNumber class]] || [pkg[@"selected"] boolValue]) {
                            [weakSelf.selectedPackages addObject:pkg[@"id"]];
                        }
                    }
                }
                for (NSDictionary *setting in allSettings) {
                    if (![setting isKindOfClass:[NSDictionary class]]) continue;
                    NSString *path = setting[@"archivePath"];
                    if (![path isKindOfClass:[NSString class]]) continue;
                    if ([setting[@"selected"] isKindOfClass:[NSNumber class]] && [setting[@"selected"] boolValue]) {
                        [weakSelf.selectedSettings addObject:path];
                    }
                    NSString *matchedPackage = setting[@"matchedPackage"];
                    if ([matchedPackage isKindOfClass:[NSString class]] && matchedPackage.length > 0) [matched addObject:setting];
                    else [unmatched addObject:setting];
                }
                weakSelf.matchedSettings = matched;
                weakSelf.unmatchedSettings = unmatched;
            }
            [weakSelf updateSaveButton];
            [weakSelf.tableView reloadData];
        });
    }];
}

- (NSInteger)activeSectionCount {
    return self.warnings.count > 0 ? 6 : 5;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (!self.scan) return 1;
    return [self activeSectionCount];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (!self.scan) return 1;
    switch (section) {
        case BKBackupSectionLabel: return 1;
        case BKBackupSectionPackages: return MAX((NSInteger)self.packages.count, 1);
        case BKBackupSectionMatchedSettings: return MAX((NSInteger)self.matchedSettings.count, 1);
        case BKBackupSectionUnmatchedSettings: return MAX((NSInteger)self.unmatchedSettings.count, 1);
        case BKBackupSectionSources: return MAX((NSInteger)self.sources.count, 1);
        case BKBackupSectionWarnings: return self.warnings.count;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (!self.scan) return nil;
    switch (section) {
        case BKBackupSectionLabel: return @"Backup Name";
        case BKBackupSectionPackages:
            return [NSString stringWithFormat:@"Tweak Packages (%lu selected)", (unsigned long)self.selectedPackages.count];
        case BKBackupSectionMatchedSettings:
            return [NSString stringWithFormat:@"Matched Tweak Settings (%lu selected)", (unsigned long)self.selectedSettings.count];
        case BKBackupSectionUnmatchedSettings:
            return [NSString stringWithFormat:@"Unmatched Settings (%lu selected)", (unsigned long)self.selectedSettings.count];
        case BKBackupSectionSources: return @"APT Sources";
        case BKBackupSectionWarnings: return @"Warnings";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (!self.scan) return nil;
    switch (section) {
        case BKBackupSectionLabel: return BKBackupShortPrivacyNotice;
        case BKBackupSectionPackages: return @"Only installed packages detected as tweaks are listed. Anything not listed here is never uninstalled or backed up.";
        case BKBackupSectionMatchedSettings: return @"Preference files linked to an installed tweak. Files that look sensitive start deselected.";
        case BKBackupSectionUnmatchedSettings: return @"Preference files that could not be linked to an installed tweak. They are deselected by default.";
        case BKBackupSectionSources: return @"APT sources are always included so missing repositories can be offered during restore.";
        case BKBackupSectionWarnings: return @"These items were skipped or need attention.";
        default: return nil;
    }
}

- (CGFloat)heightForMultilineText:(NSString *)text font:(UIFont *)font width:(CGFloat)width extra:(CGFloat)extra {
    if (text.length == 0) return 44.0;
    CGFloat usable = MAX(width, 120.0);
    CGRect rect = [text boundingRectWithSize:CGSizeMake(usable, CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin
                                  attributes:@{ NSFontAttributeName: font }
                                     context:nil];
    return ceil(rect.size.height) + extra;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat width = tableView.bounds.size.width;
    if (!self.scan) {
        NSString *text = self.scanError ? [NSString stringWithFormat:@"Could not scan this device: %@\n\nTap to retry.", self.scanError.localizedDescription ?: @"Unknown error"] : @"Scanning installed packages and preferences…";
        return [self heightForMultilineText:text font:[UIFont systemFontOfSize:15.0] width:width - 60.0 extra:44.0];
    }
    if (indexPath.section == BKBackupSectionWarnings) {
        NSString *warning = indexPath.row < (NSInteger)self.warnings.count ? self.warnings[indexPath.row] : @"";
        return [self heightForMultilineText:warning font:[UIFont systemFontOfSize:13.0] width:width - 40.0 extra:24.0];
    }
    if (indexPath.section == BKBackupSectionUnmatchedSettings) {
        NSString *text = [self settingsCellDetailForEmptyState:NO];
        (void)text;
        if (self.unmatchedSettings.count == 0) return 60.0;
    }
    return UITableViewAutomaticDimension;
}

- (NSString *)settingsCellDetailForEmptyState:(BOOL)unused {
    (void)unused;
    return @"";
}

- (UITableViewCell *)loadingCell {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.numberOfLines = 0;
    if (self.loading) {
        cell.textLabel.text = @"Scanning installed packages and preferences…";
        cell.textLabel.textColor = [UIColor darkGrayColor];
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else {
        cell.textLabel.text = [NSString stringWithFormat:@"Could not scan this device: %@\n\nTap to retry.", self.scanError.localizedDescription ?: @"Unknown error"];
        cell.textLabel.textColor = [UIColor redColor];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (UITableViewCell *)emptyCellWithText:(NSString *)text {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = text;
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.font = [UIFont italicSystemFontOfSize:14.0];
    cell.textLabel.textColor = [UIColor grayColor];
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!self.scan) return [self loadingCell];

    if (indexPath.section == BKBackupSectionLabel) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.textLabel.text = @"Name";
        cell.detailTextLabel.text = self.label.length ? self.label : @"Automatic";
        cell.detailTextLabel.textColor = self.label.length ? [UIColor darkTextColor] : [UIColor grayColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.accessibilityIdentifier = @"com.backked.backup.label";
        return cell;
    }
    if (indexPath.section == BKBackupSectionPackages) {
        if (self.packages.count == 0) return [self emptyCellWithText:@"No installed tweak packages were found."];
        NSDictionary *pkg = indexPath.row < (NSInteger)self.packages.count ? self.packages[indexPath.row] : nil;
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        NSString *identifier = [pkg[@"id"] isKindOfClass:[NSString class]] ? pkg[@"id"] : @"";
        cell.textLabel.text = identifier;
        NSString *version = [pkg[@"version"] isKindOfClass:[NSString class]] ? pkg[@"version"] : @"?";
        NSString *role = [pkg[@"role"] isKindOfClass:[NSString class]] ? pkg[@"role"] : @"tweak";
        BOOL manual = ![pkg[@"manual"] isKindOfClass:[NSNumber class]] || [pkg[@"manual"] boolValue];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ • %@%@", version, role, manual ? @"" : @" • automatic"];
        cell.accessoryType = [self.selectedPackages containsObject:identifier] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.accessibilityIdentifier = [@"com.backked.package." stringByAppendingString:identifier];
        return cell;
    }
    if (indexPath.section == BKBackupSectionMatchedSettings) {
        if (self.matchedSettings.count == 0) return [self emptyCellWithText:@"No preference files matched an installed tweak."];
        NSDictionary *setting = indexPath.row < (NSInteger)self.matchedSettings.count ? self.matchedSettings[indexPath.row] : nil;
        return [self cellForSetting:setting];
    }
    if (indexPath.section == BKBackupSectionUnmatchedSettings) {
        if (self.unmatchedSettings.count == 0) return [self emptyCellWithText:@"Every discovered preference file matched a tweak, or none were found."];
        NSDictionary *setting = indexPath.row < (NSInteger)self.unmatchedSettings.count ? self.unmatchedSettings[indexPath.row] : nil;
        return [self cellForSetting:setting];
    }
    if (indexPath.section == BKBackupSectionSources) {
        if (self.sources.count == 0) return [self emptyCellWithText:@"No APT sources were found."];
        NSDictionary *source = indexPath.row < (NSInteger)self.sources.count ? self.sources[indexPath.row] : nil;
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = [source[@"uri"] isKindOfClass:[NSString class]] ? source[@"uri"] : @"";
        cell.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        NSArray *components = [source[@"components"] isKindOfClass:[NSArray class]] ? source[@"components"] : @[];
        NSString *suite = [source[@"suite"] isKindOfClass:[NSString class]] ? source[@"suite"] : @"";
        NSString *compText = components.count ? [components componentsJoinedByString:@" "] : @"";
        NSString *options = [source[@"options"] isKindOfClass:[NSString class]] ? source[@"options"] : @"";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@%@%@%@", suite, compText.length ? [@" " stringByAppendingString:compText] : @"", options.length ? [@" [" stringByAppendingString:options] : @"", options.length ? @"]" : @""];
        cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        return cell;
    }
    if (indexPath.section == BKBackupSectionWarnings) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        NSString *warning = indexPath.row < (NSInteger)self.warnings.count ? self.warnings[indexPath.row] : @"";
        cell.textLabel.text = warning;
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = [UIFont systemFontOfSize:13.0];
        cell.textLabel.textColor = [UIColor darkGrayColor];
        return cell;
    }
    return [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
}

- (UITableViewCell *)cellForSetting:(NSDictionary *)setting {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSString *archivePath = [setting[@"archivePath"] isKindOfClass:[NSString class]] ? setting[@"archivePath"] : @"";
    NSString *domain = [setting[@"domain"] isKindOfClass:[NSString class]] ? setting[@"domain"] : @"";
    NSString *groupId = [setting[@"groupId"] isKindOfClass:[NSString class]] ? setting[@"groupId"] : nil;
    BOOL sensitive = [setting[@"sensitive"] isKindOfClass:[NSNumber class]] && [setting[@"sensitive"] boolValue];
    cell.textLabel.text = groupId.length ? [NSString stringWithFormat:@"%@ (App Group: %@)", domain, groupId] : domain;
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    NSString *matched = [setting[@"matchedPackage"] isKindOfClass:[NSString class]] ? setting[@"matchedPackage"] : nil;
    if (matched.length) [details addObject:[@"Matched: " stringByAppendingString:matched]];
    else [details addObject:@"No matching package"];
    NSNumber *size = [setting[@"size"] isKindOfClass:[NSNumber class]] ? setting[@"size"] : nil;
    if (size) [details addObject:BKUIFormatBytes(size.unsignedLongLongValue)];
    if (sensitive) [details addObject:@"Sensitive — review before including"];
    cell.detailTextLabel.text = [details componentsJoinedByString:@" • "];
    cell.detailTextLabel.numberOfLines = 2;
    cell.detailTextLabel.textColor = sensitive ? [UIColor colorWithRed:0.75 green:0.40 blue:0.0 alpha:1.0] : [UIColor grayColor];
    cell.accessoryType = [self.selectedSettings containsObject:archivePath] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityIdentifier = [@"com.backked.setting." stringByAppendingString:archivePath];
    return cell;
}

- (void)promptForLabel {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Backup Name" message:@"Optional. Leave empty to use an automatic timestamped name." preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Backup name";
        textField.text = self.label;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeSentences;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (text.length > 80) text = [text substringToIndex:80];
        weakSelf.label = text;
        [weakSelf.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:0 inSection:BKBackupSectionLabel]] withRowAnimation:UITableViewRowAnimationNone];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!self.scan) {
        if (!self.loading && self.scanError) [self startScan];
        return;
    }
    switch (indexPath.section) {
        case BKBackupSectionLabel:
            [self promptForLabel];
            break;
        case BKBackupSectionPackages: {
            if (indexPath.row >= (NSInteger)self.packages.count) return;
            NSString *identifier = self.packages[indexPath.row][@"id"];
            if (![identifier isKindOfClass:[NSString class]]) return;
            if ([self.selectedPackages containsObject:identifier]) [self.selectedPackages removeObject:identifier];
            else [self.selectedPackages addObject:identifier];
            [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
            [tableView reloadSections:[NSIndexSet indexSetWithIndex:BKBackupSectionPackages] withRowAnimation:UITableViewRowAnimationNone];
            break;
        }
        case BKBackupSectionMatchedSettings:
        case BKBackupSectionUnmatchedSettings: {
            NSArray<NSDictionary *> *list = indexPath.section == BKBackupSectionMatchedSettings ? self.matchedSettings : self.unmatchedSettings;
            if (indexPath.row >= (NSInteger)list.count) return;
            NSString *archivePath = list[indexPath.row][@"archivePath"];
            if (![archivePath isKindOfClass:[NSString class]]) return;
            if ([self.selectedSettings containsObject:archivePath]) [self.selectedSettings removeObject:archivePath];
            else [self.selectedSettings addObject:archivePath];
            [tableView reloadSections:[NSIndexSet indexSetWithIndex:(NSUInteger)indexPath.section] withRowAnimation:UITableViewRowAnimationNone];
            /* Reload the other settings section header because it also shows the total selected count. */
            NSInteger other = indexPath.section == BKBackupSectionMatchedSettings ? BKBackupSectionUnmatchedSettings : BKBackupSectionMatchedSettings;
            [tableView reloadSections:[NSIndexSet indexSetWithIndex:(NSUInteger)other] withRowAnimation:UITableViewRowAnimationNone];
            break;
        }
        default:
            break;
    }
}

- (void)saveTapped {
    if (self.loading || self.saving || !self.scan) return;
    NSMutableDictionary *selection = [NSMutableDictionary dictionary];
    selection[@"packageIds"] = [[self.selectedPackages allObjects] sortedArrayUsingSelector:@selector(compare:)];
    selection[@"settingPaths"] = [[self.selectedSettings allObjects] sortedArrayUsingSelector:@selector(compare:)];
    if (self.label.length) selection[@"label"] = self.label;
    self.saving = YES;
    [self updateSaveButton];
    BKUIShowBusy(self.view, @"Creating backup…");
    __weak typeof(self) weakSelf = self;
    [[BKDaemonClient sharedClient] createBackupWithSelection:selection reply:^(NSDictionary<NSString *, id> * _Nullable item, NSString * _Nullable errorMessage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.saving = NO;
            BKUIHideBusy(weakSelf.view);
            [weakSelf updateSaveButton];
            if (!item) {
                NSString *message = errorMessage ?: BKUIDaemonUnavailable();
                BKUIAlert(weakSelf, @"Backup Not Saved", message);
                return;
            }
            NSString *savedName = [item[@"fileName"] isKindOfClass:[NSString class]] ? item[@"fileName"] : @"Backup";
            NSUInteger packageCount = [item[@"packageCount"] isKindOfClass:[NSNumber class]] ? [item[@"packageCount"] unsignedIntegerValue] : 0;
            NSUInteger settingCount = [item[@"settingCount"] isKindOfClass:[NSNumber class]] ? [item[@"settingCount"] unsignedIntegerValue] : 0;
            NSUInteger warningCount = [item[@"warningsCount"] isKindOfClass:[NSNumber class]] ? [item[@"warningsCount"] unsignedIntegerValue] : 0;
            NSMutableString *message = [NSMutableString stringWithFormat:@"Saved %@\n%lu package(s), %lu preference file(s)", savedName, (unsigned long)packageCount, (unsigned long)settingCount];
            if (warningCount > 0) [message appendFormat:@", %lu warning(s)", (unsigned long)warningCount];
            [message appendString:@".\n\nThis backup is an unencrypted local file. Keep it somewhere private."];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Backup Saved" message:message preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                [weakSelf.navigationController popToRootViewControllerAnimated:YES];
            }]];
            [weakSelf presentViewController:alert animated:YES completion:nil];
        });
    }];
}

@end
