#ifndef MemoryUtils_h
#define MemoryUtils_h

#include <mach/mach.h>
#include <sys/sysctl.h>
#include <stdint.h>
#include <stddef.h>
#include <string>

#pragma mark - Get PID

static mach_port_t get_task;
static pid_t Processpid;

extern "C" kern_return_t mach_vm_region_recurse(vm_map_t                 map,
                                                mach_vm_address_t        *address,
                                                mach_vm_size_t           *size,
                                                uint32_t                 *depth,
                                                vm_region_recurse_info_t info,
                                                mach_msg_type_number_t   *infoCnt);

inline bool isVaildPtr(long addr){
    return addr > 0x100000000 && addr < 0x1600000000;
}

pid_t GetGameProcesspid(char* GameProcessName);
vm_map_offset_t GetGameModule_Base(char* GameProcessName);
bool _read(long addr, void *buffer, int len);

// Attaches to the target process (or re-attaches after a restart). Returns false
// while the game is not running.
bool ESPEnsureTargetTask(const char *GameProcessName);

// Human-readable attach/scan status for the on-screen HUD diagnostics.
void ESPGetTargetStatusText(char *buffer, size_t size);

// Incremented whenever the target task is replaced. Cached offsets are only
// valid for one generation.
uint64_t ESPGetTargetGeneration(void);

// Raw target-process reads. Unlike _read(), these do not enforce isVaildPtr so
// Mach-O headers and segment ranges can be inspected safely.
bool ESPReadRaw(uint64_t addr, void *buffer, size_t len);

// Returns readable non-__TEXT segment ranges of the loaded Mach-O image at
// imageBase (normally the UnityFramework image).
size_t ESPGetImageDataRanges(uint64_t imageBase, uint64_t *outAddrs, uint64_t *outSizes, size_t maxRanges);

template<typename T> T ReadAddr(long address) {
    T data = T();
    _read(address, reinterpret_cast<void *>(&data), sizeof(T));
    return data;
}

#endif
