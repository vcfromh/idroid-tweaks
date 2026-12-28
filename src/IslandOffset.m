// SPDX-License-Identifier: GPL-3.0-or-later
//
// Moves iDroid's iOS Dynamic Island vertically in SpringBoard.
//
// iDroid installs its own SpringBoard hooks from /usr/libexec/idroid-status-bar.dylib.
// This tweak loads after it and wraps the values that position the island:
//   - SBSystemApertureViewController -_frameForSensorRegionInBounds:  (sensor region / island frame)
//   - UISDisplaySingleRectShape -rect                                 (top exclusion area)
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
static struct Box (*gOrigRect)(id, SEL);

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

static struct Box adjusted_rect(id self, SEL cmd) {
    struct Box value = gOrigRect(self, cmd);
    // Only shift the top-of-screen exclusion shape; leave unrelated single-rect shapes alone.
    if (gBarOffset != 0 && value.y >= 0 && value.x > 0 && value.width >= value.height &&
        value.y + value.height <= 80) {
        value.y += gBarOffset;
    }
    return value;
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
    Class shape = objc_getClass("UISDisplaySingleRectShape");

    gOrigFrame = (struct Box (*)(id, SEL, struct Box))replace_method(controller,
        "_frameForSensorRegionInBounds:",
        "{CGRect={CGPoint=dd}{CGSize=dd}}48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16",
        (IMP)adjusted_frame);
    gOrigRect = (struct Box (*)(id, SEL))replace_method(shape, "rect",
        "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8", (IMP)adjusted_rect);

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        prefs_changed, CFSTR("com.idroid.islandoffset.changed"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);

    log_line("loaded island=%.2f bar=%.2f controller=%d shape=%d frameHooked=%d rectHooked=%d",
             gIslandOffset, gBarOffset, controller != nil, shape != nil,
             gOrigFrame != NULL, gOrigRect != NULL);
}
