#import "GameLogic.h"

#include <atomic>
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <cstring>
#include <vector>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>

#pragma mark - Runtime offset resolution

// UNRESOLVED: 0x9985B70 is the legacy GameFacade TypeInfo global RVA. dump.cs
// is fields-only and cannot provide a binary data symbol RVA. It remains the
// first candidate; if it fails validation, the runtime scan below finds the
// 1.135.1 RVA.
static const uint64_t kLegacyGameFacadeRVA = 0x9985B70;

static std::atomic<uint64_t> gGameFacadeRVA(kLegacyGameFacadeRVA);
static std::atomic<bool> gGameFacadeConfirmed(false);
static std::atomic<bool> gGameFacadeScanInProgress(false);
static std::atomic<uint64_t> gPendingGameFacadeRVA(0);
static std::atomic<uint64_t> gPendingGameFacadeGeneration(0);
static std::atomic<int> gGameFacadeScanFailures(0);
static std::atomic<double> gNextGameFacadeScanTime(0.0);
static uint64_t gResolverGeneration = 0;

// Player ITransformNode fields from 1.135.1 dump.cs (TypeDef 32128). Only fields
// whose declared type is GCommon.ITransformNode are listed; Transform fields
// such as Player+0x708 and Player+0x2198 are deliberately excluded.
static const int kPlayerITransformNodeOffsets[] = {
    0x6A0, 0x6A8, 0x6B0, 0x6B8, 0x6C0, 0x6C8, 0x6D0, 0x6D8, 0x6E0, 0x6E8,
    0x6F0, 0x6F8, 0x700,
    0x710, 0x718, 0x720, 0x728, 0x730, 0x738,
    0x9F0, 0x9F8, 0xA00, 0xA08, 0xA10, 0xA18, 0xA20,
    0x2150, 0x2158, 0x2160, 0x2168, 0x2170, 0x2178, 0x2180, 0x2188, 0x2190,
};
static const int kPlayerITransformNodeCount =
    sizeof(kPlayerITransformNodeOffsets) / sizeof(kPlayerITransformNodeOffsets[0]);

static int gHeadNodeOffset = 0;
static int gToeNodeOffset = 0;
static CFAbsoluteTime gLastBoneResolveAttempt = 0;
static CFAbsoluteTime gLastBoneCandidateLog = 0;

static void ESPResetBoneCache(void) {
    gHeadNodeOffset = 0;
    gToeNodeOffset = 0;
    gLastBoneResolveAttempt = 0;
    gLastBoneCandidateLog = 0;
}

static bool ESPReadCameraMatrix(uint64_t camera, float *outMatrix) {
    if (!isVaildPtr((long)camera)) return false;
    uint64_t nativeCamera = ReadAddr<uint64_t>(camera + 0x10);
    if (!isVaildPtr((long)nativeCamera)) return false;

    uint64_t matrixAddr = nativeCamera + 0xD8;
    if (!isVaildPtr((long)(matrixAddr + 15 * 0x4))) return false;

    float matrix[16];
    if (!ESPReadRaw(matrixAddr, matrix, sizeof(matrix))) return false;
    int nonZero = 0;
    for (int i = 0; i < 16; i++) {
        if (!isfinite(matrix[i]) || fabsf(matrix[i]) > 1000000.0f) return false;
        if (fabsf(matrix[i]) > 0.000001f) nonZero++;
    }
    // A perspective view-projection matrix can legitimately have matrix[15] == 0,
    // so only require a sane, non-empty finite matrix here.
    if (nonZero < 4) return false;
    if (outMatrix != NULL) memcpy(outMatrix, matrix, sizeof(matrix));
    return true;
}

enum ESPGameFacadeState {
    ESPGameFacadeInvalid = 0,
    ESPGameFacadeNoMatch = 1,
    ESPGameFacadeMatchIncomplete = 2,
    ESPGameFacadeReady = 3,
};

// Field offsets used here are from 1.135.1 dump.cs:
//   GameFacade.CurrentMatchGame static +0x8
//   MatchGame.m_Match +0x90
//   MatchGame.m_CameraControllerManager +0xD8
//   CameraControllerManager.EKIPKGNKILM +0x20, LBHAFMEPGCO +0x28
//   JMAGGLCNGIG.MHJCLOPOBAA (local Player) +0xD8
static int ESPProbeTypeInfo(uint64_t typeInfo, uint64_t *outMatchGame) {
    if (!isVaildPtr((long)typeInfo)) return ESPGameFacadeInvalid;

    uint64_t staticBlock = ReadAddr<uint64_t>(typeInfo + 0xB8);
    if (!isVaildPtr((long)staticBlock)) return ESPGameFacadeInvalid;

    uint64_t matchGame = ReadAddr<uint64_t>(staticBlock + 0x8);
    if (outMatchGame != NULL) *outMatchGame = matchGame;
    if (!isVaildPtr((long)matchGame)) return ESPGameFacadeNoMatch;

    uint64_t match = ReadAddr<uint64_t>(matchGame + 0x90);
    if (!isVaildPtr((long)match)) return ESPGameFacadeMatchIncomplete;

    uint64_t cameraManager = ReadAddr<uint64_t>(matchGame + 0xD8);
    if (!isVaildPtr((long)cameraManager)) return ESPGameFacadeMatchIncomplete;

    uint64_t localPlayer = ReadAddr<uint64_t>(match + 0xD8);
    if (!isVaildPtr((long)localPlayer)) return ESPGameFacadeMatchIncomplete;

    uint64_t camera = ReadAddr<uint64_t>(cameraManager + 0x20);
    if (!isVaildPtr((long)camera)) {
        camera = ReadAddr<uint64_t>(cameraManager + 0x28);
    }
    if (!isVaildPtr((long)camera)) return ESPGameFacadeMatchIncomplete;
    if (!ESPReadCameraMatrix(camera, NULL)) return ESPGameFacadeMatchIncomplete;

    return ESPGameFacadeReady;
}

static int ESPProbeGameFacadeRVA(uint64_t moduleBase, uint64_t rva, uint64_t *outMatchGame) {
    if (outMatchGame != NULL) *outMatchGame = 0;
    if (moduleBase == 0 || rva == 0) return ESPGameFacadeInvalid;

    uint64_t typeInfo = 0;
    if (!ESPReadRaw(moduleBase + rva, &typeInfo, sizeof(typeInfo))) {
        return ESPGameFacadeInvalid;
    }
    return ESPProbeTypeInfo(typeInfo, outMatchGame);
}

static uint64_t ESPScanGameFacadeGlobal(uint64_t moduleBase, uint64_t generation) {
    uint64_t ranges[24];
    uint64_t sizes[24];
    size_t rangeCount = ESPGetImageDataRanges(moduleBase, ranges, sizes, 24);
    if (rangeCount == 0) {
        NSLog(@"[Flork] GameFacade scan: no readable UnityFramework data ranges");
        return 0;
    }

    uint64_t totalBytes = 0;
    for (size_t i = 0; i < rangeCount; i++) totalBytes += sizes[i];
    NSLog(@"[Flork] GameFacade scan start: ranges=%zu bytes=%llu", rangeCount,
          (unsigned long long)totalBytes);

    const size_t chunkSize = 16 * 1024;
    std::vector<uint8_t> buffer(chunkSize);
    // Bounded direct-mapped dedupe table (2 MB) instead of an unbounded set:
    // a stale candidate must never grow the HUD process without limit.
    const size_t seenSlotCount = 1 << 18;
    const size_t seenSlotMask = seenSlotCount - 1;
    std::vector<uint64_t> seen(seenSlotCount, 0);

    uint64_t scannedBytes = 0;
    uint64_t probes = 0;
    uint64_t chunkIndex = 0;

    for (size_t r = 0; r < rangeCount; r++) {
        uint64_t start = ranges[r];
        uint64_t end = start + sizes[r];
        if (end <= start) continue;

        for (uint64_t current = start; current < end; current += chunkSize) {
            if ((chunkIndex++ & 0x3F) == 0 && ESPGetTargetGeneration() != generation) {
                NSLog(@"[Flork] GameFacade scan aborted (target restarted)");
                return 0;
            }

            size_t toRead = (size_t)std::min<uint64_t>(chunkSize, end - current);
            if (!ESPReadRaw(current, buffer.data(), toRead)) continue;
            scannedBytes += toRead;

            for (size_t offset = 0; offset + sizeof(uint64_t) <= toRead; offset += sizeof(uint64_t)) {
                uint64_t candidateTypeInfo = 0;
                memcpy(&candidateTypeInfo, buffer.data() + offset, sizeof(candidateTypeInfo));
                if (!isVaildPtr((long)candidateTypeInfo)) continue;
                if ((candidateTypeInfo & 0x7) != 0) continue;

                uint64_t hash = candidateTypeInfo * 11400714819323198485ULL;
                size_t seenSlot = (size_t)((hash >> 46) & seenSlotMask);
                if (seen[seenSlot] == candidateTypeInfo) continue;
                seen[seenSlot] = candidateTypeInfo;

                probes++;
                if (ESPProbeTypeInfo(candidateTypeInfo, NULL) == ESPGameFacadeReady) {
                    uint64_t rva = (current + offset) - moduleBase;
                    NSLog(@"[Flork] GameFacade TypeInfo global RVA=0x%llx slot=0x%llx "
                          @"probes=%llu scanned=%llu",
                          (unsigned long long)rva,
                          (unsigned long long)(current + offset),
                          (unsigned long long)probes,
                          (unsigned long long)scannedBytes);
                    return rva;
                }
            }
        }
    }

    NSLog(@"[Flork] GameFacade scan finished without a match (scanned=%llu probes=%llu)",
          (unsigned long long)scannedBytes, (unsigned long long)probes);
    return 0;
}

static void ESPRequestGameFacadeScan(uint64_t moduleBase) {
    if (moduleBase == 0) return;

    double now = CFAbsoluteTimeGetCurrent();
    double next = gNextGameFacadeScanTime.load();
    if (next != 0.0 && now < next) return;

    bool expected = false;
    if (!gGameFacadeScanInProgress.compare_exchange_strong(expected, true)) return;

    uint64_t generation = ESPGetTargetGeneration();
    gNextGameFacadeScanTime.store(now + 5.0);
    NSLog(@"[Flork] requesting GameFacade runtime scan (base=0x%llx)",
          (unsigned long long)moduleBase);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        uint64_t foundRVA = 0;
        if (ESPGetTargetGeneration() == generation) {
            foundRVA = ESPScanGameFacadeGlobal(moduleBase, generation);
        }

        bool stillCurrent = (ESPGetTargetGeneration() == generation);
        if (foundRVA != 0 && stillCurrent) {
            gPendingGameFacadeRVA.store(foundRVA);
            gPendingGameFacadeGeneration.store(generation);
            gGameFacadeScanFailures.store(0);
            gNextGameFacadeScanTime.store(0.0);
            NSLog(@"[Flork] GameFacade scan found RVA=0x%llx for generation %llu",
                  (unsigned long long)foundRVA,
                  (unsigned long long)generation);
        } else {
            if (foundRVA != 0) {
                NSLog(@"[Flork] GameFacade scan result discarded (target restarted)");
            }
            if (stillCurrent) {
                int failures = gGameFacadeScanFailures.fetch_add(1) + 1;
                int shift = std::min(failures - 1, 2);
                double delay = 5.0 * (double)(1 << shift);
                if (delay > 15.0) delay = 15.0;
                gNextGameFacadeScanTime.store(CFAbsoluteTimeGetCurrent() + delay);
            }
        }
        gGameFacadeScanInProgress.store(false);
    });
}

static void ESPResetResolverStateIfNeeded(void) {
    uint64_t generation = ESPGetTargetGeneration();
    if (generation == gResolverGeneration) return;

    gResolverGeneration = generation;
    gGameFacadeRVA.store(kLegacyGameFacadeRVA);
    gGameFacadeConfirmed.store(false);
    gPendingGameFacadeRVA.store(0);
    gPendingGameFacadeGeneration.store(0);
    gGameFacadeScanFailures.store(0);
    gNextGameFacadeScanTime.store(0.0);
    ESPResetBoneCache();
    NSLog(@"[Flork] resolver reset for target generation %llu",
          (unsigned long long)generation);
}

#pragma mark - Function Game

uint64_t getMatchGame(uint64_t Moudule_Base) {
    if (Moudule_Base == 0) return 0;
    ESPResetResolverStateIfNeeded();

    uint64_t generation = ESPGetTargetGeneration();
    if (!gGameFacadeConfirmed.load()) {
        uint64_t pendingGeneration = gPendingGameFacadeGeneration.load();
        if (pendingGeneration == generation) {
            uint64_t pendingRVA = gPendingGameFacadeRVA.load();
            gPendingGameFacadeGeneration.store(0);
            if (pendingRVA != 0) {
                gGameFacadeRVA.store(pendingRVA);
                NSLog(@"[Flork] consuming scanned GameFacade RVA=0x%llx",
                      (unsigned long long)pendingRVA);
            }
        }
    }

    uint64_t rva = gGameFacadeRVA.load();
    bool confirmed = gGameFacadeConfirmed.load();

    if (confirmed) {
        // The RVA was already validated by the full chain for this target
        // generation. Only re-read the cheap chain on frame ticks; the full
        // camera/player validation is reserved for initial confirmation.
        uint64_t typeInfo = 0;
        bool ok = ESPReadRaw(Moudule_Base + rva, &typeInfo, sizeof(typeInfo)) &&
                  isVaildPtr((long)typeInfo);
        uint64_t staticBlock = ok ? ReadAddr<uint64_t>(typeInfo + 0xB8) : 0;
        ok = ok && isVaildPtr((long)staticBlock);
        if (!ok) {
            NSLog(@"[Flork] cached GameFacade RVA 0x%llx became invalid; rescanning",
                  (unsigned long long)rva);
            gGameFacadeConfirmed.store(false);
            gGameFacadeRVA.store(kLegacyGameFacadeRVA);
            gPendingGameFacadeGeneration.store(0);
            gGameFacadeScanFailures.store(0);
            gNextGameFacadeScanTime.store(0.0);
            ESPRequestGameFacadeScan(Moudule_Base);
            return 0;
        }
        uint64_t matchGame = ReadAddr<uint64_t>(staticBlock + 0x8);
        return isVaildPtr((long)matchGame) ? matchGame : 0;
    }

    uint64_t matchGame = 0;
    int state = ESPProbeGameFacadeRVA(Moudule_Base, rva, &matchGame);
    if (state == ESPGameFacadeReady) {
        gGameFacadeConfirmed.store(true);
        gGameFacadeScanFailures.store(0);
        gNextGameFacadeScanTime.store(0.0);
        NSLog(@"[Flork] GameFacade global confirmed RVA=0x%llx",
              (unsigned long long)rva);
        return matchGame;
    }

    // The active candidate is not proven yet. Scan in the background; if the
    // game is in a match this finds the 1.135.1 global without blocking UI.
    ESPRequestGameFacadeScan(Moudule_Base);

    if (state == ESPGameFacadeMatchIncomplete) return matchGame;
    return 0;
}

uint64_t getMatch(uint64_t matchgame) {
    if (!isVaildPtr((long)matchgame)) return 0;
    return ReadAddr<uint64_t>(matchgame + 0x90);
}

uint64_t CameraMain(uint64_t matchgame) {
    if (!isVaildPtr((long)matchgame)) return 0;
    uint64_t CameraControllerManager = ReadAddr<uint64_t>(matchgame + 0xD8);
    if (!isVaildPtr((long)CameraControllerManager)) return 0;

    static int lastCameraOffset = 0;
    uint64_t camera = ReadAddr<uint64_t>(CameraControllerManager + 0x20);
    int cameraOffset = 0x20;
    if (!isVaildPtr((long)camera)) {
        camera = ReadAddr<uint64_t>(CameraControllerManager + 0x28);
        cameraOffset = 0x28;
    }
    if (isVaildPtr((long)camera) && cameraOffset != lastCameraOffset) {
        lastCameraOffset = cameraOffset;
        NSLog(@"[Flork] camera offset 0x%x", cameraOffset);
    }
    return camera;
}

float* GetViewMatrix(uint64_t cameraMain) {
    static float matrix[16];
    static float zeroMatrix[16] = {0};
    if (!isVaildPtr((long)cameraMain)) return zeroMatrix;

    uint64_t v1 = ReadAddr<uint64_t>(cameraMain + 0x10);
    if (!isVaildPtr((long)v1)) return zeroMatrix;
    
    for (int i = 0; i < 16; i++) {
        matrix[i] = ReadAddr<float>(v1 + 0xD8 + i * 0x4);
    }
    
    return matrix;
}

uint64_t getTransNode(uint64_t BodyPart) {
    if (!isVaildPtr((long)BodyPart)) return 0;
    return ReadAddr<uint64_t>(BodyPart + 0x10);
}

static bool ESPGetNodeWorldPosition(uint64_t node, Vector3 *outPosition) {
    if (!isVaildPtr((long)node)) return false;
    uint64_t transform = getTransNode(node);
    if (!isVaildPtr((long)transform)) return false;

    Vector3 position = getPositionExt(transform);
    if (!isfinite(position.x) || !isfinite(position.y) || !isfinite(position.z)) return false;
    if (fabsf(position.x) > 100000.0f || fabsf(position.y) > 100000.0f ||
        fabsf(position.z) > 100000.0f) return false;
    if (fabsf(position.x) + fabsf(position.y) + fabsf(position.z) < 0.001f) return false;

    if (outPosition != NULL) *outPosition = position;
    return true;
}

static bool ESPResolveBoneOffsets(uint64_t player) {
    if (!isVaildPtr((long)player)) return false;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gLastBoneResolveAttempt != 0 && now - gLastBoneResolveAttempt < 0.5) return false;
    gLastBoneResolveAttempt = now;
    bool logCandidates = (gLastBoneCandidateLog == 0 || now - gLastBoneCandidateLog >= 5.0);
    if (logCandidates) gLastBoneCandidateLog = now;

    float bestHeadY = -FLT_MAX;
    float bestToeY = FLT_MAX;
    int bestHeadOffset = 0;
    int bestToeOffset = 0;
    int validCount = 0;

    for (int i = 0; i < kPlayerITransformNodeCount; i++) {
        int offset = kPlayerITransformNodeOffsets[i];
        uint64_t node = ReadAddr<uint64_t>(player + offset);
        Vector3 position;
        if (!ESPGetNodeWorldPosition(node, &position)) continue;

        validCount++;
        if (logCandidates) {
            NSLog(@"[Flork] bone candidate 0x%x node=0x%llx pos=(%.2f,%.2f,%.2f)",
                  offset, (unsigned long long)node, position.x, position.y, position.z);
        }

        if (position.y > bestHeadY) {
            bestHeadY = position.y;
            bestHeadOffset = offset;
        }
        if (position.y < bestToeY) {
            bestToeY = position.y;
            bestToeOffset = offset;
        }
    }

    if (validCount < 3 || bestHeadOffset == 0 || bestToeOffset == 0) {
        NSLog(@"[Flork] bone resolution failed (valid=%d)", validCount);
        return false;
    }
    if (bestHeadY - bestToeY < 0.05f) {
        NSLog(@"[Flork] bone resolution rejected (headY=%.2f toeY=%.2f)", bestHeadY, bestToeY);
        return false;
    }

    gHeadNodeOffset = bestHeadOffset;
    gToeNodeOffset = bestToeOffset;
    NSLog(@"[Flork] bone offsets resolved: head=0x%x toe=0x%x "
          @"(headY=%.2f toeY=%.2f valid=%d)",
          gHeadNodeOffset, gToeNodeOffset, bestHeadY, bestToeY, validCount);
    return true;
}

uint64_t getHead(uint64_t player) {
    if (!isVaildPtr((long)player)) return 0;

    if (gHeadNodeOffset == 0 || gToeNodeOffset == 0) {
        if (!ESPResolveBoneOffsets(player)) return 0;
    }

    uint64_t node = ReadAddr<uint64_t>(player + gHeadNodeOffset);
    if (!isVaildPtr((long)node)) return 0;
    uint64_t transform = getTransNode(node);
    if (!isVaildPtr((long)transform)) return 0;
    return transform;
}

uint64_t getRightToeNode(uint64_t player) {
    if (!isVaildPtr((long)player)) return 0;

    if (gHeadNodeOffset == 0 || gToeNodeOffset == 0) {
        if (!ESPResolveBoneOffsets(player)) return 0;
    }

    uint64_t node = ReadAddr<uint64_t>(player + gToeNodeOffset);
    if (!isVaildPtr((long)node)) return 0;
    uint64_t transform = getTransNode(node);
    if (!isVaildPtr((long)transform)) return 0;
    return transform;
}

uint64_t getLocalPlayer(uint64_t match) {
    if (!isVaildPtr((long)match)) return 0;
    return ReadAddr<uint64_t>(match + 0xD8);
}

bool isLocalTeamMate(uint64_t localPlayer, uint64_t Player) {
    if (!isVaildPtr((long)localPlayer) || !isVaildPtr((long)Player)) return false;

    COW_GamePlay_PlayerID_o myPlayerID = ReadAddr<COW_GamePlay_PlayerID_o>(localPlayer + 0x410);
    COW_GamePlay_PlayerID_o PlayerID = ReadAddr<COW_GamePlay_PlayerID_o>(Player + 0x410);
    
    int myTeamID = myPlayerID.m_TeamID;
    int TeamID = PlayerID.m_TeamID;
    
    return myTeamID == TeamID;
}

int GetDataUInt16(uint64_t player, int varID) {
    if (!isVaildPtr((long)player)) return 0;

    uint64_t IPRIDataPool = ReadAddr<uint64_t>(player + 0x70);
    if (isVaildPtr((long)IPRIDataPool)) {
        uint64_t v2 = ReadAddr<uint64_t>(IPRIDataPool + 0x10);
        if (!isVaildPtr((long)v2)) return 0;
        uint64_t v4 = ReadAddr<uint64_t>(v2 + 0x8 * varID + 0x20);
        if (!isVaildPtr((long)v4)) return 0;
        int v6 = ReadAddr<int>(v4 + 0x18);
        return v6;
    }
    return 0;
}

int get_CurHP(uint64_t Player) {
    return GetDataUInt16(Player, 0);
}

int get_MaxHP(uint64_t Player) {
    return GetDataUInt16(Player, 1);
}

bool ESPIsGameFacadeConfirmed(void) {
    return gGameFacadeConfirmed.load();
}

bool ESPIsGameFacadeScanInProgress(void) {
    return gGameFacadeScanInProgress.load();
}

uint64_t ESPGetGameFacadeRVA(void) {
    return gGameFacadeRVA.load();
}
