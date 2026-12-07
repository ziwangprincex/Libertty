// Process facts for the inspector: descendants of a shell, their names and
// working directories, and the TCP ports they listen on. libproc only; no
// privileges needed for the user's own processes.
#include "cpty.h"

#ifdef __APPLE__
#include <arpa/inet.h>
#include <errno.h>
#include <libproc.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include <sys/proc.h>
#include <mach/mach_time.h>
#include <mach/mach_host.h>
#include <mach/mach_init.h>
#include <stdlib.h>

int libertty_proc_descendants(pid_t root, pid_t *out, int cap) {
    int count = 0, next = 0;
    pid_t queue_root = root;
    pid_t children[512];
    for (;;) {
        // proc_listchildpids answers how many pids it wrote, not how many
        // bytes (unlike proc_listpids): read as bytes, fewer than four
        // children would come out as none.
        int n = proc_listchildpids(queue_root, children, sizeof children);
        if (n < 0) n = 0;
        if (n > (int)(sizeof children / sizeof children[0])) n = sizeof children / sizeof children[0];
        for (int i = 0; i < n && count < cap; i++) {
            if (children[i] > 0) out[count++] = children[i];
        }
        if (next >= count) break;
        queue_root = out[next++];
    }
    return count;
}

void libertty_proc_name(pid_t pid, char *out, int cap) {
    if (cap <= 0) return;
    out[0] = 0;
    if (proc_name(pid, out, (uint32_t)cap) <= 0) out[0] = 0;
}

int libertty_proc_argv(pid_t pid, char *out, int cap) {
    if (cap <= 0) return 0;
    out[0] = 0;
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, (int)pid };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size <= sizeof(int)) return 0;
    // The block holds the environment after the arguments and there is no
    // way to ask for less, so a process with a huge environment would have
    // it copied here every poll. Past a megabyte, go without.
    if (size > (1u << 20)) return 0;
    char *buf = malloc(size);
    if (!buf) return 0;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0) { free(buf); return 0; }
    int argc = 0;
    memcpy(&argc, buf, sizeof argc);
    char *p = buf + sizeof argc, *end = buf + size;
    // The layout is: argc, the executable path, NUL padding, then argv[0…].
    // Padding and an empty argv[0] are indistinguishable, so a program
    // whose argv[0] is "" loses one argument here; nothing does that.
    while (p < end && *p) p++;
    while (p < end && !*p) p++;
    int written = 0;
    for (int i = 0; i < argc && p < end; i++) {
        size_t len = strnlen(p, (size_t)(end - p));
        if (i > 0) {  // skip argv[0]: the interpreter, not the program
            if (written > 0 && written < cap - 1) out[written++] = ' ';
            for (size_t k = 0; k < len && written < cap - 1; k++) out[written++] = p[k];
        }
        p += len + 1;
    }
    out[written] = 0;
    free(buf);
    return written;
}

int libertty_proc_argv_list(pid_t pid, char *out, int cap, size_t *used) {
    if (used) *used = 0;
    if (cap <= 0) return 0;
    out[0] = 0;
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, (int)pid };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size <= sizeof(int)) return 0;
    if (size > (1u << 20)) return 0;
    char *buf = malloc(size);
    if (!buf) return 0;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0) { free(buf); return 0; }
    int argc = 0;
    memcpy(&argc, buf, sizeof argc);
    char *p = buf + sizeof argc, *end = buf + size;
    // argc, the executable path, NUL padding, then argv[0…], then the environment.
    while (p < end && *p) p++;
    while (p < end && !*p) p++;
    int count = 0;
    size_t written = 0;
    for (int i = 0; i < argc && p < end; i++) {
        size_t len = strnlen(p, (size_t)(end - p));
        if (count >= cap || written + len + 1 > (size_t)cap) { count = 0; break; }
        memcpy(out + written, p, len);
        written += len;
        out[written++] = 0;
        count++;
        p += len + 1;
    }
    if (count > 0 && used) *used = written;
    free(buf);
    return count;
}

pid_t libertty_proc_parent(pid_t pid) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) return -1;
    return (pid_t)info.pbi_ppid;
}

uid_t libertty_proc_uid(pid_t pid) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) return (uid_t)-1;
    return info.pbi_uid;
}

int libertty_proc_env(pid_t pid, const char *name, char *out, int cap) {
    if (cap <= 0) return -1;
    out[0] = 0;
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, (int)pid };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size <= sizeof(int)) return -1;
    if (size > (1u << 20)) return -1;
    char *buf = malloc(size);
    if (!buf) return -1;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0) { free(buf); return -1; }
    int argc = 0;
    memcpy(&argc, buf, sizeof argc);
    char *p = buf + sizeof argc, *end = buf + size;
    while (p < end && *p) p++;   // the executable path
    while (p < end && !*p) p++;  // padding
    for (int i = 0; i < argc && p < end; i++) p += strnlen(p, (size_t)(end - p)) + 1;
    size_t name_len = strlen(name);
    int found = -1;
    // The environment, up to the empty string that ends it.
    while (p < end && *p) {
        size_t len = strnlen(p, (size_t)(end - p));
        if (len > name_len && strncmp(p, name, name_len) == 0 && p[name_len] == '=') {
            size_t value = len - name_len - 1;
            if (value < (size_t)cap) {
                memcpy(out, p + name_len + 1, value);
                out[value] = 0;
                found = (int)value;
            }
            break;
        }
        p += len + 1;
    }
    free(buf);
    return found;
}

int64_t libertty_proc_tty(pid_t pid) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) return -1;
    return info.e_tdev ? (int64_t)info.e_tdev : -1;
}

void libertty_proc_exe(pid_t pid, char *out, int cap) {
    if (cap <= 0) return;
    out[0] = 0;
    // proc_pidpath refuses a buffer larger than PROC_PIDPATHINFO_MAXSIZE
    // (4096) with EOVERFLOW, whatever the path's length: never ask for more.
    if (cap > 4096) cap = 4096;
    int n = proc_pidpath(pid, out, (uint32_t)cap);
    if (n <= 0 || n >= cap) out[0] = 0;
}

void libertty_proc_cwd(pid_t pid, char *out, int cap) {
    if (cap <= 0) return;
    out[0] = 0;
    struct proc_vnodepathinfo info;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof info) == (int)sizeof info) {
        strlcpy(out, info.pvi_cdir.vip_path, (size_t)cap);
    }
}

int libertty_proc_listening_ports(pid_t pid, uint16_t *out, int cap) {
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (bytes <= 0) return 0;
    struct proc_fdinfo *fds = malloc((size_t)bytes);
    if (!fds) return 0;
    bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, bytes);
    int n = bytes > 0 ? bytes / (int)sizeof(struct proc_fdinfo) : 0, count = 0;
    for (int i = 0; i < n && count < cap; i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo si;
        if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &si, sizeof si) != (int)sizeof si) continue;
        if (si.psi.soi_kind != SOCKINFO_TCP || si.psi.soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) continue;
        uint16_t port = ntohs((uint16_t)si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport);
        int dup = 0;
        for (int j = 0; j < count; j++) if (out[j] == port) dup = 1;
        if (!dup) out[count++] = port;
    }
    free(fds);
    return count;
}

int libertty_proc_listeners(pid_t pid, struct libertty_listener *out, int cap) {
    errno = 0;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    // Nothing to read from a process that has ended; anything else (another
    // user's) is a list we don't get to see.
    if (bytes <= 0) return (errno == 0 || errno == ESRCH) ? 0 : -1;
    struct proc_fdinfo *fds = malloc((size_t)bytes);
    if (!fds) return -1;
    bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, bytes);
    int n = bytes > 0 ? bytes / (int)sizeof(struct proc_fdinfo) : 0, count = 0;
    for (int i = 0; i < n && count < cap; i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo si;
        if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &si, sizeof si) != (int)sizeof si) continue;
        if (si.psi.soi_kind != SOCKINFO_TCP || si.psi.soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) continue;
        struct in_sockinfo *in = &si.psi.soi_proto.pri_tcp.tcpsi_ini;
        struct libertty_listener *l = &out[count];
        memset(l, 0, sizeof *l);
        l->port = ntohs((uint16_t)in->insi_lport);
        const char *text = (in->insi_vflag & INI_IPV6)
            ? inet_ntop(AF_INET6, &in->insi_laddr.ina_6, l->address, sizeof l->address)
            : inet_ntop(AF_INET, &in->insi_laddr.ina_46.i46a_addr4, l->address, sizeof l->address);
        if (!text) l->address[0] = 0;
        count++;
    }
    free(fds);
    return count;
}

int libertty_proc_socket_inodes(pid_t pid, uint64_t *out, int cap) {
    // libproc answers what a socket is directly (libertty_proc_listeners).
    (void)pid; (void)out; (void)cap;
    return -1;
}

int libertty_proc_snapshot(struct libertty_proc *out, int cap) {
    // A count of pids (not bytes, despite the man page), plus room for new ones.
    int listed = proc_listallpids(NULL, 0);
    if (listed <= 0) return 0;
    int room = listed + 64;
    pid_t *pids = malloc(sizeof(pid_t) * (size_t)room);
    if (!pids) return 0;
    int n = proc_listallpids(pids, (int)sizeof(pid_t) * room);
    // Mach time to nanoseconds (Apple silicon counts in 41.67 ns ticks).
    static mach_timebase_info_data_t base;
    if (base.denom == 0) mach_timebase_info(&base);
    int count = 0;
    for (int i = 0; i < n && count < cap; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct libertty_proc *p = &out[count];
        memset(p, 0, sizeof *p);
        struct proc_taskallinfo all;
        if (proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &all, sizeof all) == (int)sizeof all) {
            p->pid = pid;
            p->known = 1;
            p->ppid = (pid_t)all.pbsd.pbi_ppid;
            p->uid = all.pbsd.pbi_uid;
            p->started = (int64_t)all.pbsd.pbi_start_tvsec;
            uint64_t ticks = all.ptinfo.pti_total_user + all.ptinfo.pti_total_system;
            p->cpu_ns = ticks * base.numer / base.denom;
            p->rss = all.ptinfo.pti_resident_size;
            p->threads = all.ptinfo.pti_threadnum;
            switch (all.pbsd.pbi_status) {
            case SRUN: p->state = 'R'; break;
            case SSLEEP: p->state = 'S'; break;
            case SSTOP: p->state = 'T'; break;
            case SZOMB: p->state = 'Z'; break;
            default: p->state = '?';
            }
            strlcpy(p->name, all.pbsd.pbi_name[0] ? all.pbsd.pbi_name : all.pbsd.pbi_comm, sizeof p->name);
        } else {
            // Not ours to look into: its name and parent still show.
            struct proc_bsdshortinfo info;
            if (proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) continue;
            p->pid = pid;
            p->ppid = (pid_t)info.pbsi_ppid;
            p->uid = info.pbsi_uid;
            p->state = '?';
            strlcpy(p->name, info.pbsi_comm, sizeof p->name);
        }
        // The long name when the short one was cut (proc_name has it).
        char longer[2 * MAXCOMLEN + 1];
        if (proc_name(pid, longer, sizeof longer) > 0 && strlen(longer) > strlen(p->name)) strlcpy(p->name, longer, sizeof p->name);
        count++;
    }
    free(pids);
    return count;
}

int libertty_host_cpu(uint64_t *busy, uint64_t *idle) {
    host_cpu_load_info_data_t load;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&load, &count) != KERN_SUCCESS) return 0;
    *busy = (uint64_t)load.cpu_ticks[CPU_STATE_USER] + load.cpu_ticks[CPU_STATE_SYSTEM] + load.cpu_ticks[CPU_STATE_NICE];
    *idle = load.cpu_ticks[CPU_STATE_IDLE];
    return 1;
}

int libertty_proc_started(pid_t pid, int64_t *seconds, int64_t *microseconds) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) return 0;
    *seconds = (int64_t)info.pbi_start_tvsec;
    *microseconds = (int64_t)info.pbi_start_tvusec;
    return 1;
}

pid_t libertty_proc_tty_pgid(pid_t pid) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) return -1;
    return (pid_t)info.e_tpgid;
}

int libertty_proc_running(pid_t pid) {
    if (pid <= 0) return 0;
    // sysctl sees a zombie too (libproc doesn't), and tells it apart.
    struct kinfo_proc kp;
    size_t length = sizeof kp;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)pid };
    if (sysctl(mib, 4, &kp, &length, NULL, 0) != 0) return 1;  // can't tell: say it runs
    return length > 0 && kp.kp_proc.p_stat != SZOMB;
}

#else
// Linux (liberttyd on a remote host): /proc. Only what liberttyd needs is real;
// the inspector's facts belong to the app, which runs on a Mac.
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>

// Every process's parent, from /proc/PID/stat (the field after the name,
// which is in parentheses and may hold spaces or parentheses itself).
static pid_t parent_of(const char *pid_dir) {
    char path[300], buf[512];
    snprintf(path, sizeof path, "/proc/%s/stat", pid_dir);
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = 0;
    char *close = strrchr(buf, ')');
    if (!close) return -1;
    char state;
    int ppid;
    if (sscanf(close + 1, " %c %d", &state, &ppid) != 2) return -1;
    return (pid_t)ppid;
}

int libertty_proc_descendants(pid_t root, pid_t *out, int cap) {
    // One pass over /proc for every (pid, parent), then breadth first from root.
    enum { MAX = 8192 };
    pid_t *pids = malloc(sizeof(pid_t) * MAX), *parents = malloc(sizeof(pid_t) * MAX);
    if (!pids || !parents) { free(pids); free(parents); return 0; }
    int total = 0;
    DIR *proc = opendir("/proc");
    if (proc) {
        struct dirent *e;
        while ((e = readdir(proc)) && total < MAX) {
            if (e->d_name[0] < '0' || e->d_name[0] > '9') continue;
            pid_t parent = parent_of(e->d_name);
            if (parent < 0) continue;
            pids[total] = (pid_t)atoi(e->d_name);
            parents[total] = parent;
            total++;
        }
        closedir(proc);
    }
    int count = 0, next = 0;
    pid_t queue_root = root;
    for (;;) {
        for (int i = 0; i < total && count < cap; i++) {
            if (parents[i] == queue_root && pids[i] > 0) out[count++] = pids[i];
        }
        if (next >= count) break;
        queue_root = out[next++];
    }
    free(pids);
    free(parents);
    return count;
}

void libertty_proc_name(pid_t pid, char *out, int cap) {
    if (cap <= 0) return;
    out[0] = 0;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/comm", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return;
    if (fgets(out, cap, f)) out[strcspn(out, "\n")] = 0;
    fclose(f);
}

int libertty_proc_argv(pid_t pid, char *out, int cap) {
    if (cap <= 0) return 0;
    out[0] = 0;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/cmdline", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    size_t n = fread(out, 1, (size_t)cap - 1, f);
    fclose(f);
    out[n] = 0;
    // NUL-separated; drop argv[0] and join what's left with spaces.
    size_t start = 0;
    while (start < n && out[start]) start++;
    while (start < n && !out[start]) start++;
    int written = 0;
    for (size_t i = start; i < n; i++) {
        out[written++] = out[i] ? out[i] : ' ';
    }
    while (written > 0 && out[written - 1] == ' ') written--;
    out[written] = 0;
    return written;
}

int libertty_proc_argv_list(pid_t pid, char *out, int cap, size_t *used) {
    if (used) *used = 0;
    if (cap <= 0) return 0;
    out[0] = 0;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/cmdline", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    size_t n = fread(out, 1, (size_t)cap, f);
    fclose(f);
    // NUL-separated; the kernel ends the list with a NUL too, but a process
    // may rewrite its arguments, so nothing is assumed about the last byte:
    // every argument must end with one, and all must fit.
    int count = 0;
    size_t start = 0;
    for (size_t i = 0; i < n; i++) {
        if (out[i]) continue;
        if (count >= cap) return 0;
        count++;
        start = i + 1;
    }
    if (start != n) return 0;  // cut short
    if (used) *used = n;
    return count;
}

pid_t libertty_proc_parent(pid_t pid) {
    char path[64];
    snprintf(path, sizeof path, "/proc/%d", (int)pid);
    return parent_of(path + 5);
}

uid_t libertty_proc_uid(pid_t pid) {
    char path[64], line[256];
    snprintf(path, sizeof path, "/proc/%d/status", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return (uid_t)-1;
    uid_t uid = (uid_t)-1;
    while (fgets(line, sizeof line, f)) {
        if (strncmp(line, "Uid:", 4) == 0) {
            uid = (uid_t)strtoul(line + 4, NULL, 10);
            break;
        }
    }
    fclose(f);
    return uid;
}

int libertty_proc_env(pid_t pid, const char *name, char *out, int cap) {
    if (cap <= 0) return -1;
    out[0] = 0;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/environ", (int)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    size_t name_len = strlen(name), total = 0;
    char *buf = NULL;
    for (;;) {
        if (total >= (1u << 20)) { free(buf); close(fd); return -1; }
        char *grown = realloc(buf, total + 4096);
        if (!grown) { free(buf); close(fd); return -1; }
        buf = grown;
        ssize_t n = read(fd, buf + total, 4096);
        if (n < 0) { free(buf); close(fd); return -1; }
        if (n == 0) break;
        total += (size_t)n;
    }
    close(fd);
    int found = -1;
    for (size_t i = 0; i < total; ) {
        size_t len = strnlen(buf + i, total - i);
        if (len > name_len && strncmp(buf + i, name, name_len) == 0 && buf[i + name_len] == '=') {
            size_t value = len - name_len - 1;
            if (value < (size_t)cap) {
                memcpy(out, buf + i + name_len + 1, value);
                out[value] = 0;
                found = (int)value;
            }
            break;
        }
        i += len + 1;
    }
    free(buf);
    return found;
}

int64_t libertty_proc_tty(pid_t pid) {
    // /proc/PID/stat: pid (comm) state ppid pgrp session tty_nr ...
    char path[64], buf[1024];
    snprintf(path, sizeof path, "/proc/%d/stat", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = 0;
    char *p = strrchr(buf, ')');  // comm may hold spaces and parentheses
    if (!p) return -1;
    char state;
    int ppid, pgrp, session, tty;
    if (sscanf(p + 2, " %c %d %d %d %d", &state, &ppid, &pgrp, &session, &tty) != 5) return -1;
    return tty ? (int64_t)tty : -1;
}

void libertty_proc_exe(pid_t pid, char *out, int cap) {
    if (cap <= 0) return;
    out[0] = 0;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/exe", (int)pid);
    ssize_t n = readlink(path, out, (size_t)cap - 1);
    if (n <= 0) { out[0] = 0; return; }
    out[n] = 0;
}

void libertty_proc_cwd(pid_t pid, char *out, int cap) {
    if (cap <= 0) return;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/cwd", (int)pid);
    ssize_t n = readlink(path, out, (size_t)cap - 1);
    out[n > 0 ? n : 0] = 0;
}

int libertty_proc_listening_ports(pid_t pid, uint16_t *out, int cap) {
    // Only the inspector on a Mac asks this one; liberttyd here reads what
    // its sessions listen on through libertty_proc_socket_inodes.
    (void)pid; (void)out; (void)cap;
    return 0;
}

int libertty_proc_listeners(pid_t pid, struct libertty_listener *out, int cap) {
    // A descriptor says only that it's a socket; /proc/net/tcp's rows say
    // which of them listen (PortScan reads them).
    (void)pid; (void)out; (void)cap;
    return -1;
}

int libertty_proc_socket_inodes(pid_t pid, uint64_t *out, int cap) {
    char dir[64];
    snprintf(dir, sizeof dir, "/proc/%d/fd", (int)pid);
    DIR *fds = opendir(dir);
    // A process that has ended has nothing to tell; one we may not look
    // into (another user's) leaves what it listens on unknown.
    if (!fds) return errno == ENOENT ? 0 : -1;
    int count = 0;
    struct dirent *e;
    while ((e = readdir(fds)) && count < cap) {
        if (e->d_name[0] < '0' || e->d_name[0] > '9') continue;
        char path[320], target[128];
        snprintf(path, sizeof path, "%s/%s", dir, e->d_name);
        ssize_t n = readlink(path, target, sizeof target - 1);
        if (n <= 0) continue;
        target[n] = 0;
        unsigned long long inode = 0;
        if (sscanf(target, "socket:[%llu]", &inode) == 1 && inode > 0) out[count++] = (uint64_t)inode;
    }
    closedir(fds);
    return count;
}

int libertty_proc_snapshot(struct libertty_proc *out, int cap) {
    (void)out; (void)cap;
    return 0;
}

pid_t libertty_proc_tty_pgid(pid_t pid) {
    // /proc/PID/stat: pid (comm) state ppid pgrp session tty_nr tpgid ...
    char path[64], buf[1024];
    snprintf(path, sizeof path, "/proc/%d/stat", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = 0;
    char *p = strrchr(buf, ')');  // comm may hold spaces and parentheses
    if (!p) return -1;
    char state;
    int ppid, pgrp, session, tty, tpgid;
    if (sscanf(p + 1, " %c %d %d %d %d %d", &state, &ppid, &pgrp, &session, &tty, &tpgid) != 6) return -1;
    return (pid_t)tpgid;
}

int libertty_proc_running(pid_t pid) {
    if (pid <= 0) return 0;
    char path[64], buf[1024];
    snprintf(path, sizeof path, "/proc/%d/stat", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) {
        // Gone, where /proc has the processes. With no /proc to ask (or none
        // we may read), whether the pid is taken says: a guardian that took
        // a live liberttyd for gone would start another beside it.
        if (errno == ENOENT && access("/proc/self/stat", R_OK) == 0) return 0;
        return kill(pid, 0) == 0 || errno != ESRCH;
    }
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = 0;
    char *p = strrchr(buf, ')');  // comm may hold spaces and parentheses
    if (!p || p[1] != ' ') return 1;
    return p[2] != 'Z' && p[2] != 'X';  // a zombie, or dead
}
int libertty_host_cpu(uint64_t *busy, uint64_t *idle) { (void)busy; (void)idle; return 0; }
int libertty_proc_started(pid_t pid, int64_t *seconds, int64_t *microseconds) {
    (void)pid; (void)seconds; (void)microseconds;
    return 0;
}
#endif
