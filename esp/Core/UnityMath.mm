#import "UnityMath.h"

#include <cmath>
#include <cstring>

#pragma mark - Function Unity

Vector3 WorldToScreen(Vector3 obj, float *matrix, float screenX, float screenY) {
    Vector3 screen;
    float w = matrix[3] * obj.x + matrix[7] * obj.y + matrix[11] * obj.z + matrix[15];
    if (w < 0.5) w = 0.5;
    
    float x = (screenX / 2) + (matrix[0] * obj.x + matrix[4] * obj.y + matrix[8] * obj.z + matrix[12]) / w * (screenX / 2);
    float y = (screenY / 2) - (matrix[1] * obj.x + matrix[5] * obj.y + matrix[9] * obj.z + matrix[13]) / w * (screenY / 2);
    screen.x = x;
    screen.y = y;
    return screen;
}

static bool ESPIsFiniteVector3(const Vector3 &v) {
    return std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z);
}

static bool ESPIsUsableWorldPosition(const Vector3 &v) {
    if (!ESPIsFiniteVector3(v)) return false;
    if (fabsf(v.x) > 100000.0f || fabsf(v.y) > 100000.0f || fabsf(v.z) > 100000.0f) return false;
    if (fabsf(v.x) + fabsf(v.y) + fabsf(v.z) < 0.001f) return false;
    return true;
}

// Unity 2022.3 Transform layout (native offsets are not present in dump.cs):
//   managed Transform +0x10      -> native Transform (m_CachedPtr)
//   native Transform  +0x38      -> TransformHierarchyState*
//   native Transform  +0x40      -> int32 hierarchy index
//   hierarchy state   +0x18      -> nodeData (array of 0x30-byte TRS nodes)
//   hierarchy state   +0x20      -> parentIndices (int32 array)
// Each node is position(vec4) + rotation(quat) + scale(vec4), stride 0x30.
// The index is read as int32 on purpose: reading 8 bytes at +0x40 can pull a
// non-zero neighbouring field into the upper 32 bits and reject every read.
bool ESPGetTransformPositionDiag(uint64_t transObj2, Vector3 *outPosition, ESPTransformDiag *outDiag) {
    ESPTransformDiag diag;
    memset(&diag, 0, sizeof(diag));
    diag.transform = transObj2;
    diag.lastParent = -1;
    if (outPosition != NULL) *outPosition = Vector3();

    if (!isVaildPtr((long)transObj2)) {
        diag.failStage = 1;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }

    uint64_t transObj = 0;
    if (!ESPReadRaw(transObj2 + 0x10, &transObj, sizeof(transObj)) || !isVaildPtr((long)transObj)) {
        diag.failStage = 2;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }
    diag.nativeTransform = transObj;

    uint64_t matrix = 0;
    uint64_t rawIndexWord = 0;
    if (!ESPReadRaw(transObj + 0x38, &matrix, sizeof(matrix)) ||
        !ESPReadRaw(transObj + 0x40, &rawIndexWord, sizeof(rawIndexWord))) {
        diag.failStage = 3;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }
    diag.state = matrix;
    diag.rawIndexWord = rawIndexWord;
    int32_t index = (int32_t)(rawIndexWord & 0xFFFFFFFFULL);
    diag.index = index;
    if (!isVaildPtr((long)matrix) || index < 0 || index > 0x100000) {
        diag.failStage = 4;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }

    uint64_t matrix_list = 0;
    uint64_t matrix_indices = 0;
    if (!ESPReadRaw(matrix + 0x18, &matrix_list, sizeof(matrix_list)) ||
        !ESPReadRaw(matrix + 0x20, &matrix_indices, sizeof(matrix_indices)) ||
        !isVaildPtr((long)matrix_list) || !isVaildPtr((long)matrix_indices)) {
        diag.failStage = 5;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }
    diag.nodeData = matrix_list;
    diag.parentIndices = matrix_indices;

    Vector3 result;
    if (!ESPReadRaw(matrix_list + sizeof(TMatrix) * (uint64_t)index, &result, sizeof(result)) ||
        !ESPIsFiniteVector3(result)) {
        diag.failStage = 6;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }

    int32_t transformIndex = -1;
    if (!ESPReadRaw(matrix_indices + sizeof(int32_t) * (uint64_t)index, &transformIndex, sizeof(transformIndex))) {
        diag.failStage = 7;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }
    diag.lastParent = transformIndex;

    int guard = 0;
    while (transformIndex >= 0 && transformIndex <= 0x100000 && guard++ < 128) {
        TMatrix tMatrix;
        if (!ESPReadRaw(matrix_list + sizeof(TMatrix) * (uint64_t)transformIndex, &tMatrix, sizeof(tMatrix))) {
            diag.failStage = 8;
            diag.steps = guard;
            if (outDiag != NULL) *outDiag = diag;
            return false;
        }

        float rotX = tMatrix.rotation.x;
        float rotY = tMatrix.rotation.y;
        float rotZ = tMatrix.rotation.z;
        float rotW = tMatrix.rotation.w;

        float scaleX = result.x * tMatrix.scale.x;
        float scaleY = result.y * tMatrix.scale.y;
        float scaleZ = result.z * tMatrix.scale.z;

        result.x = tMatrix.position.x + scaleX +
                    (scaleX * ((rotY * rotY * -2.0) - (rotZ * rotZ * 2.0))) +
                    (scaleY * ((rotW * rotZ * -2.0) - (rotY * rotX * -2.0))) +
                    (scaleZ * ((rotZ * rotX * 2.0) - (rotW * rotY * -2.0)));
        result.y = tMatrix.position.y + scaleY +
                    (scaleX * ((rotX * rotY * 2.0) - (rotW * rotZ * -2.0))) +
                    (scaleY * ((rotZ * rotZ * -2.0) - (rotX * rotX * 2.0))) +
                    (scaleZ * ((rotW * rotX * -2.0) - (rotZ * rotY * -2.0)));
        result.z = tMatrix.position.z + scaleZ +
                    (scaleX * ((rotW * rotY * -2.0) - (rotX * rotZ * -2.0))) +
                    (scaleY * ((rotY * rotZ * 2.0) - (rotW * rotX * -2.0))) +
                    (scaleZ * ((rotX * rotX * -2.0) - (rotY * rotY * 2.0)));

        int32_t nextIndex = -1;
        const uint64_t nextAddr = matrix_indices + sizeof(int32_t) * (uint64_t)transformIndex;
        if (!ESPReadRaw(nextAddr, &nextIndex, sizeof(nextIndex))) {
            diag.lastParent = transformIndex;
            diag.steps = guard;
            // Keep the position accumulated so far only if it is finite; the
            // chain is truncated here but the parent index is simply missing.
            break;
        }
        diag.lastParent = nextIndex;
        if (nextIndex == transformIndex) break;
        transformIndex = nextIndex;
    }

    diag.steps = guard;
    diag.chainOk = ESPIsFiniteVector3(result);
    if (!diag.chainOk) {
        diag.failStage = 9;
        if (outDiag != NULL) *outDiag = diag;
        return false;
    }
    if (outDiag != NULL) *outDiag = diag;
    if (outPosition != NULL) *outPosition = result;
    return true;
}

Vector3 getPositionExt(uint64_t transObj2) {
    Vector3 result;
    if (!ESPGetTransformPositionDiag(transObj2, &result, NULL)) return Vector3();
    return result;
}

bool ESPGetTransformPosition(uint64_t transform, Vector3 *outPosition) {
    Vector3 position;
    if (!ESPGetTransformPositionDiag(transform, &position, NULL)) return false;
    if (!ESPIsUsableWorldPosition(position)) return false;
    if (outPosition != NULL) *outPosition = position;
    return true;
}

NSString *GetNickName(uint64_t PawnObject) {
    if (!isVaildPtr((long)PawnObject)) return @"";
    uint64_t name = ReadAddr<uint64_t>(PawnObject + 0x4A0);
    if (!isVaildPtr((long)name)) return @"";
    
    UTF8 PlayerName[32] = "";
    UTF16 buf16[16] = {0};
    
    _read(name + 0x14, buf16, 28);
    Utf16_To_Utf8(buf16, PlayerName, 28, strictConversion);
    
    NSString *result = [NSString stringWithUTF8String:(const char *)PlayerName];
    return result ?: @"";
}
