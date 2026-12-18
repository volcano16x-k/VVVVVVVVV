#import "GameLogic.h"

#include <atomic>
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>

#pragma mark - Runtime offset resolution

// 1.135.1 GameFacade TypeInfo metadata usage slot. global-metadata.dat (v31)
// has a single TypeInfo metadata usage token 0x200115BB (type index 35549,
// GameFacade byvalTypeIndex) at UnityFramework RVA 0xBA0F5A8 in __DATA,__data,
// inside the contiguous metadataUsages table. IL2CPP replaces that token with
// the GameFacade Il2CppClass* at runtime. dump.cs is fields-only, so this RVA
// comes from the shipped 1.135.1 UnityFramework + global-metadata.dat pair and
// is verified at runtime by checking Il2CppClass.name == "GameFacade".
static const uint64_t kGameFacadeTypeInfoRVA = 0xBA0F5A8;
static const uint64_t kGameFacadeTypeInfoToken = 0x200115BBULL;

// UNRESOLVED: 0x9985B70 was the legacy GameFacade TypeInfo global RVA. In
// 1.135.1 it falls inside __text and the class-name check rejects it; kept only
// as an explicitly marked fallback candidate before the runtime scan.
static const uint64_t kLegacyGameFacadeRVA = 0x9985B70;

static const uint64_t kGameFacadeCandidateRVAs[] = {
    kGameFacadeTypeInfoRVA,
    kLegacyGameFacadeRVA,
};
static const size_t kGameFacadeCandidateCount =
    sizeof(kGameFacadeCandidateRVAs) / sizeof(kGameFacadeCandidateRVAs[0]);

static std::atomic<uint64_t> gGameFacadeRVA(kGameFacadeTypeInfoRVA);
static std::atomic<bool> gGameFacadeConfirmed(false);
static std::atomic<bool> gGameFacadeScanInProgress(false);
static std::atomic<int> gGameFacadeState(ESPGameFacadeStateInvalid);
static std::atomic<uint64_t> gPendingGameFacadeRVA(0);
static std::atomic<uint64_t> gPendingGameFacadeGeneration(0);
static std::atomic<int> gGameFacadeScanFailures(0);
static std::atomic<double> gNextGameFacadeScanTime(0.0);
static std::atomic<uint64_t> gGameFacadeScanScannedBytes(0);
static std::atomic<uint64_t> gGameFacadeScanTotalBytes(0);
static std::atomic<uint64_t> gGameFacadeScanProbes(0);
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
static CFAbsoluteTime gLastBoneFailureLog = 0;

static void ESPResetBoneCache(void) {
    gHeadNodeOffset = 0;
    gToeNodeOffset = 0;
    gLastBoneResolveAttempt = 0;
    gLastBoneCandidateLog = 0;
    gLastBoneFailureLog = 0;
}

// UNRESOLVED native Camera view-projection matrix offsets (not in dump.cs):
// Unity 2022.3 native Camera stores viewProjectionMatrix at +0x100 (verified
// external Unity 2022.x runtime layout research); +0xD8 is the legacy offset
// used by the older upstream Free Fire source and is kept only as an explicit
// fallback. A candidate is accepted only if it validates as a projective
// matrix (finite values, unit clip-w row); if both fail, the first 0x300 bytes
// of the native Camera object are scanned for a validated matrix.
// managed Camera +0x10 -> native Camera (m_CachedPtr).
static const uint32_t kCameraMatrixCandidateOffsets[] = { 0x100, 0xD8 };
static uint64_t gCameraMatrixNative = 0;
static uint32_t gCameraMatrixOffset = 0;
static CFAbsoluteTime gLastCameraMatrixFailLog = 0;
static bool gCameraMatrixScanLogged = false;

static bool ESPIsFiniteMatrix(const float m[16]) {
    for (int i = 0; i < 16; i++) {
        if (!isfinite(m[i]) || fabsf(m[i]) > 1000000.0f) return false;
    }
    return true;
}

static float ESPMatrixRow3Length(const float m[16]) {
    return sqrtf(m[3] * m[3] + m[7] * m[7] + m[11] * m[11]);
}

// A perspective view-projection matrix maps clip.w to view-space depth, so the
// row (m[3], m[7], m[11], m[15]) is [forward, -dot(forward, camPos)] and its
// xyz part has unit length. Projection-only / rigid matrices fail this test or
// rank lower because they lack the camera-position contribution.
static bool ESPMatrixLooksProjective(const float m[16], float *outRow3) {
    if (!ESPIsFiniteMatrix(m)) return false;
    float row3 = ESPMatrixRow3Length(m);
    if (outRow3 != NULL) *outRow3 = row3;
    if (!(row3 > 0.80f && row3 < 1.25f)) return false;
    int nonZero = 0;
    for (int i = 0; i < 16; i++) {
        if (fabsf(m[i]) > 0.000001f) nonZero++;
    }
    if (nonZero < 6) return false;
    if (fabsf(m[0]) + fabsf(m[1]) + fabsf(m[4]) + fabsf(m[5]) < 0.0001f) return false;
    return true;
}

static float ESPMatrixScore(const float m[16], float row3) {
    float score = 1.0f - fabsf(row3 - 1.0f);
    if (fabsf(m[12]) + fabsf(m[13]) > 0.0001f) score += 1.0f;
    if (fabsf(m[15]) > 0.0001f) score += 0.5f;
    return score;
}

static void ESPLogMatrixValues(const char *tag, uint64_t nativeCamera, uint32_t offset, const float m[16]) {
    NSLog(@"[Flork] %s native=0x%llx off=0x%x m=[%.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f]",
          tag, (unsigned long long)nativeCamera, offset,
          m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7],
          m[8], m[9], m[10], m[11], m[12], m[13], m[14], m[15]);
}

static bool ESPResolveNativeCameraViewProj(uint64_t nativeCamera, float outMatrix[16], uint32_t *outOffset) {
    if (!isVaildPtr((long)nativeCamera)) return false;

    float m[16];
    // Reuse the resolved offset for this camera while it stays valid.
    if (gCameraMatrixNative == nativeCamera && gCameraMatrixOffset != 0) {
        if (ESPReadRaw(nativeCamera + gCameraMatrixOffset, m, sizeof(m)) &&
            ESPMatrixLooksProjective(m, NULL)) {
            if (outMatrix != NULL) memcpy(outMatrix, m, sizeof(m));
            if (outOffset != NULL) *outOffset = gCameraMatrixOffset;
            return true;
        }
    }

    bool found = false;
    uint32_t bestOffset = 0;
    float bestMatrix[16];
    memset(bestMatrix, 0, sizeof(bestMatrix));
    float bestScore = -FLT_MAX;
    float bestRow3 = 0.0f;
    bool fromScan = false;

    // 1. Explicit candidates in preference order (0x100 first).
    for (size_t i = 0; i < sizeof(kCameraMatrixCandidateOffsets) / sizeof(kCameraMatrixCandidateOffsets[0]); i++) {
        uint32_t off = kCameraMatrixCandidateOffsets[i];
        if (!ESPReadRaw(nativeCamera + off, m, sizeof(m))) continue;
        float row3 = 0.0f;
        if (!ESPMatrixLooksProjective(m, &row3)) continue;
        float score = ESPMatrixScore(m, row3);
        if (!found || score > bestScore) {
            found = true;
            bestOffset = off;
            memcpy(bestMatrix, m, sizeof(bestMatrix));
            bestScore = score;
            bestRow3 = row3;
        }
    }

    // 2. Bounded scan of the native Camera object if the known offsets failed.
    if (!found) {
        int scanMatches = 0;
        for (uint32_t off = 0x40; off <= 0x300; off += 8) {
            bool isKnown = false;
            for (size_t i = 0; i < sizeof(kCameraMatrixCandidateOffsets) / sizeof(kCameraMatrixCandidateOffsets[0]); i++) {
                if (kCameraMatrixCandidateOffsets[i] == off) isKnown = true;
            }
            if (isKnown) continue;
            if (!ESPReadRaw(nativeCamera + off, m, sizeof(m))) continue;
            float row3 = 0.0f;
            if (!ESPMatrixLooksProjective(m, &row3)) continue;
            scanMatches++;
            float score = ESPMatrixScore(m, row3);
            if (!found || score > bestScore) {
                found = true;
                bestOffset = off;
                memcpy(bestMatrix, m, sizeof(bestMatrix));
                bestScore = score;
                bestRow3 = row3;
                fromScan = true;
            }
        }
        if (found && !gCameraMatrixScanLogged) {
            gCameraMatrixScanLogged = true;
            NSLog(@"[Flork] camera matrix found by scan (matches=%d) off=0x%x row3=%.3f",
                  scanMatches, bestOffset, bestRow3);
        }
    }

    if (!found) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (gLastCameraMatrixFailLog == 0 || now - gLastCameraMatrixFailLog >= 5.0) {
            gLastCameraMatrixFailLog = now;
            float sample100[4] = {0}, sampleD8[4] = {0};
            bool ok100 = ESPReadRaw(nativeCamera + 0x100, sample100, sizeof(sample100));
            bool okD8 = ESPReadRaw(nativeCamera + 0xD8, sampleD8, sizeof(sampleD8));
            NSLog(@"[Flork] camera matrix unresolved native=0x%llx "
                  @"0x100(ok=%d %.3f %.3f %.3f %.3f row3=?) "
                  @"0xD8(ok=%d %.3f %.3f %.3f %.3f)",
                  (unsigned long long)nativeCamera, ok100 ? 1 : 0,
                  sample100[0], sample100[1], sample100[2], sample100[3],
                  okD8 ? 1 : 0, sampleD8[0], sampleD8[1], sampleD8[2], sampleD8[3]);
        }
        return false;
    }

    bool changed = (nativeCamera != gCameraMatrixNative || bestOffset != gCameraMatrixOffset);
    gCameraMatrixNative = nativeCamera;
    gCameraMatrixOffset = bestOffset;
    gLastCameraMatrixFailLog = 0;
    if (changed) {
        char tag[64];
        snprintf(tag, sizeof(tag), "camera matrix %s row3=%.3f", fromScan ? "scan" : "selected", bestRow3);
        ESPLogMatrixValues(tag, nativeCamera, bestOffset, bestMatrix);
    }
    if (outMatrix != NULL) memcpy(outMatrix, bestMatrix, sizeof(bestMatrix));
    if (outOffset != NULL) *outOffset = bestOffset;
    return true;
}

static bool ESPReadCameraMatrix(uint64_t camera, float *outMatrix) {
    if (!isVaildPtr((long)camera)) return false;
    uint64_t nativeCamera = 0;
    if (!ESPReadRaw(camera + 0x10, &nativeCamera, sizeof(nativeCamera)) ||
        !isVaildPtr((long)nativeCamera)) {
        return false;
    }
    float matrix[16];
    if (!ESPResolveNativeCameraViewProj(nativeCamera, matrix, NULL)) return false;
    if (outMatrix != NULL) memcpy(outMatrix, matrix, sizeof(matrix));
    return true;
}

static const char *ESPGameFacadeStateName(int state) {
    switch (state) {
        case ESPGameFacadeStateInvalid: return "invalid";
        case ESPGameFacadeStateUninitialized: return "uninitialized";
        case ESPGameFacadeStateWrongClass: return "wrong-class";
        case ESPGameFacadeStatePending: return "pending-static-fields";
        case ESPGameFacadeStateNoMatch: return "lobby-no-match";
        case ESPGameFacadeStateMatchIncomplete: return "match-incomplete";
        case ESPGameFacadeStateReady: return "ready";
        default: return "unknown";
    }
}

static void ESPNoteGameFacadeState(int state, uint64_t rva, const char *className) {
    int previous = gGameFacadeState.exchange(state);
    if (previous == state) return;
    if (className != NULL && className[0] != '\0') {
        NSLog(@"[Flork] GameFacade state %s -> %s (rva=0x%llx class=%s)",
              ESPGameFacadeStateName(previous), ESPGameFacadeStateName(state),
              (unsigned long long)rva, className);
    } else {
        NSLog(@"[Flork] GameFacade state %s -> %s (rva=0x%llx)",
              ESPGameFacadeStateName(previous), ESPGameFacadeStateName(state),
              (unsigned long long)rva);
    }
}

// Reads a NUL-terminated target string. Class names live in __TEXT,__cstring
// and are short; reads are chunked and shrink on page boundaries so a failed
// bulk read never rejects a valid short name.
static bool ESPReadTargetCString(uint64_t addr, char *out, size_t outSize) {
    if (out == NULL || outSize == 0) return false;
    out[0] = '\0';
    if (!isVaildPtr((long)addr)) return false;

    size_t limit = outSize - 1;
    if (limit > 63) limit = 63;
    size_t pos = 0;
    while (pos < limit) {
        char chunk[16];
        size_t remaining = limit - pos;
        size_t chunkLen = remaining < sizeof(chunk) ? remaining : sizeof(chunk);
        // Ask for one extra byte when possible so the NUL arrives with the chunk.
        size_t readLen = chunkLen < sizeof(chunk) ? (chunkLen + 1) : chunkLen;
        bool gotChunk = false;
        while (readLen >= 1) {
            if (ESPReadRaw(addr + pos, chunk, readLen)) {
                gotChunk = true;
                break;
            }
            readLen /= 2;
        }
        if (!gotChunk) return false;

        for (size_t i = 0; i < readLen; i++) {
            char c = chunk[i];
            if (c == '\0') {
                out[pos] = '\0';
                return true;
            }
            out[pos++] = c;
            if (pos >= limit) {
                out[pos] = '\0';
                return false;
            }
        }
    }
    out[pos] = '\0';
    return false;
}

// Il2CppClass layout (Unity 2022.3 / metadata v31):
//   +0x00 image, +0x08 gc_desc, +0x10 name (const char*), ...
static bool ESPReadIl2CppClassName(uint64_t typeInfo, char *outName, size_t outNameSize) {
    if (outName == NULL || outNameSize == 0) return false;
    outName[0] = '\0';
    if (!isVaildPtr((long)typeInfo)) return false;

    uint64_t namePtr = 0;
    if (!ESPReadRaw(typeInfo + 0x10, &namePtr, sizeof(namePtr))) return false;
    if (!isVaildPtr((long)namePtr)) return false;
    return ESPReadTargetCString(namePtr, outName, outNameSize);
}

// Field offsets used here are from 1.135.1 dump.cs:
//   GameFacade.CurrentMatchGame static +0x8 (Il2CppClass.static_fields at +0xB8)
//   MatchGame.m_Match +0x90
//   MatchGame.m_CameraControllerManager +0xD8
//   CameraControllerManager.EKIPKGNKILM +0x20, LBHAFMEPGCO +0x28
//   JMAGGLCNGIG.MHJCLOPOBAA (local Player) +0xD8
static int ESPProbeTypeInfo(uint64_t typeInfo, uint64_t *outMatchGame,
                            char *outClassName, size_t outClassNameSize) {
    if (outMatchGame != NULL) *outMatchGame = 0;
    if (outClassName != NULL && outClassNameSize > 0) outClassName[0] = '\0';
    if (!isVaildPtr((long)typeInfo)) return ESPGameFacadeStateInvalid;

    char className[32] = {0};
    if (!ESPReadIl2CppClassName(typeInfo, className, sizeof(className))) {
        return ESPGameFacadeStateInvalid;
    }
    if (outClassName != NULL && outClassNameSize > 0) {
        size_t copyLen = strlen(className);
        if (copyLen >= outClassNameSize) copyLen = outClassNameSize - 1;
        memcpy(outClassName, className, copyLen);
        outClassName[copyLen] = '\0';
    }
    if (strcmp(className, "GameFacade") != 0) {
        return ESPGameFacadeStateWrongClass;
    }

    uint64_t staticBlock = 0;
    if (!ESPReadRaw(typeInfo + 0xB8, &staticBlock, sizeof(staticBlock)) ||
        !isVaildPtr((long)staticBlock)) {
        return ESPGameFacadeStatePending;
    }

    uint64_t matchGame = 0;
    if (!ESPReadRaw(staticBlock + 0x8, &matchGame, sizeof(matchGame))) {
        return ESPGameFacadeStatePending;
    }
    if (outMatchGame != NULL) *outMatchGame = matchGame;
    if (!isVaildPtr((long)matchGame)) return ESPGameFacadeStateNoMatch;

    uint64_t match = ReadAddr<uint64_t>(matchGame + 0x90);
    if (!isVaildPtr((long)match)) return ESPGameFacadeStateMatchIncomplete;

    uint64_t cameraManager = ReadAddr<uint64_t>(matchGame + 0xD8);
    if (!isVaildPtr((long)cameraManager)) return ESPGameFacadeStateMatchIncomplete;

    uint64_t localPlayer = ReadAddr<uint64_t>(match + 0xD8);
    if (!isVaildPtr((long)localPlayer)) return ESPGameFacadeStateMatchIncomplete;

    uint64_t camera = ReadAddr<uint64_t>(cameraManager + 0x20);
    if (!isVaildPtr((long)camera)) {
        camera = ReadAddr<uint64_t>(cameraManager + 0x28);
    }
    if (!isVaildPtr((long)camera)) return ESPGameFacadeStateMatchIncomplete;
    if (!ESPReadCameraMatrix(camera, NULL)) return ESPGameFacadeStateMatchIncomplete;

    return ESPGameFacadeStateReady;
}

static int ESPProbeGameFacadeRVA(uint64_t moduleBase, uint64_t rva, uint64_t *outMatchGame,
                                 char *outClassName, size_t outClassNameSize) {
    if (outMatchGame != NULL) *outMatchGame = 0;
    if (outClassName != NULL && outClassNameSize > 0) outClassName[0] = '\0';
    if (moduleBase == 0 || rva == 0) return ESPGameFacadeStateInvalid;

    uint64_t rawSlot = 0;
    if (!ESPReadRaw(moduleBase + rva, &rawSlot, sizeof(rawSlot))) {
        return ESPGameFacadeStateInvalid;
    }
    if (rva == kGameFacadeTypeInfoRVA && rawSlot == kGameFacadeTypeInfoToken) {
        // IL2CPP has not run its metadata usage initialization yet.
        return ESPGameFacadeStateUninitialized;
    }
    if (!isVaildPtr((long)rawSlot)) {
        return ESPGameFacadeStateInvalid;
    }
    return ESPProbeTypeInfo(rawSlot, outMatchGame, outClassName, outClassNameSize);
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
    gGameFacadeScanTotalBytes.store(totalBytes);
    gGameFacadeScanScannedBytes.store(0);
    gGameFacadeScanProbes.store(0);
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
                // Accept any slot holding a name-verified GameFacade Il2CppClass*,
                // including in the lobby where CurrentMatchGame is still null.
                int candidateState = ESPProbeTypeInfo(candidateTypeInfo, NULL, NULL, 0);
                if (candidateState >= ESPGameFacadeStatePending) {
                    uint64_t rva = (current + offset) - moduleBase;
                    NSLog(@"[Flork] GameFacade class verified by scan: RVA=0x%llx slot=0x%llx "
                          @"state=%s probes=%llu scanned=%llu",
                          (unsigned long long)rva,
                          (unsigned long long)(current + offset),
                          ESPGameFacadeStateName(candidateState),
                          (unsigned long long)probes,
                          (unsigned long long)scannedBytes);
                    gGameFacadeScanScannedBytes.store(scannedBytes);
                    gGameFacadeScanProbes.store(probes);
                    return rva;
                }
            }

            gGameFacadeScanScannedBytes.store(scannedBytes);
            gGameFacadeScanProbes.store(probes);
        }
    }

    gGameFacadeScanScannedBytes.store(scannedBytes);
    gGameFacadeScanProbes.store(probes);
    NSLog(@"[Flork] GameFacade scan finished without a class match (scanned=%llu probes=%llu)",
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
    gGameFacadeScanScannedBytes.store(0);
    gGameFacadeScanTotalBytes.store(0);
    gGameFacadeScanProbes.store(0);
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
    gGameFacadeRVA.store(kGameFacadeTypeInfoRVA);
    gGameFacadeConfirmed.store(false);
    gGameFacadeState.store(ESPGameFacadeStateInvalid);
    gGameFacadeScanScannedBytes.store(0);
    gGameFacadeScanTotalBytes.store(0);
    gGameFacadeScanProbes.store(0);
    gPendingGameFacadeRVA.store(0);
    gPendingGameFacadeGeneration.store(0);
    gGameFacadeScanFailures.store(0);
    gNextGameFacadeScanTime.store(0.0);
    ESPResetBoneCache();
    NSLog(@"[Flork] resolver reset for target generation %llu",
          (unsigned long long)generation);
}

#pragma mark - Function Game

static uint64_t ESPConfirmGameFacadeCandidate(uint64_t rva, int state, uint64_t matchGame,
                                              const char *className) {
    gGameFacadeRVA.store(rva);
    gGameFacadeConfirmed.store(true);
    gGameFacadeScanFailures.store(0);
    gNextGameFacadeScanTime.store(0.0);
    ESPNoteGameFacadeState(state, rva, className);
    NSLog(@"[Flork] GameFacade confirmed by class name RVA=0x%llx state=%s",
          (unsigned long long)rva, ESPGameFacadeStateName(state));
    return isVaildPtr((long)matchGame) ? matchGame : 0;
}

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
                // Verify the scanned slot again on the main path before use.
                uint64_t pendingMatchGame = 0;
                char pendingClassName[32] = {0};
                int pendingState = ESPProbeGameFacadeRVA(Moudule_Base, pendingRVA,
                                                         &pendingMatchGame,
                                                         pendingClassName,
                                                         sizeof(pendingClassName));
                if (pendingState >= ESPGameFacadeStatePending) {
                    NSLog(@"[Flork] consuming scanned GameFacade RVA=0x%llx state=%s",
                          (unsigned long long)pendingRVA,
                          ESPGameFacadeStateName(pendingState));
                    return ESPConfirmGameFacadeCandidate(pendingRVA, pendingState,
                                                         pendingMatchGame,
                                                         pendingClassName);
                }
                NSLog(@"[Flork] scanned GameFacade RVA=0x%llx rejected (state=%s class=%s)",
                      (unsigned long long)pendingRVA,
                      ESPGameFacadeStateName(pendingState),
                      pendingClassName[0] ? pendingClassName : "?");
            }
        }
    }

    uint64_t rva = gGameFacadeRVA.load();
    bool confirmed = gGameFacadeConfirmed.load();

    if (confirmed) {
        // Confirmed by class name for this target generation. Re-read only the
        // slot -> Il2CppClass -> static_fields chain each frame; the class name
        // cannot change while the same game process is alive.
        uint64_t typeInfo = 0;
        bool ok = ESPReadRaw(Moudule_Base + rva, &typeInfo, sizeof(typeInfo)) &&
                  isVaildPtr((long)typeInfo);
        uint64_t staticBlock = 0;
        if (ok) {
            ok = ESPReadRaw(typeInfo + 0xB8, &staticBlock, sizeof(staticBlock)) &&
                 isVaildPtr((long)staticBlock);
        }
        if (!ok) {
            NSLog(@"[Flork] confirmed GameFacade slot RVA=0x%llx became invalid; rescanning",
                  (unsigned long long)rva);
            gGameFacadeConfirmed.store(false);
            gGameFacadeRVA.store(kGameFacadeTypeInfoRVA);
            gPendingGameFacadeGeneration.store(0);
            gGameFacadeScanFailures.store(0);
            gNextGameFacadeScanTime.store(0.0);
            ESPNoteGameFacadeState(ESPGameFacadeStateInvalid, kGameFacadeTypeInfoRVA, NULL);
            ESPRequestGameFacadeScan(Moudule_Base);
            return 0;
        }

        uint64_t matchGame = 0;
        if (!ESPReadRaw(staticBlock + 0x8, &matchGame, sizeof(matchGame)) ||
            !isVaildPtr((long)matchGame)) {
            // Lobby: GameFacade class is confirmed but no match is running.
            ESPNoteGameFacadeState(ESPGameFacadeStateNoMatch, rva, NULL);
            return 0;
        }
        if (gGameFacadeState.load() == ESPGameFacadeStateNoMatch ||
            gGameFacadeState.load() == ESPGameFacadeStatePending) {
            ESPNoteGameFacadeState(ESPGameFacadeStateMatchIncomplete, rva, NULL);
        }
        return matchGame;
    }

    // Not confirmed yet: probe the active candidate first (primary known slot
    // unless a scan/fallback put another RVA there).
    uint64_t matchGame = 0;
    char className[32] = {0};
    int state = ESPProbeGameFacadeRVA(Moudule_Base, rva, &matchGame,
                                      className, sizeof(className));
    if (state >= ESPGameFacadeStatePending) {
        return ESPConfirmGameFacadeCandidate(rva, state, matchGame, className);
    }

    // A stale fallback/scan RVA failed; always retry the primary known slot.
    if (rva != kGameFacadeTypeInfoRVA) {
        rva = kGameFacadeTypeInfoRVA;
        gGameFacadeRVA.store(rva);
        matchGame = 0;
        className[0] = '\0';
        state = ESPProbeGameFacadeRVA(Moudule_Base, rva, &matchGame,
                                      className, sizeof(className));
        if (state >= ESPGameFacadeStatePending) {
            return ESPConfirmGameFacadeCandidate(rva, state, matchGame, className);
        }
    }

    if (state == ESPGameFacadeStateUninitialized) {
        // The slot still holds the encoded TypeInfo token; IL2CPP has not
        // initialized metadataUsages yet. Waiting is cheaper than scanning.
        ESPNoteGameFacadeState(state, rva, NULL);
        return 0;
    }

    ESPNoteGameFacadeState(state, rva, className);
    int reportedState = state;
    uint64_t reportedRVA = rva;

    // Try the remaining fallback candidates in order.
    for (size_t i = 0; i < kGameFacadeCandidateCount; i++) {
        uint64_t candidateRVA = kGameFacadeCandidateRVAs[i];
        if (candidateRVA == rva) continue;
        uint64_t candidateMatchGame = 0;
        char candidateClassName[32] = {0};
        int candidateState = ESPProbeGameFacadeRVA(Moudule_Base, candidateRVA,
                                                   &candidateMatchGame,
                                                   candidateClassName,
                                                   sizeof(candidateClassName));
        if (candidateState >= ESPGameFacadeStatePending) {
            return ESPConfirmGameFacadeCandidate(candidateRVA, candidateState,
                                                 candidateMatchGame,
                                                 candidateClassName);
        }
        if (reportedState == ESPGameFacadeStateInvalid &&
            candidateState != ESPGameFacadeStateInvalid) {
            reportedState = candidateState;
            reportedRVA = candidateRVA;
        }
    }

    if (reportedState != state) {
        ESPNoteGameFacadeState(reportedState, reportedRVA, NULL);
    }

    // Neither candidate matched. Search writable UnityFramework data in the
    // background, accepting a class-name match even while still in the lobby.
    ESPRequestGameFacadeScan(Moudule_Base);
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

float* GetViewMatrixEx(uint64_t cameraMain, uint64_t *outOffset, bool *outValid) {
    static float matrix[16];
    static float zeroMatrix[16] = {0};
    if (outOffset != NULL) *outOffset = 0;
    if (outValid != NULL) *outValid = false;
    if (!isVaildPtr((long)cameraMain)) return zeroMatrix;

    uint64_t nativeCamera = 0;
    if (!ESPReadRaw(cameraMain + 0x10, &nativeCamera, sizeof(nativeCamera)) ||
        !isVaildPtr((long)nativeCamera)) {
        return zeroMatrix;
    }

    uint32_t offset = 0;
    float resolved[16];
    if (!ESPResolveNativeCameraViewProj(nativeCamera, resolved, &offset)) return zeroMatrix;
    memcpy(matrix, resolved, sizeof(matrix));
    if (outOffset != NULL) *outOffset = offset;
    if (outValid != NULL) *outValid = true;
    return matrix;
}

float* GetViewMatrix(uint64_t cameraMain) {
    return GetViewMatrixEx(cameraMain, NULL, NULL);
}

uint64_t getTransNode(uint64_t BodyPart) {
    if (!isVaildPtr((long)BodyPart)) return 0;
    return ReadAddr<uint64_t>(BodyPart + 0x10);
}

static bool ESPGetNodeWorldPositionDiag(uint64_t node, Vector3 *outPosition,
                                        ESPTransformDiag *outDiag,
                                        uint64_t *outNodeTransform) {
    if (outPosition != NULL) *outPosition = Vector3();
    if (outDiag != NULL) memset(outDiag, 0, sizeof(*outDiag));
    if (outNodeTransform != NULL) *outNodeTransform = 0;
    if (!isVaildPtr((long)node)) return false;

    uint64_t transform = getTransNode(node);
    if (outNodeTransform != NULL) *outNodeTransform = transform;
    if (!isVaildPtr((long)transform)) return false;

    Vector3 position;
    if (!ESPGetTransformPositionDiag(transform, &position, outDiag)) return false;
    if (!isfinite(position.x) || !isfinite(position.y) || !isfinite(position.z)) return false;
    if (fabsf(position.x) > 100000.0f || fabsf(position.y) > 100000.0f ||
        fabsf(position.z) > 100000.0f) return false;
    if (fabsf(position.x) + fabsf(position.y) + fabsf(position.z) < 0.001f) return false;

    if (outPosition != NULL) *outPosition = position;
    return true;
}

static void ESPLogBoneCandidate(const char *reason, uint64_t player, int fieldOffset,
                                uint64_t node, uint64_t transform, const ESPTransformDiag &diag,
                                const Vector3 &pos, bool ok) {
    NSLog(@"[Flork] bone %s player=0x%llx field=0x%x node=0x%llx xform=0x%llx "
          @"native=0x%llx state=0x%llx idxWord=0x%llx idx=%d nodeData=0x%llx parents=0x%llx "
          @"steps=%d lastParent=%d stage=%d ok=%d pos=(%.2f,%.2f,%.2f)",
          reason, (unsigned long long)player, fieldOffset,
          (unsigned long long)node, (unsigned long long)transform,
          (unsigned long long)diag.nativeTransform, (unsigned long long)diag.state,
          (unsigned long long)diag.rawIndexWord, diag.index,
          (unsigned long long)diag.nodeData, (unsigned long long)diag.parentIndices,
          diag.steps, diag.lastParent, diag.failStage, ok ? 1 : 0,
          pos.x, pos.y, pos.z);
}

struct ESPBoneCandidate {
    int offset;
    float y;
    Vector3 position;
};

static bool ESPResolveBoneOffsets(uint64_t player) {
    if (!isVaildPtr((long)player)) return false;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    bool logCandidates = (gLastBoneCandidateLog == 0 || now - gLastBoneCandidateLog >= 5.0);
    if (logCandidates) gLastBoneCandidateLog = now;

    ESPBoneCandidate candidates[64];
    int candidateCount = 0;
    int validCount = 0;
    int failCount = 0;
    int loggedFailures = 0;
    int loggedValid = 0;

    for (int i = 0; i < kPlayerITransformNodeCount; i++) {
        int offset = kPlayerITransformNodeOffsets[i];
        uint64_t node = ReadAddr<uint64_t>(player + offset);
        Vector3 position;
        ESPTransformDiag diag;
        uint64_t transform = 0;
        bool ok = ESPGetNodeWorldPositionDiag(node, &position, &diag, &transform);
        if (!ok) {
            failCount++;
            if (logCandidates && loggedFailures < 3) {
                loggedFailures++;
                ESPLogBoneCandidate("fail", player, offset, node, transform, diag, position, false);
            }
            continue;
        }

        validCount++;
        if (logCandidates && loggedValid < 3) {
            loggedValid++;
            ESPLogBoneCandidate("ok", player, offset, node, transform, diag, position, true);
        }
        if (candidateCount < 64) {
            candidates[candidateCount].offset = offset;
            candidates[candidateCount].y = position.y;
            candidates[candidateCount].position = position;
            candidateCount++;
        }
    }

    if (validCount < 3 || candidateCount < 3) {
        if (gLastBoneFailureLog == 0 || now - gLastBoneFailureLog >= 2.0) {
            gLastBoneFailureLog = now;
            NSLog(@"[Flork] bone resolution failed player=0x%llx valid=%d failed=%d",
                  (unsigned long long)player, validCount, failCount);
        }
        return false;
    }

    // Pick the tallest vertical pair that still looks like a humanoid skeleton
    // (0.05..4.0 world units). This avoids a stray far-away node taking over
    // the head/toe extremes. If no pair fits, fall back to the overall extremes.
    float bestSpan = -1.0f;
    int bestHeadOffset = 0;
    int bestToeOffset = 0;
    float bestHeadY = 0.0f;
    float bestToeY = 0.0f;
    for (int i = 0; i < candidateCount; i++) {
        for (int j = 0; j < candidateCount; j++) {
            if (i == j) continue;
            float span = candidates[i].y - candidates[j].y;
            if (span < 0.05f || span > 4.0f) continue;
            if (span > bestSpan) {
                bestSpan = span;
                bestHeadOffset = candidates[i].offset;
                bestToeOffset = candidates[j].offset;
                bestHeadY = candidates[i].y;
                bestToeY = candidates[j].y;
            }
        }
    }
    if (bestHeadOffset == 0 || bestToeOffset == 0) {
        for (int i = 0; i < candidateCount; i++) {
            if (candidates[i].y > bestHeadY) {
                bestHeadY = candidates[i].y;
                bestHeadOffset = candidates[i].offset;
            }
            if (candidates[i].y < bestToeY) {
                bestToeY = candidates[i].y;
                bestToeOffset = candidates[i].offset;
            }
        }
    }
    if (bestHeadOffset == 0 || bestToeOffset == 0 || bestHeadY - bestToeY < 0.05f) {
        if (gLastBoneFailureLog == 0 || now - gLastBoneFailureLog >= 2.0) {
            gLastBoneFailureLog = now;
            NSLog(@"[Flork] bone resolution rejected player=0x%llx headY=%.2f toeY=%.2f valid=%d",
                  (unsigned long long)player, bestHeadY, bestToeY, validCount);
        }
        return false;
    }

    gHeadNodeOffset = bestHeadOffset;
    gToeNodeOffset = bestToeOffset;
    NSLog(@"[Flork] bone offsets resolved: head=0x%x toe=0x%x "
          @"(headY=%.2f toeY=%.2f span=%.2f valid=%d player=0x%llx)",
          gHeadNodeOffset, gToeNodeOffset, bestHeadY, bestToeY,
          bestHeadY - bestToeY, validCount, (unsigned long long)player);
    return true;
}

bool ESPEnsureBoneOffsets(uint64_t primaryPlayer, const uint64_t *fallbackPlayers, int fallbackCount) {
    if (gHeadNodeOffset != 0 && gToeNodeOffset != 0) return true;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gLastBoneResolveAttempt != 0 && now - gLastBoneResolveAttempt < 0.25) return false;
    gLastBoneResolveAttempt = now;

    if (isVaildPtr((long)primaryPlayer) && ESPResolveBoneOffsets(primaryPlayer)) return true;
    if (fallbackPlayers != NULL) {
        int limit = fallbackCount;
        if (limit > 8) limit = 8;
        for (int i = 0; i < limit; i++) {
            uint64_t p = fallbackPlayers[i];
            if (!isVaildPtr((long)p) || p == primaryPlayer) continue;
            if (ESPResolveBoneOffsets(p)) return true;
        }
    }
    return false;
}

bool ESPIsBoneResolved(void) {
    return gHeadNodeOffset != 0 && gToeNodeOffset != 0;
}

void ESPGetResolvedBoneOffsets(int *outHeadOffset, int *outToeOffset) {
    if (outHeadOffset != NULL) *outHeadOffset = gHeadNodeOffset;
    if (outToeOffset != NULL) *outToeOffset = gToeNodeOffset;
}

uint64_t getHead(uint64_t player) {
    if (!isVaildPtr((long)player)) return 0;

    if (gHeadNodeOffset == 0 || gToeNodeOffset == 0) {
        if (!ESPEnsureBoneOffsets(player, NULL, 0)) return 0;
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
        if (!ESPEnsureBoneOffsets(player, NULL, 0)) return 0;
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

bool ESPReadPlayerId(uint64_t player, COW_GamePlay_PlayerID_o *outId) {
    if (outId != NULL) memset(outId, 0, sizeof(*outId));
    if (!isVaildPtr((long)player)) return false;

    COW_GamePlay_PlayerID_o id;
    if (!ESPReadRaw(player + 0x410, &id, sizeof(id))) return false;
    if (outId != NULL) *outId = id;
    return true;
}

bool isLocalTeamMate(uint64_t localPlayer, uint64_t Player) {
    COW_GamePlay_PlayerID_o myPlayerID;
    COW_GamePlay_PlayerID_o PlayerID;
    if (!ESPReadPlayerId(localPlayer, &myPlayerID) || !ESPReadPlayerId(Player, &PlayerID)) {
        return false;
    }
    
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

int ESPGetGameFacadeState(void) {
    return gGameFacadeState.load();
}

void ESPGetGameFacadeScanProgress(uint64_t *scannedBytes, uint64_t *totalBytes, uint64_t *probes) {
    if (scannedBytes != NULL) *scannedBytes = gGameFacadeScanScannedBytes.load();
    if (totalBytes != NULL) *totalBytes = gGameFacadeScanTotalBytes.load();
    if (probes != NULL) *probes = gGameFacadeScanProbes.load();
}

#pragma mark - Match player collections (1.135.1 dump.cs)

// JMAGGLCNGIG (TypeDef 32437) containers from dump.cs:
//   List<Player>: LMOIPODCHOL +0x158, DPFFPGAFGDK +0x160, DNCDEEJNHIA +0x570
//   Dictionary<BEADLMGGGGL, Player>: +0x128, +0x130, +0x140, +0x150, +0x5D8, +0x5E0
//   Dictionary<byte, Player>: DKCLHINMMFO +0x148
//   JJJKAJNLCLC KINLLGLKICH +0x110 -> Dictionary<BEADLMGGGGL, Player> +0x18
// IL2CPP v31 layouts verified from il2cpp_dumper headers + metadata:
//   Il2CppArray data +0x20, max_length +0x18
//   List<T>: _items +0x10, _size +0x18
//   Dictionary: _entries +0x18, _count +0x20
//   Entry<TKey,TValue>: hashCode +0x0, next +0x4, key +0x8, value aligned
//   BEADLMGGGGL is 0x18 bytes -> Entry size 0x28, value at +0x20
//   byte key -> Entry size 0x18, value at +0x10
enum ESPPlayerContainerKind {
    ESPPlayerContainerList = 0,
    ESPPlayerContainerDictUid = 1,
    ESPPlayerContainerDictByte = 2,
};

struct ESPPlayerContainerRef {
    const char *label;
    uint16_t offset;
    uint16_t innerOffset;
    uint8_t kind;
};

static const ESPPlayerContainerRef kMatchPlayerContainers[] = {
    {"L158", 0x158, 0, ESPPlayerContainerList},
    {"L160", 0x160, 0, ESPPlayerContainerList},
    {"L570", 0x570, 0, ESPPlayerContainerList},
    {"D128", 0x128, 0, ESPPlayerContainerDictUid},
    {"D130", 0x130, 0, ESPPlayerContainerDictUid},
    {"D140", 0x140, 0, ESPPlayerContainerDictUid},
    {"D148", 0x148, 0, ESPPlayerContainerDictByte},
    {"D150", 0x150, 0, ESPPlayerContainerDictUid},
    {"D5D8", 0x5D8, 0, ESPPlayerContainerDictUid},
    {"D5E0", 0x5E0, 0, ESPPlayerContainerDictUid},
    {"K18", 0x110, 0x18, ESPPlayerContainerDictUid},
};

static void ESPDiagAppend(char *buf, size_t size, size_t *len, const char *text) {
    if (buf == NULL || size == 0 || len == NULL || text == NULL) return;
    size_t textLen = strlen(text);
    size_t room = (*len < size - 1) ? (size - 1 - *len) : 0;
    if (textLen > room) textLen = room;
    if (textLen > 0) memcpy(buf + *len, text, textLen);
    *len += textLen;
    buf[*len] = '\0';
}

// Il2CppClass.parent is at +0x58 after image/gc_desc/name/namespaze and the
// two inline Il2CppType values (byval_arg +0x20, this_arg +0x30; element_class
// +0x40, castClass +0x48, declaringType +0x50). Accept the local player's
// exact class, a subclass up to 4 levels down, or a class literally named
// "Player".
static bool ESPClassIsPlayer(uint64_t klass, uint64_t playerClass) {
    uint64_t cur = klass;
    for (int depth = 0; depth < 5; depth++) {
        if (!isVaildPtr((long)cur)) return false;
        if (playerClass != 0 && cur == playerClass) return true;
        char name[32] = {0};
        if (ESPReadIl2CppClassName(cur, name, sizeof(name)) && strcmp(name, "Player") == 0) {
            return true;
        }
        uint64_t parent = 0;
        if (!ESPReadRaw(cur + 0x58, &parent, sizeof(parent))) return false;
        cur = parent;
    }
    return false;
}

static int ESPAppendUniquePlayer(uint64_t *players, int count, int maxPlayers,
                                 uint64_t candidate, uint64_t playerClass) {
    if (count >= maxPlayers || !isVaildPtr((long)candidate)) return count;
    for (int i = 0; i < count; i++) {
        if (players[i] == candidate) return count;
    }
    uint64_t klass = ReadAddr<uint64_t>(candidate);
    if (!ESPClassIsPlayer(klass, playerClass)) return count;
    players[count++] = candidate;
    return count;
}

static int ESPCollectContainerPlayers(uint64_t match, const ESPPlayerContainerRef *ref,
                                      uint64_t playerClass, uint64_t *players, int count,
                                      int maxPlayers, char *outToken, size_t tokenSize) {
    if (outToken == NULL || tokenSize == 0) return count;
    outToken[0] = '\0';

    uint64_t container = ReadAddr<uint64_t>(match + ref->offset);
    if (ref->innerOffset != 0) {
        if (!isVaildPtr((long)container)) {
            snprintf(outToken, tokenSize, "-");
            return count;
        }
        container = ReadAddr<uint64_t>(container + ref->innerOffset);
    }
    if (!isVaildPtr((long)container)) {
        snprintf(outToken, tokenSize, "-");
        return count;
    }

    if (ref->kind == ESPPlayerContainerList) {
        int headerCount = ReadAddr<int>(container + 0x18);
        uint64_t items = ReadAddr<uint64_t>(container + 0x10);
        int arrLen = isVaildPtr((long)items) ? ReadAddr<int>(items + 0x18) : -1;
        if (headerCount < 0 || headerCount > 200 || !isVaildPtr((long)items) ||
            arrLen <= 0 || arrLen > 100000) {
            snprintf(outToken, tokenSize, "!");
            return count;
        }
        int take = headerCount;
        if (arrLen < take) take = arrLen;
        if (take > 128) take = 128;
        snprintf(outToken, tokenSize, "%d", headerCount);
        if (take <= 0) return count;

        uint64_t raw[128];
        bool bulk = ESPReadRaw(items + 0x20, raw, (size_t)take * sizeof(uint64_t));
        for (int i = 0; i < take && count < maxPlayers; i++) {
            uint64_t candidate = bulk ? raw[i]
                                      : ReadAddr<uint64_t>(items + 0x20 + (uint64_t)i * 8);
            count = ESPAppendUniquePlayer(players, count, maxPlayers, candidate, playerClass);
        }
        return count;
    }

    const bool uidKey = (ref->kind == ESPPlayerContainerDictUid);
    const int entrySize = uidKey ? 0x28 : 0x18;
    const int valueOffset = uidKey ? 0x20 : 0x10;
    int headerCount = ReadAddr<int>(container + 0x20);
    uint64_t entries = ReadAddr<uint64_t>(container + 0x18);
    int arrLen = isVaildPtr((long)entries) ? ReadAddr<int>(entries + 0x18) : -1;
    if (headerCount < 0 || headerCount > 200 || !isVaildPtr((long)entries) ||
        arrLen <= 0 || arrLen > 100000) {
        snprintf(outToken, tokenSize, "!");
        return count;
    }
    int take = arrLen < 128 ? arrLen : 128;
    snprintf(outToken, tokenSize, "%d", headerCount);
    if (take <= 0) return count;

    uint8_t raw[128 * 0x28];
    bool bulk = ESPReadRaw(entries + 0x20, raw, (size_t)take * (size_t)entrySize);
    for (int i = 0; i < take && count < maxPlayers; i++) {
        uint64_t candidate = 0;
        if (bulk) {
            memcpy(&candidate, raw + (size_t)i * (size_t)entrySize + (size_t)valueOffset,
                   sizeof(candidate));
        } else {
            uint64_t addr = entries + 0x20 + (uint64_t)i * (uint64_t)entrySize +
                            (uint64_t)valueOffset;
            candidate = ReadAddr<uint64_t>(addr);
        }
        count = ESPAppendUniquePlayer(players, count, maxPlayers, candidate, playerClass);
    }
    return count;
}

int ESPCollectMatchPlayers(uint64_t match, uint64_t localPlayer,
                           uint64_t *outPlayers, int maxPlayers,
                           char *outDiag, size_t diagSize) {
    if (outDiag != NULL && diagSize > 0) outDiag[0] = '\0';
    if (outPlayers == NULL || maxPlayers <= 0) return 0;
    if (maxPlayers > ESP_MAX_MATCH_PLAYERS) maxPlayers = ESP_MAX_MATCH_PLAYERS;
    if (!isVaildPtr((long)match)) return 0;

    uint64_t playerClass = 0;
    if (isVaildPtr((long)localPlayer)) {
        playerClass = ReadAddr<uint64_t>(localPlayer);
        if (!isVaildPtr((long)playerClass)) playerClass = 0;
    }

    char diag[256] = {0};
    size_t diagLen = 0;
    ESPDiagAppend(diag, sizeof(diag), &diagLen, playerClass != 0 ? "cls=ok" : "cls=?");

    int count = 0;
    size_t containerCount = sizeof(kMatchPlayerContainers) / sizeof(kMatchPlayerContainers[0]);
    for (size_t i = 0; i < containerCount; i++) {
        char token[32] = {0};
        count = ESPCollectContainerPlayers(match, &kMatchPlayerContainers[i], playerClass,
                                           outPlayers, count, maxPlayers,
                                           token, sizeof(token));
        char piece[64];
        snprintf(piece, sizeof(piece), " %s=%s", kMatchPlayerContainers[i].label,
                 token[0] ? token : "?");
        ESPDiagAppend(diag, sizeof(diag), &diagLen, piece);
    }

    if (outDiag != NULL && diagSize > 0) {
        size_t n = strlen(diag);
        if (n >= diagSize) n = diagSize - 1;
        memcpy(outDiag, diag, n);
        outDiag[n] = '\0';
    }

    static char lastDiag[256] = {0};
    static int lastCount = -1;
    if (count != lastCount || strcmp(lastDiag, diag) != 0) {
        strncpy(lastDiag, diag, sizeof(lastDiag) - 1);
        lastDiag[sizeof(lastDiag) - 1] = '\0';
        lastCount = count;
        NSLog(@"[Flork] match players=%d %s", count, diag);
    }
    return count;
}
