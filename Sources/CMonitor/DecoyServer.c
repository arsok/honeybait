#include "DecoyServer.h"
#include <arpa/inet.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

// An NFS 4.0 server for one flat folder. The protocol defines the numbers below.
enum { PROGRAM = 100003, VERSION = 4, ROOT = 2, FIRST_COOKIE = 3, READ_LIMIT = 65536, CALL_LIMIT = 65536, WRITE = 2 };
enum {
    OP_ACCESS = 3, OP_CLOSE = 4, OP_COMMIT = 5, OP_CREATE = 6, OP_GETATTR = 9, OP_GETFH = 10, OP_LINK = 11,
    OP_LOOKUP = 15, OP_LOOKUPP = 16, OP_OPEN = 18, OP_PUTFH = 22, OP_PUTROOTFH = 24, OP_READ = 25, OP_READDIR = 26,
    OP_REMOVE = 28, OP_RENAME = 29, OP_RENEW = 30, OP_RESTOREFH = 31, OP_SAVEFH = 32, OP_SECINFO = 33,
    OP_SETATTR = 34, OP_SETCLIENTID = 35, OP_SETCLIENTID_CONFIRM = 36, OP_WRITE = 38, OP_LAST = 39, OP_ILLEGAL = 10044
};
enum {
    OK = 0, ERR_NOENT = 2, ERR_ACCESS = 13, ERR_NOTDIR = 20, ERR_ISDIR = 21, ERR_ROFS = 30, ERR_STALE = 70,
    ERR_NOTSUPP = 10004, ERR_TOOSMALL = 10005, ERR_NOFILEHANDLE = 10020, ERR_MINOR_VERS_MISMATCH = 10021,
    ERR_BADXDR = 10036
};

typedef struct { uint64_t id, length, change; int64_t modified; char *name; void *bytes; } decoy;
struct honeybait_server {
    pthread_mutex_t mutex;
    decoy *decoys;
    size_t count;
    uint64_t change, changes; // of the folder, of all decoys
    int64_t modified;
    uint32_t owner, group, opens;
    void *context;
    honeybait_observer observer;
};

typedef struct { const uint8_t *at, *end; int bad; } input;
typedef struct { uint8_t *bytes; size_t length, capacity; int bad; } output;

static const uint8_t *take(input *in, size_t length) {
    size_t padded = (length + 3) & ~(size_t)3;
    if (in->bad || length > CALL_LIMIT || (size_t)(in->end - in->at) < padded) { in->bad = 1; return NULL; }
    const uint8_t *bytes = in->at;
    in->at += padded;
    return bytes;
}
static uint32_t take32(input *in) {
    const uint8_t *b = take(in, 4);
    return b ? (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3] : 0;
}
static uint64_t take64(input *in) {
    uint64_t high = take32(in);
    return high << 32 | take32(in);
}
static const uint8_t *take_opaque(input *in, uint32_t *length) {
    *length = take32(in);
    return take(in, *length);
}
static void put(output *out, const void *bytes, size_t length) {
    size_t padded = (length + 3) & ~(size_t)3;
    if (out->bad) return;
    if (out->length + padded > out->capacity) {
        size_t capacity = (out->length + padded) * 2;
        uint8_t *grown = realloc(out->bytes, capacity);
        if (!grown) { out->bad = 1; return; }
        out->bytes = grown; out->capacity = capacity;
    }
    if (length) memcpy(out->bytes + out->length, bytes, length);
    memset(out->bytes + out->length + length, 0, padded - length);
    out->length += padded;
}
static void put32(output *out, uint32_t value) {
    uint32_t wire = htonl(value);
    put(out, &wire, 4);
}
static void put64(output *out, uint64_t value) { put32(out, (uint32_t)(value >> 32)); put32(out, (uint32_t)value); }
static void put_opaque(output *out, const void *bytes, size_t length) {
    put32(out, (uint32_t)length);
    put(out, bytes, length);
}
static void set32(output *out, size_t at, uint32_t value) {
    uint32_t wire = htonl(value);
    if (!out->bad) memcpy(out->bytes + at, &wire, 4);
}

static decoy *decoy_with_id(const honeybait_server *s, uint64_t id) {
    for (size_t i = 0; i < s->count; i++) if (s->decoys[i].id == id) return &s->decoys[i];
    return NULL;
}
static decoy *decoy_named(const honeybait_server *s, const uint8_t *name, uint32_t length) {
    for (size_t i = 0; name && i < s->count; i++) {
        if (strlen(s->decoys[i].name) == length && !memcmp(s->decoys[i].name, name, length)) return &s->decoys[i];
    }
    return NULL;
}

typedef struct { uint32_t words[2]; } bitmap;
static bitmap take_bitmap(input *in) {
    bitmap map = {{0, 0}};
    uint32_t count = take32(in);
    for (uint32_t i = 0; i < count && !in->bad; i++) {
        uint32_t word = take32(in);
        if (i < 2) map.words[i] = word;
    }
    return map;
}
static void put_bitmap(output *out, bitmap map) { put32(out, 2); put32(out, map.words[0]); put32(out, map.words[1]); }
static void put_id(output *out, uint32_t id) {
    char digits[11];
    size_t at = sizeof(digits);
    do { digits[--at] = (char)('0' + id % 10); id /= 10; } while (id);
    put_opaque(out, digits + at, sizeof(digits) - at);
}
static void put_time(output *out, int64_t seconds) { put64(out, (uint64_t)seconds); put32(out, 0); }
static void put_handle(output *out, uint64_t id) { put32(out, 8); put64(out, id); }

// `file` is NULL for the folder.
static void put_attribute(output *out, const honeybait_server *s, const decoy *file, unsigned number, bitmap supported) {
    int64_t modified = file ? file->modified : s->modified;
    switch (number) {
    case 0: put_bitmap(out, supported); break;
    case 1: put32(out, file ? 1 : 2); break;                          // type
    case 2: put32(out, 0); break;                                     // handles never expire
    case 3: put64(out, file ? file->change : s->change); break;       // change
    case 4: put64(out, file ? file->length : 512); break;             // size
    case 5: case 6: case 7: put32(out, 0); break;                     // hard links, symlinks, named attributes
    case 8: put64(out, 0x686f6e6579); put64(out, 1); break;           // file system ID
    case 9: put32(out, 1); break;                                     // unique handles
    case 10: put32(out, 3600); break;                                 // lease, seconds
    case 11: put32(out, 0); break;                                    // attribute error
    case 16: put32(out, 0); break;                                    // case insensitive
    case 17: case 18: put32(out, 1); break;                           // case preserving, chown restricted
    case 19: put_handle(out, file ? file->id : ROOT); break;
    case 20: case 55: put64(out, file ? file->id : ROOT); break;      // file ID
    case 21: case 22: put64(out, 0); break;                           // free file slots
    case 23: put64(out, s->count + 1); break;                         // files
    case 26: put32(out, 1); break;                                    // homogeneous
    case 27: put64(out, INT64_MAX); break;                            // largest file
    case 28: put32(out, 1); break;                                    // largest link count
    case 29: put32(out, 255); break;                                  // longest name
    case 30: case 31: put64(out, READ_LIMIT); break;                  // largest read, largest write
    case 33: put32(out, file ? 0600 : 0700); break;                   // mode
    case 34: put32(out, 1); break;                                    // no name truncation
    case 35: put32(out, file ? 1 : 2); break;                         // links
    case 36: put_id(out, s->owner); break;
    case 37: put_id(out, s->group); break;
    case 41: put64(out, 0); break;                                    // device number
    case 42: case 43: put64(out, 0); break;                           // space available, space free
    case 44: put64(out, 1 << 20); break;                              // space total
    case 45: put64(out, file ? (file->length + 4095) & ~4095ULL : 0); break;
    case 47: case 50: case 52: case 53: put_time(out, modified); break; // accessed, created, changed, modified
    case 51: put_time(out, 1); break;                                 // time step
    }
}
static const bitmap supported_attributes = {{
    0x7ffu | 1u << 11 | 0xffu << 16 | 0xfcu << 24,
    1u << 1 | 1u << 2 | 1u << 3 | 1u << 4 | 1u << 5 | 1u << 9 | 1u << 10 | 1u << 11 | 1u << 12 | 1u << 13 |
        1u << 15 | 1u << 18 | 1u << 19 | 1u << 20 | 1u << 21 | 1u << 23
}};
static void put_attributes(output *out, const honeybait_server *s, const decoy *file, bitmap wanted) {
    wanted.words[0] &= supported_attributes.words[0];
    wanted.words[1] &= supported_attributes.words[1];
    put_bitmap(out, wanted);
    size_t start = out->length;
    put32(out, 0);
    for (unsigned i = 0; i < 64; i++) {
        if (wanted.words[i / 32] >> (i % 32) & 1) put_attribute(out, s, file, i, supported_attributes);
    }
    set32(out, start, (uint32_t)(out->length - start - 4));
}

typedef struct { uint64_t handle, saved; uint32_t uid; } caller;

static int allowed(const honeybait_server *s, const caller *c) { return c->uid == s->owner || c->uid == 0; }

// Decoys can change while the observer runs, so look a decoy up again after this.
static void report(honeybait_server *s, honeybait_access access) {
    pthread_mutex_unlock(&s->mutex);
    s->observer(s->context, &access);
    pthread_mutex_lock(&s->mutex);
}
// Reports success and keeps the decoy: macOS names the process only after a delete or rename succeeds.
static uint32_t keep(honeybait_server *s, const caller *c, honeybait_action action, const uint8_t *name, uint32_t length) {
    const decoy *file = decoy_named(s, name, length);
    if (!file) return ERR_NOENT;
    if (!allowed(s, c)) return ERR_ACCESS;
    report(s, (honeybait_access){.action = action, .decoy = file->id, .pid = -1, .uid = c->uid});
    return OK;
}
// The folder's next change number differs from this one, so macOS looks up the names again.
static void put_folder_change(output *out, const honeybait_server *s) { put32(out, 1); put64(out, s->change); put64(out, s->change); }

static uint32_t read_folder(honeybait_server *s, input *in, output *out) {
    uint64_t cookie = take64(in);
    (void)take64(in); // verifier
    (void)take32(in); // name limit
    uint32_t limit = take32(in);
    bitmap wanted = take_bitmap(in);
    if (in->bad) return ERR_BADXDR;
    size_t start = out->length, index = cookie < FIRST_COOKIE ? 0 : (size_t)(cookie - FIRST_COOKIE) + 1, first = index;
    put64(out, s->change);
    for (; index < s->count; index++) {
        size_t entry = out->length;
        put32(out, 1);
        put64(out, index + FIRST_COOKIE);
        put_opaque(out, s->decoys[index].name, strlen(s->decoys[index].name));
        put_attributes(out, s, &s->decoys[index], wanted);
        if (out->length - start + 16 > limit) {
            out->length = entry;
            if (index == first) { out->length = start; return ERR_TOOSMALL; }
            break;
        }
    }
    put32(out, 0);
    put32(out, index >= s->count);
    return OK;
}
static uint32_t open_file(honeybait_server *s, caller *c, input *in, output *out) {
    (void)take32(in); // sequence
    uint32_t access = take32(in), length;
    (void)take32(in); // deny
    (void)take64(in); // client
    const uint8_t *owner = take_opaque(in, &length);
    // vfs.generic.nfs.client.split_open_owner makes macOS send the PID, then the user ID.
    input who = {owner, owner ? owner + length : NULL, 0};
    int32_t pid = length == 8 ? (int32_t)take32(&who) : -1;
    uint32_t create = take32(in);
    if (in->bad) return ERR_BADXDR;
    if (create) return ERR_ROFS;
    if (take32(in) != 0) return ERR_NOTSUPP; // claim
    const uint8_t *name = take_opaque(in, &length);
    if (in->bad) return ERR_BADXDR;
    if (c->handle != ROOT) return ERR_NOTDIR;
    decoy *file = decoy_named(s, name, length);
    if (!file) return ERR_NOENT;
    if (!allowed(s, c)) return ERR_ACCESS;
    // After a refusal macOS asks again for write access alone, so only the first request counts.
    if (access == WRITE) return ERR_ROFS;
    honeybait_access opened = {.action = access & WRITE ? HONEYBAIT_CHANGE : HONEYBAIT_OPEN, .decoy = file->id,
                               .open = ++s->opens, .pid = pid, .uid = c->uid};
    // A new change number makes macOS drop its cached copy, so each open that reads the file sends a read.
    file->change = ++s->changes;
    report(s, opened);
    if (opened.action == HONEYBAIT_CHANGE) return ERR_ROFS;
    c->handle = opened.decoy;
    put32(out, 1); put64(out, opened.decoy); put32(out, opened.open); // state
    put_folder_change(out, s);
    put32(out, 4); // POSIX locks
    put32(out, 0); // attributes set
    put32(out, 0); // no delegation, so every later open comes here too
    return OK;
}
static uint32_t perform(honeybait_server *s, caller *c, uint32_t op, input *in, output *out) {
    uint32_t length;
    switch (op) {
    case OP_PUTROOTFH: c->handle = ROOT; return OK;
    case OP_PUTFH: {
        uint32_t size = take32(in);
        if (size != 8) return in->bad ? ERR_BADXDR : ERR_STALE;
        c->handle = take64(in);
        return in->bad ? ERR_BADXDR : OK;
    }
    case OP_SETCLIENTID:
        (void)take64(in);
        (void)take_opaque(in, &length);
        (void)take32(in);
        (void)take_opaque(in, &length);
        (void)take_opaque(in, &length);
        (void)take32(in);
        if (in->bad) return ERR_BADXDR;
        put64(out, 1); put64(out, 1);
        return OK;
    case OP_SETCLIENTID_CONFIRM: (void)take64(in); (void)take64(in); return in->bad ? ERR_BADXDR : OK;
    case OP_RENEW: (void)take64(in); return in->bad ? ERR_BADXDR : OK;
    case OP_CREATE: case OP_LINK: case OP_SETATTR: case OP_WRITE: case OP_COMMIT:
        return ERR_ROFS;
    default: break;
    }
    if (!c->handle) return ERR_NOFILEHANDLE;
    const decoy *file = c->handle == ROOT ? NULL : decoy_with_id(s, c->handle);
    if (!file && c->handle != ROOT) return ERR_STALE;
    switch (op) {
    case OP_GETFH: put_handle(out, c->handle); return OK;
    case OP_SAVEFH: c->saved = c->handle; return OK;
    case OP_RESTOREFH:
        if (!c->saved) return ERR_NOFILEHANDLE;
        c->handle = c->saved;
        return OK;
    case OP_LOOKUPP: return file ? ERR_NOTDIR : ERR_NOENT;
    case OP_LOOKUP: {
        const uint8_t *name = take_opaque(in, &length);
        if (in->bad) return ERR_BADXDR;
        if (file) return ERR_NOTDIR;
        const decoy *found = decoy_named(s, name, length);
        if (!found) return ERR_NOENT;
        c->handle = found->id;
        return OK;
    }
    case OP_SECINFO:
        (void)take_opaque(in, &length);
        if (in->bad) return ERR_BADXDR;
        put32(out, 1); put32(out, 1); // one flavour: user and group IDs
        return OK;
    case OP_GETATTR: {
        bitmap wanted = take_bitmap(in);
        if (in->bad) return ERR_BADXDR;
        put_attributes(out, s, file, wanted);
        return OK;
    }
    case OP_ACCESS: {
        uint32_t asked = take32(in);
        if (in->bad) return ERR_BADXDR;
        put32(out, asked & 0x3f);
        // Everything except execute: macOS sends a write, rename or delete only after a yes here.
        put32(out, allowed(s, c) ? asked & (file ? 0x1d : 0x1f) : 0);
        return OK;
    }
    case OP_REMOVE: case OP_RENAME: {
        static const char deleted[] = ".nfs."; // macOS gives this name to a deleted file that is still open.
        const uint8_t *name = take_opaque(in, &length), *new_name = NULL;
        uint32_t new_length = 0;
        if (op == OP_RENAME) new_name = take_opaque(in, &new_length);
        if (in->bad) return ERR_BADXDR;
        if (file || (op == OP_RENAME && c->saved != ROOT)) return ERR_NOTDIR;
        int renamed = op == OP_RENAME && (new_length < strlen(deleted) || memcmp(new_name, deleted, strlen(deleted)));
        uint32_t status = keep(s, c, renamed ? HONEYBAIT_RENAME : HONEYBAIT_DELETE, name, length);
        if (status != OK) return status;
        put_folder_change(out, s);
        if (op == OP_RENAME) put_folder_change(out, s);
        s->change++;
        return OK;
    }
    case OP_READDIR:
        if (file) return ERR_NOTDIR;
        return allowed(s, c) ? read_folder(s, in, out) : ERR_ACCESS;
    case OP_OPEN: return open_file(s, c, in, out);
    case OP_CLOSE: {
        (void)take32(in);
        const uint8_t *state = take(in, 16);
        if (in->bad) return ERR_BADXDR;
        put(out, state, 16);
        return OK;
    }
    case OP_READ: {
        (void)take(in, 12);
        uint32_t open = take32(in);
        uint64_t offset = take64(in);
        uint32_t count = take32(in);
        if (in->bad) return ERR_BADXDR;
        if (!file) return ERR_ISDIR;
        if (!allowed(s, c)) return ERR_ACCESS;
        report(s, (honeybait_access){.action = HONEYBAIT_READ, .decoy = c->handle, .open = open, .pid = -1, .uid = c->uid});
        file = decoy_with_id(s, c->handle);
        if (!file) return ERR_STALE;
        uint64_t left = offset < file->length ? file->length - offset : 0;
        if (count > READ_LIMIT) count = READ_LIMIT;
        if (count > left) count = (uint32_t)left;
        put32(out, count == left);
        put_opaque(out, left ? (const uint8_t *)file->bytes + offset : NULL, count);
        return OK;
    }
    default: return ERR_NOTSUPP;
    }
}
static void compound(honeybait_server *s, uint32_t uid, input *in, output *out) {
    uint32_t length;
    const uint8_t *tag = take_opaque(in, &length);
    uint32_t minor = take32(in), count = take32(in), status = OK, done = 0;
    if (in->bad) { put32(out, ERR_BADXDR); put32(out, 0); put32(out, 0); return; }
    size_t start = out->length;
    put32(out, 0);
    put_opaque(out, tag, length);
    size_t total = out->length;
    put32(out, 0);
    if (minor) status = ERR_MINOR_VERS_MISMATCH;
    caller c = {.uid = uid};
    pthread_mutex_lock(&s->mutex);
    while (status == OK && done < count) {
        uint32_t op = take32(in);
        int known = !in->bad && op >= OP_ACCESS && op <= OP_LAST;
        put32(out, known ? op : OP_ILLEGAL);
        size_t result = out->length;
        put32(out, 0);
        status = in->bad ? ERR_BADXDR : known ? perform(s, &c, op, in, out) : OP_ILLEGAL;
        if (status != OK) {
            out->length = result + 4;
            if (op == OP_SETATTR) put32(out, 0); // macOS reads the list of set attributes after a failure too
        }
        set32(out, result, status);
        done++;
    }
    pthread_mutex_unlock(&s->mutex);
    set32(out, start, status);
    set32(out, total, done);
}
static void answer(honeybait_server *s, input *in, output *out) {
    uint32_t id = take32(in), type = take32(in), rpc = take32(in), program = take32(in), version = take32(in);
    uint32_t procedure = take32(in), flavour = take32(in), length, uid = UINT32_MAX;
    const uint8_t *body = take_opaque(in, &length);
    if (flavour == 1 && body) {
        input credentials = {body, body + length, 0};
        (void)take32(&credentials);
        uint32_t host;
        (void)take_opaque(&credentials, &host);
        uint32_t user = take32(&credentials);
        if (!credentials.bad) uid = user;
    }
    (void)take32(in);
    (void)take_opaque(in, &length);
    if (in->bad || type != 0 || rpc != 2) { out->bad = 1; return; }
    put32(out, id); put32(out, 1); put32(out, 0);
    put32(out, 0); put32(out, 0); // verifier
    if (program != PROGRAM) { put32(out, 1); return; }
    if (version != VERSION) { put32(out, 2); put32(out, VERSION); put32(out, VERSION); return; }
    if (procedure > 1) { put32(out, 3); return; }
    put32(out, 0);
    if (procedure == 1) compound(s, uid, in, out);
}

static int read_all(int fd, uint8_t *bytes, size_t length) {
    while (length) {
        ssize_t n = read(fd, bytes, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        bytes += n; length -= (size_t)n;
    }
    return 0;
}
static int write_all(int fd, const uint8_t *bytes, size_t length) {
    while (length) {
        ssize_t n = send(fd, bytes, length, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        bytes += n; length -= (size_t)n;
    }
    return 0;
}
void honeybait_server_answer(honeybait_server *s, int connection) {
    uint8_t *call = malloc(CALL_LIMIT);
    output out = {0};
    while (call) {
        size_t length = 0;
        uint32_t header = 0;
        while (!(header & 0x80000000u)) {
            if (read_all(connection, (uint8_t *)&header, 4)) goto done;
            header = ntohl(header);
            size_t part = header & 0x7fffffffu;
            if (part > CALL_LIMIT - length || read_all(connection, call + length, part)) goto done;
            length += part;
        }
        input in = {call, call + length, 0};
        out.length = 0; out.bad = 0;
        put32(&out, 0);
        answer(s, &in, &out);
        set32(&out, 0, 0x80000000u | (uint32_t)(out.length - 4));
        if (out.bad || write_all(connection, out.bytes, out.length)) break;
    }
done:
    free(call);
    free(out.bytes);
}

static void free_decoys(decoy *decoys, size_t count) {
    for (size_t i = 0; decoys && i < count; i++) { free(decoys[i].name); free(decoys[i].bytes); }
    free(decoys);
}
honeybait_server *honeybait_server_create(uint32_t owner, uint32_t group, void *context, honeybait_observer observer) {
    honeybait_server *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    pthread_mutex_init(&s->mutex, NULL);
    s->owner = owner; s->group = group; s->context = context; s->observer = observer;
    s->modified = time(NULL); s->change = s->changes = (uint64_t)s->modified << 20;
    return s;
}
int honeybait_server_decoys(honeybait_server *s, const honeybait_decoy *decoys, size_t count) {
    decoy *copy = calloc(count ? count : 1, sizeof(*copy));
    if (!copy) return ENOMEM;
    for (size_t i = 0; i < count; i++) {
        honeybait_decoy d = decoys[i];
        copy[i] = (decoy){.id = d.id, .length = d.length, .modified = d.modified,
                          .name = strdup(d.name), .bytes = malloc(d.length ? d.length : 1)};
        if (d.id <= ROOT || !copy[i].name || !copy[i].bytes) {
            free_decoys(copy, count);
            return d.id <= ROOT ? EINVAL : ENOMEM;
        }
        memcpy(copy[i].bytes, d.bytes, d.length);
    }
    pthread_mutex_lock(&s->mutex);
    decoy *old = s->decoys;
    size_t previous = s->count;
    s->decoys = copy; s->count = count;
    for (size_t i = 0; i < count; i++) copy[i].change = ++s->changes;
    s->change++; s->modified = time(NULL);
    pthread_mutex_unlock(&s->mutex);
    free_decoys(old, previous);
    return 0;
}
void honeybait_server_destroy(honeybait_server *s) {
    if (!s) return;
    free_decoys(s->decoys, s->count);
    pthread_mutex_destroy(&s->mutex);
    free(s);
}
