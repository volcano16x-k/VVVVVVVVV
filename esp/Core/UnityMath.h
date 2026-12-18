#ifndef UnityMath_h
#define UnityMath_h

#import "Vector3.h"
#import "Quaternion.h"
#import "MemoryUtils.h"
#import "utf.h"
#import <Foundation/Foundation.h>

#pragma mark - Struct Game

struct Vector4 {
    float x,y,z,w;
};

struct TMatrix {
    Vector4 position;
    Quaternion rotation;
    Vector4 scale;
};

struct COW_GamePlay_PlayerID_o {
    uint32_t m_Value;
    uint32_t m_ID;
    uint8_t m_TeamID;
    uint8_t m_ShortID;
    uint64_t m_IDMask;
};

// Per-call diagnostic for the Unity 2022.3 Transform -> hierarchy state ->
// nodeData chain used by getPositionExt. Native offsets (0x10 / 0x38 / 0x40 /
// 0x18 / 0x20 / stride 0x30) are runtime layout offsets, not dump.cs fields.
struct ESPTransformDiag {
    uint64_t transform;
    uint64_t nativeTransform;
    uint64_t state;
    uint64_t nodeData;
    uint64_t parentIndices;
    uint64_t rawIndexWord;
    int32_t index;
    int32_t steps;
    int32_t lastParent;
    int32_t failStage;
    bool chainOk;
};

#pragma mark - Function Unity

Vector3 WorldToScreen(Vector3 obj, float *matrix, float screenX, float screenY);
Vector3 getPositionExt(uint64_t transObj2);
// Checked variant: returns false when any link of the Transform chain fails and
// fills outDiag (when non-NULL) with the raw link values for logging.
// outPosition only receives a finite world position on success.
bool ESPGetTransformPositionDiag(uint64_t transform, Vector3 *outPosition, ESPTransformDiag *outDiag);
// Checked variant that additionally rejects non-finite, all-zero and out-of-map
// (abs > 100000) positions.
bool ESPGetTransformPosition(uint64_t transform, Vector3 *outPosition);
NSString *GetNickName(uint64_t PawnObject);

#endif
