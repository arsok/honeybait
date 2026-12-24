#include "ProcessIdentity.h"
#include <bsm/libbsm.h>
#include <errno.h>
#include <libproc.h>
#include <mach/mach.h>
#include <string.h>
#include <sys/types.h>

int csops(pid_t pid, unsigned int operation, void *value, size_t size);
enum { CSOPS_STATUS = 0, CSOPS_CDHASH = 5, CSOPS_IDENTITY = 11, CSOPS_TEAM = 14, CS_PLATFORM = 0x04000000 };

static int copy_name(int32_t pid, unsigned int operation, char *name, size_t capacity) {
    char blob[1032] = {0}; // 8 header bytes, then the name
    if (csops(pid, operation, blob, sizeof(blob) - 1)) return errno;
    return strlcpy(name, blob + 8, capacity) < capacity ? 0 : ERANGE;
}
static uint32_t pid_version(int32_t pid) {
    mach_port_name_t task = MACH_PORT_NULL;
    audit_token_t token;
    mach_msg_type_number_t count = TASK_AUDIT_TOKEN_COUNT;
    if (task_name_for_pid(mach_task_self(), pid, &task) != KERN_SUCCESS) return 0;
    kern_return_t result = task_info(task, TASK_AUDIT_TOKEN, (task_info_t)&token, &count);
    mach_port_deallocate(mach_task_self(), task);
    return result == KERN_SUCCESS ? (uint32_t)audit_token_to_pidversion(token) : 0;
}
int honeybait_process_identify(int32_t pid, honeybait_process *process) {
    *process = (honeybait_process){.pid = pid};
    if (pid <= 0) return EINVAL;
    if (proc_name(pid, process->name, sizeof(process->name) - 1) <= 0) return ESRCH;
    if (proc_pidpath(pid, process->path, sizeof(process->path) - 1) <= 0) process->path[0] = 0;
    process->pidversion = pid_version(pid);
    uint32_t flags = 0;
    if (csops(pid, CSOPS_STATUS, &flags, sizeof(flags)) ||
        csops(pid, CSOPS_CDHASH, process->hash, sizeof(process->hash)) ||
        copy_name(pid, CSOPS_IDENTITY, process->signing, sizeof(process->signing))) return 0;
    int team = copy_name(pid, CSOPS_TEAM, process->team, sizeof(process->team));
    if (team && team != ENOENT) return 0;
    process->flags = flags;
    process->platform = (flags & CS_PLATFORM) != 0;
    return 0;
}
int honeybait_process_list(int32_t *pids, int capacity) { return proc_listallpids(pids, capacity * (int)sizeof(*pids)); }
