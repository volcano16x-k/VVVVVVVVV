#ifndef GameLogic_h
#define GameLogic_h

#import "MemoryUtils.h"
#import "UnityMath.h"

#pragma mark - Function Game

uint64_t getMatchGame(uint64_t Moudule_Base);
uint64_t getMatch(uint64_t matchgame);
uint64_t CameraMain(uint64_t matchgame);
float* GetViewMatrix(uint64_t cameraMain);
// Checked camera view-projection resolver. outOffset/outValid are optional.
float* GetViewMatrixEx(uint64_t cameraMain, uint64_t *outOffset, bool *outValid);
uint64_t getTransNode(uint64_t BodyPart);
uint64_t getHead(uint64_t player);
uint64_t getRightToeNode(uint64_t player);
uint64_t getLocalPlayer(uint64_t match);
int GetDataUInt16(uint64_t player, int varID);
int get_CurHP(uint64_t Player);
int get_MaxHP(uint64_t Player);
bool isLocalTeamMate(uint64_t localPlayer, uint64_t Player);
// Reads the inline BEADLMGGGGL (COW_GamePlay_PlayerID_o, 0x18 bytes) at
// Player+0x410 from dump.cs. Returns false if the read fails.
bool ESPReadPlayerId(uint64_t player, COW_GamePlay_PlayerID_o *outId);
// Resolves the shared Player ITransformNode head/toe offsets (dump.cs 1.135.1
// TypeDef 32128). Tries primaryPlayer first, then fallbackPlayers in order.
// Throttled to one resolution pass per 0.25 s.
bool ESPEnsureBoneOffsets(uint64_t primaryPlayer, const uint64_t *fallbackPlayers, int fallbackCount);
bool ESPIsBoneResolved(void);
void ESPGetResolvedBoneOffsets(int *outHeadOffset, int *outToeOffset);

enum ESPGameFacadeState {
    ESPGameFacadeStateInvalid = 0,          // slot unreadable / not a class pointer
    ESPGameFacadeStateUninitialized = 1,    // known slot still holds the TypeInfo token
    ESPGameFacadeStateWrongClass = 2,       // slot value is not a GameFacade Il2CppClass*
    ESPGameFacadeStatePending = 3,          // GameFacade verified; static_fields not ready
    ESPGameFacadeStateNoMatch = 4,          // GameFacade verified; CurrentMatchGame null (lobby)
    ESPGameFacadeStateMatchIncomplete = 5,  // CurrentMatchGame set; match chain not ready
    ESPGameFacadeStateReady = 6,            // full match/camera/player chain validated
};

bool ESPIsGameFacadeConfirmed(void);
bool ESPIsGameFacadeScanInProgress(void);
uint64_t ESPGetGameFacadeRVA(void);
int ESPGetGameFacadeState(void);
void ESPGetGameFacadeScanProgress(uint64_t *scannedBytes, uint64_t *totalBytes, uint64_t *probes);

// Enumerates player collections on the 1.135.1 JMAGGLCNGIG match object
// (lists and dictionaries from dump.cs) and returns unique objects whose
// Il2CppClass is Player. outDiag receives a compact per-collection diagnostic.
#define ESP_MAX_MATCH_PLAYERS 128
int ESPCollectMatchPlayers(uint64_t match, uint64_t localPlayer,
                           uint64_t *outPlayers, int maxPlayers,
                           char *outDiag, size_t diagSize);

#endif
