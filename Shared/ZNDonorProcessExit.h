#ifndef ZN_DONOR_PROCESS_EXIT_H
#define ZN_DONOR_PROCESS_EXIT_H

#include <errno.h>
#include <signal.h>
#include <sys/types.h>
#include <unistd.h>

/*
 * Exact-process exit proof for a Guest PID. Signal 0 delivers nothing; only
 * ESRCH (no process has this PID) proves the Guest, and so its mappings, are
 * gone. Success, EPERM, a zombie or a reused PID all count as "still alive",
 * so the region stays quarantined.
 */
static inline int ZNDonorGuestProcessHasExited(int pid) {
    if (pid <= 0) return 0;
    errno = 0;
    return kill((pid_t)pid, 0) == -1 && errno == ESRCH;
}

#endif
