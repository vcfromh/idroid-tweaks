// SPDX-License-Identifier: GPL-3.0-or-later
//
// Moves iDroid's iOS Dynamic Island and status bar vertically in SpringBoard.
//
// iDroid installs its own SpringBoard hooks from /usr/libexec/idroid-status-bar.dylib.
// This tweak wraps:
//   - SBSystemApertureViewController -minimumSensorRegionFrame       (primary island container basis) -> islandOffset
//   - SBSystemApertureViewController -_frameForSensorRegionInBounds: (sensor region frame)          -> islandOffset
//   - STUIStatusBarVisualProvider_DynamicSplit -setupInContainerView: (status bar cutout / row)    -> barOffset
//
// On iOS 27 the primary SystemAperture container is laid out from
// minimumSensorRegionFrame and _portraitFrameForPrimaryContainerViewInBounds:withPreferredEdgeOutsets:layoutDirection:.
// The older _frameForSensorRegionInBounds: hook alone only moves the sensor-region subview.
// Status bar items are centered on mainRegionsLayoutGuide and the cutout guide is anchored
// to the top exclusion area; both constraints are shifted for barOffset.
//
// Preferences (com.idroid.islandoffset):
//   islandOffset  double, points, negative = up (default 0)
//   barOffset     double, optional; defaults to islandOffset (default 0)
// Changes take effect after a SpringBoard restart.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

static double gIslandOffset = 0.0;
static double gBarOffset = 0.0;

struct Box { double x, y, width, height; };

static struct Box (*gOrigFrame)(id, SEL, struct Box);
static struct Box (*gOrigMinFrame)(id, SEL);
static id (*gOrigSetup)(id, SEL, id);

static double clamp_value(double v) {
    if (!isfinite(v)) return 0;
    if (v < -20) return -20;
    if (v > 20) return 20;
    return v;
}

static bool pref_number(CFStringRef key, double *out) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(key, CFSTR("com.idroid.islandoffset"));
    if (!value) {
        // SpringBoard can miss the mobile user's cfprefsd domain; read the same file the
        // PreferenceLoader pane writes as a fallback.
        NSDictionary *filePrefs = [NSDictionary dictionaryWithContentsOfFile:
            @"/var/mobile/Library/Preferences/com.idroid.islandoffset.plist"];
        id fv = filePrefs[(NSString *)key];
        if (!fv) return false;
        if ([fv isKindOfClass:[NSNumber class]]) {
            double d = [fv doubleValue];
            if (!isfinite(d)) return false;
            *out = clamp_value(d);
            return true;
        }
        if ([fv isKindOfClass:[NSString class]]) {
            double d = 0;
            NSScanner *sc = [NSScanner scannerWithString:fv];
            if (![sc scanDouble:&d] || !isfinite(d)) return false;
            *out = clamp_value(d);
            return true;
        }
        return false;
    }
    bool ok = false;
    if (CFGetTypeID(value) == CFNumberGetTypeID()) {
        double d = 0;
        if (CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &d)) {
            *out = clamp_value(d);
            ok = true;
        }
    } else if (CFGetTypeID(value) == CFStringGetTypeID()) {
        const char *s = CFStringGetCStringPtr((CFStringRef)value, kCFStringEncodingUTF8);
        char buf[64];
        if (!s) {
            if (CFStringGetCString((CFStringRef)value, buf, sizeof buf, kCFStringEncodingUTF8)) s = buf;
        }
        if (s) {
            char *end = NULL;
            double d = strtod(s, &end);
            while (end && (*end == ' ' || *end == '\t' || *end == '\r' || *end == '\n')) end++;
            if (end != s && end && *end == '\0' && isfinite(d)) {
                *out = clamp_value(d);
                ok = true;
            }
        }
    }
    CFRelease(value);
    return ok;
}

static void load_config(void) {
    double island = NAN, bar = NAN;
    bool haveIsland = pref_number(CFSTR("islandOffset"), &island);
    bool haveBar = pref_number(CFSTR("barOffset"), &bar);
    if (!haveIsland) island = 0.0;
    if (!haveBar) bar = island;
    gIslandOffset = clamp_value(island);
    gBarOffset = clamp_value(bar);
}

static void prefs_changed(CFNotificationCenterRef center, void *observer, CFStringRef name,
                          const void *object, CFDictionaryRef info) {
    load_config();
}

static struct Box adjusted_frame(id self, SEL cmd, struct Box bounds) {
    struct Box value = gOrigFrame(self, cmd, bounds);
    if (gIslandOffset != 0) value.y += gIslandOffset;
    return value;
}

static struct Box adjusted_min_frame(id self, SEL cmd) {
    struct Box value = gOrigMinFrame(self, cmd);
    if (gIslandOffset != 0) value.y += gIslandOffset;
    return value;
}

// NSLayoutAttributeTop == 3, NSLayoutAttributeCenterY == 10 (NSLayoutConstraint.h);
// kept numeric so this dylib does not need to link UIKit.
enum { kAttrTop = 3, kAttrCenterY = 10 };

static void adjust_guide_constraints(id guide, long attr, double delta) {
    if (!guide) return;
    SEL selOwning = sel_registerName("owningView");
    id owning = [guide respondsToSelector:selOwning]
        ? ((id (*)(id, SEL))objc_msgSend)(guide, selOwning)
        : nil;
    if (!owning) return;
    SEL selConstraints = sel_registerName("constraints");
    NSArray *constraints = ((id (*)(id, SEL))objc_msgSend)(owning, selConstraints);
    if (![constraints isKindOfClass:[NSArray class]]) return;

    SEL selFirstItem = sel_registerName("firstItem");
    SEL selFirstAttr = sel_registerName("firstAttribute");
    SEL selSecondItem = sel_registerName("secondItem");
    SEL selSecondAttr = sel_registerName("secondAttribute");
    SEL selConstant = sel_registerName("constant");
    SEL selSetConstant = sel_registerName("setConstant:");

    for (id c in constraints) {
        id first = ((id (*)(id, SEL))objc_msgSend)(c, selFirstItem);
        long fa = (long)((NSInteger (*)(id, SEL))objc_msgSend)(c, selFirstAttr);
        id second = ((id (*)(id, SEL))objc_msgSend)(c, selSecondItem);
        long sa = (long)((NSInteger (*)(id, SEL))objc_msgSend)(c, selSecondAttr);
        BOOL hit = (first == guide && fa == attr) || (second == guide && sa == attr);
        if (!hit) continue;
        double cur = ((double (*)(id, SEL))objc_msgSend)(c, selConstant);
        ((void (*)(id, SEL, double))objc_msgSend)(c, selSetConstant, cur + delta);
    }
}

static void apply_bar_offset(id provider) {
    if (gBarOffset == 0) return;

    id cutout = [provider respondsToSelector:sel_registerName("cutoutLayoutGuide")]
        ? ((id (*)(id, SEL))objc_msgSend)(provider, sel_registerName("cutoutLayoutGuide"))
        : nil;
    if (cutout) {
        adjust_guide_constraints(cutout, kAttrTop, gBarOffset);
    }

    // New SpringBoard centers the status bar row on mainRegionsLayoutGuide:
    // item.centerY = mainRegions.centerY + constant. Shift those constraints too;
    // moving only the cutout guide does not move the clock/icons row.
    id mainRegions = [provider respondsToSelector:sel_registerName("mainRegionsLayoutGuide")]
        ? ((id (*)(id, SEL))objc_msgSend)(provider, sel_registerName("mainRegionsLayoutGuide"))
        : nil;
    if (mainRegions) {
        adjust_guide_constraints(mainRegions, kAttrCenterY, gBarOffset);
    }
}

static id adjusted_setup(id self, SEL cmd, id view) {
    id result = gOrigSetup(self, cmd, view);
    apply_bar_offset(self);
    return result;
}

static void *replace_method(Class cls, const char *name, const char *type, IMP replacement) {
    if (!cls) return NULL;
    Method method = class_getInstanceMethod(cls, sel_registerName(name));
    if (!method) return NULL;
    const char *encoding = method_getTypeEncoding(method);
    if (type && (!encoding || strcmp(encoding, type) != 0)) return NULL;
    return (void *)method_setImplementation(method, replacement);
}

__attribute__((constructor)) static void init_islandoffset(void) {
    load_config();

    Class controller = objc_getClass("SBSystemApertureViewController");
    Class dynamicSplit = objc_getClass("STUIStatusBarVisualProvider_DynamicSplit");

    gOrigMinFrame = (struct Box (*)(id, SEL))replace_method(controller,
        "minimumSensorRegionFrame",
        "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8",
        (IMP)adjusted_min_frame);
    gOrigFrame = (struct Box (*)(id, SEL, struct Box))replace_method(controller,
        "_frameForSensorRegionInBounds:",
        "{CGRect={CGPoint=dd}{CGSize=dd}}48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16",
        (IMP)adjusted_frame);
    gOrigSetup = (id (*)(id, SEL, id))replace_method(dynamicSplit,
        "setupInContainerView:",
        "@24@0:8@16",
        (IMP)adjusted_setup);

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        prefs_changed, CFSTR("com.idroid.islandoffset.changed"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
