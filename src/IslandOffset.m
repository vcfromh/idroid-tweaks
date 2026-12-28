// SPDX-License-Identifier: GPL-3.0-or-later
//
// Moves iDroid's iOS Dynamic Island and status bar vertically in SpringBoard.
//
// iDroid installs its own SpringBoard hooks from /usr/libexec/idroid-status-bar.dylib.
// This tweak loads after it and wraps:
//   - SBSystemApertureViewController -_frameForSensorRegionInBounds:  (island frame)   -> islandOffset
//   - STUIStatusBarVisualProvider_DynamicSplit -setupInContainerView: (status bar cutout) -> barOffset
//
// On iOS 27 the status bar's vertical position comes from the "cutout" layout guide
// (top = view.top + exclusionArea.y, height = exclusionArea.height) which the
// DynamicSplit provider builds in -setupInContainerView:. Shifting that top constraint
// moves the clock / signal / battery row; it does not touch the island.
//
// Preferences (com.idroid.islandoffset):
//   islandOffset  double, points, negative = up (default 0)
//   barOffset     double, optional; defaults to islandOffset (default 0)
// Changes take effect after a SpringBoard restart.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *kDomain = "com.idroid.islandoffset";
static const char *kLogPath = "/var/mobile/Media/iDroidIslandOffset.log";
static const char *kChangedNote = "com.idroid.islandoffset.changed";

static double gIslandOffset = 0.0;
static double gBarOffset = 0.0;

struct Box { double x, y, width, height; };

static struct Box (*gOrigFrame)(id, SEL, struct Box);
static id (*gOrigSetup)(id, SEL, id);

static void log_line(const char *fmt, ...) {
    FILE *f = fopen(kLogPath, "a");
    if (!f) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static double clamp_value(double v) {
    if (!isfinite(v)) return 0;
    if (v < -20) return -20;
    if (v > 20) return 20;
    return v;
}

static bool pref_number(CFStringRef key, double *out) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(key, CFSTR("com.idroid.islandoffset"));
    if (!value) return false;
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
    log_line("prefs island=%.2f bar=%.2f", gIslandOffset, gBarOffset);
}

static struct Box adjusted_frame(id self, SEL cmd, struct Box bounds) {
    struct Box value = gOrigFrame(self, cmd, bounds);
    if (gIslandOffset != 0) value.y += gIslandOffset;
    return value;
}

// NSLayoutAttributeTop == 3 (NSLayoutConstraint.h); kept numeric so this dylib
// does not need to link UIKit.
enum { kAttrTop = 3 };

static void apply_bar_offset(id provider) {
    if (gBarOffset == 0) return;
    SEL selGuide = sel_registerName("cutoutLayoutGuide");
    if (![provider respondsToSelector:selGuide]) return;
    id guide = ((id (*)(id, SEL))objc_msgSend)(provider, selGuide);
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

    int changed = 0;
    for (id c in constraints) {
        id first = ((id (*)(id, SEL))objc_msgSend)(c, selFirstItem);
        long fa = (long)((NSInteger (*)(id, SEL))objc_msgSend)(c, selFirstAttr);
        id second = ((id (*)(id, SEL))objc_msgSend)(c, selSecondItem);
        long sa = (long)((NSInteger (*)(id, SEL))objc_msgSend)(c, selSecondAttr);
        BOOL hit = NO;
        double delta = 0;
        if (first == guide && fa == kAttrTop) {
            hit = YES;
            delta = gBarOffset;          // guide.top = other.top + constant
        } else if (second == guide && sa == kAttrTop) {
            hit = YES;
            delta = -gBarOffset;         // other.top = guide.top + constant
        }
        if (!hit) continue;
        double cur = ((double (*)(id, SEL))objc_msgSend)(c, selConstant);
        ((void (*)(id, SEL, double))objc_msgSend)(c, selSetConstant, cur + delta);
        changed++;
        log_line("bar constraint: %.2f -> %.2f", cur, cur + delta);
    }
    log_line("bar applied=%.2f guide=%d changed=%d", gBarOffset, guide != nil, changed);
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
    if (type && (!encoding || strcmp(encoding, type) != 0)) {
        log_line("skip %s.%s: encoding %s", class_getName(cls), name, encoding ?: "(null)");
        return NULL;
    }
    return (void *)method_setImplementation(method, replacement);
}

__attribute__((constructor)) static void init_islandoffset(void) {
    load_config();

    Class controller = objc_getClass("SBSystemApertureViewController");
    Class dynamicSplit = objc_getClass("STUIStatusBarVisualProvider_DynamicSplit");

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

    log_line("loaded island=%.2f bar=%.2f controller=%d frameHooked=%d split=%d setupHooked=%d",
             gIslandOffset, gBarOffset, controller != nil,
             gOrigFrame != NULL, dynamicSplit != nil, gOrigSetup != NULL);
}
