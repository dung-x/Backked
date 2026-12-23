#import "BKRestorePreviewViewController.h"
#import "BKUICommon.h"
#import "BKDaemonClient.h"

typedef NS_ENUM(NSInteger, BKPreviewSectionKind) {
    BKPreviewSectionSummary = 0,
    BKPreviewSectionOptions = 1,
    BKPreviewSectionPackagesToInstall = 2,
    BKPreviewSectionPackagesPresent = 3,
    BKPreviewSectionSourcesToAdd = 4,
    BKPreviewSectionSettingsToRestore = 5,
    BKPreviewSectionSettingsSkipped = 6,
    BKPreviewSectionWarnings = 7,
};

typedef NS_ENUM(NSInteger, BKPreviewSwitchTag) {
    BKPreviewSwitchPackages = 1001,
    BKPreviewSwitchSettings = 1002,
    BKPreviewSwitchSources = 1003,
    BKPreviewSwitchSnapshot = 1004,
};

@interface BKRestorePreviewViewController ()
@property (nonatomic, strong) NSData *archiveData;
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, strong) NSDictionary<NSString *, id> *archiveInfo;
@property (nonatomic, strong) NSDictionary<NSString *, id> *plan;
@property (nonatomic, strong) NSArray<NSNumber *> *sectionOrder;
@property (nonatomic, copy) NSArray<NSString *> *packagesToInstall;
@property (nonatomic, copy) NSArray<NSDictionary *> *packagesPresent;
@property (nonatomic, copy) NSArray<NSString *> *sourcesToAdd;
@property (nonatomic, copy) NSArray<NSDictionary *> *settingsToRestore;
@property (nonatomic, copy) NSArray<NSDictionary *> *settingsSkipped;
@property (nonatomic, copy) NSArray<NSString *> *warnings;
@property (nonatomic, assign) BOOL restoring;
@property (nonatomic, strong) UISwitch *packagesSwitch;
@property (nonatomic, strong) UISwitch *settingsSwitch;
@property (nonatomic, strong) UISwitch *sourcesSwitch;
@property (nonatomic, strong) UISwitch *snapshotSwitch;
@property (nonatomic, strong) UIBarButtonItem *restoreItem;
- (NSArray<NSString *> *)stringArray:(id)value;
- (NSArray<NSDictionary *> *)dictionaryArray:(id)value;
- (void)updateRestoreButton;
- (BKPreviewSectionKind)sectionKindForIndex:(NSInteger)section;
- (NSString *)summaryText;
- (CGFloat)heightForMultilineText:(NSString *)text font:(UIFont *)font width:(CGFloat)width extra:(CGFloat)extra;
- (UITableViewCell *)infoCellWithText:(NSString *)text;
- (UITableViewCell *)switchCellWithTitle:(NSString *)title detail:(NSString *)detail tag:(BKPreviewSwitchTag)tag on:(BOOL)on;
- (void)switchChanged:(UISwitch *)sender;
- (void)restoreTapped;
- (void)performRestore;
- (NSString *)resultMessageForReport:(NSDictionary<NSString *, id> *)report;
- (void)presentResultForReport:(NSDictionary<NSString *, id> *)report transportError:(NSString *)errorMessage;
- (void)respring;
@end

@implementation BKRestorePreviewViewController

- (instancetype)initWithArchiveData:(NSData *)archiveData
                           fileName:(NSString *)fileName
                         planReport:(NSDictionary<NSString *, id> *)planReport {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _archiveData = archiveData;
        _fileName = [fileName copy];
        _archiveInfo = [planReport[@"archive"] isKindOfClass:[NSDictionary class]] ? planReport[@"archive"] : @{};
        _plan = [planReport[@"plan"] isKindOfClass:[NSDictionary class]] ? planReport[@"plan"] : @{};
        _packagesToInstall = [self stringArray:_plan[@"packagesToInstall"]];
        _packagesPresent = [self dictionaryArray:_plan[@"packagesPresent"]];
        _sourcesToAdd = [self stringArray:_plan[@"sourcesToAdd"]];
        _settingsToRestore = [self dictionaryArray:_plan[@"settingsToRestore"]];
        _settingsSkipped = [self dictionaryArray:_plan[@"settingsSkipped"]];
        _warnings = [self stringArray:_plan[@"warnings"]];
        NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithObjects:
            @(BKPreviewSectionSummary), @(BKPreviewSectionOptions),
            @(BKPreviewSectionPackagesToInstall), @(BKPreviewSectionSourcesToAdd),
            @(BKPreviewSectionSettingsToRestore), nil];
        if (_packagesPresent.count) [order insertObject:@(BKPreviewSectionPackagesPresent) atIndex:3];
        if (_settingsSkipped.count) [order addObject:@(BKPreviewSectionSettingsSkipped)];
        if (_warnings.count) [order addObject:@(BKPreviewSectionWarnings)];
        _sectionOrder = order;
    }
    return self;
}

- (NSArray<NSString *> *)stringArray:(id)value {
    if (![value isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (id item in (NSArray *)value) {
        if ([item isKindOfClass:[NSString class]]) [out addObject:item];
        else if ([item isKindOfClass:[NSNumber class]]) [out addObject:[item stringValue]];
    }
    return out;
}

- (NSArray<NSDictionary *> *)dictionaryArray:(id)value {
    if (![value isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (id item in (NSArray *)value) {
        if ([item isKindOfClass:[NSDictionary class]]) [out addObject:item];
    }
    return out;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Restore Backup";
    self.tableView.accessibilityIdentifier = @"com.backked.restorePreview.table";
    self.tableView.estimatedRowHeight = 60.0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.restoreItem = [[UIBarButtonItem alloc] initWithTitle:@"Restore" style:UIBarButtonItemStyleDone target:self action:@selector(restoreTapped)];
    self.restoreItem.accessibilityIdentifier = @"com.backked.restore.confirm";
    self.navigationItem.rightBarButtonItem = self.restoreItem;
    [self updateRestoreButton];
}

- (void)updateRestoreButton {
    self.restoreItem.enabled = !self.restoring;
}

- (BKPreviewSectionKind)sectionKindForIndex:(NSInteger)section {
    if (section < 0 || section >= (NSInteger)self.sectionOrder.count) return BKPreviewSectionSummary;
    return (BKPreviewSectionKind)[self.sectionOrder[section] integerValue];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.sectionOrder.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self sectionKindForIndex:section]) {
        case BKPreviewSectionSummary: return 1;
        case BKPreviewSectionOptions: return 4;
        case BKPreviewSectionPackagesToInstall: return MAX((NSInteger)self.packagesToInstall.count, 1);
        case BKPreviewSectionPackagesPresent: return self.packagesPresent.count;
        case BKPreviewSectionSourcesToAdd: return MAX((NSInteger)self.sourcesToAdd.count, 1);
        case BKPreviewSectionSettingsToRestore: return MAX((NSInteger)self.settingsToRestore.count, 1);
        case BKPreviewSectionSettingsSkipped: return self.settingsSkipped.count;
        case BKPreviewSectionWarnings: return self.warnings.count;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self sectionKindForIndex:section]) {
        case BKPreviewSectionSummary: return @"Backup Summary";
        case BKPreviewSectionOptions: return @"Restore Options";
        case BKPreviewSectionPackagesToInstall: return [NSString stringWithFormat:@"Packages to Install (%lu)", (unsigned long)self.packagesToInstall.count];
        case BKPreviewSectionPackagesPresent: return [NSString stringWithFormat:@"Already Installed (%lu)", (unsigned long)self.packagesPresent.count];
        case BKPreviewSectionSourcesToAdd: return [NSString stringWithFormat:@"APT Sources to Add (%lu)", (unsigned long)self.sourcesToAdd.count];
        case BKPreviewSectionSettingsToRestore: return [NSString stringWithFormat:@"Preferences to Restore (%lu)", (unsigned long)self.settingsToRestore.count];
        case BKPreviewSectionSettingsSkipped: return [NSString stringWithFormat:@"Skipped Settings (%lu)", (unsigned long)self.settingsSkipped.count];
        case BKPreviewSectionWarnings: return [NSString stringWithFormat:@"Warnings (%lu)", (unsigned long)self.warnings.count];
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch ([self sectionKindForIndex:section]) {
        case BKPreviewSectionSummary:
            return @"Restoring overwrites preference files on this device. When the snapshot option is on, existing sources and preference files are copied into the Backked restore-snapshot folder before changes are made.";
        case BKPreviewSectionOptions:
            return @"Packages are installed with apt-get by the Backked helper. Already-installed packages are left alone.";
        case BKPreviewSectionPackagesToInstall:
            return @"Only packages recorded in this backup are offered. Nothing else is removed.";
        case BKPreviewSectionSourcesToAdd:
            return @"Missing sources are added as a new file in /etc/apt/sources.list.d. Existing source files are never edited in place.";
        case BKPreviewSectionSettingsToRestore:
            return @"Only valid preference dictionaries are restored, with owner mobile (501:501) and mode 0600.";
        case BKPreviewSectionSettingsSkipped:
            return @"These entries are part of the archive but will not be restored on this device.";
        default:
            return nil;
    }
}

- (NSString *)summaryText {
    NSString *label = [self.archiveInfo[@"label"] isKindOfClass:[NSString class]] ? self.archiveInfo[@"label"] : @"";
    NSString *identifier = [self.archiveInfo[@"id"] isKindOfClass:[NSString class]] ? self.archiveInfo[@"id"] : @"";
    NSString *title = label.length ? label : (identifier.length ? identifier : self.fileName);
    NSString *created = [self.archiveInfo[@"createdAt"] isKindOfClass:[NSString class]] ? BKUIFormatDateString(self.archiveInfo[@"createdAt"]) : @"";
    NSString *layout = [self.archiveInfo[@"layout"] isKindOfClass:[NSString class]] ? self.archiveInfo[@"layout"] : @"";
    NSString *ios = [self.archiveInfo[@"ios"] isKindOfClass:[NSString class]] ? self.archiveInfo[@"ios"] : @"";
    NSString *arch = [self.archiveInfo[@"arch"] isKindOfClass:[NSString class]] ? self.archiveInfo[@"arch"] : @"";
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (created.length) [meta addObject:created];
    if (layout.length) [meta addObject:layout];
    if (ios.length) [meta addObject:[@"iOS " stringByAppendingString:ios]];
    if (arch.length) [meta addObject:arch];
    NSUInteger sensitiveCount = 0;
    for (NSDictionary *setting in self.settingsToRestore) {
        if ([setting[@"sensitive"] isKindOfClass:[NSNumber class]] && [setting[@"sensitive"] boolValue]) sensitiveCount++;
    }
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@\n%@\n", title, self.fileName];
    if (meta.count) [text appendFormat:@"%@\n", [meta componentsJoinedByString:@" • "]];
    [text appendFormat:@"%lu package(s) to install • %lu already installed\n%lu source(s) to add • %lu preference file(s) to restore",
        (unsigned long)self.packagesToInstall.count, (unsigned long)self.packagesPresent.count,
        (unsigned long)self.sourcesToAdd.count, (unsigned long)self.settingsToRestore.count];
    if (sensitiveCount > 0) {
        [text appendFormat:@"\n%lu preference file(s) look sensitive. Review them before restoring.", (unsigned long)sensitiveCount];
    }
    return text;
}

- (CGFloat)heightForMultilineText:(NSString *)text font:(UIFont *)font width:(CGFloat)width extra:(CGFloat)extra {
    if (text.length == 0) return 44.0;
    CGRect rect = [text boundingRectWithSize:CGSizeMake(MAX(width, 120.0), CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin
                                  attributes:@{ NSFontAttributeName: font }
                                     context:nil];
    return ceil(rect.size.height) + extra;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat width = tableView.bounds.size.width - 40.0;
    switch ([self sectionKindForIndex:indexPath.section]) {
        case BKPreviewSectionSummary:
            return [self heightForMultilineText:[self summaryText] font:[UIFont systemFontOfSize:14.0] width:width extra:28.0];
        case BKPreviewSectionSourcesToAdd:
            if (self.sourcesToAdd.count == 0) return 60.0;
            if (indexPath.row < (NSInteger)self.sourcesToAdd.count) {
                return [self heightForMultilineText:self.sourcesToAdd[indexPath.row] font:[UIFont fontWithName:@"Menlo" size:12.0] ?: [UIFont systemFontOfSize:12.0] width:width extra:24.0];
            }
            break;
        case BKPreviewSectionWarnings:
            if (indexPath.row < (NSInteger)self.warnings.count) {
                return [self heightForMultilineText:self.warnings[indexPath.row] font:[UIFont systemFontOfSize:13.0] width:width extra:24.0];
            }
            break;
        case BKPreviewSectionSettingsSkipped:
            if (indexPath.row < (NSInteger)self.settingsSkipped.count) {
                NSDictionary *entry = self.settingsSkipped[indexPath.row];
                NSString *text = [NSString stringWithFormat:@"%@\n%@", entry[@"archivePath"] ?: @"", entry[@"reason"] ?: @""];
                return [self heightForMultilineText:text font:[UIFont systemFontOfSize:13.0] width:width extra:32.0];
            }
            break;
        default:
            break;
    }
    return UITableViewAutomaticDimension;
}

- (UITableViewCell *)infoCellWithText:(NSString *)text {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = text;
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.font = [UIFont italicSystemFontOfSize:14.0];
    cell.textLabel.textColor = [UIColor grayColor];
    return cell;
}

- (UITableViewCell *)switchCellWithTitle:(NSString *)title detail:(NSString *)detail tag:(BKPreviewSwitchTag)tag on:(BOOL)on {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.numberOfLines = 2;
    UISwitch *toggle = [[UISwitch alloc] init];
    toggle.on = on;
    toggle.tag = tag;
    [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    switch (tag) {
        case BKPreviewSwitchPackages: self.packagesSwitch = toggle; break;
        case BKPreviewSwitchSettings: self.settingsSwitch = toggle; break;
        case BKPreviewSwitchSources: self.sourcesSwitch = toggle; break;
        case BKPreviewSwitchSnapshot: self.snapshotSwitch = toggle; break;
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    BKPreviewSectionKind kind = [self sectionKindForIndex:indexPath.section];
    switch (kind) {
        case BKPreviewSectionSummary: {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = [self summaryText];
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.font = [UIFont systemFontOfSize:14.0];
            return cell;
        }
        case BKPreviewSectionOptions: {
            switch (indexPath.row) {
                case 0: return [self switchCellWithTitle:@"Install missing tweaks" detail:@"Run apt-get install for packages not already installed." tag:BKPreviewSwitchPackages on:YES];
                case 1: return [self switchCellWithTitle:@"Restore preferences" detail:@"Overwrite preference plists recorded in this backup." tag:BKPreviewSwitchSettings on:YES];
                case 2: return [self switchCellWithTitle:@"Add missing APT sources" detail:@"Add repositories that are not already configured." tag:BKPreviewSwitchSources on:YES];
                default: return [self switchCellWithTitle:@"Create restore snapshot" detail:@"Copy current sources and preferences before changing them." tag:BKPreviewSwitchSnapshot on:YES];
            }
        }
        case BKPreviewSectionPackagesToInstall: {
            if (self.packagesToInstall.count == 0) return [self infoCellWithText:@"All archived tweaks are already installed."];
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = self.packagesToInstall[indexPath.row];
            cell.detailTextLabel.text = @"Not currently installed";
            return cell;
        }
        case BKPreviewSectionPackagesPresent: {
            NSDictionary *pkg = self.packagesPresent[indexPath.row];
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = [pkg[@"id"] isKindOfClass:[NSString class]] ? pkg[@"id"] : @"";
            NSString *installed = [pkg[@"version"] isKindOfClass:[NSString class]] ? pkg[@"version"] : @"?";
            NSString *archived = [pkg[@"archivedVersion"] isKindOfClass:[NSString class]] ? pkg[@"archivedVersion"] : @"";
            cell.detailTextLabel.text = archived.length && ![archived isEqualToString:installed] ? [NSString stringWithFormat:@"Installed %@ • backup had %@", installed, archived] : [NSString stringWithFormat:@"Installed %@", installed];
            return cell;
        }
        case BKPreviewSectionSourcesToAdd: {
            if (self.sourcesToAdd.count == 0) return [self infoCellWithText:@"All archived sources are already configured."];
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = self.sourcesToAdd[indexPath.row];
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.font = [UIFont fontWithName:@"Menlo" size:12.0] ?: [UIFont systemFontOfSize:12.0];
            return cell;
        }
        case BKPreviewSectionSettingsToRestore: {
            if (self.settingsToRestore.count == 0) return [self infoCellWithText:@"No preference files will be restored."];
            NSDictionary *entry = self.settingsToRestore[indexPath.row];
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            NSString *domain = [entry[@"domain"] isKindOfClass:[NSString class]] ? entry[@"domain"] : @"";
            NSString *groupId = [entry[@"groupId"] isKindOfClass:[NSString class]] ? entry[@"groupId"] : nil;
            BOOL sensitive = [entry[@"sensitive"] isKindOfClass:[NSNumber class]] && [entry[@"sensitive"] boolValue];
            cell.textLabel.text = groupId.length ? [NSString stringWithFormat:@"%@ (App Group: %@)", domain, groupId] : domain;
            NSString *archivePath = [entry[@"archivePath"] isKindOfClass:[NSString class]] ? entry[@"archivePath"] : @"";
            NSString *matched = [entry[@"matchedPackage"] isKindOfClass:[NSString class]] ? entry[@"matchedPackage"] : @"";
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            if (matched.length) [parts addObject:[@"Matched: " stringByAppendingString:matched]];
            if (sensitive) [parts addObject:@"Sensitive"];
            cell.detailTextLabel.text = parts.count ? [NSString stringWithFormat:@"%@ • %@", archivePath, [parts componentsJoinedByString:@" • "]] : archivePath;
            cell.detailTextLabel.numberOfLines = 2;
            cell.detailTextLabel.textColor = sensitive ? [UIColor colorWithRed:0.75 green:0.40 blue:0.0 alpha:1.0] : [UIColor grayColor];
            return cell;
        }
        case BKPreviewSectionSettingsSkipped: {
            NSDictionary *entry = self.settingsSkipped[indexPath.row];
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = [entry[@"archivePath"] isKindOfClass:[NSString class]] ? entry[@"archivePath"] : @"";
            cell.textLabel.font = [UIFont systemFontOfSize:13.0];
            cell.detailTextLabel.text = [entry[@"reason"] isKindOfClass:[NSString class]] ? entry[@"reason"] : @"Unavailable on this device.";
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.textColor = [UIColor darkGrayColor];
            return cell;
        }
        case BKPreviewSectionWarnings: {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = self.warnings[indexPath.row];
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.font = [UIFont systemFontOfSize:13.0];
            cell.textLabel.textColor = [UIColor darkGrayColor];
            return cell;
        }
    }
    return [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
}

- (void)switchChanged:(UISwitch *)sender {
    /* States are read directly from the switches when Restore is tapped. */
    (void)sender;
}

- (void)restoreTapped {
    if (self.restoring) return;
    NSMutableArray<NSString *> *changes = [NSMutableArray array];
    if (self.packagesSwitch.isOn && self.packagesToInstall.count) [changes addObject:[NSString stringWithFormat:@"install %lu package(s)", (unsigned long)self.packagesToInstall.count]];
    if (self.sourcesSwitch.isOn && self.sourcesToAdd.count) [changes addObject:[NSString stringWithFormat:@"add %lu source(s)", (unsigned long)self.sourcesToAdd.count]];
    if (self.settingsSwitch.isOn && self.settingsToRestore.count) [changes addObject:[NSString stringWithFormat:@"overwrite %lu preference file(s)", (unsigned long)self.settingsToRestore.count]];
    NSString *summary = changes.count ? [@"This will " stringByAppendingString:[changes componentsJoinedByString:@", "]] : @"No changes are selected.";
    NSString *message = [NSString stringWithFormat:@"%@\n\nRestoring packages requires network access. Existing preference files selected for restore will be overwritten.%@", summary, (self.snapshotSwitch.isOn ? @" A snapshot will be saved first." : @" No snapshot will be saved.")];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Restore Backup?" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Restore" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [weakSelf performRestore];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performRestore {
    BOOL restorePackages = self.packagesSwitch.isOn;
    BOOL restoreSettings = self.settingsSwitch.isOn;
    BOOL installSources = self.sourcesSwitch.isOn;
    BOOL snapshot = self.snapshotSwitch.isOn;
    NSDictionary *options = @{
        @"dryRun": @NO,
        @"restorePackages": @(restorePackages),
        @"restoreSettings": @(restoreSettings),
        @"installMissingSources": @(installSources),
        @"snapshot": @(snapshot),
    };
    self.restoring = YES;
    [self updateRestoreButton];
    BKUIShowBusy(self.view, @"Restoring backup…");
    __weak typeof(self) weakSelf = self;
    [[BKDaemonClient sharedClient] restoreArchiveData:self.archiveData options:options reply:^(NSDictionary<NSString *, id> * _Nullable report, NSString * _Nullable errorMessage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.restoring = NO;
            [weakSelf updateRestoreButton];
            BKUIHideBusy(weakSelf.view);
            if (!report) {
                BKUIAlert(weakSelf, @"Restore Failed", errorMessage ?: BKUIDaemonUnavailable());
                return;
            }
            [weakSelf presentResultForReport:report transportError:errorMessage];
        });
    }];
}

- (NSString *)resultMessageForReport:(NSDictionary<NSString *, id> *)report {
    NSMutableString *message = [NSMutableString string];
    NSArray<NSString *> *installed = [self stringArray:report[@"installed"]];
    NSArray<NSString *> *restored = [self stringArray:report[@"restoredSettings"]];
    NSArray<NSString *> *sourcesAdded = [self stringArray:report[@"sourcesAdded"]];
    NSArray<NSString *> *failedPackages = [self stringArray:report[@"failedPackages"]];
    NSArray<NSDictionary *> *failedSettings = [self dictionaryArray:report[@"failedSettings"]];
    NSArray<NSString *> *errors = [self stringArray:report[@"errors"]];
    NSArray<NSString *> *warnings = [self stringArray:report[@"warnings"]];
    [message appendFormat:@"Installed %lu package(s)\nRestored %lu preference file(s)\nAdded %lu APT source(s)",
        (unsigned long)installed.count, (unsigned long)restored.count, (unsigned long)sourcesAdded.count];
    NSString *snapshotId = [report[@"snapshotId"] isKindOfClass:[NSString class]] ? report[@"snapshotId"] : nil;
    if (snapshotId.length) [message appendFormat:@"\nRestore snapshot: %@", snapshotId];
    if (failedPackages.count) [message appendFormat:@"\n\nPackages that may not have installed:\n%@", [failedPackages componentsJoinedByString:@"\n"]];
    if (failedSettings.count) {
        [message appendString:@"\n\nPreferences that failed:"];
        for (NSDictionary *failure in failedSettings) {
            [message appendFormat:@"\n%@ — %@", failure[@"archivePath"] ?: @"?", failure[@"error"] ?: @"error"];
        }
    }
    if (errors.count) [message appendFormat:@"\n\nErrors:\n• %@", [errors componentsJoinedByString:@"\n• "]];
    if (warnings.count) [message appendFormat:@"\n\nWarnings:\n• %@", [warnings componentsJoinedByString:@"\n• "]];
    if (message.length > 4500) {
        [message deleteCharactersInRange:NSMakeRange(4200, message.length - 4200)];
        [message appendString:@"\n…"];
    }
    return message;
}

- (void)presentResultForReport:(NSDictionary<NSString *, id> *)report transportError:(NSString *)errorMessage {
    BOOL ok = [report[@"ok"] isKindOfClass:[NSNumber class]] && [report[@"ok"] boolValue];
    BOOL respring = [report[@"respringRecommended"] isKindOfClass:[NSNumber class]] && [report[@"respringRecommended"] boolValue];
    NSString *title = ok ? @"Restore Complete" : @"Restore Finished with Issues";
    NSMutableString *message = [[self resultMessageForReport:report] mutableCopy];
    if (!ok && !message.length) [message appendString:errorMessage ?: @"The restore did not complete."];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Done" style:respring ? UIAlertActionStyleDefault : UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        if (weakSelf.navigationController.topViewController == weakSelf) {
            [weakSelf.navigationController popViewControllerAnimated:YES];
        }
    }]];
    if (respring) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Respring Now" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [weakSelf respring];
        }]];
    }
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)respring {
    BKUIShowBusy(self.view, @"Respiring…");
    __weak typeof(self) weakSelf = self;
    [[BKDaemonClient sharedClient] respringWithReply:^(BOOL ok, NSString * _Nullable errorMessage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BKUIHideBusy(weakSelf.view);
            if (!ok) {
                BKUIAlert(weakSelf, @"Respring Failed", errorMessage ?: @"The helper could not respring SpringBoard. You can respring manually.");
            } else if (weakSelf.navigationController.topViewController == weakSelf) {
                [weakSelf.navigationController popViewControllerAnimated:YES];
            }
        });
    }];
}

@end
