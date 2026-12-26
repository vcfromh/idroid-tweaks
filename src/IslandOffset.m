// SPDX-License-Identifier: GPL-3.0-or-later
//
// Moves iDroid's iOS Dynamic Island vertically in SpringBoard.
//
// iDroid installs its own SpringBoard hooks from /usr/libexec/idroid-status-bar.dylib.
// This tweak loads after it and wraps the two layout values that position the island:
//   - SBUISystemApertureLayoutMetrics -minimumScreenEdgeInsets  (top of sensor region)
//   - UISDisplaySingleRectShape -rect                           (top exclusion area)
//
// Preferences (com.idroid.islandoffset):
//   islandOffset  double, points, negative = up (default 0)
//   barOffset     double, optional; defaults to islandOffset (default 0)
// Legacy text fallback: /var/mobile/Media/iDroidIslandOffset
//   line 1 = islandOffset, optional line 2 = barOffset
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
static const char *kConfigPath = "/var/mobile/Media/iDroidIslandOffset";
static const char *kLogPath = "/var/mobile/Media/iDroidIslandOffset.log";
static const char *kChangedNote = "com.idroid.islandoffset.changed";

static double gIslandOffset = 0.0;
static double gBarOffset = 0.0;

struct Insets { double top, leading, bottom, trailing; };
struct Box { double x, y, width, height; };

static struct Insets (*gOrigInsets)(id, SEL);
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

static bool parse_number(const char *p, const char **rest, double *out) {
    while (*p == ' ' || *p == '\t' || *p == ',') p++;
    if (!*p || *p == '\r' || *p == '\n' || *p == '#') return false;
    char *end = NULL;
    double v = strtod(p, &end);
    if (end == p || !isfinite(v)) return false;
    *out = clamp_value(v);
    *rest = end;
    return true;
}

static void read_legacy_file(double *island, double *bar, bool *haveIsland, bool *haveBar) {
    FILE *f = fopen(kConfigPath, "r");
    if (!f) return;
    char buf[256] = {0};
    char *ok = fgets(buf, sizeof buf, f);
    fclose(f);
    if (!ok) return;
    const char *p = buf;
    double first = 0, second = 0;
    if (!parse_number(p, &p, &first)) return;
    *island = first;
    *haveIsland = true;
    if (parse_number(p, &p, &second)) {
        *bar = second;
        *haveBar = true;
    }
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
    if (!haveIsland || !haveBar) {
        double fileIsland = NAN, fileBar = NAN;
        bool fileHaveIsland = false, fileHaveBar = false;
        read_legacy_file(&fileIsland, &fileBar, &fileHaveIsland, &fileHaveBar);
        if (!haveIsland && fileHaveIsland) { island = fileIsland; haveIsland = true; }
        if (!haveBar && fileHaveBar) { bar = fileBar; haveBar = true; }
    }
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

static struct Insets adjusted_insets(id self, SEL cmd) {
    struct Insets value = gOrigInsets(self, cmd);
    if (gIslandOffset != 0) value.top += gIslandOffset;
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

    Class metrics = objc_getClass("SBUISystemApertureLayoutMetrics");
    Class shape = objc_getClass("UISDisplaySingleRectShape");

    gOrigInsets = (struct Insets (*)(id, SEL))replace_method(metrics, "minimumScreenEdgeInsets",
        "{NSDirectionalEdgeInsets=dddd}16@0:8", (IMP)adjusted_insets);
    gOrigRect = (struct Box (*)(id, SEL))replace_method(shape, "rect",
        "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8", (IMP)adjusted_rect);

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        prefs_changed, CFSTR("com.idroid.islandoffset.changed"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);

    log_line("loaded island=%.2f bar=%.2f metrics=%d shape=%d insetHooked=%d rectHooked=%d",
             gIslandOffset, gBarOffset, metrics != nil, shape != nil,
             gOrigInsets != NULL, gOrigRect != NULL);
}
