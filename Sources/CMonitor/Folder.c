#include "Folder.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/ucred.h>
#include <sys/un.h>
#include <unistd.h>

static int ignored(const char *name) {
    return !strcmp(name, ".") || !strcmp(name, "..") || !strcmp(name, ".DS_Store") || !strcmp(name, ".localized");
}
// ENOTEMPTY means that the folder holds more than Finder's own files.
static int check_empty(DIR *folder) {
    struct dirent *entry;
    while ((errno = 0, entry = readdir(folder))) {
        if (!ignored(entry->d_name)) return ENOTEMPTY;
    }
    return errno;
}
int honeybait_folder_claim(const char *home, const char *name, uint32_t owner, uint32_t group) {
    int parent = open(home, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (parent < 0) return errno;
    int created = !mkdirat(parent, name, 0700);
    int fd = created || errno == EEXIST ? openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
    int result = fd < 0 ? errno : 0;
    close(parent);
    if (result) return result;
    DIR *folder = fdopendir(fd);
    if (!folder) {
        result = errno;
        close(fd);
        return result;
    }
    result = check_empty(folder);
    if (!result && created && fchown(fd, owner, group)) result = errno;
    struct stat st;
    if (!result) result = fstat(fd, &st) ? errno : st.st_uid != owner ? EPERM : 0;
    closedir(folder);
    return result;
}
int honeybait_folder_remove(const char *path) {
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return errno;
    DIR *folder = fdopendir(fd);
    if (!folder) {
        int error = errno;
        close(fd);
        return error;
    }
    int result = check_empty(folder);
    if (!result) {
        unlinkat(fd, ".DS_Store", 0);
        unlinkat(fd, ".localized", 0);
        // Keeps a folder that got a file after the check.
        if (rmdir(path)) result = errno;
    }
    closedir(folder);
    return result;
}
int honeybait_folder_listen(const char *directory, const char *socket_path, int *listener) {
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    if (strlcpy(address.sun_path, socket_path, sizeof(address.sun_path)) >= sizeof(address.sun_path)) return ENAMETOOLONG;
    if (mkdir(directory, 0700) && errno != EEXIST) return errno;
    struct stat st;
    if (lstat(directory, &st)) return errno;
    if (!S_ISDIR(st.st_mode) || st.st_uid != 0 || st.st_mode & 077) return EPERM;
    if (unlink(socket_path) && errno != ENOENT) return errno;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return errno;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) || bind(fd, (struct sockaddr *)&address, sizeof(address)) || listen(fd, 4)) {
        int error = errno;
        close(fd);
        return error;
    }
    *listener = fd;
    return 0;
}
// Copies the path of the folder behind the socket.
static int find(const char *socket_path, char folder[MAXPATHLEN]) {
    struct statfs *list = NULL;
    int count = getmntinfo_r_np(&list, MNT_NOWAIT), found = 0;
    for (int i = 0; i < count && !found; i++) {
        found = !strcmp(list[i].f_fstypename, "nfs") && strstr(list[i].f_mntfromname, socket_path);
        if (found) strlcpy(folder, list[i].f_mntonname, MAXPATHLEN);
    }
    free(list);
    return found;
}
int honeybait_folder_mounted(const char *socket_path) {
    char folder[MAXPATHLEN];
    return find(socket_path, folder);
}
int honeybait_folder_unmount(const char *socket_path) {
    char folder[MAXPATHLEN];
    for (int tries = 0; find(socket_path, folder); tries++) {
        if (tries == 8) return EBUSY;
        // Forced, so a process that keeps a honeypot open can't hold the folder.
        if (unmount(folder, MNT_NOFOLLOW | MNT_FORCE)) return errno;
    }
    return 0;
}
int honeybait_folder_send_pid(int on, int *previous) {
    size_t size = sizeof(*previous);
    return sysctlbyname("vfs.generic.nfs.client.split_open_owner", previous, previous ? &size : NULL, &on, sizeof(on)) ? errno : 0;
}
