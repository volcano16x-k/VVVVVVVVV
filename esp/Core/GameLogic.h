#ifndef GameLogic_h
#define GameLogic_h

#import "MemoryUtils.h"
#import "UnityMath.h"

#pragma mark - Function Game

uint64_t getMatchGame(uint64_t Moudule_Base);
uint64_t getMatch(uint64_t matchgame);
uint64_t CameraMain(uint64_t matchgame);
float* GetViewMatrix(uint64_t cameraMain);
uint64_t getTransNode(uint64_t BodyPart);
uint64_t getHead(uint64_t player);
uint64_t getRightToeNode(uint64_t player);
uint64_t getLocalPlayer(uint64_t match);
int GetDataUInt16(uint64_t player, int varID);
int get_CurHP(uint64_t Player);
int get_MaxHP(uint64_t Player);
bool isLocalTeamMate(uint64_t localPlayer, uint64_t Player);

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