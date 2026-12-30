// A session's process and terminal, and the clipboard.
#import "notch.h"
#import <libproc.h>

void notch_copy(const char *text) {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:@(text) forType:NSPasteboardTypeString];
}

/// Asks a Claude Code process to finish. Does nothing unless `pid` is still this user's Claude Code
/// on the terminal the session had, since process numbers are used again. 1 when asked.
int32_t notch_end(int32_t pid, const char *tty) {
    struct proc_bsdinfo p;
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (pid <= 1 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &p, sizeof p) != sizeof p || p.pbi_uid != getuid()) return 0;
    char *on = p.e_tdev ? devname((dev_t)p.e_tdev, S_IFCHR) : NULL;
    if (!on || strcmp(on, tty) != 0 || proc_pidpath(pid, path, sizeof path) <= 0 || !strcasestr(path, "claude")) return 0;
    return kill(pid, SIGTERM) == 0;
}

/// The nearest ancestor with a terminal; its name, such as "ttys003", goes to `out`. 0 when none.
int32_t notch_terminal(uint8_t *out, size_t n) {
    pid_t pid = getpid();
    for (int i = 0; i < 12 && pid > 1; i++) {
        struct proc_bsdinfo p;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &p, sizeof p) != sizeof p) return 0;
        if (p.e_tdev != 0 && p.e_tdev != (uint32_t)NODEV) {
            char *name = devname((dev_t)p.e_tdev, S_IFCHR);
            if (name && strncmp(name, "tty", 3) == 0) { strlcpy((char *)out, name, n); return pid; }
        }
        pid = (pid_t)p.pbi_ppid;
    }
    return 0;
}
