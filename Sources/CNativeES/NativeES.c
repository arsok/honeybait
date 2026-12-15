#include "NativeES.h"
#include <EndpointSecurity/EndpointSecurity.h>
#include <bsm/libbsm.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

struct honeybait_es {
    es_client_t *client;
    pthread_mutex_t mutex;
    honeybait_target targets[512];
    size_t count;
    uint32_t uid;
    uint64_t next, losses;
    void *context;
    honeybait_receiver receive;
};
static bool token(char *dest, size_t cap, es_string_token_t src) {
    if (src.length >= cap || (src.length && !src.data)) return false;
    if (src.length) memcpy(dest, src.data, src.length);
    dest[src.length] = 0;
    return true;
}
static void consume(honeybait_es *s, const es_message_t *message) {
    if (message->event_type != ES_EVENT_TYPE_NOTIFY_OPEN) return;
    const es_event_open_t *event = &message->event.open;
    const struct stat *st = &event->file->stat;
    honeybait_target target = {.ino=st->st_ino,
        .seconds=st->st_birthtimespec.tv_sec, .nanos=st->st_birthtimespec.tv_nsec};
    bool match = false;
    pthread_mutex_lock(&s->mutex);
    if (message->version >= 2) {
        if (message->seq_num > s->next) s->losses += message->seq_num - s->next;
        s->next = message->seq_num + 1;
    }
    if ((event->fflag & FREAD) && S_ISREG(st->st_mode) && st->st_uid == s->uid) {
        for (size_t i = 0; i < s->count; i++) {
            honeybait_target t = s->targets[i];
            if (t.ino == target.ino && t.seconds == target.seconds && t.nanos == target.nanos) { match = true; break; }
        }
    }
    pthread_mutex_unlock(&s->mutex);
    if (!match) return;
    const es_process_t *p = message->process;
    char path[PATH_MAX + 1], exe[PATH_MAX + 1], signing[1024], team[256];
    bool pathOK = !event->file->path_truncated && token(path, sizeof(path), event->file->path);
    bool executableOK = !p->executable->path_truncated && token(exe, sizeof(exe), p->executable->path);
    bool signOK = token(signing, sizeof(signing), p->signing_id);
    bool teamOK = token(team, sizeof(team), p->team_id);
    honeybait_open record = {.target=target, .owner=st->st_uid, .pidversion=(uint32_t)audit_token_to_pidversion(p->audit_token),
        .csflags=(executableOK && signOK && teamOK) ? p->codesigning_flags : 0,
        .pid=audit_token_to_pid(p->audit_token), .fflag=event->fflag, .platform=p->is_platform_binary,
        .time=(double)message->time.tv_sec + (double)message->time.tv_nsec / 1e9,
        .path=pathOK ? path : "(path unavailable)", .exe=executableOK ? exe : "(executable unavailable)",
        .signing=signOK ? signing : "", .team=teamOK ? team : "", .hash=p->cdhash};
    s->receive(s->context, &record);
}
int honeybait_es_targets(honeybait_es *s, const honeybait_target *targets, size_t count) {
    if (!s || count > 512) return -1;
    pthread_mutex_lock(&s->mutex);
    if (count) memcpy(s->targets, targets, count * sizeof(honeybait_target));
    s->count = count;
    pthread_mutex_unlock(&s->mutex);
    return 0;
}
int honeybait_es_start(uint32_t uid, const honeybait_target *targets, size_t count, void *context,
                       honeybait_receiver receive, honeybait_es **result) {
    *result = NULL;
    if (count > 512) return 5;
    honeybait_es *s = calloc(1, sizeof(*s));
    if (!s) return 6;
    pthread_mutex_init(&s->mutex, NULL);
    s->uid=uid; s->context=context; s->receive=receive;
    honeybait_es_targets(s, targets, count);
    es_new_client_result_t status = es_new_client(&s->client, ^(es_client_t *client, const es_message_t *message) {
        (void)client; consume(s, message);
    });
    if (status != ES_NEW_CLIENT_RESULT_SUCCESS) {
        pthread_mutex_destroy(&s->mutex); free(s);
        switch (status) {
            case ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED: return 1;
            case ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED: return 2;
            case ES_NEW_CLIENT_RESULT_ERR_NOT_PRIVILEGED: return 3;
            default: return 100 + (int)status;
        }
    }
    es_event_type_t type = ES_EVENT_TYPE_NOTIFY_OPEN;
    if (es_subscribe(s->client, &type, 1) != ES_RETURN_SUCCESS) { honeybait_es_stop(s); return 4; }
    *result=s;
    return 0;
}
uint64_t honeybait_es_losses(honeybait_es *s) {
    pthread_mutex_lock(&s->mutex); uint64_t n=s->losses; pthread_mutex_unlock(&s->mutex); return n;
}
void honeybait_es_stop(honeybait_es *s) {
    if (!s) return;
    es_unsubscribe_all(s->client);
    es_delete_client(s->client);
    pthread_mutex_destroy(&s->mutex);
    free(s);
}
