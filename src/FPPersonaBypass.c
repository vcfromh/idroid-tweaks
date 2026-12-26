// Bypass the "personas seem to have changed" exit in fileproviderd.
// The daemon calls -[NSError fp_isFileProviderInternalError:] with the
// NSFileProviderInternalErrorDomain code; when it reports code 18 it exits.
// Returning NO for code 18 keeps fileproviderd alive.
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

static const char *kLogPaths[] = {
    "/private/var/mobile/tmp/com.apple.fileproviderd/dev.idroid.fppersona.log",
    "/private/var/mobile/tmp/dev.idroid.fppersona.log",
    "/tmp/dev.idroid.fppersona.log",
    NULL,
};

static int open_log(void) {
    for (int i = 0; kLogPaths[i]; i++) {
        int fd = open(kLogPaths[i], O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
        if (fd >= 0) return fd;
    }
    return -1;
}

static void write_all(int fd, const char *s, size_t n) {
    while (n > 0) {
        ssize_t w = write(fd, s, n);
        if (w < 0) { if (errno == EINTR) continue; return; }
        if (w == 0) return;
        s += (size_t)w; n -= (size_t)w;
    }
}

static void log_event(const char *kind, int status, const char *detail, int want_bt) {
    int saved_errno = errno;
    int fd = open_log();
    if (fd < 0) { errno = saved_errno; return; }
    struct timeval tv; gettimeofday(&tv, NULL);
    char head[768];
    int n = snprintf(head, sizeof head,
                     "[%ld.%06ld] pid=%d kind=%s status=%d errno=%d%s%s\n",
                     (long)tv.tv_sec, (long)tv.tv_usec, (int)getpid(), kind, status,
                     saved_errno, detail ? " detail=" : "", detail ? detail : "");
    if (n > 0) write_all(fd, head, (size_t)(n < (int)sizeof head ? n : (int)sizeof head - 1));
    if (want_bt) {
        void *frames[48]; int nf = backtrace(frames, 48);
        if (nf > 0) { const char *bt = "  backtrace:\n"; write_all(fd, bt, strlen(bt)); backtrace_symbols_fd(frames, nf, fd); }
    }
    close(fd);
    errno = saved_errno;
}

typedef BOOL (*fp_error_check_fn)(id self, SEL cmd, long code);
static fp_error_check_fn real_fp_check;

static BOOL my_fp_isFileProviderInternalError(id self, SEL cmd, long code) {
    char detail[256];
    snprintf(detail, sizeof detail, "code=%ld self=%p", code, (void *)self);
    log_event("fp_isFileProviderInternalError", (int)code, detail, 0);
    if (code == 18) {
        log_event("bypass", 0, "suppressing code 18", 0);
        return NO;
    }
    if (real_fp_check) return real_fp_check(self, cmd, code);
    return NO;
}

static void *lookup(const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (!p) p = dlsym(RTLD_NEXT, name);
    return p;
}

typedef void (*exit_fn)(int);
static exit_fn real_exit, real_underscore_exit;
static void resolve_exit(void) {
    if (!real_exit) real_exit = (exit_fn)lookup("exit");
    if (!real_underscore_exit) real_underscore_exit = (exit_fn)lookup("_exit");
}
static void __attribute__((noreturn)) diag_exit(int status) {
    log_event("exit", status, NULL, 1);
    resolve_exit();
    if (real_exit) real_exit(status);
    if (real_underscore_exit) real_underscore_exit(status);
    _Exit(status);
}
static void __attribute__((noreturn)) diag_underscore_exit(int status) {
    log_event("_exit", status, NULL, 1);
    resolve_exit();
    if (real_underscore_exit) real_underscore_exit(status);
    if (real_exit) real_exit(status);
    _Exit(status);
}

__attribute__((constructor)) static void init_bypass(void) {
    resolve_exit();
    log_event("ctor", 0, "FPPersonaBypass loaded", 0);
    void *h = dlopen("/System/Library/Frameworks/FileProvider.framework/FileProvider", RTLD_LAZY);
    (void)h;
    Class cls = (Class)objc_getClass("NSError");
    if (!cls) {
        log_event("error", 0, "NSError class missing", 0);
        return;
    }
    SEL sel = sel_registerName("fp_isFileProviderInternalError:");
    Method m = class_getInstanceMethod(cls, sel);
    if (m) {
        real_fp_check = (fp_error_check_fn)method_getImplementation(m);
        method_setImplementation(m, (IMP)my_fp_isFileProviderInternalError);
        log_event("swizzle", 0, "replaced NSError fp_isFileProviderInternalError:", 0);
    } else {
        BOOL added = class_addMethod(cls, sel, (IMP)my_fp_isFileProviderInternalError, "c@:q");
        log_event("swizzle", added ? 1 : -1, "method absent; addMethod attempted", 0);
    }
}

#define FP_INTERPOSE(replacement, replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)&replacement, (const void *)&replacee \
    };
FP_INTERPOSE(diag_exit, exit)
FP_INTERPOSE(diag_underscore_exit, _exit)
