// SPDX-License-Identifier: GPL-3.0-or-later
// PreferenceLoader pane for IslandOffset.

#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

@class PSSpecifier;

@interface PSSpecifier : NSObject
+ (instancetype)groupSpecifierWithName:(NSString *)name;
+ (instancetype)preferenceSpecifierNamed:(NSString *)name
                                 target:(id)target
                                    set:(SEL)set
                                    get:(SEL)get
                                 detail:(Class)detail
                                   cell:(NSInteger)cell
                                   edit:(Class)edit;
- (void)setProperty:(id)value forKey:(NSString *)key;
- (id)propertyForKey:(NSString *)key;
@end

@interface PSListController : UIViewController
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
- (void)reloadSpecifiers;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
@end

static NSString *const kDomain = @"com.idroid.islandoffset";
static NSString *const kConfigPath = @"/var/mobile/Media/iDroidIslandOffset";
static NSString *const kChangedNote = @"com.idroid.islandoffset.changed";

static double clamp_value(double v) {
    if (!isfinite(v)) return 0;
    if (v < -20) return -20;
    if (v > 20) return 20;
    return v;
}

static double read_file_double(NSString *key, double fallback) {
    NSString *text = [NSString stringWithContentsOfFile:kConfigPath encoding:NSUTF8StringEncoding error:nil];
    if (!text) return fallback;
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSInteger index = [key isEqualToString:@"barOffset"] ? 1 : 0;
    if (lines.count <= (NSUInteger)index) return fallback;
    NSString *line = [lines objectAtIndex:(NSUInteger)index];
    NSScanner *scanner = [NSScanner scannerWithString:line];
    double v = 0;
    if (![scanner scanDouble:&v]) return fallback;
    return clamp_value(v);
}

static double read_pref(NSString *key, double fallback) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kDomain);
    if (value) {
        double result = fallback;
        if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &result);
            result = clamp_value(result);
        }
        CFRelease(value);
        return result;
    }
    if ([key isEqualToString:@"islandOffset"]) {
        double legacy = read_file_double(@"islandOffset", NAN);
        return isfinite(legacy) ? legacy : -1.5;
    }
    double island = read_pref(@"islandOffset", -1.5);
    double legacyBar = read_file_double(@"barOffset", NAN);
    return isfinite(legacyBar) ? legacyBar : island;
}

static void write_pref(NSString *key, double value) {
    NSNumber *number = @(clamp_value(value));
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFNumberRef)number, (__bridge CFStringRef)kDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFNotificationName)kChangedNote, NULL, NULL, true);
}

static NSString *format_value(double value) {
    if (fabs(value) < 0.005) value = 0;
    return [NSString stringWithFormat:@"%+.2f pt", value];
}

@interface IslandOffsetPrefsRootController : PSListController
@end

@implementation IslandOffsetPrefsRootController

- (instancetype)init {
    self = [super init];
    if (self) self.title = @"灵动岛位置";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"灵动岛位置";
    if ([super specifiers].count == 0) {
        [self setSpecifiers:[self buildSpecifiers]];
    }
}

- (PSSpecifier *)buttonNamed:(NSString *)name action:(SEL)action {
    PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:name target:self set:nil get:nil detail:nil cell:13 edit:nil];
    [spec setProperty:NSStringFromSelector(action) forKey:@"action"];
    return spec;
}

- (PSSpecifier *)groupNamed:(NSString *)name footer:(NSString *)footer {
    PSSpecifier *group = nil;
    if ([PSSpecifier respondsToSelector:@selector(groupSpecifierWithName:)])
        group = [PSSpecifier groupSpecifierWithName:name];
    else
        group = [PSSpecifier preferenceSpecifierNamed:name target:nil set:nil get:nil detail:nil cell:0 edit:nil];
    if (footer) [group setProperty:footer forKey:@"footerText"];
    return group;
}

- (NSArray *)buildSpecifiers {
    NSMutableArray *rows = [NSMutableArray array];
    double island = read_pref(@"islandOffset", -1.5);
    double bar = read_pref(@"barOffset", island);

    [rows addObject:[self groupNamed:@"灵动岛位置"
        footer:@"单位 pt，负数为向上，范围 -20 到 20。修改后重启 SpringBoard 生效；第二项设为 0 可以只移动灵动岛。"]];
    [rows addObject:[self buttonNamed:[NSString stringWithFormat:@"灵动岛上下偏移：%@", format_value(island)]
                              action:@selector(editIsland:)]];
    [rows addObject:[self buttonNamed:[NSString stringWithFormat:@"状态栏/顶部避让偏移：%@", format_value(bar)]
                              action:@selector(editBar:)]];
    [rows addObject:[self groupNamed:nil footer:nil]];
    [rows addObject:[self buttonNamed:@"恢复默认（-1.5 / -1.5）" action:@selector(resetDefaults:)]];
    return rows;
}

- (NSArray *)specifiers {
    NSArray *specs = [super specifiers];
    if (specs.count == 0) {
        specs = [self buildSpecifiers];
        [self setSpecifiers:specs];
    }
    return specs;
}

- (void)refreshRows {
    [self setSpecifiers:[self buildSpecifiers]];
    [self reloadSpecifiers];
}

- (void)promptForTitle:(NSString *)title current:(double)current save:(void (^)(double value))save {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:@"负数向上，范围 -20.0 到 20.0" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = [NSString stringWithFormat:@"%.2f", current];
        field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        NSScanner *scanner = [NSScanner scannerWithString:text];
        double value = 0;
        if (![scanner scanDouble:&value] || ![scanner isAtEnd]) {
            UIAlertController *bad = [UIAlertController alertControllerWithTitle:@"输入无效"
                message:@"请输入 -20 到 20 之间的数字" preferredStyle:UIAlertControllerStyleAlert];
            [bad addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:bad animated:YES completion:nil];
            return;
        }
        save(clamp_value(value));
        [self refreshRows];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)editIsland:(PSSpecifier *)sender {
    double current = read_pref(@"islandOffset", -1.5);
    [self promptForTitle:@"灵动岛上下偏移" current:current save:^(double value) {
        write_pref(@"islandOffset", value);
    }];
}

- (void)editBar:(PSSpecifier *)sender {
    double island = read_pref(@"islandOffset", -1.5);
    double current = read_pref(@"barOffset", island);
    [self promptForTitle:@"状态栏/顶部避让偏移" current:current save:^(double value) {
        write_pref(@"barOffset", value);
    }];
}

- (void)resetDefaults:(PSSpecifier *)sender {
    write_pref(@"islandOffset", -1.5);
    write_pref(@"barOffset", -1.5);
    [self refreshRows];
}

@end
