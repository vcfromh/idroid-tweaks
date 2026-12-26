// SPDX-License-Identifier: GPL-3.0-or-later
//
// Moves iDroid's iOS Dynamic Island vertically in SpringBoard.
//
// iDroid installs its own SpringBoard hooks from /usr/libexec/idroid-status-bar.dylib.
// This tweak loads after it and wraps the two layout values that position the island:
//   - SBUISystemApertureLayoutMetrics -minimumScreenEdgeInsets  (top of sensor region)
//   - UISDisplaySingleRectShape -rect                           (top exclusion area)
//
// Configuration file (plain text, points, negative = up):
//   /var/mobile/Media/iDroidIslandOffset
//     line 1: island offset (default -1.5)
//     line 2: optional bar/exclusion-area offset (default = line 1)
// Values are clamped to [-20, 20]. Changes take effect after a SpringBoard restart.

#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *kConfigPath = "/var/mobile/Media/iDroidIslandOffset";
static const char *kLogPath = "/var/mobile/Media/iDroidIslandOffset.log";

static double gIslandOffset = -1.5;
static double gBarOffset = -1.5;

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

static bool parse_number(const char *p, const char **rest, double *out) {
    while (*p == ' ' || *p == '\t' || *p == ',') p++;
    if (!*p || *p == '\r' || *p == '\n' || *p == '#') return false;
    char *end = NULL;
    double v = strtod(p, &end);
    if (end == p || !isfinite(v)) return false;
    if (v < -20) v = -20;
    if (v > 20) v = 20;
    *out = v;
    *rest = end;
    return true;
}

static void load_config(void) {
    FILE *f = fopen(kConfigPath, "r");
    if (!f) return;
    char buf[256] = {0};
    char *ok = fgets(buf, sizeof buf, f);
    fclose(f);
    if (!ok) return;
    const char *p = buf;
    double first = 0, second = 0;
    if (!parse_number(p, &p, &first)) return;
    gIslandOffset = first;
    gBarOffset = first;
    if (parse_number(p, &p, &second)) gBarOffset = second;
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

static bool replace_method(Class cls, const char *name, const char *type, IMP replacement, IMP *old) {
    if (!cls) return false;
    Method method = class_getInstanceMethod(cls, sel_registerName(name));
    if (!method) return false;
    const char *encoding = method_getTypeEncoding(method);
    if (type && (!encoding || strcmp(encoding, type) != 0)) {
        log_line("skip %s.%s: encoding %s", class_getName(cls), name, encoding ?: "(null)");
        return false;
    }
    *old = method_getImplementation(method);
    method_setImplementation(method, replacement);
    return true;
}

__attribute__((constructor)) static void init_islandoffset(void) {
    load_config();

    Class metrics = objc_getClass("SBUISystemApertureLayoutMetrics");
    Class shape = objc_getClass("UISDisplaySingleRectShape");
    IMP oldInsets = NULL, oldRect = NULL;

    bool insetHooked = replace_method(metrics, "minimumScreenEdgeInsets",
        "{NSDirectionalEdgeInsets=dddd}16@0:8", (IMP)adjusted_insets, &oldInsets);
    if (insetHooked) gOrigInsets = (struct Insets (*)(id, SEL))oldInsets;

    bool rectHooked = replace_method(shape, "rect",
        "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8", (IMP)adjusted_rect, &oldRect);
    if (rectHooked) gOrigRect = (struct Box (*)(id, SEL))oldRect;

    log_line("loaded island=%.2f bar=%.2f metrics=%d shape=%d insetHooked=%d rectHooked=%d",
             gIslandOffset, gBarOffset, metrics != nil, shape != nil, insetHooked, rectHooked);
}
