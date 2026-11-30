#ifndef CPROCESSPROBE_H
#define CPROCESSPROBE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The process identity and inexpensive BSD metadata returned by the process list.
/// The start time is split to keep conversion free of signed overflow in C callers.
#define CP_PROCESS_NAME_LENGTH 128
#define CP_USER_NAME_LENGTH 256
#define CP_PATH_LENGTH 4096
#define CP_STATUS_LENGTH 32
#define CP_COMMAND_LENGTH 4096

typedef struct {
    int32_t pid;
    int32_t parent_pid;
    uint32_t uid;
    uint64_t start_seconds;
    uint64_t start_microseconds;
    uint32_t status;
    uint32_t flags;
    char name[CP_PROCESS_NAME_LENGTH];
    char user_name[CP_USER_NAME_LENGTH];
    char executable_path[CP_PATH_LENGTH];
    char status_name[CP_STATUS_LENGTH];
} CPProcessListing;

enum {
    CP_PROCESS_METRIC_CPU = 1u << 0,
    CP_PROCESS_METRIC_FOOTPRINT = 1u << 1,
    CP_PROCESS_METRIC_RESIDENT = 1u << 2,
    CP_PROCESS_METRIC_THREADS = 1u << 3
};

typedef struct {
    uint64_t user_time_nanoseconds;
    uint64_t system_time_nanoseconds;
    uint64_t footprint_bytes;
    uint64_t resident_bytes;
    uint32_t thread_count;
    uint32_t available;
} CPProcessMetrics;

typedef struct {
    int32_t pid;
    int32_t parent_pid;
    uint32_t uid;
    uint64_t start_seconds;
    uint64_t start_microseconds;
    uint32_t status;
    uint32_t flags;
    char name[CP_PROCESS_NAME_LENGTH];
    char user_name[CP_USER_NAME_LENGTH];
    char executable_path[CP_PATH_LENGTH];
    char status_name[CP_STATUS_LENGTH];
    char command_line[CP_COMMAND_LENGTH];
} CPProcessMetadata;

enum {
    CP_PROCESS_OK = 0,
    CP_PROCESS_INVALID_ARGUMENT = -1,
    CP_PROCESS_DISAPPEARED = -2,
    CP_PROCESS_IDENTITY_CHANGED = -3,
    CP_PROCESS_UNAVAILABLE = -4,
    CP_PROCESS_BUFFER_TOO_SMALL = -5,
    CP_PROCESS_PARSE_ERROR = -6
};

/// Return the number of entries written, or a negative CP_PROCESS_* status.
/// Passing NULL/zero capacity still performs the enumeration and returns the
/// number of entries that would be written.
int32_t cp_list_processes(CPProcessListing *buffer, int32_t capacity);

/// Read metrics while checking that the process start identity is unchanged
/// before and after all metric reads.
int cp_read_process_metrics(int32_t pid,
                            uint64_t expected_start_seconds,
                            uint64_t expected_start_microseconds,
                            CPProcessMetrics *out_metrics);

/// Read metadata and, optionally, the argument vector. The command line is
/// formed only from argc argv entries in KERN_PROCARGS2; environment strings
/// are never copied.
int cp_read_process_metadata(int32_t pid,
                             uint64_t expected_start_seconds,
                             uint64_t expected_start_microseconds,
                             int include_command_line,
                             CPProcessMetadata *out_metadata);

/// Parse a KERN_PROCARGS2 payload. The return value is the output length not
/// including the terminating NUL. Negative values are CP_PROCESS_* statuses.
/// A zero-capacity output query returns the required length on valid input.
int cp_format_procargs2(const void *payload,
                        size_t payload_length,
                        char *output,
                        size_t output_capacity);

/// Monotonic nanoseconds, useful to callers that need a single clock domain.
uint64_t cp_monotonic_time_nanoseconds(void);

#ifdef __cplusplus
}
#endif

#endif /* CPROCESSPROBE_H */
