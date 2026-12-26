#include <sys/acl.h>
#include <stddef.h>
#include <mach-o/dyld.h>

static int bird_acl_set_file(const char *path, acl_type_t type, acl_t acl) {
    (void)path; (void)type; (void)acl;
    return 0;
}
static int bird_acl_set_link_np(const char *path, acl_type_t type, acl_t acl) {
    (void)path; (void)type; (void)acl;
    return 0;
}
static int bird_acl_set_fd(int fd, acl_t acl) {
    (void)fd; (void)acl;
    return 0;
}
static int bird_acl_set_fd_np(int fd, acl_t acl, acl_type_t type) {
    (void)fd; (void)acl; (void)type;
    return 0;
}

#define BIRD_INTERPOSE(replacement, replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)&replacement, (const void *)&replacee \
    };

BIRD_INTERPOSE(bird_acl_set_file, acl_set_file)
BIRD_INTERPOSE(bird_acl_set_link_np, acl_set_link_np)
BIRD_INTERPOSE(bird_acl_set_fd, acl_set_fd)
BIRD_INTERPOSE(bird_acl_set_fd_np, acl_set_fd_np)
