//
//  HUDHelper.mm
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import <cstdint>
#import <cstring>
#import <cerrno>
#import <spawn.h>
#import <notify.h>
#import <sys/sysctl.h>
#import <sys/wait.h>
#import <TargetConditionals.h>
#import "rootless.h"
#import <mach-o/dyld.h>

#import "HUDHelper.h"

extern "C" char **environ;

#define POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1
extern "C" int posix_spawnattr_set_persona_np(const posix_spawnattr_t* __restrict, uid_t, uint32_t);
extern "C" int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t* __restrict, uid_t);
extern "C" int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t* __restrict, uid_t);

static NSString *gLastLaunchDiagnostic = nil;

static BOOL ESPProcessIsAlive(pid_t pid)
{
    if (pid <= 0) return NO;

    errno = 0;
    int rc = kill(pid, 0);
    if (rc != 0 && errno != EPERM) return NO;

    // Confirm the PID belongs to our executable so a stale PID file pointing at
    // a recycled PID is not treated as the HUD. If sysctl is unavailable, the
    // kill() probe above is still sufficient.
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    struct kinfo_proc info;
    memset(&info, 0, sizeof(info));
    size_t len = sizeof(info);
    if (sysctl(mib, 4, &info, &len, NULL, 0) != 0 || len == 0) return YES;
    if (info.kp_proc.p_pid != pid) return NO;

    NSString *processName = [[NSProcessInfo processInfo] processName];
    if (processName.length == 0) return NO;
    return strncmp(info.kp_proc.p_comm, processName.UTF8String, sizeof(info.kp_proc.p_comm)) == 0;
}

static NSString *ESHPIDFilePath(void)
{
    return ROOT_PATH_NS(PID_PATH);
}

static int ESHSpawnHUDProcess(char *executablePath, pid_t *outPID, BOOL overridePersona)
{
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);

#if !TARGET_OS_SIMULATOR
    if (overridePersona) {
        int prc = posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
        int urc = posix_spawnattr_set_persona_uid_np(&attr, 0);
        int grc = posix_spawnattr_set_persona_gid_np(&attr, 0);
        if (prc != 0 || urc != 0 || grc != 0) {
            NSLog(@"[Flork] persona attr errors: persona=%d uid=%d gid=%d", prc, urc, grc);
        }
    }
#endif

    posix_spawnattr_setpgroup(&attr, 0);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);

    pid_t task_pid = 0;
    const char *args[] = { executablePath, "-hud", NULL };
    int rc = posix_spawn(&task_pid, executablePath, NULL, &attr, (char **)args, environ);
    posix_spawnattr_destroy(&attr);

    NSLog(@"[Flork] posix_spawn -hud (persona=%d) rc=%d (%s) pid=%d",
          overridePersona ? 1 : 0, rc, rc == 0 ? "ok" : strerror(rc), task_pid);
    if (outPID) *outPID = task_pid;
    return rc;
}

NSString *HUDLastLaunchDiagnostic(void)
{
    return gLastLaunchDiagnostic;
}

BOOL IsHUDEnabled(void)
{
    NSString *pidPath = ESHPIDFilePath();
    NSString *pidString = [NSString stringWithContentsOfFile:pidPath
                                                    encoding:NSUTF8StringEncoding
                                                       error:nil];
    if (pidString.length == 0) return NO;

    pid_t pid = (pid_t)[pidString intValue];
    BOOL alive = ESPProcessIsAlive(pid);
    if (!alive) {
        // Remove stale PID files (crash, reboot, PID reuse) so the button state
        // cannot get stuck on "Exit HUD".
        unlink(pidPath.UTF8String);
    }
    return alive;
}

BOOL SetHUDEnabled(BOOL isEnabled)
{
    notify_post(NOTIFY_DESTROY_HUD);

    NSString *pidPath = ESHPIDFilePath();

    if (!isEnabled)
    {
        NSString *pidString = [NSString stringWithContentsOfFile:pidPath
                                                        encoding:NSUTF8StringEncoding
                                                           error:nil];
        if (pidString.length > 0)
        {
            pid_t pid = (pid_t)[pidString intValue];
            if (pid > 0) {
                int rc = kill(pid, SIGKILL);
                NSLog(@"[Flork] HUD exit kill(%d) rc=%d", pid, rc);
            }
        }
        unlink(pidPath.UTF8String);
        gLastLaunchDiagnostic = @"HUD stopped";
        return YES;
    }

    // Drop a stale PID file before spawning so the UI poll only observes the
    // new HUD instance.
    if (!IsHUDEnabled()) {
        unlink(pidPath.UTF8String);
    }

    static char *executablePath = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        uint32_t executablePathSize = 0;
        _NSGetExecutablePath(NULL, &executablePathSize);
        executablePath = (char *)calloc(1, executablePathSize);
        _NSGetExecutablePath(executablePath, &executablePathSize);
    });

    pid_t task_pid = 0;
    int rc = ESHSpawnHUDProcess(executablePath, &task_pid, YES);
    if (rc != 0) {
        NSLog(@"[Flork] HUD spawn with root persona failed; retrying as mobile");
        rc = ESHSpawnHUDProcess(executablePath, &task_pid, NO);
    }

    if (rc != 0) {
        gLastLaunchDiagnostic = [NSString stringWithFormat:@"posix_spawn failed (%d: %s)",
                                 rc, strerror(rc)];
        NSLog(@"[Flork] HUD launch failed: %@", gLastLaunchDiagnostic);
        return NO;
    }

    int unused = 0;
    waitpid(task_pid, &unused, WNOHANG);

    gLastLaunchDiagnostic = [NSString stringWithFormat:@"HUD process spawned (pid %d)", task_pid];
    NSLog(@"[Flork] %@ executable=%s", gLastLaunchDiagnostic, executablePath);
    return YES;
}
