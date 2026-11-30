#include "CProcessProbe.h"

#include <errno.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <pwd.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

/*
 * proc_taskinfo.pti_total_user and pti_total_system are the task CPU
 * accounting values returned by XNU's fill_taskprocinfo path. On current
 * Darwin they are Mach absolute-time ticks, so they must be converted with
 * mach_timebase_info before being exposed as nanoseconds. See Apple's XNU
 * source osfmk/kern/bsd_kern.c (fill_taskprocinfo/fill_task_rusage) and the
 * task accounting path that stores rm_time_mach.
 *
 * The SDK intentionally leaves the field comments short ("total time").
 * Keeping this note next to the conversion prevents accidentally treating
 * these counters as nanoseconds, timeval units, or scheduler ticks.
 */

static uint64_t cp_mach_ticks_to_nanoseconds(uint64_t ticks) {
    static mach_timebase_info_data_t timebase = { 0, 0 };
    if (timebase.denom == 0) {
        (void)mach_timebase_info(&timebase);
    }
    if (timebase.numer == 1 && timebase.denom == 1) {
        return ticks;
    }
    __uint128_t nanoseconds = (__uint128_t)ticks * timebase.numer / timebase.denom;
    return nanoseconds > UINT64_MAX ? UINT64_MAX : (uint64_t)nanoseconds;
}

static void cp_copy_string(char *destination, size_t capacity, const char *source) {
    if (destination == NULL || capacity == 0) {
        return;
    }
    if (source == NULL) {
        destination[0] = '\0';
        return;
    }
    size_t length = strnlen(source, capacity - 1);
    memcpy(destination, source, length);
    destination[length] = '\0';
}

static int cp_read_bsdinfo(int32_t pid, struct proc_bsdinfo *info) {
    if (pid <= 0 || info == NULL) {
        return -1;
    }
    memset(info, 0, sizeof(*info));
    int result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, info, (int)sizeof(*info));
    if (result != (int)sizeof(*info)) {
        return -1;
    }
    return 0;
}

static int cp_read_kinfo_proc(int32_t pid, struct kinfo_proc *info) {
    if (pid <= 0 || info == NULL) {
        return -1;
    }
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    size_t length = sizeof(*info);
    memset(info, 0, sizeof(*info));
    if (sysctl(mib, 4, info, &length, NULL, 0) != 0 ||
        length < sizeof(*info)) {
        return -1;
    }
    return 0;
}

typedef struct {
    uint64_t seconds;
    uint64_t microseconds;
} CPProcessStart;

/* PROC_PIDTBSDINFO is the fast path. KERN_PROC_PID is intentionally kept as
 * a fallback: it exposes the BSD identity for system processes for which the
 * libproc task/bsd flavor is denied. */
static int cp_read_process_start(int32_t pid, CPProcessStart *start) {
    if (pid <= 0 || start == NULL) {
        return -1;
    }
    struct proc_bsdinfo bsd;
    if (cp_read_bsdinfo(pid, &bsd) == 0) {
        start->seconds = bsd.pbi_start_tvsec;
        start->microseconds = bsd.pbi_start_tvusec;
        return 0;
    }
    struct kinfo_proc kinfo;
    if (cp_read_kinfo_proc(pid, &kinfo) == 0) {
        if (kinfo.kp_proc.p_starttime.tv_sec < 0 ||
            kinfo.kp_proc.p_starttime.tv_usec < 0) {
            return -1;
        }
        start->seconds = (uint64_t)kinfo.kp_proc.p_starttime.tv_sec;
        start->microseconds = (uint64_t)kinfo.kp_proc.p_starttime.tv_usec;
        return 0;
    }
    return -1;
}

static int cp_same_start_stamp(const CPProcessStart *start,
                               uint64_t expected_seconds,
                               uint64_t expected_microseconds) {
    return start != NULL &&
           start->seconds == expected_seconds &&
           start->microseconds == expected_microseconds;
}

static int cp_same_start(const struct proc_bsdinfo *info,
                         uint64_t expected_seconds,
                         uint64_t expected_microseconds) {
    return info != NULL &&
           info->pbi_start_tvsec == expected_seconds &&
           info->pbi_start_tvusec == expected_microseconds;
}

typedef struct {
    uint32_t uid;
    int populated;
    char name[CP_USER_NAME_LENGTH];
} CPUserNameCacheEntry;

/* UID names are stable for the lifetime of this short-lived monitor and are
 * much cheaper to reuse than doing getpwuid_r once per process per sample. */
static CPUserNameCacheEntry cp_user_name_cache[64];

static const char *cp_status_name(uint32_t status) {
    /* Values are the stable BSD process states from <sys/proc.h>. */
    switch (status) {
        case 1: return "idle";       /* SIDL */
        case 2: return "running";    /* SRUN */
        case 3: return "sleeping";   /* SSLEEP */
        case 4: return "stopped";    /* SSTOP */
        case 5: return "zombie";     /* SZOMB */
        case 6: return "waiting";    /* SWAIT */
        case 7: return "dead";       /* SDEAD */
        default: return "unknown";
    }
}

static void cp_fill_user_name(uint32_t uid, char *destination, size_t capacity) {
    if (destination == NULL || capacity == 0) {
        return;
    }
    destination[0] = '\0';

    CPUserNameCacheEntry *free_entry = NULL;
    for (size_t index = 0; index < sizeof(cp_user_name_cache) /
                               sizeof(cp_user_name_cache[0]); index++) {
        CPUserNameCacheEntry *entry = &cp_user_name_cache[index];
        if (entry->populated && entry->uid == uid) {
            cp_copy_string(destination, capacity, entry->name);
            return;
        }
        if (!entry->populated && free_entry == NULL) {
            free_entry = entry;
        }
    }

    struct passwd password;
    struct passwd *result = NULL;
    char storage[4096];
    if (getpwuid_r((uid_t)uid, &password, storage, sizeof(storage), &result) == 0 &&
        result != NULL && result->pw_name != NULL) {
        cp_copy_string(destination, capacity, result->pw_name);
    }
    if (free_entry != NULL) {
        free_entry->uid = uid;
        free_entry->populated = 1;
        cp_copy_string(free_entry->name, sizeof(free_entry->name), destination);
    }
}

static void cp_fill_listing(const struct proc_bsdinfo *bsd,
                            CPProcessListing *listing) {
    memset(listing, 0, sizeof(*listing));
    listing->pid = (int32_t)bsd->pbi_pid;
    listing->parent_pid = (int32_t)bsd->pbi_ppid;
    listing->uid = (uint32_t)bsd->pbi_uid;
    listing->start_seconds = bsd->pbi_start_tvsec;
    listing->start_microseconds = bsd->pbi_start_tvusec;
    listing->status = bsd->pbi_status;
    listing->flags = bsd->pbi_flags;
    cp_copy_string(listing->name, sizeof(listing->name), bsd->pbi_name);
    if (listing->name[0] == '\0') {
        cp_copy_string(listing->name, sizeof(listing->name), bsd->pbi_comm);
    }
    cp_fill_user_name(listing->uid, listing->user_name, sizeof(listing->user_name));
    cp_copy_string(listing->status_name, sizeof(listing->status_name),
                   cp_status_name(listing->status));

    char path[CP_PATH_LENGTH];
    memset(path, 0, sizeof(path));
    if (proc_pidpath((int)listing->pid, path, (uint32_t)sizeof(path)) > 0) {
        cp_copy_string(listing->executable_path,
                       sizeof(listing->executable_path), path);
    }
}

static void cp_fill_listing_from_kinfo(const struct kinfo_proc *kinfo,
                                       CPProcessListing *listing) {
    memset(listing, 0, sizeof(*listing));
    listing->pid = (int32_t)kinfo->kp_proc.p_pid;
    listing->parent_pid = (int32_t)kinfo->kp_eproc.e_ppid;
    listing->uid = (uint32_t)kinfo->kp_eproc.e_ucred.cr_uid;
    if (kinfo->kp_proc.p_starttime.tv_sec >= 0 &&
        kinfo->kp_proc.p_starttime.tv_usec >= 0) {
        listing->start_seconds = (uint64_t)kinfo->kp_proc.p_starttime.tv_sec;
        listing->start_microseconds = (uint64_t)kinfo->kp_proc.p_starttime.tv_usec;
    }
    listing->status = (uint32_t)(unsigned char)kinfo->kp_proc.p_stat;
    listing->flags = (uint32_t)kinfo->kp_proc.p_flag;
    cp_copy_string(listing->name, sizeof(listing->name), kinfo->kp_proc.p_comm);
    cp_fill_user_name(listing->uid, listing->user_name, sizeof(listing->user_name));
    cp_copy_string(listing->status_name, sizeof(listing->status_name),
                   cp_status_name(listing->status));

    char path[CP_PATH_LENGTH];
    memset(path, 0, sizeof(path));
    if (proc_pidpath((int)listing->pid, path, (uint32_t)sizeof(path)) > 0) {
        cp_copy_string(listing->executable_path,
                       sizeof(listing->executable_path), path);
    }
}

static int32_t cp_list_processes_sysctl(CPProcessListing *buffer, int32_t capacity) {
    int mib[3] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL };
    size_t bytes = 0;
    if (sysctl(mib, 3, NULL, &bytes, NULL, 0) != 0 ||
        bytes < sizeof(struct kinfo_proc)) {
        return CP_PROCESS_UNAVAILABLE;
    }

    struct kinfo_proc *entries = (struct kinfo_proc *)malloc(bytes);
    if (entries == NULL) {
        return CP_PROCESS_UNAVAILABLE;
    }
    size_t actual_bytes = bytes;
    if (sysctl(mib, 3, entries, &actual_bytes, NULL, 0) != 0) {
        free(entries);
        return CP_PROCESS_UNAVAILABLE;
    }

    int32_t output_count = 0;
    size_t entry_count = actual_bytes / sizeof(struct kinfo_proc);
    for (size_t index = 0; index < entry_count; index++) {
        const struct kinfo_proc *entry = &entries[index];
        if (entry->kp_proc.p_pid <= 0) {
            continue;
        }
        if (buffer != NULL && output_count < capacity) {
            cp_fill_listing_from_kinfo(entry, &buffer[output_count]);
        }
        output_count++;
    }
    free(entries);
    return output_count;
}

int32_t cp_list_processes(CPProcessListing *buffer, int32_t capacity) {
    if (capacity < 0) {
        return CP_PROCESS_INVALID_ARGUMENT;
    }

    /* The sysctl snapshot includes protected/system processes for which the
     * more detailed libproc BSD flavor can be unavailable. */
    int32_t sysctl_count = cp_list_processes_sysctl(buffer, capacity);
    if (sysctl_count >= 0) {
        return sysctl_count;
    }

    int bytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (bytes <= 0) {
        return CP_PROCESS_UNAVAILABLE;
    }

    size_t pid_capacity = (size_t)bytes / sizeof(pid_t) + 64;
    pid_t *pids = (pid_t *)calloc(pid_capacity, sizeof(pid_t));
    if (pids == NULL) {
        return CP_PROCESS_UNAVAILABLE;
    }

    int listed_bytes = proc_listpids(PROC_ALL_PIDS, 0, pids,
                                     (int)(pid_capacity * sizeof(pid_t)));
    if (listed_bytes < 0) {
        free(pids);
        return CP_PROCESS_UNAVAILABLE;
    }

    /* A process may appear between the size query and the second call. */
    size_t pid_count = (size_t)listed_bytes / sizeof(pid_t);
    int32_t output_count = 0;
    for (size_t index = 0; index < pid_count; index++) {
        if (pids[index] <= 0) {
            continue;
        }

        struct proc_bsdinfo bsd;
        if (cp_read_bsdinfo((int32_t)pids[index], &bsd) != 0) {
            /* The PID may have exited, or the process may be in a race. */
            continue;
        }

        if (buffer != NULL && output_count < capacity) {
            cp_fill_listing(&bsd, &buffer[output_count]);
        }
        output_count++;
    }

    free(pids);
    return output_count;
}

int cp_read_process_metrics(int32_t pid,
                            uint64_t expected_start_seconds,
                            uint64_t expected_start_microseconds,
                            CPProcessMetrics *out_metrics) {
    if (pid <= 0 || out_metrics == NULL) {
        return CP_PROCESS_INVALID_ARGUMENT;
    }
    memset(out_metrics, 0, sizeof(*out_metrics));

    CPProcessStart before;
    if (cp_read_process_start(pid, &before) != 0) {
        return CP_PROCESS_DISAPPEARED;
    }
    if (!cp_same_start_stamp(&before, expected_start_seconds, expected_start_microseconds)) {
        return CP_PROCESS_IDENTITY_CHANGED;
    }

    struct proc_taskinfo task_info;
    memset(&task_info, 0, sizeof(task_info));
    int task_result = proc_pidinfo(pid, PROC_PIDTASKINFO, 0,
                                   &task_info, (int)sizeof(task_info));
    if (task_result == (int)sizeof(task_info)) {
        out_metrics->user_time_nanoseconds = cp_mach_ticks_to_nanoseconds(
            task_info.pti_total_user
        );
        out_metrics->system_time_nanoseconds = cp_mach_ticks_to_nanoseconds(
            task_info.pti_total_system
        );
        out_metrics->resident_bytes = task_info.pti_resident_size;
        out_metrics->thread_count = task_info.pti_threadnum >= 0
            ? (uint32_t)task_info.pti_threadnum : 0;
        out_metrics->available |= CP_PROCESS_METRIC_CPU |
                                  CP_PROCESS_METRIC_RESIDENT |
                                  CP_PROCESS_METRIC_THREADS;
    }

    /* physical footprint is only available through the rusage ABI. */
    /* V2 contains physical footprint and is present on macOS 13+. */
    struct rusage_info_v2 usage;
    memset(&usage, 0, sizeof(usage));
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t)&usage) == 0) {
        out_metrics->footprint_bytes = usage.ri_phys_footprint;
        out_metrics->available |= CP_PROCESS_METRIC_FOOTPRINT;
    }

    CPProcessStart after;
    if (cp_read_process_start(pid, &after) != 0) {
        return CP_PROCESS_DISAPPEARED;
    }
    if (!cp_same_start_stamp(&after, expected_start_seconds, expected_start_microseconds)) {
        return CP_PROCESS_IDENTITY_CHANGED;
    }
    return CP_PROCESS_OK;
}

static int cp_payload_string_end(const unsigned char *payload,
                                 size_t payload_length,
                                 size_t offset,
                                 size_t *end) {
    if (payload == NULL || end == NULL || offset >= payload_length) {
        return -1;
    }
    const unsigned char *terminator = (const unsigned char *)memchr(
        payload + offset, '\0', payload_length - offset);
    if (terminator == NULL) {
        return -1;
    }
    *end = (size_t)(terminator - payload);
    return 0;
}

static int cp_is_identifier_byte(unsigned char value) {
    return (value >= 'a' && value <= 'z') ||
           (value >= 'A' && value <= 'Z') ||
           (value >= '0' && value <= '9') ||
           value == '_';
}

/* Environment records use the shell's NAME=value form. Rejecting these
 * strings while parsing the declared argv count is intentionally conservative:
 * an application may legally use one as an argument, but it is better to omit
 * its optional command line than to ever display an environment record. */
static int cp_looks_like_environment(const unsigned char *value, size_t length) {
    if (value == NULL || length < 3 ||
        !((value[0] >= 'a' && value[0] <= 'z') ||
          (value[0] >= 'A' && value[0] <= 'Z') || value[0] == '_')) {
        return 0;
    }
    size_t equal_index = 1;
    while (equal_index < length && value[equal_index] != '=') {
        if (!cp_is_identifier_byte(value[equal_index])) {
            return 0;
        }
        equal_index++;
    }
    return equal_index < length;
}

static int cp_is_reasonable_argv0(const unsigned char *candidate,
                                  size_t candidate_length,
                                  const unsigned char *executable,
                                  size_t executable_length) {
    if (candidate == NULL || executable == NULL || candidate_length == 0 ||
        executable_length == 0) {
        return 0;
    }
    if (candidate_length == executable_length &&
        memcmp(candidate, executable, candidate_length) == 0) {
        return 1;
    }

    size_t basename_offset = 0;
    for (size_t index = 0; index < executable_length; index++) {
        if (executable[index] == '/') {
            basename_offset = index + 1;
        }
    }
    size_t basename_length = executable_length - basename_offset;
    if (candidate_length == basename_length &&
        memcmp(candidate, executable + basename_offset, basename_length) == 0) {
        return 1;
    }

    /* Login shells commonly prefix argv[0] with '-'. */
    if (candidate_length == basename_length + 1 && candidate[0] == '-' &&
        memcmp(candidate + 1, executable + basename_offset, basename_length) == 0) {
        return 1;
    }
    return 0;
}

int cp_format_procargs2(const void *raw_payload,
                        size_t payload_length,
                        char *output,
                        size_t output_capacity) {
    if (raw_payload == NULL || payload_length < sizeof(int32_t)) {
        return CP_PROCESS_PARSE_ERROR;
    }

    const unsigned char *payload = (const unsigned char *)raw_payload;
    int32_t argc = 0;
    memcpy(&argc, payload, sizeof(argc));
    if (argc < 0 || argc > 4096) {
        return CP_PROCESS_PARSE_ERROR;
    }

    size_t offset = sizeof(argc);
    size_t executable_end = 0;
    if (cp_payload_string_end(payload, payload_length, offset, &executable_end) != 0) {
        return CP_PROCESS_PARSE_ERROR;
    }
    size_t executable_length = executable_end - (sizeof(argc));
    const unsigned char *executable = payload + sizeof(argc);
    offset = executable_end + 1;

    /* KERN_PROCARGS2 leaves zero padding between exec path and argv. */
    while (offset < payload_length && payload[offset] == '\0') {
        offset++;
    }

    if (argc > 0) {
        size_t first_argument_end = 0;
        if (offset >= payload_length ||
            cp_payload_string_end(payload, payload_length, offset,
                                   &first_argument_end) != 0) {
            return CP_PROCESS_PARSE_ERROR;
        }
        size_t first_argument_length = first_argument_end - offset;
        if (cp_looks_like_environment(payload + offset, first_argument_length) ||
            !cp_is_reasonable_argv0(payload + offset,
                                     first_argument_length,
                                     executable,
                                     executable_length)) {
            /* A non-standard/empty argv[0] makes padding vs environment
             * ambiguous. Omit the optional command line conservatively. */
            return CP_PROCESS_PARSE_ERROR;
        }
    }

    size_t required = 0;
    for (int32_t argument_index = 0; argument_index < argc; argument_index++) {
        size_t argument_end = 0;
        if (offset >= payload_length ||
            cp_payload_string_end(payload, payload_length, offset, &argument_end) != 0) {
            return CP_PROCESS_PARSE_ERROR;
        }
        size_t argument_length = argument_end - offset;
        if (cp_looks_like_environment(payload + offset, argument_length)) {
            return CP_PROCESS_PARSE_ERROR;
        }
        if (argument_index > 0) {
            if (required == SIZE_MAX) {
                return CP_PROCESS_PARSE_ERROR;
            }
            required++;
        }
        if (argument_length > SIZE_MAX - required) {
            return CP_PROCESS_PARSE_ERROR;
        }
        required += argument_length;
        offset = argument_end + 1;
    }

    if (output == NULL || output_capacity == 0) {
        return required > INT32_MAX ? CP_PROCESS_BUFFER_TOO_SMALL : (int)required;
    }
    if (required == SIZE_MAX || required + 1 > output_capacity) {
        return CP_PROCESS_BUFFER_TOO_SMALL;
    }

    offset = executable_end + 1;
    while (offset < payload_length && payload[offset] == '\0') {
        offset++;
    }
    size_t written = 0;
    for (int32_t argument_index = 0; argument_index < argc; argument_index++) {
        size_t argument_end = 0;
        if (cp_payload_string_end(payload, payload_length, offset, &argument_end) != 0) {
            return CP_PROCESS_PARSE_ERROR;
        }
        if (argument_index > 0) {
            output[written++] = ' ';
        }
        size_t argument_length = argument_end - offset;
        memcpy(output + written, payload + offset, argument_length);
        written += argument_length;
        offset = argument_end + 1;
    }
    output[written] = '\0';
    return (int)written;
}

static int cp_read_procargs2(int32_t pid, char *output, size_t output_capacity) {
    if (pid <= 0 || output == NULL || output_capacity == 0) {
        return CP_PROCESS_INVALID_ARGUMENT;
    }
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t payload_length = 0;
    if (sysctl(mib, 3, NULL, &payload_length, NULL, 0) != 0 ||
        payload_length < sizeof(int32_t) || payload_length > (size_t)(4 * 1024 * 1024)) {
        return CP_PROCESS_UNAVAILABLE;
    }

    void *payload = malloc(payload_length);
    if (payload == NULL) {
        return CP_PROCESS_UNAVAILABLE;
    }
    size_t actual_length = payload_length;
    int result = sysctl(mib, 3, payload, &actual_length, NULL, 0);
    if (result != 0) {
        free(payload);
        return CP_PROCESS_UNAVAILABLE;
    }
    int formatted = cp_format_procargs2(payload, actual_length, output, output_capacity);
    free(payload);
    return formatted;
}

static void cp_fill_metadata(const struct proc_bsdinfo *bsd,
                             CPProcessMetadata *metadata) {
    memset(metadata, 0, sizeof(*metadata));
    metadata->pid = (int32_t)bsd->pbi_pid;
    metadata->parent_pid = (int32_t)bsd->pbi_ppid;
    metadata->uid = (uint32_t)bsd->pbi_uid;
    metadata->start_seconds = bsd->pbi_start_tvsec;
    metadata->start_microseconds = bsd->pbi_start_tvusec;
    metadata->status = bsd->pbi_status;
    metadata->flags = bsd->pbi_flags;
    cp_copy_string(metadata->name, sizeof(metadata->name), bsd->pbi_name);
    if (metadata->name[0] == '\0') {
        cp_copy_string(metadata->name, sizeof(metadata->name), bsd->pbi_comm);
    }
    cp_fill_user_name(metadata->uid, metadata->user_name, sizeof(metadata->user_name));
    cp_copy_string(metadata->status_name, sizeof(metadata->status_name),
                   cp_status_name(metadata->status));

    char path[CP_PATH_LENGTH];
    memset(path, 0, sizeof(path));
    if (proc_pidpath((int)metadata->pid, path, (uint32_t)sizeof(path)) > 0) {
        cp_copy_string(metadata->executable_path,
                       sizeof(metadata->executable_path), path);
    }
}

static void cp_fill_metadata_from_kinfo(const struct kinfo_proc *kinfo,
                                        CPProcessMetadata *metadata) {
    memset(metadata, 0, sizeof(*metadata));
    metadata->pid = (int32_t)kinfo->kp_proc.p_pid;
    metadata->parent_pid = (int32_t)kinfo->kp_eproc.e_ppid;
    metadata->uid = (uint32_t)kinfo->kp_eproc.e_ucred.cr_uid;
    if (kinfo->kp_proc.p_starttime.tv_sec >= 0 &&
        kinfo->kp_proc.p_starttime.tv_usec >= 0) {
        metadata->start_seconds = (uint64_t)kinfo->kp_proc.p_starttime.tv_sec;
        metadata->start_microseconds = (uint64_t)kinfo->kp_proc.p_starttime.tv_usec;
    }
    metadata->status = (uint32_t)(unsigned char)kinfo->kp_proc.p_stat;
    metadata->flags = (uint32_t)kinfo->kp_proc.p_flag;
    cp_copy_string(metadata->name, sizeof(metadata->name), kinfo->kp_proc.p_comm);
    cp_fill_user_name(metadata->uid, metadata->user_name, sizeof(metadata->user_name));
    cp_copy_string(metadata->status_name, sizeof(metadata->status_name),
                   cp_status_name(metadata->status));

    char path[CP_PATH_LENGTH];
    memset(path, 0, sizeof(path));
    if (proc_pidpath((int)metadata->pid, path, (uint32_t)sizeof(path)) > 0) {
        cp_copy_string(metadata->executable_path,
                       sizeof(metadata->executable_path), path);
    }
}

int cp_read_process_metadata(int32_t pid,
                             uint64_t expected_start_seconds,
                             uint64_t expected_start_microseconds,
                             int include_command_line,
                             CPProcessMetadata *out_metadata) {
    if (pid <= 0 || out_metadata == NULL) {
        return CP_PROCESS_INVALID_ARGUMENT;
    }
    memset(out_metadata, 0, sizeof(*out_metadata));

    CPProcessStart before;
    if (cp_read_process_start(pid, &before) != 0) {
        return CP_PROCESS_DISAPPEARED;
    }
    if (!cp_same_start_stamp(&before, expected_start_seconds, expected_start_microseconds)) {
        return CP_PROCESS_IDENTITY_CHANGED;
    }
    struct proc_bsdinfo bsd;
    if (cp_read_bsdinfo(pid, &bsd) == 0 &&
        cp_same_start(&bsd, expected_start_seconds, expected_start_microseconds)) {
        cp_fill_metadata(&bsd, out_metadata);
    } else {
        struct kinfo_proc kinfo;
        if (cp_read_kinfo_proc(pid, &kinfo) != 0) {
            return CP_PROCESS_UNAVAILABLE;
        }
        cp_fill_metadata_from_kinfo(&kinfo, out_metadata);
    }

    if (include_command_line) {
        int command_result = cp_read_procargs2(pid,
                                               out_metadata->command_line,
                                               sizeof(out_metadata->command_line));
        if (command_result < 0) {
            /* Metadata remains valid; commandLine is explicitly optional. */
            out_metadata->command_line[0] = '\0';
        }
    }

    CPProcessStart after;
    if (cp_read_process_start(pid, &after) != 0) {
        return CP_PROCESS_DISAPPEARED;
    }
    if (!cp_same_start_stamp(&after, expected_start_seconds, expected_start_microseconds)) {
        return CP_PROCESS_IDENTITY_CHANGED;
    }
    return CP_PROCESS_OK;
}

uint64_t cp_monotonic_time_nanoseconds(void) {
    uint64_t ticks = mach_absolute_time();
    return cp_mach_ticks_to_nanoseconds(ticks);
}
