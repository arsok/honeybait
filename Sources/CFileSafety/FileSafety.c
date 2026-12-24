#include "FileSafety.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

int honeybait_private_directory(const char *path) {
    if (mkdir(path, 0700) && errno != EEXIST) return errno;
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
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
