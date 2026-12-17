#import "MemoryUtils.h"

#include <mach/mach.h>
#include <mach/vm_map.h>
#include <mach/vm_region.h>
#include <mach/vm_prot.h>
#include <mach-o/loader.h>
#include <mach-o/fat.h>
#include <os/log.h>
#include <atomic>
#include <ctype.h>
#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// Private libproc API (not in the public SDK headers). Available on iOS since
// iOS 2.0 and used here to identify the game by its .app bundle path.
extern "C" int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

static std::atomic<uint64_t> gTargetGeneration(0);
static pid_t gTargetPid = -1;
static uint64_t gUnityFrameworkBase = 0;
static time_t gLastTargetGoneLog = 0;
static time_t gLastAttachFailLog = 0;
static time_t gLastImageMissLog = 0;
static std::atomic<int> gProcScanCount(0);
static std::atomic<int> gProcScanErrno(0);
static char gRunningAppsText[160] = {0};
static pid_t gLastLoggedGamePid = -1;

enum ESPTargetStatus {
    ESPTargetWaitingForGame = 0,
    ESPTargetAttachFailed = 1,
    ESPTargetScanningImage = 2,
    ESPTargetImageReady = 3,
};
static std::atomic<int> gTargetStatus(ESPTargetWaitingForGame);
static std::atomic<int> gLastAttachKr(0);
static std::atomic<int> gAttachedPid(0);

void ESPGetTargetStatusText(char *buffer, size_t size)
{
    if (buffer == NULL || size == 0) return;
    buffer[0] = '\0';

    int status = gTargetStatus.load();
    switch (status) {
        case ESPTargetWaitingForGame: {
            int scanErr = gProcScanErrno.load();
            int scanCount = gProcScanCount.load();
            if (scanErr != 0) {
                snprintf(buffer, size, "HUD active\nWaiting for Free Fire...\n(proc scan failed: errno=%d)", scanErr);
            } else if (gRunningAppsText[0] != '\0') {
                snprintf(buffer, size, "HUD active\nWaiting for Free Fire...\nRunning apps: %.110s\n(scanned %d processes)",
                         gRunningAppsText, scanCount);
            } else {
                snprintf(buffer, size, "HUD active\nWaiting for Free Fire...\n(scanned %d processes)", scanCount);
            }
            break;
        }
        case ESPTargetAttachFailed:
            snprintf(buffer, size, "HUD active\ntask_for_pid(%d) failed (kr=%d).\nTrollStore install required.",
                     gAttachedPid.load(), gLastAttachKr.load());
            break;
        case ESPTargetScanningImage:
            snprintf(buffer, size, "HUD attached (pid %d)\nScanning UnityFramework...",
                     gAttachedPid.load());
            break;
        case ESPTargetImageReady:
            snprintf(buffer, size, "HUD attached (pid %d)\nUnityFramework found; waiting for match...",
                     gAttachedPid.load());
            break;
        default:
            snprintf(buffer, size, "HUD active");
            break;
    }
}

static void ESPLog(const char *fmt, ...)
{
    char buffer[512];
    va_list args;
    va_start(args, fmt);
    vsnprintf(buffer, sizeof(buffer), fmt, args);
    va_end(args);
    os_log(OS_LOG_DEFAULT, "%{public}s", buffer);
}

static bool ESPReadMachHeader64(uint64_t base, struct mach_header_64 *outHeader)
{
    if (base == 0 || outHeader == NULL) return false;
    if (!ESPReadRaw(base, outHeader, sizeof(*outHeader))) return false;
    if (outHeader->magic != MH_MAGIC_64) return false;
    if (outHeader->cputype != CPU_TYPE_ARM64) return false;
    if (outHeader->ncmds == 0 || outHeader->ncmds > 20000) return false;
    if (outHeader->sizeofcmds < sizeof(struct load_command) || outHeader->sizeofcmds > (4 * 1024 * 1024)) return false;
    return true;
}

struct ESPMachImageInfo {
    uint64_t base;
    uint64_t textVMAddr;
    uint64_t textVMSize;
    uint32_t filetype;
    char id[256];
};

static bool ESPReadImageInfo(uint64_t base, struct ESPMachImageInfo *info)
{
    if (info == NULL) return false;
    memset(info, 0, sizeof(*info));
    info->base = base;

    struct mach_header_64 header;
    if (!ESPReadMachHeader64(base, &header)) return false;
    info->filetype = header.filetype;

    uint64_t cmdAddr = base + sizeof(struct mach_header_64);
    uint64_t cmdEnd = cmdAddr + header.sizeofcmds;
    for (uint32_t i = 0; i < header.ncmds && cmdAddr + sizeof(struct load_command) <= cmdEnd; i++) {
        struct load_command lc;
        if (!ESPReadRaw(cmdAddr, &lc, sizeof(lc))) break;
        if (lc.cmdsize < sizeof(struct load_command) || lc.cmdsize > (1024 * 1024)) break;
        if (cmdAddr + lc.cmdsize > cmdEnd + 0x1000) break;

        if (lc.cmd == LC_SEGMENT_64 && lc.cmdsize >= sizeof(struct segment_command_64)) {
            struct segment_command_64 seg;
            if (ESPReadRaw(cmdAddr, &seg, sizeof(seg))) {
                if (strncmp(seg.segname, "__TEXT", sizeof(seg.segname)) == 0) {
                    info->textVMAddr = seg.vmaddr;
                    info->textVMSize = seg.vmsize;
                }
            }
        } else if (lc.cmd == LC_ID_DYLIB && lc.cmdsize >= sizeof(struct dylib_command) && info->id[0] == 0) {
            uint8_t cmdBuf[1024];
            size_t toRead = lc.cmdsize < sizeof(cmdBuf) ? (size_t)lc.cmdsize : sizeof(cmdBuf);
            if (toRead >= sizeof(struct dylib_command) && ESPReadRaw(cmdAddr, cmdBuf, toRead)) {
                struct dylib_command *dc = (struct dylib_command *)cmdBuf;
                uint32_t nameOffset = dc->dylib.name.offset;
                if (nameOffset < toRead) {
                    const char *name = (const char *)cmdBuf + nameOffset;
                    size_t maxLen = toRead - nameOffset;
                    size_t n = 0;
                    while (n + 1 < sizeof(info->id) && n < maxLen && name[n] != '\0') {
                        info->id[n] = name[n];
                        n++;
                    }
                    info->id[n] = '\0';
                }
            }
        }

        cmdAddr += lc.cmdsize;
    }

    return info->textVMSize != 0;
}

static bool ESPNextRegion(uint64_t *cursor, uint64_t *outAddr, uint64_t *outSize, vm_prot_t *outProtection)
{
    if (cursor == NULL || outAddr == NULL || outSize == NULL || outProtection == NULL) return false;

    mach_port_t task = get_task;
    if (task == MACH_PORT_NULL) return false;
    mach_vm_address_t address = (mach_vm_address_t)(*cursor);
    mach_vm_size_t size = 0;
    uint32_t depth = 0;
    struct vm_region_submap_info_64 info;
    memset(&info, 0, sizeof(info));
    mach_msg_type_number_t infoCount = VM_REGION_SUBMAP_INFO_COUNT_64;
    kern_return_t kr = mach_vm_region_recurse(task, &address, &size, &depth,
                                              (vm_region_recurse_info_t)&info, &infoCount);
    if (kr != KERN_SUCCESS || size == 0) return false;
    if (address + size <= address) return false;

    *outAddr = (uint64_t)address;
    *outSize = (uint64_t)size;
    *outProtection = info.protection;
    *cursor = (uint64_t)(address + size);
    return true;
}

static uint64_t ESPFindUnityFrameworkImage(void)
{
    uint64_t cursor = 0;
    uint64_t bestBase = 0;
    uint64_t bestSize = 0;
    uint32_t bestType = 0;
    char bestName[256] = {0};

    for (int i = 0; i < 200000; i++) {
        uint64_t addr = 0;
        uint64_t size = 0;
        vm_prot_t protection = 0;
        if (!ESPNextRegion(&cursor, &addr, &size, &protection)) break;
        if (!(protection & VM_PROT_READ)) continue;

        uint32_t magic = 0;
        if (!ESPReadRaw(addr, &magic, sizeof(magic)) || magic != MH_MAGIC_64) continue;

        struct ESPMachImageInfo info;
        if (!ESPReadImageInfo(addr, &info)) continue;
        if (info.filetype != MH_DYLIB && info.filetype != MH_BUNDLE) continue;

        if (strstr(info.id, "UnityFramework") != NULL) {
            ESPLog("[Flork] UnityFramework image base=0x%llx text=0x%llx id=%s",
                   (unsigned long long)info.base,
                   (unsigned long long)info.textVMSize,
                   info.id[0] ? info.id : "(unnamed)");
            return info.base;
        }

        if (info.textVMSize > bestSize) {
            bestSize = info.textVMSize;
            bestBase = info.base;
            bestType = info.filetype;
            strncpy(bestName, info.id, sizeof(bestName) - 1);
            bestName[sizeof(bestName) - 1] = '\0';
        }
    }

    // LC_ID_DYLIB can be stripped by some packers. The UnityFramework image is
    // by far the largest application-owned Mach-O in Free Fire, so use it as a
    // fallback only when its __TEXT is at least 20 MB.
    if (bestBase != 0 && bestSize >= (20 * 1024 * 1024)) {
        ESPLog("[Flork] UnityFramework name missing; using largest image base=0x%llx text=0x%llx type=%u id=%s",
               (unsigned long long)bestBase,
               (unsigned long long)bestSize,
               bestType,
               bestName[0] ? bestName : "(unnamed)");
        return bestBase;
    }

    time_t now = time(NULL);
    if (now - gLastImageMissLog >= 10) {
        gLastImageMissLog = now;
        ESPLog("[Flork] UnityFramework image not found yet");
    }
    return 0;
}

static void ESPLowerCopy(const char *src, char *dst, size_t dstSize)
{
    if (dst == NULL || dstSize == 0) return;
    size_t i = 0;
    if (src != NULL) {
        for (; src[i] != '\0' && i + 1 < dstSize; i++) {
            dst[i] = (char)tolower((unsigned char)src[i]);
        }
    }
    dst[i] = '\0';
}

static bool ESPGameNameMatch(const char *text, const char *wantedLower)
{
    if (text == NULL || text[0] == '\0') return false;
    char lower[1024];
    ESPLowerCopy(text, lower, sizeof(lower));
    if (wantedLower != NULL && wantedLower[0] != '\0' && strstr(lower, wantedLower) != NULL) return true;
    if (strstr(lower, "freefire") != NULL) return true;
    if (strstr(lower, "free fire") != NULL) return true;
    if (strstr(lower, "garena") != NULL && strstr(lower, "fire") != NULL) return true;
    return false;
}

static void ESPAppendRunningApp(char *list, size_t listSize, size_t *listLen, const char *path)
{
    if (list == NULL || listLen == NULL || path == NULL) return;
    const char *appDot = strstr(path, ".app/");
    if (appDot == NULL) return;

    const char *start = appDot;
    while (start > path && *(start - 1) != '/') start--;
    size_t nameLen = (size_t)(appDot - start);
    if (nameLen == 0 || nameLen > 24) return;

    char name[32] = {0};
    memcpy(name, start, nameLen);
    name[nameLen] = '\0';
    if (strstr(list, name) != NULL) return;

    size_t currentLen = *listLen;
    size_t needed = nameLen + (currentLen > 0 ? 1 : 0);
    if (currentLen + needed + 1 >= listSize) return;
    if (currentLen > 0) list[currentLen++] = ',';
    memcpy(list + currentLen, name, nameLen);
    currentLen += nameLen;
    list[currentLen] = '\0';
    *listLen = currentLen;
}

pid_t GetGameProcesspid(char* GameProcessName) {
    char wantedLower[64] = {0};
    if (GameProcessName != NULL) {
        ESPLowerCopy(GameProcessName, wantedLower, sizeof(wantedLower));
    }

    size_t length = 0;
    static const int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    errno = 0;
    int err = sysctl((int *)name, (sizeof(name) / sizeof(*name)) - 1, NULL, &length, NULL, 0);
    if (err != 0) {
        gProcScanErrno.store(errno);
        gProcScanCount.store(0);
        return -1;
    }

    struct kinfo_proc *procBuffer = (struct kinfo_proc *)malloc(length);
    if (procBuffer == NULL) {
        gProcScanErrno.store(ENOMEM);
        return -1;
    }

    errno = 0;
    err = sysctl((int *)name, (sizeof(name) / sizeof(*name)) - 1, procBuffer, &length, NULL, 0);
    if (err != 0) {
        gProcScanErrno.store(errno);
        gProcScanCount.store(0);
        free(procBuffer);
        return -1;
    }
    gProcScanErrno.store(0);

    int count = (int)length / sizeof(struct kinfo_proc);
    gProcScanCount.store(count);

    pid_t commPid = -1;
    pid_t pathPid = -1;
    char matchedComm[32] = {0};
    char matchedPath[256] = {0};
    char runningApps[160] = {0};
    size_t runningAppsLen = 0;
    pid_t selfPid = getpid();

    for (int i = 0; i < count; ++i) {
        const char *procname = procBuffer[i].kp_proc.p_comm;
        pid_t pid = procBuffer[i].kp_proc.p_pid;
        if (pid <= 0 || pid == selfPid) continue;

        char path[4096] = {0};
        int pathLen = proc_pidpath(pid, path, sizeof(path) - 1);
        bool isAppContainer = (pathLen > 0 && strstr(path, "/Bundle/Application/") != NULL);
        if (isAppContainer) {
            ESPAppendRunningApp(runningApps, sizeof(runningApps), &runningAppsLen, path);
        }

        bool commMatch = ESPGameNameMatch(procname, wantedLower);
        bool pathMatch = isAppContainer && ESPGameNameMatch(path, wantedLower);

        if (commMatch && commPid < 0) {
            commPid = pid;
            strncpy(matchedComm, procname, sizeof(matchedComm) - 1);
            strncpy(matchedPath, path, sizeof(matchedPath) - 1);
        } else if (pathMatch && pathPid < 0) {
            pathPid = pid;
            if (matchedComm[0] == '\0') strncpy(matchedComm, procname, sizeof(matchedComm) - 1);
            if (matchedPath[0] == '\0') strncpy(matchedPath, path, sizeof(matchedPath) - 1);
        }
    }

    free(procBuffer);
    strncpy(gRunningAppsText, runningApps, sizeof(gRunningAppsText) - 1);
    gRunningAppsText[sizeof(gRunningAppsText) - 1] = '\0';

    pid_t found = commPid > 0 ? commPid : pathPid;
    if (found > 0) {
        if (found != gLastLoggedGamePid) {
            gLastLoggedGamePid = found;
            ESPLog("[Flork] game process matched pid=%d comm=%s path=%s",
                   found, matchedComm[0] ? matchedComm : "?",
                   matchedPath[0] ? matchedPath : "?");
        }
        return found;
    }

    static time_t lastNotFoundLog = 0;
    time_t now = time(NULL);
    if (now - lastNotFoundLog >= 10) {
        lastNotFoundLog = now;
        ESPLog("[Flork] game process not found among %d processes; apps=%s",
               count, runningApps[0] ? runningApps : "(none)");
    }
    return -1;
}

bool ESPEnsureTargetTask(const char *GameProcessName) {
    if (GameProcessName == NULL) return false;

    pid_t pid = GetGameProcesspid((char *)GameProcessName);
    if (pid <= 0) {
        gTargetStatus.store(ESPTargetWaitingForGame);
        if (gTargetPid != -1 || get_task != MACH_PORT_NULL) {
            if (get_task != MACH_PORT_NULL) {
                mach_port_deallocate(mach_task_self(), get_task);
                get_task = MACH_PORT_NULL;
            }
            gTargetPid = -1;
            gUnityFrameworkBase = 0;
            gTargetGeneration.fetch_add(1);
            time_t now = time(NULL);
            if (now - gLastTargetGoneLog >= 10) {
                gLastTargetGoneLog = now;
                ESPLog("[Flork] target process not running; waiting");
            }
        }
        return false;
    }

    if (pid == gTargetPid && get_task != MACH_PORT_NULL) return true;

    if (get_task != MACH_PORT_NULL) {
        mach_port_deallocate(mach_task_self(), get_task);
        get_task = MACH_PORT_NULL;
    }

    mach_port_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS || task == MACH_PORT_NULL) {
        gLastAttachKr.store((int)kr);
        gAttachedPid.store((int)pid);
        gTargetStatus.store(ESPTargetAttachFailed);
        time_t now = time(NULL);
        if (now - gLastAttachFailLog >= 10) {
            gLastAttachFailLog = now;
            ESPLog("[Flork] task_for_pid(%d) failed kr=%d", pid, (int)kr);
        }
        gTargetPid = -1;
        return false;
    }

    get_task = task;
    gTargetPid = pid;
    gLastAttachKr.store(0);
    gAttachedPid.store((int)pid);
    gTargetStatus.store(ESPTargetScanningImage);
    gUnityFrameworkBase = 0;
    gTargetGeneration.fetch_add(1);
    ESPLog("[Flork] attached to game pid=%d", pid);
    return true;
}

uint64_t ESPGetTargetGeneration(void) {
    return gTargetGeneration.load();
}

bool ESPReadRaw(uint64_t addr, void *buffer, size_t len) {
    mach_port_t task = get_task;
    if (task == MACH_PORT_NULL || buffer == NULL || len == 0) return false;
    vm_size_t size = 0;
    kern_return_t error = vm_read_overwrite(task, (vm_address_t)addr, (vm_size_t)len,
                                            (vm_address_t)buffer, &size);
    return error == KERN_SUCCESS && size == len;
}

bool _read(long addr, void *buffer, int len)
{
    if (len <= 0 || !isVaildPtr(addr)) return false;
    return ESPReadRaw((uint64_t)addr, buffer, (size_t)len);
}

vm_map_offset_t GetGameModule_Base(char* GameProcessName) {
    if (!ESPEnsureTargetTask(GameProcessName)) return 0;
    if (gUnityFrameworkBase != 0) return (vm_map_offset_t)gUnityFrameworkBase;

    uint64_t base = ESPFindUnityFrameworkImage();
    if (base != 0) {
        gUnityFrameworkBase = base;
        gTargetStatus.store(ESPTargetImageReady);
    }
    return (vm_map_offset_t)gUnityFrameworkBase;
}

size_t ESPGetImageDataRanges(uint64_t imageBase, uint64_t *outAddrs, uint64_t *outSizes, size_t maxRanges) {
    if (imageBase == 0 || outAddrs == NULL || outSizes == NULL || maxRanges == 0) return 0;

    struct ESPMachImageInfo info;
    if (!ESPReadImageInfo(imageBase, &info)) return 0;

    struct mach_header_64 header;
    if (!ESPReadMachHeader64(imageBase, &header)) return 0;

    struct {
        uint64_t addr;
        uint64_t size;
        int priority;
    } segments[64];
    size_t segmentCount = 0;

    int64_t slide = (int64_t)imageBase - (int64_t)info.textVMAddr;
    uint64_t cmdAddr = imageBase + sizeof(struct mach_header_64);
    uint64_t cmdEnd = cmdAddr + header.sizeofcmds;

    for (uint32_t i = 0; i < header.ncmds && cmdAddr + sizeof(struct load_command) <= cmdEnd; i++) {
        struct load_command lc;
        if (!ESPReadRaw(cmdAddr, &lc, sizeof(lc))) break;
        if (lc.cmdsize < sizeof(struct load_command) || lc.cmdsize > (1024 * 1024)) break;
        if (cmdAddr + lc.cmdsize > cmdEnd + 0x1000) break;

        if (lc.cmd == LC_SEGMENT_64 && lc.cmdsize >= sizeof(struct segment_command_64)) {
            struct segment_command_64 seg;
            if (ESPReadRaw(cmdAddr, &seg, sizeof(seg))) {
                bool skip = strncmp(seg.segname, "__TEXT", 6) == 0 ||
                            strncmp(seg.segname, "__LINKEDIT", 10) == 0 ||
                            strncmp(seg.segname, "__PAGEZERO", 10) == 0;
                bool readable = ((seg.initprot | seg.maxprot) & VM_PROT_READ) != 0;
                bool isDataSegment = strncmp(seg.segname, "__DATA", 6) == 0;
                bool isMainDataSegment = strncmp(seg.segname, "__DATA", sizeof("__DATA")) == 0;
                bool writable = (seg.initprot & VM_PROT_WRITE) != 0;
                // IL2CPP TypeInfo globals are mutable pointers and therefore live
                // in __DATA*/writable segments. Skip read-only const segments to
                // keep the scan fast and focused.
                if (!skip && readable && (isDataSegment || writable) &&
                    seg.vmsize != 0 && seg.vmsize <= (1024ULL * 1024 * 1024) &&
                    segmentCount < 64) {
                    uint64_t runtimeAddr = (uint64_t)((int64_t)seg.vmaddr + slide);
                    if (runtimeAddr != 0 && runtimeAddr + seg.vmsize > runtimeAddr) {
                        int priority = isMainDataSegment ? 0 : (isDataSegment ? 1 : 2);
                        segments[segmentCount].addr = runtimeAddr;
                        segments[segmentCount].size = (uint64_t)seg.vmsize;
                        segments[segmentCount].priority = priority;
                        segmentCount++;
                    }
                }
            }
        }

        cmdAddr += lc.cmdsize;
    }

    // Scan __DATA first (where IL2CPP globals are usually placed), then other
    // __DATA* segments, then any other writable data segments.
    size_t count = 0;
    for (int priority = 0; priority <= 2 && count < maxRanges; priority++) {
        for (size_t i = 0; i < segmentCount && count < maxRanges; i++) {
            if (segments[i].priority != priority) continue;
            outAddrs[count] = segments[i].addr;
            outSizes[count] = segments[i].size;
            count++;
        }
    }

    return count;
}
