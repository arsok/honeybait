#define _GNU_SOURCE
#include "FileSafety.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __linux__
#include <linux/fs.h>
#endif

static int valid_leaf(const char *s) {
    return s && *s && strcmp(s, ".") && strcmp(s, "..") && !strchr(s, '/');
}
static int stage_name(const char *id, char out[64]) {
    if (!id || strlen(id) != 36) return EINVAL;
    for (int i = 0; i < 36; ++i) {
        if ((i == 8 || i == 13 || i == 18 || i == 23) ? id[i] != '-' : !isxdigit((unsigned char)id[i]))
            return EINVAL;
    }
    snprintf(out, 64, ".honeybait-%s", id);
    return 0;
}
static int dirfd_for(const char *path) {
    return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
}
static int inspect(int dir, const char *leaf, honeybait_identity *out) {
    struct stat st;
    if (fstatat(dir, leaf, &st, AT_SYMLINK_NOFOLLOW)) return errno;
    if (!S_ISREG(st.st_mode)) return S_ISLNK(st.st_mode) ? ELOOP : EINVAL;
    *out = (honeybait_identity){.inode=st.st_ino, .owner=st.st_uid};
#ifdef __APPLE__
    out->seconds = st.st_birthtimespec.tv_sec;
    out->nanos = st.st_birthtimespec.tv_nsec;
#else
    struct statx sx;
    if (!statx(dir, leaf, AT_SYMLINK_NOFOLLOW, STATX_BTIME, &sx) && (sx.stx_mask & STATX_BTIME)) {
        out->seconds = sx.stx_btime.tv_sec;
        out->nanos = sx.stx_btime.tv_nsec;
    }
#endif
    return 0;
}
int honeybait_same(honeybait_identity a, honeybait_identity b) {
    return a.inode == b.inode && a.seconds == b.seconds && a.nanos == b.nanos && a.owner == b.owner;
}
int honeybait_identity_at(const char *directory, const char *name, honeybait_identity *out) {
    if (!valid_leaf(name)) return EINVAL;
    int d = dirfd_for(directory);
    if (d < 0) return errno;
    int e = inspect(d, name, out);
    close(d);
    return e;
}
static int workspace(int dir, const char *name, int create) {
    if (create && mkdirat(dir, name, 0700) && errno != EEXIST) return -1;
    int fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) || st.st_uid != geteuid() || (st.st_mode & 0777) != 0700) {
        close(fd); errno = EPERM; return -1;
    }
    return fd;
}
static int move_exclusive(int src, const char *from, int dst, const char *to) {
#ifdef __APPLE__
    return renameatx_np(src, from, dst, to, RENAME_EXCL);
#else
    return renameat2(src, from, dst, to, RENAME_NOREPLACE);
#endif
}
static int sync_directory(int fd) {
    if (fsync(fd) && errno != EINVAL && errno != ENOTSUP) return errno;
    return 0;
}
int honeybait_read_regular(const char *directory, const char *name, void *buffer, size_t capacity,
                           size_t *length, uint32_t *mode, uint32_t *links, honeybait_identity *out) {
    if (!valid_leaf(name) || !buffer || !length || !mode || !links || !out) return EINVAL;
    *length = 0; *mode = 0; *links = 0; *out = (honeybait_identity){0};
    int dir = dirfd_for(directory);
    if (dir < 0) return errno;
    int fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    int e = fd < 0 ? errno : 0;
    struct stat st;
    if (!e && fstat(fd, &st)) e = errno;
    if (!e && !S_ISREG(st.st_mode)) e = EINVAL;
    if (!e && (uint64_t)st.st_size > (uint64_t)capacity) e = EFBIG;
    if (!e) {
        *out = (honeybait_identity){.inode=st.st_ino, .owner=st.st_uid};
#ifdef __APPLE__
        out->seconds = st.st_birthtimespec.tv_sec;
        out->nanos = st.st_birthtimespec.tv_nsec;
#else
        struct statx sx;
        if (!statx(fd, "", AT_EMPTY_PATH, STATX_BTIME, &sx) && (sx.stx_mask & STATX_BTIME)) {
            out->seconds = sx.stx_btime.tv_sec;
            out->nanos = sx.stx_btime.tv_nsec;
        }
#endif
        *mode = (uint32_t)(st.st_mode & 07777);
        *links = (uint32_t)st.st_nlink;
        size_t pos = 0;
        while (pos < capacity) {
            ssize_t n = read(fd, (char *)buffer + pos, capacity - pos);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) { e = errno; break; }
            if (n == 0) break;
            pos += (size_t)n;
        }
        // The file changed during the read.
        if (!e && pos != (size_t)st.st_size) e = ESTALE;
        *length = pos;
    }
    if (fd >= 0) close(fd);
    close(dir);
    return e;
}
// A crash can leave "writing" behind. Only this reservation uses the name, so replace it.
static int write_payload(int stage, const void *bytes, size_t length) {
    int fd = openat(stage, "writing", O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0600);
    if (fd < 0 && errno == EEXIST) {
        struct stat st;
        if (fstatat(stage, "writing", &st, AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode) ||
            st.st_uid != geteuid() || st.st_nlink != 1) return ESTALE;
        if (unlinkat(stage, "writing", 0)) return errno;
        fd = openat(stage, "writing", O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0600);
    }
    if (fd < 0) return errno;
    size_t pos = 0;
    int e = 0;
    while (pos < length) {
        ssize_t n = write(fd, (const char *)bytes + pos, length - pos);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { e = n < 0 ? errno : EIO; break; }
        pos += (size_t)n;
    }
    if (!e && fsync(fd)) e = errno;
    if (close(fd) && !e) e = errno;
    if (!e && move_exclusive(stage, "writing", stage, "payload")) e = errno;
    if (!e) e = sync_directory(stage);
    return e;
}
// The staged "payload" link keeps the inode until honeybait_finish runs after the DB commit.
int honeybait_publish(const char *directory, const char *name, const char *token,
                      const void *bytes, size_t length, honeybait_identity *out) {
    char stage_name_buf[64];
    if (!out || !valid_leaf(name) || stage_name(token, stage_name_buf)) return EINVAL;
    *out = (honeybait_identity){0};
    int dir = dirfd_for(directory);
    if (dir < 0) return errno;
    int stage = workspace(dir, stage_name_buf, 1);
    int e = stage < 0 ? errno : inspect(stage, "payload", out);
    if (stage >= 0 && e == ENOENT) {
        e = write_payload(stage, bytes, length);
        if (!e) e = inspect(stage, "payload", out);
    }
    if (!e && out->owner != geteuid()) e = EPERM;
    if (!e && linkat(stage, "payload", dir, name, 0)) {
        e = errno;
        honeybait_identity existing;
        if (e == EEXIST && !inspect(dir, name, &existing) && honeybait_same(existing, *out)) e = 0;
    }
    if (!e) e = sync_directory(dir);
    if (stage >= 0) close(stage);
    close(dir);
    return e;
}
int honeybait_finish(const char *directory, const char *token, honeybait_identity expected) {
    char path[64];
    if (stage_name(token, path)) return EINVAL;
    int dir = dirfd_for(directory);
    if (dir < 0) return errno;
    int stage = workspace(dir, path, 0);
    int e = stage < 0 ? (errno == ENOENT ? 0 : errno) : 0;
    if (stage >= 0) {
        honeybait_identity id;
        e = inspect(stage, "payload", &id);
        if (!e) {
            if (!honeybait_same(id, expected)) e = ESTALE;
            else if (unlinkat(stage, "payload", 0)) e = errno;
        } else if (e == ENOENT) e = 0;
        close(stage);
        if (!e && unlinkat(dir, path, AT_REMOVEDIR)) e = errno;
    }
    close(dir);
    return e;
}
// Unlinks only the expected file. Moves any other object back without overwriting, or leaves it held.
int honeybait_remove(const char *directory, const char *name, const char *token, honeybait_identity expected) {
    char path[64];
    if (!valid_leaf(name) || stage_name(token, path)) return EINVAL;
    int dir = dirfd_for(directory);
    if (dir < 0) return errno;
    int stage = workspace(dir, path, 1);
    if (stage < 0) { int e = errno; close(dir); return e; }
    honeybait_identity id;
    int e = inspect(stage, "held", &id);
    if (e == ENOENT) {
        e = inspect(dir, name, &id);
        if (!e && !honeybait_same(id, expected)) e = ESTALE;
        if (!e && move_exclusive(dir, name, stage, "held")) e = errno;
        if (!e) e = inspect(stage, "held", &id);
    }
    if (!e && honeybait_same(id, expected)) {
        if (unlinkat(stage, "held", 0)) e = errno;
    } else if (!e || e == ELOOP || e == EINVAL) {
        e = ESTALE;
        (void)move_exclusive(stage, "held", dir, name);
    }
    close(stage);
    if (unlinkat(dir, path, AT_REMOVEDIR) && !e && errno != ENOENT) e = errno;
    if (!e) e = sync_directory(dir);
    close(dir);
    return e;
}
// Never overwrites. Store journals the destination first, and a replay finishes the move or changes nothing.
int honeybait_move(const char *directory, const char *name, const char *target_directory,
                   const char *destination, const char *token, honeybait_identity expected) {
    char path[64];
    if (!valid_leaf(name) || !valid_leaf(destination) || stage_name(token, path) ||
        !strcmp(destination, path)) return EINVAL;
    int dir = dirfd_for(directory);
    if (dir < 0) return errno;
    int dst = dirfd_for(target_directory);
    if (dst < 0) { int e = errno; close(dir); return e; }
    struct stat from_stat, to_stat;
    int e = 0, stage = -1;
    if (fstat(dir, &from_stat) || fstat(dst, &to_stat)) { e = errno; goto done; }
    if (from_stat.st_dev != to_stat.st_dev) { e = EXDEV; goto done; }
    if (from_stat.st_ino == to_stat.st_ino && !strcmp(name, destination)) { e = EINVAL; goto done; }
    honeybait_identity source, target, held;
    int a = inspect(dir, name, &source), b = inspect(dst, destination, &target);
    int moved = !b && honeybait_same(target, expected) &&
        (a == ENOENT || a == ELOOP || a == EINVAL || (!a && !honeybait_same(source, expected)));
    stage = workspace(dir, path, 0);
    if (stage < 0 && errno != ENOENT) { e = errno; goto done; }
    // A crash after the move and before the DB commit lands here.
    if (stage < 0 && moved) goto sync;
    if (stage < 0) {
        if (a || !honeybait_same(source, expected) || b != ENOENT) {
            e = a ? a : (!honeybait_same(source, expected) ? ESTALE : EEXIST);
            goto done;
        }
        stage = workspace(dir, path, 1);
        if (stage < 0) { e = errno; goto done; }
    }
    e = inspect(stage, "held", &held);
    if (e == ENOENT) {
        if (moved) e = 0;
        else if (a || !honeybait_same(source, expected) || b != ENOENT)
            e = a ? a : (!honeybait_same(source, expected) ? ESTALE : EEXIST);
        else if (move_exclusive(dir, name, stage, "held")) e = errno;
        else e = inspect(stage, "held", &held);
    }
    if (!e) {
        int h = inspect(stage, "held", &held);
        if (!h) {
            if (!honeybait_same(held, expected)) e = ESTALE;
            else if (move_exclusive(stage, "held", dst, destination)) e = errno;
            if (e) (void)move_exclusive(stage, "held", dir, name);
        } else if (h != ENOENT) e = h;
        if (!e) {
            e = inspect(dst, destination, &target);
            if (!e && !honeybait_same(target, expected)) e = ESTALE;
        }
    } else if (e == ELOOP || e == EINVAL) {
        e = ESTALE;
        (void)move_exclusive(stage, "held", dir, name);
    }
    close(stage); stage = -1;
    if (unlinkat(dir, path, AT_REMOVEDIR) && !e && errno != ENOENT) e = errno;
    if (e) goto done;
sync:
    e = sync_directory(dst);
    if (!e) e = sync_directory(dir);
done:
    if (stage >= 0) close(stage);
    close(dst); close(dir);
    return e;
}
// The user owns this folder, so reject a shared writable one instead of changing its mode.
int honeybait_seed_directory(const char *path) {
    if (mkdir(path, 0700) && errno != EEXIST) return errno;
    int fd = dirfd_for(path);
    if (fd < 0) return errno;
    struct stat st;
    int e = 0;
    if (fstat(fd, &st)) e = errno;
    else if (st.st_uid != geteuid() || (st.st_mode & 0022)) e = EPERM;
    close(fd);
    return e;
}
int honeybait_private_directory(const char *path) {
    if (mkdir(path, 0700) && errno != EEXIST) return errno;
    int fd = dirfd_for(path);
    if (fd < 0) return errno;
    struct stat st;
    int e = 0;
    if (fstat(fd, &st)) e = errno;
    else if (st.st_uid != geteuid()) e = EPERM;
    else if ((st.st_mode & 0777) != 0700 && fchmod(fd, 0700)) e = errno;
    close(fd);
    return e;
}
int honeybait_lock(const char *path) {
    int fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    if (flock(fd, LOCK_EX | LOCK_NB)) { int e=errno; close(fd); errno=e; return -1; }
    return fd;
}
int honeybait_reads(int flags) { return (flags & 1) != 0; } // Darwin FREAD, also set with FWRITE
int honeybait_trustable(uint32_t flags, int platform, int has_team, const char *hash) {
    if (!(flags & 0x1u) || (flags & 0x2u) || (!platform && !has_team) ||
        !hash || strlen(hash) != 40) return 0; // CS_VALID, CS_ADHOC
    int nonzero = 0;
    for (size_t i = 0; i < 40; ++i) {
        if (!isxdigit((unsigned char)hash[i])) return 0;
        nonzero |= hash[i] != '0';
    }
    return nonzero;
}
