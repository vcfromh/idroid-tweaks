// SPDX-License-Identifier: GPL-3.0-or-later
//
// Moves iDroid's iOS Dynamic Island and status bar vertically in SpringBoard.
//
// iDroid installs its own SpringBoard hooks from /usr/libexec/idroid-status-bar.dylib.
// This tweak wraps:
//   - SBSystemApertureViewController -minimumSensorRegionFrame       (primary island container basis) -> islandOffset
//   - SBSystemApertureViewController -_frameForSensorRegionInBounds: (sensor region frame)          -> islandOffset
//   - STUIStatusBarVisualProvider_DynamicSplit -setupInContainerView: (binds status bar regions)   -> barOffset
//   - STUIStatusBarVisualProvider_DynamicSplit -dataUpdated:
//   - STUIStatusBarVisualProvider_DynamicSplit -avoidanceFrameUpdatedFromFrame:withAnimationSettings:options:
//
// On iOS 27 the primary SystemAperture container is laid out from
// minimumSensorRegionFrame and _portraitFrameForPrimaryContainerViewInBounds:withPreferredEdgeOutsets:layoutDirection:.
// The older _frameForSensorRegionInBounds: hook alone only moves the sensor-region subview.
//
// The status bar leading (clock) and trailing (icons) regions are both constrained with
// item.centerY = mainRegionsLayoutGuide.centerY + constant. SpringBoard recalculates the
// leading constraint's constant in -dataUpdated: and
// -avoidanceFrameUpdatedFromFrame:withAnimationSettings:options:, and rewrites the
// cutout center/width constraints in the latter. Do not rely on a one-time change to
// cutoutLayoutGuide.top or mainRegionsLayoutGuide.bottom; instead track both region
// centerY constraints, keep their SpringBoard-authored base constants, and replay
// base + barOffset idempotently from those two update paths and from prefs_changed.
//
// Preferences (com.idroid.islandoffset):
//   islandOffset  double, points, negative = up (default 0)
//   barOffset     double, optional; defaults to islandOffset (default 0)
// Changes are replayed to the existing status bar constraints immediately.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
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
static void (*gOrigDataUpdated)(id, SEL, id);
static void (*gOrigAvoidanceUpdated)(id, SEL, struct Box, id, unsigned long);

// NSLayoutAttributeCenterY == 10 (NSLayoutConstraint.h); kept numeric so this dylib
// does not need to link UIKit.
enum { kAttrCenterY = 10, kMaxTrackedConstraints = 8 };

// Strong references keep the tracked guide/constraints alive across callbacks; the
// owningView is always re-read from the guide (UILayoutGuide clears it on teardown),
// so a stale provider cannot leave us writing to a dead hierarchy.
static id gMainRegionsGuide = nil;
static int gTrackedCount = 0;
static id gTrackedConstraint[kMaxTrackedConstraints];
static double gTrackedBase[kMaxTrackedConstraints];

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

static void retain_obj(id obj) {
    if (obj) ((id (*)(id, SEL))objc_msgSend)(obj, sel_registerName("retain"));
}

static void release_obj(id obj) {
    if (obj) ((void (*)(id, SEL))objc_msgSend)(obj, sel_registerName("release"));
}

static id guide_owning_view(id guide) {
    if (!guide) return nil;
    SEL selOwning = sel_registerName("owningView");
    if (![guide respondsToSelector:selOwning]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(guide, selOwning);
}

static void clear_bar_tracking(void) {
    for (int i = 0; i < gTrackedCount; i++) {
        release_obj(gTrackedConstraint[i]);
        gTrackedConstraint[i] = nil;
        gTrackedBase[i] = 0;
    }
    gTrackedCount = 0;
    if (gMainRegionsGuide) {
        release_obj(gMainRegionsGuide);
        gMainRegionsGuide = nil;
    }
}

static void set_tracked_constant(int i, double value) {
    id c = gTrackedConstraint[i];
    if (!c) return;
    ((void (*)(id, SEL, double))objc_msgSend)(c, sel_registerName("setConstant:"), value);
}

static bool tracked_constraint_valid(int i) {
    id c = gTrackedConstraint[i];
    if (!c || !gMainRegionsGuide) return false;
    id second = ((id (*)(id, SEL))objc_msgSend)(c, sel_registerName("secondItem"));
    long attr = (long)((NSInteger (*)(id, SEL))objc_msgSend)(c, sel_registerName("secondAttribute"));
    return second == gMainRegionsGuide && attr == kAttrCenterY;
}

// Called before SpringBoard's own update methods: remove our delta so a constant that
// SpringBoard rewrites is observed as its clean base value.
static void restore_bar_baseline(void) {
    if (!gMainRegionsGuide || gTrackedCount == 0) return;
    if (!guide_owning_view(gMainRegionsGuide)) {
        clear_bar_tracking();
        return;
    }
    for (int i = 0; i < gTrackedCount; i++) {
        if (tracked_constraint_valid(i)) set_tracked_constant(i, gTrackedBase[i]);
    }
}

// Apply barOffset from the stored clean bases. Used for prefs_changed replay; never
// reads the current constant as a base, so repeated preference notifications cannot drift.
static void apply_bar_from_baseline(bool layoutNow) {
    if (!gMainRegionsGuide || gTrackedCount == 0) return;
    id owning = guide_owning_view(gMainRegionsGuide);
    if (!owning) {
        clear_bar_tracking();
        return;
    }

    for (int i = 0; i < gTrackedCount; i++) {
        if (!tracked_constraint_valid(i)) continue;
        set_tracked_constant(i, gTrackedBase[i] + gBarOffset);
    }

    ((void (*)(id, SEL))objc_msgSend)(owning, sel_registerName("setNeedsLayout"));
    if (layoutNow) {
        ((void (*)(id, SEL))objc_msgSend)(owning, sel_registerName("layoutIfNeeded"));
    }
}

// Re-read SpringBoard-authored base constants after its update and apply barOffset
// exactly once from the stored base. Called only after restore_bar_baseline() ran before
// SpringBoard's update, so the read-back value is the clean base.
static void sync_and_apply_bar_offset(bool layoutNow) {
    if (!gMainRegionsGuide || gTrackedCount == 0) return;
    if (!guide_owning_view(gMainRegionsGuide)) {
        clear_bar_tracking();
        return;
    }

    SEL selConstant = sel_registerName("constant");
    for (int i = 0; i < gTrackedCount; i++) {
        if (!tracked_constraint_valid(i)) continue;
        gTrackedBase[i] = ((double (*)(id, SEL))objc_msgSend)(gTrackedConstraint[i], selConstant);
    }
    apply_bar_from_baseline(layoutNow);
}

// Bind to the current DynamicSplit provider instance. Both leading (clock) and trailing
// (signal/battery) constraints are the ones whose secondItem is mainRegionsLayoutGuide
// and secondAttribute is centerY; mainRegionsLayoutGuide.bottom is intentionally untouched
// (it is tied to cutoutLayoutGuide.bottom alongside a fixed height constraint).
static void install_bar_tracking(id provider) {
    clear_bar_tracking();

    SEL selMainRegions = sel_registerName("mainRegionsLayoutGuide");
    if (!provider || ![provider respondsToSelector:selMainRegions]) return;
    id guide = ((id (*)(id, SEL))objc_msgSend)(provider, selMainRegions);
    if (!guide) return;
    id owning = guide_owning_view(guide);
    if (!owning) return;

    SEL selConstraints = sel_registerName("constraints");
    NSArray *constraints = ((id (*)(id, SEL))objc_msgSend)(owning, selConstraints);
    if (![constraints isKindOfClass:[NSArray class]]) return;

    SEL selFirstItem = sel_registerName("firstItem");
    SEL selSecondItem = sel_registerName("secondItem");
    SEL selSecondAttr = sel_registerName("secondAttribute");
    SEL selConstant = sel_registerName("constant");

    retain_obj(guide);
    gMainRegionsGuide = guide;

    for (id c in constraints) {
        if (gTrackedCount >= kMaxTrackedConstraints) break;
        id first = ((id (*)(id, SEL))objc_msgSend)(c, selFirstItem);
        id second = ((id (*)(id, SEL))objc_msgSend)(c, selSecondItem);
        long sa = (long)((NSInteger (*)(id, SEL))objc_msgSend)(c, selSecondAttr);
        if (second != guide || sa != kAttrCenterY || first == guide) continue;
        retain_obj(c);
        gTrackedConstraint[gTrackedCount] = c;
        gTrackedBase[gTrackedCount] = ((double (*)(id, SEL))objc_msgSend)(c, selConstant);
        gTrackedCount++;
    }

    if (gTrackedCount > 0) apply_bar_from_baseline(false);
    else clear_bar_tracking();
}

static void bar_replay_main(void *context) {
    (void)context;
    apply_bar_from_baseline(true);
}

static void prefs_changed(CFNotificationCenterRef center, void *observer, CFStringRef name,
                          const void *object, CFDictionaryRef info) {
    load_config();
    if ([NSThread isMainThread]) {
        apply_bar_from_baseline(true);
    } else {
        dispatch_async_f(dispatch_get_main_queue(), NULL, bar_replay_main);
    }
}

static id adjusted_setup(id self, SEL cmd, id view) {
    id result = gOrigSetup(self, cmd, view);
    install_bar_tracking(self);
    return result;
}

static void adjusted_data_updated(id self, SEL cmd, id data) {
    restore_bar_baseline();
    if (gOrigDataUpdated) gOrigDataUpdated(self, cmd, data);
    sync_and_apply_bar_offset(false);
}

static void adjusted_avoidance_updated(id self, SEL cmd, struct Box frame, id settings,
                                       unsigned long options) {
    restore_bar_baseline();
    if (gOrigAvoidanceUpdated) gOrigAvoidanceUpdated(self, cmd, frame, settings, options);
    sync_and_apply_bar_offset(false);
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
    gOrigDataUpdated = (void (*)(id, SEL, id))replace_method(dynamicSplit,
        "dataUpdated:",
        "v24@0:8@16",
        (IMP)adjusted_data_updated);
    gOrigAvoidanceUpdated = (void (*)(id, SEL, struct Box, id, unsigned long))replace_method(dynamicSplit,
        "avoidanceFrameUpdatedFromFrame:withAnimationSettings:options:",
        "v64@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16@48Q56",
        (IMP)adjusted_avoidance_updated);

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        prefs_changed, CFSTR("com.idroid.islandoffset.changed"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
