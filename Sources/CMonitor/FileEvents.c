#include "FileEvents.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <unistd.h>

// The macOS SDK leaves out sys/fsevents.h.
enum { DELETED = 1, RENAMED = 3, EVENT_TYPES = 4, QUEUE = 4096 };
typedef struct {
    int8_t *types;
    int32_t type_count, queue;
    int32_t *stream;
} clone_arguments;
#define FSEVENTS_CLONE _IOW('s', 1, clone_arguments)

int honeybait_file_events(void) {
    int device = open("/dev/fsevents", O_RDONLY | O_CLOEXEC);
    if (device < 0) return -1;
    int8_t types[EVENT_TYPES] = {[DELETED] = 1, [RENAMED] = 1};
    int32_t stream = -1;
    clone_arguments arguments = {types, EVENT_TYPES, QUEUE, &stream};
    int result = ioctl(device, FSEVENTS_CLONE, &arguments), error = errno;
    close(device);
    if (result) { errno = error; return -1; }
    (void)fcntl(stream, F_SETFD, FD_CLOEXEC);
    return stream;
}
