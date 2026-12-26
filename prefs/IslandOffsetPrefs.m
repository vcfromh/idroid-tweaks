// SPDX-License-Identifier: GPL-3.0-or-later
// PreferenceLoader pane for IslandOffset.

#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

@class PSSpecifier;

@interface PSSpecifier : NSObject
+ (instancetype)preferenceSpecifierNamed:(NSString *)name
                                 target:(id)target
                                    set:(SEL)set
                                    get:(SEL)get
                                 detail:(Class)detail
                                   cell:(NSInteger)cell
                                   edit:(Class)edit;
+ (instancetype)groupSpecifierWithName:(NSString *)name;
+ (instancetype)emptyGroupSpecifier;
- (void)setProperty:(id)value forKey:(NSString *)key;
- (id)propertyForKey:(NSString *)key;
@property (nonatomic, assign) SEL buttonAction;
@end

@interface PSListController : UIViewController {
    NSArray *_specifiers;
}
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
- (void)reloadSpecifiers;
- (void)reloadSpecifier:(PSSpecifier *)specifier;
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

static BOOL parse_number(NSString *text, double *out) {
    if (text.length == 0) return NO;
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    text = [text stringByTrimmingCharactersInSet:ws];
    text = [text stringByReplacingOccurrencesOfString:@"\u2212" withString:@"-"];
    text = [text stringByReplacingOccurrencesOfString:@"\uFF0D" withString:@"-"];
    text = [text stringByReplacingOccurrencesOfString:@"\uFF0B" withString:@"+"];
    text = [text stringByTrimmingCharactersInSet:ws];
    if (text.length == 0) return NO;
    NSScanner *scanner = [NSScanner scannerWithString:text];
    double v = 0;
    if (![scanner scanDouble:&v] || !scanner.isAtEnd || !isfinite(v)) return NO;
    *out = v;
    return YES;
}

static double read_file_double(NSString *key, double fallback) {
    NSString *text = [NSString stringWithContentsOfFile:kConfigPath encoding:NSUTF8StringEncoding error:nil];
    if (!text) return fallback;
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSInteger index = [key isEqualToString:@"barOffset"] ? 1 : 0;
    if (lines.count <= (NSUInteger)index) return fallback;
    double v = 0;
    if (!parse_number([lines objectAtIndex:(NSUInteger)index], &v)) return fallback;
    return clamp_value(v);
}

static BOOL read_pref_raw(NSString *key, double *out) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kDomain);
    if (!value) return NO;
    BOOL ok = NO;
    if (CFGetTypeID(value) == CFNumberGetTypeID()) {
        double v = 0;
        if (CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &v)) {
            *out = clamp_value(v);
            ok = YES;
        }
    } else if (CFGetTypeID(value) == CFStringGetTypeID()) {
        double v = 0;
        NSString *str = (__bridge NSString *)value;
        if (parse_number(str, &v)) {
            *out = clamp_value(v);
            ok = YES;
        }
    }
    CFRelease(value);
    return ok;
}

static double read_pref(NSString *key, double fallback) {
    double v = 0;
    if (read_pref_raw(key, &v)) return v;
    double legacy = read_file_double(key, NAN);
    if (isfinite(legacy)) return legacy;
    if ([key isEqualToString:@"barOffset"]) return read_pref(@"islandOffset", fallback);
    return fallback;
}

static void write_prefs(double island, double bar) {
    island = clamp_value(island);
    bar = clamp_value(bar);
    NSNumber *islandNumber = @(island);
    NSNumber *barNumber = @(bar);
    CFPreferencesSetAppValue(CFSTR("islandOffset"), (__bridge CFNumberRef)islandNumber, (__bridge CFStringRef)kDomain);
    CFPreferencesSetAppValue(CFSTR("barOffset"), (__bridge CFNumberRef)barNumber, (__bridge CFStringRef)kDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    NSString *legacy = [NSString stringWithFormat:@"%.3f\n%.3f\n", island, bar];
    [legacy writeToFile:kConfigPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFNotificationName)kChangedNote, NULL, NULL, true);
}

static NSString *format_value(double value) {
    if (fabs(value) < 0.005) value = 0;
    return [NSString stringWithFormat:@"%+.2f pt", value];
}

@interface IslandOffsetPrefsRootController : PSListController
@property (nonatomic, strong) PSSpecifier *footerGroup;
@end

@implementation IslandOffsetPrefsRootController

- (instancetype)init {
    self = [super init];
    if (self) self.title = @"灵动岛位置";
    return self;
}

- (NSString *)footnoteText {
    double island = read_pref(@"islandOffset", 0);
    double bar = read_pref(@"barOffset", island);
    return [NSString stringWithFormat:
        @"当前生效：灵动岛 %@，顶部避让 %@。\n负数为向上，范围 -20 到 20；第二项设为 0 只移动灵动岛，不动状态栏。修改后若未立刻变化，重启 SpringBoard 或重开 iDroid。",
        format_value(island), format_value(bar)];
}

- (PSSpecifier *)groupWithFooter:(NSString *)footer {
    PSSpecifier *group = nil;
    if ([PSSpecifier respondsToSelector:@selector(emptyGroupSpecifier)])
        group = [PSSpecifier emptyGroupSpecifier];
    else
        group = [PSSpecifier preferenceSpecifierNamed:@""
            target:nil set:nil get:nil detail:nil cell:0 edit:nil];
    if (footer) [group setProperty:footer forKey:@"footerText"];
    return group;
}

- (PSSpecifier *)editRowNamed:(NSString *)name key:(NSString *)key {
    PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:name
        target:self
           set:@selector(setPreferenceValue:specifier:)
           get:@selector(readPreferenceValue:)
        detail:nil
          cell:8
          edit:nil];
    [spec setProperty:key forKey:@"key"];
    [spec setProperty:@"0" forKey:@"default"];
    return spec;
}

- (NSArray *)buildSpecifiers {
    PSSpecifier *header = [self groupWithFooter:[self footnoteText]];
    self.footerGroup = header;
    PSSpecifier *islandRow = [self editRowNamed:@"灵动岛上下偏移（pt）" key:@"islandOffset"];
    PSSpecifier *barRow = [self editRowNamed:@"状态栏/顶部避让偏移（pt）" key:@"barOffset"];
    PSSpecifier *resetGroup = [self groupWithFooter:nil];
    PSSpecifier *reset = [PSSpecifier preferenceSpecifierNamed:@"恢复默认（0 / 0）"
        target:self set:nil get:nil detail:nil cell:13 edit:nil];
    if ([reset respondsToSelector:@selector(setButtonAction:)]) {
        reset.buttonAction = @selector(resetDefaults:);
    } else {
        [reset setProperty:NSStringFromSelector(@selector(resetDefaults:)) forKey:@"action"];
    }
    return @[header, islandRow, barRow, resetGroup, reset];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self buildSpecifiers];
        [self setSpecifiers:_specifiers];
    }
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"灵动岛位置";
    if (!_specifiers) {
        _specifiers = [self buildSpecifiers];
        [self setSpecifiers:_specifiers];
    }
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"] ?: @"islandOffset";
    double island = read_pref(@"islandOffset", 0);
    double v = [key isEqualToString:@"barOffset"] ? read_pref(@"barOffset", island) : island;
    return [NSString stringWithFormat:@"%.2f", v];
}

- (void)updateFootnote {
    if (!self.footerGroup) return;
    [self.footerGroup setProperty:[self footnoteText] forKey:@"footerText"];
    [self reloadSpecifier:self.footerGroup];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"] ?: @"islandOffset";
    double v = 0;
    if ([value isKindOfClass:NSNumber.class]) {
        v = [value doubleValue];
    } else if (!parse_number([value description], &v)) {
        return;
    }
    double island = read_pref(@"islandOffset", 0);
    double bar = read_pref(@"barOffset", island);
    if ([key isEqualToString:@"barOffset"]) bar = clamp_value(v);
    else island = clamp_value(v);
    write_prefs(island, bar);
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf updateFootnote];
    });
}

- (void)refreshSpecifiers {
    _specifiers = [self buildSpecifiers];
    [self setSpecifiers:_specifiers];
    [self reloadSpecifiers];
}

- (void)resetDefaults:(PSSpecifier *)sender {
    write_prefs(0, 0);
    [self refreshSpecifiers];
}

@end
