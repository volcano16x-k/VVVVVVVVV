#import "esp.h"
#import <cmath>
#include <cstdio>
#include <cstring>

#define sWidth  [UIScreen mainScreen].bounds.size.width
#define sHeight [UIScreen mainScreen].bounds.size.height

@interface ESP_View ()
@property (nonatomic, strong) NSMutableArray<CALayer *> *layers;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) CADisplayLink *displayLinkDATA;
@property (nonatomic, strong) NSArray<NSValue *> *boxesData;
@property (nonatomic, strong) NSArray<NSDictionary *> *labelsData;
@property (nonatomic, strong) NSMutableArray<CATextLayer *> *labelLayers;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, copy) NSString *statusText;
@end

uint64_t Moudule_Base = 0;

@implementation ESP_View

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.layers = [NSMutableArray array];
        self.labelLayers = [NSMutableArray array];
        self.backgroundColor = [UIColor clearColor];

        self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(updateBoxes)];
        [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        
        self.displayLinkDATA = [CADisplayLink displayLinkWithTarget:self selector:@selector(update_data)];
        [self.displayLinkDATA addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.superview) {
        self.frame = self.superview.bounds;
    }
    [self layoutStatusLabel];
    [self updateBoxes];
}

- (void)setBoxes:(NSArray<NSValue *> *)boxes { [self setBoxes:boxes labels:nil]; }
- (void)setBoxes:(NSArray<NSValue *> *)boxes labels:(NSArray<NSDictionary *> *)labels
{
    _boxesData = [boxes copy];
    _labelsData = [labels copy];
    [self updateBoxes];
}

- (void)updateBoxes {
    if (!self.window) return;
    NSUInteger count = self.boxesData.count;
    
    if (count == 0)
    {
        for (CALayer *layer in self.layers)
        {
            [layer removeFromSuperlayer];
        }
        [self.layers removeAllObjects];
        for (CATextLayer *l in self.labelLayers) [l removeFromSuperlayer];
        [self.labelLayers removeAllObjects];
        return;
    }
    
    while (self.layers.count < count)
    {
        CALayer *layer = [CALayer layer];
        layer.borderColor = [UIColor colorWithRed:1 green:0 blue:0 alpha:0.8].CGColor;
        layer.borderWidth = 2.0;
        layer.cornerRadius = 3.0;
        [self.layer addSublayer:layer];
        [self.layers addObject:layer];

        CATextLayer *lbl = [CATextLayer layer];
        lbl.contentsScale = [UIScreen mainScreen].scale;
        lbl.fontSize = 10.0;
        lbl.font = (__bridge CFTypeRef)[UIFont monospacedSystemFontOfSize:10.0
                                                                weight:UIFontWeightBold];
        lbl.alignmentMode = kCAAlignmentCenter;
        lbl.foregroundColor = [UIColor whiteColor].CGColor;
        lbl.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.5].CGColor;
        lbl.cornerRadius = 2.0;
        lbl.masksToBounds = YES;
        [self.layer addSublayer:lbl];
        [self.labelLayers addObject:lbl];
    }

    for (NSUInteger i = 0; i < self.layers.count; i++)
    {
        CALayer *layer = self.layers[i];

        if (i < count)
        {
            ESPBox box;
            [self.boxesData[i] getValue:&box];
            layer.hidden = NO;
            
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            layer.frame = CGRectMake(box.pos.x, box.pos.y, box.width, box.height);
            [CATransaction commit];

            if (i < self.labelLayers.count) {
                CATextLayer *lbl = self.labelLayers[i];
                if (i < self.labelsData.count) {
                    NSDictionary *d = self.labelsData[i];
                    NSString *nm = d[@"name"] ?: @"";
                    int hp = [d[@"hp"] intValue];
                    int mx = [d[@"maxhp"] intValue];
                    lbl.string = mx > 0 ? [NSString stringWithFormat:@"%@ %d/%d", nm, hp, mx] : nm;
                    CGFloat lw = MAX(84.0, box.width * 1.6);
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    lbl.frame = CGRectMake(box.pos.x + box.width * 0.5 - lw * 0.5,
                                           MAX(0.0, box.pos.y - 14.0), lw, 13.0);
                    [CATransaction commit];
                    NSString *lblText = (NSString *)lbl.string;
                    lbl.hidden = (lblText.length == 0);
                } else {
                    lbl.hidden = YES;
                }
            }

        } else {
            layer.hidden = YES;
            if (i < self.labelLayers.count) {
                self.labelLayers[i].hidden = YES;
            }
        }
    }
}

- (void)dealloc {
    [self.displayLink invalidate];
    [self.displayLinkDATA invalidate];
    self.displayLink = nil;
    self.displayLinkDATA = nil;
    self.labelLayers = nil;
    self.labelsData = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Status label

- (void)ensureStatusLabel {
    if (self.statusLabel) return;

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.numberOfLines = 0;
    label.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightMedium];
    label.textColor = [UIColor whiteColor];
    label.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
    label.layer.cornerRadius = 6.0;
    label.layer.masksToBounds = YES;
    label.userInteractionEnabled = NO;
    label.hidden = YES;
    [self addSubview:label];
    self.statusLabel = label;
}

- (void)layoutStatusLabel {
    UILabel *label = self.statusLabel;
    if (!label || label.hidden) return;

    CGFloat maxWidth = MAX(140.0, self.bounds.size.width - 24.0);
    CGSize fit = [label sizeThatFits:CGSizeMake(maxWidth - 16.0, CGFLOAT_MAX)];
    CGFloat width = MIN(maxWidth, ceil(fit.width) + 16.0);
    CGFloat height = ceil(fit.height) + 10.0;
    label.frame = CGRectMake(12.0, 12.0, width, height);
}

- (void)updateStatusText:(NSString *)text {
    if (text == nil) text = @"";
    if (text.length == 0 && self.statusText.length == 0) return;
    if (self.statusText != nil && [self.statusText isEqualToString:text]) return;

    self.statusText = text;
    if (text.length == 0) {
        self.statusLabel.hidden = YES;
        NSLog(@"[Flork] status: ESP boxes active");
        return;
    }

    [self ensureStatusLabel];
    self.statusLabel.text = text;
    self.statusLabel.hidden = NO;
    [self layoutStatusLabel];
    [self bringSubviewToFront:self.statusLabel];
    NSLog(@"[Flork] status: %@", [text stringByReplacingOccurrencesOfString:@"\n" withString:@" | "]);
}

#pragma mark - ESP

static bool ESPBruteForceBones(uint64_t player, Vector3 *headOut, Vector3 *toeOut)
{
    static const int kCand[] = {
        0x6A0,0x6A8,0x6B0,0x6B8,0x6C0,0x6C8,0x6D0,0x6D8,0x6E0,0x6E8,
        0x6F0,0x6F8,0x700,0x710,0x718,0x720,0x728,0x730,0x738,
        0x9F0,0x9F8,0xA00,0xA08,0xA10,0xA18,0xA20,
        0x2150,0x2158,0x2160,0x2168,0x2170,0x2178,0x2180,0x2188,0x2190
    };
    static const int kN = (int)(sizeof(kCand)/sizeof(int));
    float bestSpan = 0.0f, bestY = -1e9f, worstY = 1e9f;
    Vector3 bestHead, bestToe;
    bool got = false;
    for (int i = 0; i < kN; i++) {
        uint64_t node = ReadAddr<uint64_t>(player + kCand[i]);
        if (!isVaildPtr((long)node)) continue;
        uint64_t tr = getTransNode(node);
        if (!isVaildPtr((long)tr)) continue;
        Vector3 p;
        if (!ESPGetTransformPositionDiag(tr, &p, NULL)) continue;
        if (!std::isfinite(p.x) || !std::isfinite(p.y) || !std::isfinite(p.z)) continue;
        if (fabsf(p.x) > 100000.0f || fabsf(p.y) > 100000.0f || fabsf(p.z) > 100000.0f) continue;
        if (p.y > bestY) { bestY = p.y; bestHead = p; }
        if (p.y < worstY) { worstY = p.y; bestToe = p; }
        got = true;
    }
    if (!got) return false;
    bestSpan = bestY - worstY;
    if (bestSpan < 0.5f || bestSpan > 4.0f) return false;
    *headOut = bestHead;
    *toeOut = bestToe;
    return true;
}

static int ESPCollectPlayersFromList(uint64_t match, uint64_t *out, int max)
{
    static const uint64_t kOffs[] = { 0x158, 0x160, 0x570 };
    int n = 0;
    for (int k = 0; k < 3 && n == 0; k++) {
        uint64_t list = ReadAddr<uint64_t>(match + kOffs[k]);
        if (!isVaildPtr((long)list)) continue;
        uint64_t items = ReadAddr<uint64_t>(list + 0x10);
        int size = ReadAddr<int>(list + 0x18);
        if (!isVaildPtr((long)items) || size <= 0) continue;
        if (size > max) size = max;
        for (int i = 0; i < size && n < max; i++) {
            uint64_t p = ReadAddr<uint64_t>(items + 0x20 + 8 * i);
            if (isVaildPtr((long)p)) out[n++] = p;
        }
    }
    return n;
}

static int ESPViewMatrixScore(uint64_t addr)
{
    float m[16];
    if (!_read(addr, m, sizeof(m))) return 0;
    for (int i = 0; i < 16; i++) if (!std::isfinite(m[i])) return 0;
    int s = 0;
    if (fabsf(m[15] - 1.0f) < 1e-3f) s += 3;
    if (fabsf(m[3]) < 1e-4f) s++;
    if (fabsf(m[7]) < 1e-4f) s++;
    if (fabsf(m[11]) < 1e-4f) s++;
    if (fabsf(m[0]) > 1e-6f) s++;
    if (fabsf(m[5]) > 1e-6f) s++;
    if (fabsf(m[10]) > 1e-6f) s++;
    return (s >= 7) ? s : 0;
}

static int ESPFindViewMatrixIn(uint64_t base, uint64_t *outOff)
{
    for (uint64_t o = 0; o <= 0x3000; o += 4) {
        if (ESPViewMatrixScore(base + o) > 0) { *outOff = o; return 1; }
    }
    return 0;
}

static int ESPMatrixScore(uint64_t addr)
{
    float m[16];
    if (!_read(addr, m, sizeof(m))) return 0;
    for (int i = 0; i < 16; i++) if (!std::isfinite(m[i])) return 0;
    int score = 0;
    if (fabsf(m[11] + 1.0f) < 0.01f) score += 3;                            // perspective
    if (fabsf(m[11]) < 1e-3f && fabsf(m[15] - 1.0f) < 1e-3f) score += 3;    // ortho
    if (fabsf(m[15]) < 1e-3f) score += 2;
    if (fabsf(m[0]) > 1e-6f) score += 1;
    if (fabsf(m[5]) > 1e-6f) score += 1;
    if (fabsf(m[14]) > 1e-6f) score += 1;
    return (score >= 6) ? score : 0;
}

static bool ESPObjectHasClass(uint64_t obj, const char *want)
{
    if (!isVaildPtr((long)obj)) return false;
    uint64_t klass = ReadAddr<uint64_t>(obj);
    if (!isVaildPtr((long)klass)) return false;
    uint64_t namePtr = ReadAddr<uint64_t>(klass + 0x10);
    if (!isVaildPtr((long)namePtr)) return false;
    char buf[64] = {0};
    if (!_read(namePtr, buf, sizeof(buf) - 1)) return false;
    return strcmp(buf, want) == 0;
}

static float gMatrixBuf[16];
static uint64_t gMatCamObj = 0, gMatOff = 0;
static bool gMatCacheValid = false;

static void ESPClassNameOf(uint64_t obj, char *buf, size_t n)
{
    buf[0] = 0;
    if (!isVaildPtr((long)obj)) return;
    uint64_t k = ReadAddr<uint64_t>(obj);
    if (!isVaildPtr((long)k)) return;
    uint64_t np = ReadAddr<uint64_t>(k + 0x10);
    if (!isVaildPtr((long)np)) return;
    _read(np, buf, n - 1);
}

static char gDiagGameCls[64] = {0};
static char gDiagMatchCls[64] = {0};
static char gDiagMgrCls[64] = {0};
static char gDiagMgr20Cls[64] = {0};
static char gDiagMgr28Cls[64] = {0};
static int gDiagCamHits = 0, gDiagVpMats = 0, gDiagViewMats = 0, gDiagNatValid = 0;
static int gDiagViewTries = 0;

static float *ESPTryCameraObject(uint64_t camObj, const char *tag,
                                 uint64_t *outOff, bool *outValid)
{
    if (!isVaildPtr((long)camObj)) return NULL;
    uint64_t nat = ReadAddr<uint64_t>(camObj + 0x10);
    if (!isVaildPtr((long)nat)) return NULL;
    gDiagNatValid = 1;
    for (uint64_t mo = 0; mo <= 0x2000; mo += 4) {
        if (ESPMatrixScore(nat + mo) > 0 && _read(nat + mo, gMatrixBuf, sizeof(gMatrixBuf))) {
            gMatCamObj = camObj; gMatOff = mo; gMatCacheValid = true;
            gDiagVpMats++;
            NSLog(@"[Flork] MATRIX %s cam=0x%llx nat=0x%llx off=0x%llx",
                  tag, (unsigned long long)camObj, (unsigned long long)nat,
                  (unsigned long long)mo);
            *outOff = mo; *outValid = true;
            return gMatrixBuf;
        }
    }
    if (gDiagViewMats < 4 && gDiagViewTries < 4) {
        gDiagViewTries++;
        uint64_t vo = 0;
        if (ESPFindViewMatrixIn(nat, &vo)) {
            gDiagViewMats++;
            NSLog(@"[Flork] VIEW %s cam=0x%llx nat=0x%llx off=0x%llx",
                  tag, (unsigned long long)camObj, (unsigned long long)nat,
                  (unsigned long long)vo);
        }
    }
    static uint64_t loggedSampleNat = 0;
    if (loggedSampleNat != nat) {
        loggedSampleNat = nat;
        float s100[4] = {0}, sD8[4] = {0};
        bool ok100 = _read(nat + 0x100, s100, sizeof(s100));
        bool okD8 = _read(nat + 0xD8, sD8, sizeof(sD8));
        NSLog(@"[Flork] nat samples %s nat=0x%llx 0x100(ok=%d)=%.3f %.3f %.3f %.3f "
              @"0xD8(ok=%d)=%.3f %.3f %.3f %.3f",
              tag, (unsigned long long)nat, ok100 ? 1 : 0, s100[0], s100[1], s100[2], s100[3],
              okD8 ? 1 : 0, sD8[0], sD8[1], sD8[2], sD8[3]);
    }
    return NULL;
}

static float *ESPResolveViewMatrix(uint64_t matchGame, uint64_t camera,
                                   uint64_t *outOff, bool *outValid)
{
    *outValid = false;

    if (gMatCacheValid && gMatCamObj) {
        uint64_t nat = ReadAddr<uint64_t>(gMatCamObj + 0x10);
        if (isVaildPtr((long)nat) && ESPMatrixScore(nat + gMatOff) > 0 &&
            _read(nat + gMatOff, gMatrixBuf, sizeof(gMatrixBuf))) {
            *outOff = gMatOff; *outValid = true;
            return gMatrixBuf;
        }
        gMatCacheValid = false;
    }

    // Full diagnostics/scans are throttled so the 60 Hz HUD loop never spams
    // thousands of target reads per frame while the camera is unresolved.
    static CFAbsoluteTime lastScanTime = 0;
    static bool scannedOnce = false;
    CFAbsoluteTime now = CACurrentMediaTime();
    if (scannedOnce && now - lastScanTime < 0.25) return NULL;
    scannedOnce = true;
    lastScanTime = now;

    gDiagGameCls[0] = 0; gDiagMatchCls[0] = 0; gDiagMgrCls[0] = 0;
    gDiagMgr20Cls[0] = 0; gDiagMgr28Cls[0] = 0;
    gDiagCamHits = 0; gDiagVpMats = 0; gDiagViewMats = 0; gDiagNatValid = 0;
    gDiagViewTries = 0;

    // GameFacade static path: typeInfo -> static_fields (+0xB8)
    //   static+0x0 = CurrentGame, static+0x8 = CurrentMatchGame
    //   CurrentMatchGame+0xD8 = m_CameraControllerManager (dump.cs 1.135.1)
    uint64_t facadeRVA = ESPGetGameFacadeRVA();
    uint64_t facadeClass = ReadAddr<uint64_t>(Moudule_Base + facadeRVA);
    uint64_t staticBlock = ReadAddr<uint64_t>(facadeClass + 0xB8);
    uint64_t currentGame = ReadAddr<uint64_t>(staticBlock + 0x0);
    uint64_t currentMatchGame = ReadAddr<uint64_t>(staticBlock + 0x8);
    ESPClassNameOf(currentGame, gDiagGameCls, sizeof(gDiagGameCls));
    ESPClassNameOf(currentMatchGame, gDiagMatchCls, sizeof(gDiagMatchCls));
    NSLog(@"[Flork] facade rva=0x%llx class=0x%llx static=0x%llx "
          @"game=%s(0x%llx) match=%s(0x%llx) arg=0x%llx",
          (unsigned long long)facadeRVA, (unsigned long long)facadeClass,
          (unsigned long long)staticBlock, gDiagGameCls, (unsigned long long)currentGame,
          gDiagMatchCls, (unsigned long long)currentMatchGame,
          (unsigned long long)matchGame);

    uint64_t mg = isVaildPtr((long)currentMatchGame) ? currentMatchGame : matchGame;
    uint64_t mgr = ReadAddr<uint64_t>(mg + 0xD8);
    uint64_t c20 = ReadAddr<uint64_t>(mgr + 0x20);
    uint64_t c28 = ReadAddr<uint64_t>(mgr + 0x28);
    ESPClassNameOf(mgr, gDiagMgrCls, sizeof(gDiagMgrCls));
    ESPClassNameOf(c20, gDiagMgr20Cls, sizeof(gDiagMgr20Cls));
    ESPClassNameOf(c28, gDiagMgr28Cls, sizeof(gDiagMgr28Cls));
    NSLog(@"[Flork] mg=0x%llx mgr(+0xD8)=0x%llx '%s' "
          @"+20=0x%llx '%s' +28=0x%llx '%s'",
          (unsigned long long)mg, (unsigned long long)mgr, gDiagMgrCls,
          (unsigned long long)c20, gDiagMgr20Cls,
          (unsigned long long)c28, gDiagMgr28Cls);

    // 1) Direct candidates from the static path.
    uint64_t direct[3] = { camera, c20, c28 };
    const char *directTags[3] = { "camera", "mgr20", "mgr28" };
    for (int i = 0; i < 3; i++) {
        uint64_t cand = direct[i];
        if (i > 0) {
            if (!ESPObjectHasClass(cand, "Camera")) continue;
            gDiagCamHits++;
        }
        float *m = ESPTryCameraObject(cand, directTags[i], outOff, outValid);
        if (m) return m;
    }

    // 2) Scan the camera manager for managed Camera objects, including cameras
    //    owned by CameraControllerBase components (their camera is at +0x30).
    if (isVaildPtr((long)mgr)) {
        for (uint64_t bo = 0x8; bo <= 0x600; bo += 8) {
            uint64_t p = ReadAddr<uint64_t>(mgr + bo);
            if (!isVaildPtr((long)p)) continue;
            char cls[64] = {0};
            ESPClassNameOf(p, cls, sizeof(cls));
            bool isCamera = strcmp(cls, "Camera") == 0;
            if (isCamera) {
                gDiagCamHits++;
                char tag[32];
                snprintf(tag, sizeof(tag), "mgr+0x%llx", (unsigned long long)bo);
                float *m = ESPTryCameraObject(p, tag, outOff, outValid);
                if (m) return m;
            } else if (strstr(cls, "Camera") != NULL) {
                for (uint64_t o2 = 0x10; o2 <= 0x80; o2 += 8) {
                    uint64_t q = ReadAddr<uint64_t>(p + o2);
                    if (!ESPObjectHasClass(q, "Camera")) continue;
                    gDiagCamHits++;
                    char tag[48];
                    snprintf(tag, sizeof(tag), "mgr+0x%llx/+0x%llx",
                             (unsigned long long)bo, (unsigned long long)o2);
                    float *m = ESPTryCameraObject(q, tag, outOff, outValid);
                    if (m) return m;
                }
            }
        }
    }

    // 3) Fallback: scan CurrentMatchGame fields and GameFacade static fields
    //    for objects of class Camera.
    if (isVaildPtr((long)mg)) {
        for (uint64_t bo = 0x8; bo <= 0x2000; bo += 8) {
            uint64_t p = ReadAddr<uint64_t>(mg + bo);
            if (!ESPObjectHasClass(p, "Camera")) continue;
            gDiagCamHits++;
            char tag[32];
            snprintf(tag, sizeof(tag), "mg+0x%llx", (unsigned long long)bo);
            float *m = ESPTryCameraObject(p, tag, outOff, outValid);
            if (m) return m;
        }
    }
    if (isVaildPtr((long)staticBlock)) {
        for (uint64_t bo = 0x0; bo <= 0x400; bo += 8) {
            uint64_t p = ReadAddr<uint64_t>(staticBlock + bo);
            if (!ESPObjectHasClass(p, "Camera")) continue;
            gDiagCamHits++;
            char tag[32];
            snprintf(tag, sizeof(tag), "facade+0x%llx", (unsigned long long)bo);
            float *m = ESPTryCameraObject(p, tag, outOff, outValid);
            if (m) return m;
        }
    }

    NSLog(@"[Flork] matrix unresolved mg=0x%llx mgr=0x%llx camHits=%d natV=%d vp=%d vm=%d",
          (unsigned long long)mg, (unsigned long long)mgr, gDiagCamHits,
          gDiagNatValid, gDiagVpMats, gDiagViewMats);
    return NULL;
}

- (void)update_data
{
    static dispatch_once_t markerOnce;
    dispatch_once(&markerOnce, ^{
        NSLog(@"[Flork] offsets 1.135.1");
    });

    CFTimeInterval t = CACurrentMediaTime();
    CGSize size = self.bounds.size;
    CGFloat viewWidth = size.width;
    CGFloat viewHeight = size.height;

    NSMutableArray<NSValue *> *boxesMutable = [NSMutableArray arrayWithCapacity:16];
    int countObject = 0;

    static CFTimeInterval lastTargetCheck = 0;
    if (lastTargetCheck == 0 || t - lastTargetCheck >= 1.0) {
        lastTargetCheck = t;
        uint64_t base = (uint64_t)GetGameModule_Base((char*)"freefireth");
        if (base != Moudule_Base) {
            Moudule_Base = base;
            if (base != 0) {
                NSLog(@"[Flork] game module base 0x%llx", (unsigned long long)base);
            } else {
                NSLog(@"[Flork] waiting for freefireth/UnityFramework");
            }
        }
    }
    if (!isVaildPtr((long)Moudule_Base)) {
        char targetStatus[256] = {0};
        ESPGetTargetStatusText(targetStatus, sizeof(targetStatus));
        [self updateStatusText:[NSString stringWithUTF8String:targetStatus]];
        return;
    }

    uint64_t matchGame = getMatchGame(Moudule_Base);
    if (!isVaildPtr((long)matchGame)) {
        char targetStatus[256] = {0};
        ESPGetTargetStatusText(targetStatus, sizeof(targetStatus));
        NSString *target = [NSString stringWithUTF8String:targetStatus] ?: @"HUD active";
        int facadeState = ESPGetGameFacadeState();
        uint64_t facadeRVA = ESPGetGameFacadeRVA();
        bool confirmed = ESPIsGameFacadeConfirmed();
        bool scanning = ESPIsGameFacadeScanInProgress();
        NSString *detail = nil;

        if (confirmed) {
            if (facadeState == ESPGameFacadeStatePending) {
                detail = [NSString stringWithFormat:@"GameFacade ok; waiting for static fields...\nslot 0x%llx",
                          (unsigned long long)facadeRVA];
            } else {
                detail = [NSString stringWithFormat:@"GameFacade ok; waiting for a match...\nslot 0x%llx",
                          (unsigned long long)facadeRVA];
            }
        } else if (scanning) {
            // Progress advances every background chunk; refresh at most twice a
            // second so the label and log do not churn every frame.
            static CFTimeInterval lastScanStatusRefresh = 0;
            CFTimeInterval now = CACurrentMediaTime();
            if (lastScanStatusRefresh != 0 && now - lastScanStatusRefresh < 0.5) return;
            lastScanStatusRefresh = now;
            uint64_t scanned = 0, total = 0, probes = 0;
            ESPGetGameFacadeScanProgress(&scanned, &total, &probes);
            detail = [NSString stringWithFormat:@"Searching GameFacade (background scan)...\n%.1f / %.1f MB, %llu probes",
                      (double)scanned / 1048576.0, (double)total / 1048576.0,
                      (unsigned long long)probes];
        } else if (facadeState == ESPGameFacadeStateUninitialized) {
            detail = [NSString stringWithFormat:@"Resolving GameFacade...\nwaiting for IL2CPP metadata (slot 0x%llx)",
                      (unsigned long long)facadeRVA];
        } else if (facadeState == ESPGameFacadeStateWrongClass) {
            detail = [NSString stringWithFormat:@"GameFacade slot mismatch\nslot 0x%llx is not GameFacade",
                      (unsigned long long)facadeRVA];
        } else if (facadeState == ESPGameFacadeStatePending) {
            detail = [NSString stringWithFormat:@"GameFacade class ok; waiting for static fields...\nslot 0x%llx",
                      (unsigned long long)facadeRVA];
        } else if (facadeState == ESPGameFacadeStateInvalid) {
            detail = [NSString stringWithFormat:@"Resolving GameFacade...\nslot 0x%llx unreadable",
                      (unsigned long long)facadeRVA];
        } else {
            detail = [NSString stringWithFormat:@"Resolving GameFacade...\nslot 0x%llx state %d",
                      (unsigned long long)facadeRVA, facadeState];
        }
        [self updateStatusText:[NSString stringWithFormat:@"%@\n%@", target, detail]];
        return;
    }

    uint64_t camera = CameraMain(matchGame);
    if (!isVaildPtr((long)camera)) {
        [self updateStatusText:@"In match\nWaiting for camera..."];
        return;
    }

    uint64_t match = getMatch(matchGame);
    if (!isVaildPtr((long)match)) {
        [self updateStatusText:@"In match\nWaiting for match object..."];
        return;
    }

    uint64_t myPawnObject = getLocalPlayer(match);
    if (!isVaildPtr((long)myPawnObject)) {
        [self updateStatusText:@"In match\nWaiting for local player..."];
        return;
    }
    
    uint64_t mainCameraTransform = ReadAddr<uint64_t>(myPawnObject + 0x3F0);
    ESPTransformDiag myLocDiag;
    memset(&myLocDiag, 0, sizeof(myLocDiag));
    Vector3 myLocation;
    bool myLocChain = ESPGetTransformPositionDiag(mainCameraTransform, &myLocation, &myLocDiag);
    bool myLocationValid = myLocChain &&
        std::isfinite(myLocation.x) && std::isfinite(myLocation.y) && std::isfinite(myLocation.z) &&
        fabsf(myLocation.x) <= 100000.0f && fabsf(myLocation.y) <= 100000.0f &&
        fabsf(myLocation.z) <= 100000.0f &&
        (fabsf(myLocation.x) + fabsf(myLocation.y) + fabsf(myLocation.z)) >= 0.001f;

    static bool lastMyLocationValid = false;
    if (myLocationValid != lastMyLocationValid) {
        lastMyLocationValid = myLocationValid;
        if (myLocationValid) {
            NSLog(@"[Flork] myLocation=(%.2f,%.2f,%.2f) xform=0x%llx native=0x%llx state=0x%llx idx=%d steps=%d",
                  myLocation.x, myLocation.y, myLocation.z,
                  (unsigned long long)mainCameraTransform,
                  (unsigned long long)myLocDiag.nativeTransform,
                  (unsigned long long)myLocDiag.state, myLocDiag.index, myLocDiag.steps);
        } else {
            NSLog(@"[Flork] myLocation INVALID xform=0x%llx chain=%d stage=%d native=0x%llx "
                  @"state=0x%llx idxWord=0x%llx idx=%d nodeData=0x%llx parents=0x%llx "
                  @"steps=%d lastParent=%d raw=(%.2f,%.2f,%.2f)",
                  (unsigned long long)mainCameraTransform, myLocChain ? 1 : 0, myLocDiag.failStage,
                  (unsigned long long)myLocDiag.nativeTransform, (unsigned long long)myLocDiag.state,
                  (unsigned long long)myLocDiag.rawIndexWord, myLocDiag.index,
                  (unsigned long long)myLocDiag.nodeData, (unsigned long long)myLocDiag.parentIndices,
                  myLocDiag.steps, myLocDiag.lastParent,
                  myLocation.x, myLocation.y, myLocation.z);
        }
    }

    uint64_t trackedPlayers[ESP_MAX_MATCH_PLAYERS];
    char containerDiag[256] = {0};
    int coutValue = ESPCollectMatchPlayers(match, myPawnObject, trackedPlayers,
                                           ESP_MAX_MATCH_PLAYERS,
                                           containerDiag, sizeof(containerDiag));
    if (coutValue <= 0) {
        coutValue = ESPCollectPlayersFromList(match, trackedPlayers, ESP_MAX_MATCH_PLAYERS);
        NSLog(@"[Flork] fallback list collector -> %d", coutValue);
    }
    if (coutValue <= 0) {
        [self updateStatusText:[NSString stringWithFormat:@"In match\nNo players found\n%s",
                                  containerDiag[0] ? containerDiag : "cls=?"]];
        return;
    }

    uint64_t camMatrixOffset = 0;
    bool camMatrixValid = false;
    float *matrix = ESPResolveViewMatrix(matchGame, camera, &camMatrixOffset, &camMatrixValid);
    if (!camMatrixValid || !matrix) {
        [self updateStatusText:[NSString stringWithFormat:
            @"In match\ng=%s mg=%s\nmgr=%s 20=%s 28=%s\nhits=%d nat=%d vp=%d vm=%d p=%d",
            gDiagGameCls[0] ? gDiagGameCls : "?", gDiagMatchCls[0] ? gDiagMatchCls : "?",
            gDiagMgrCls[0] ? gDiagMgrCls : "?",
            gDiagMgr20Cls[0] ? gDiagMgr20Cls : "?",
            gDiagMgr28Cls[0] ? gDiagMgr28Cls : "?",
            gDiagCamHits, gDiagNatValid, gDiagVpMats, gDiagViewMats, coutValue]];
        return;
    }
    static uint64_t lastMatrixOffset = 0;
    if (camMatrixOffset != lastMatrixOffset) {
        lastMatrixOffset = camMatrixOffset;
        NSLog(@"[Flork] matrix offset=0x%llx", (unsigned long long)camMatrixOffset);
    }

    static bool loggedMatrix = false;
    if (!loggedMatrix) {
        loggedMatrix = true;
        NSLog(@"[Flork] matrix sample [0]=%.3f [5]=%.3f [11]=%.3f [14]=%.3f [15]=%.3f",
              matrix[0], matrix[5], matrix[11], matrix[14], matrix[15]);
    }

    if (!ESPIsBoneResolved()) {
        // Resolve the shared ITransformNode offsets using the local player first
        // (its skeleton is always loaded), then a few collected players.
        ESPEnsureBoneOffsets(myPawnObject, trackedPlayers, coutValue);
    }

    COW_GamePlay_PlayerID_o localId;
    memset(&localId, 0, sizeof(localId));
    bool localIdOk = ESPReadPlayerId(myPawnObject, &localId);
    COW_GamePlay_PlayerID_o playerIds[ESP_MAX_MATCH_PLAYERS];
    bool playerIdsOk[ESP_MAX_MATCH_PLAYERS];
    memset(playerIds, 0, sizeof(playerIds));
    memset(playerIdsOk, 0, sizeof(playerIdsOk));
    int localTeamMatches = 0;
    for (int i = 0; i < coutValue && i < ESP_MAX_MATCH_PLAYERS; i++) {
        uint64_t p = trackedPlayers[i];
        bool ok = ESPReadPlayerId(p, &playerIds[i]);
        playerIdsOk[i] = ok;
        if (ok && localIdOk && p != myPawnObject &&
            playerIds[i].m_TeamID == localId.m_TeamID) {
            localTeamMatches++;
        }
    }
    // Only trust m_TeamID for teammate filtering when it is a non-zero team id
    // shared by at most a full squad (<= 4 including the local player). If every
    // player appears to share it (e.g. all zero/wrong field), filtering would
    // hide everyone, so it is disabled for this frame.
    bool teamFilterUsable = localIdOk && localId.m_TeamID != 0 &&
                            localTeamMatches >= 1 && localTeamMatches <= 4;

    CFTimeInterval diagNow = CACurrentMediaTime();
    static CFTimeInterval lastDiagLog = 0;
    bool diagDue = (lastDiagLog == 0 || diagNow - lastDiagLog >= 2.0);
    if (diagDue) lastDiagLog = diagNow;
    static int lastFrameBoxCount = 0;
    bool detailDue = diagDue && lastFrameBoxCount == 0;
    int loggedPlayers = 0;

    int selfSkips = 0, invalidSkips = 0, teamSkips = 0, nameEmpty = 0;
    int headNodeFails = 0, toeNodeFails = 0, headPosFails = 0, toePosFails = 0;
    int w2sFails = 0, distSkips = 0, boxHeightSkips = 0;

    NSMutableArray<NSDictionary *> *labelsMutable = [NSMutableArray arrayWithCapacity:16];

    for (int pass = 0; pass < 2 && countObject == 0; pass++) {
      const bool relaxed = (pass == 1);
      if (relaxed) NSLog(@"[Flork] relaxed pass (no team filter, no distance cap)");
      if (viewWidth > 0 && viewHeight > 0) {
        for (int i = 0; i < coutValue; i++) {
            uint64_t PawnObject = trackedPlayers[i];
            if (!isVaildPtr((long)PawnObject)) {
                invalidSkips++;
                continue;
            }
            if (PawnObject == myPawnObject) {
                selfSkips++;
                continue;
            }

            COW_GamePlay_PlayerID_o pid = playerIds[i];
            bool pidOk = playerIdsOk[i];
            bool teamSkip = !relaxed && teamFilterUsable && pidOk && (pid.m_TeamID == localId.m_TeamID);

            NSString *Name = GetNickName(PawnObject);
            NSUInteger nameLen = Name.length;
            if (nameLen == 0) nameEmpty++;

            int CurHP = get_CurHP(PawnObject);
            int MaxHP = get_MaxHP(PawnObject);
            (void)CurHP;
            (void)MaxHP;

            int headOff = 0, toeOff = 0;
            ESPGetResolvedBoneOffsets(&headOff, &toeOff);
            Vector3 headWorld, toeWorld;
            ESPTransformDiag headDiag, toeDiag;
            memset(&headDiag, 0, sizeof(headDiag));
            memset(&toeDiag, 0, sizeof(toeDiag));
            bool headChain = false;
            bool toeChain = false;

            uint64_t headTransform = getHead(PawnObject);
            uint64_t toeTransform = getRightToeNode(PawnObject);
            if (!isVaildPtr((long)headTransform) || !isVaildPtr((long)toeTransform)) {
                Vector3 bh, bt;
                if (ESPBruteForceBones(PawnObject, &bh, &bt)) {
                    headWorld = bh;
                    toeWorld = bt;
                    headChain = toeChain = true;
                }
            }
            if (!headChain) {
                headChain = isVaildPtr((long)headTransform) &&
                            ESPGetTransformPositionDiag(headTransform, &headWorld, &headDiag);
            }
            if (!toeChain) {
                toeChain = isVaildPtr((long)toeTransform) &&
                           ESPGetTransformPositionDiag(toeTransform, &toeWorld, &toeDiag);
            }
            if (!headChain) headWorld = Vector3();
            if (!toeChain) toeWorld = Vector3();
            bool headPosOk = headChain &&
                std::isfinite(headWorld.x) && std::isfinite(headWorld.y) && std::isfinite(headWorld.z) &&
                fabsf(headWorld.x) <= 100000.0f && fabsf(headWorld.y) <= 100000.0f &&
                fabsf(headWorld.z) <= 100000.0f &&
                (fabsf(headWorld.x) + fabsf(headWorld.y) + fabsf(headWorld.z)) >= 0.001f;
            bool toePosOk = toeChain &&
                std::isfinite(toeWorld.x) && std::isfinite(toeWorld.y) && std::isfinite(toeWorld.z) &&
                fabsf(toeWorld.x) <= 100000.0f && fabsf(toeWorld.y) <= 100000.0f &&
                fabsf(toeWorld.z) <= 100000.0f &&
                (fabsf(toeWorld.x) + fabsf(toeWorld.y) + fabsf(toeWorld.z)) >= 0.001f;

            if (!toePosOk && headPosOk) {
                toeWorld = headWorld;
                toeWorld.y -= 1.75f;
                toePosOk = toeChain = true;
            }

            Vector3 headForScreen = headPosOk ? headWorld : Vector3();
            if (headPosOk) headForScreen.y += 0.2f;
            Vector3 toeForScreen = toePosOk ? toeWorld : Vector3();

            Vector3 w2sHead = WorldToScreen(headForScreen, matrix, viewWidth, viewHeight);
            Vector3 w2sToe = WorldToScreen(toeForScreen, matrix, viewWidth, viewHeight);
            bool w2sOk = std::isfinite(w2sHead.x) && std::isfinite(w2sHead.y) &&
                         std::isfinite(w2sToe.x) && std::isfinite(w2sToe.y);

            // Without a valid local-player position the distance test cannot be
            // trusted, so it is skipped instead of rejecting every player.
            float dis = myLocationValid ? Vector3::Distance(myLocation, headForScreen) : 0.0f;
            bool distOk = relaxed || !myLocationValid || (std::isfinite(dis) && dis <= 220.0f);

            float boxHeight = fabsf(w2sHead.y - w2sToe.y);
            float boxWidth = boxHeight * 0.5f;
            float x = w2sHead.x - boxWidth * 0.5f;
            float y = w2sHead.y;
            bool boxOk = w2sOk && std::isfinite(boxHeight) && std::isfinite(boxWidth) &&
                         std::isfinite(x) && std::isfinite(y) &&
                         boxHeight >= 0.5f && boxHeight <= viewHeight * 4.0f;

            const char *reason = "ok";
            if (teamSkip) {
                teamSkips++;
                reason = "team";
            } else if (!isVaildPtr((long)headTransform) && !headPosOk) {
                headNodeFails++;
                reason = "headNode";
            } else if (!isVaildPtr((long)toeTransform) && !toePosOk) {
                toeNodeFails++;
                reason = "toeNode";
            } else if (!headPosOk) {
                headPosFails++;
                reason = "headPos";
            } else if (!toePosOk) {
                toePosFails++;
                reason = "toePos";
            } else if (!w2sOk) {
                w2sFails++;
                reason = "w2s";
            } else if (!distOk) {
                distSkips++;
                reason = "dist";
            } else if (!boxOk) {
                boxHeightSkips++;
                reason = "boxHeight";
            }

            bool logThis = detailDue && (relaxed || pass == 0) && loggedPlayers < 3;
            if (logThis) {
                loggedPlayers++;
                NSLog(@"[Flork] p[%d] ptr=0x%llx reason=%s teamF=%d teamSkip=%d "
                      @"pidOk=%d{v=0x%x id=0x%x t=%u s=%u mask=0x%llx} "
                      @"headOff=0x%x toeOff=0x%x headT=0x%llx headChain=%d headStage=%d "
                      @"headPos=(%.2f,%.2f,%.2f) toeT=0x%llx toeChain=%d toeStage=%d "
                      @"toePos=(%.2f,%.2f,%.2f) w2sH=(%.1f,%.1f) w2sT=(%.1f,%.1f) "
                      @"dist=%.2f myLoc=%d boxH=%.2f boxW=%.2f nameLen=%lu",
                      i, (unsigned long long)PawnObject, reason,
                      teamFilterUsable ? 1 : 0, teamSkip ? 1 : 0,
                      pidOk ? 1 : 0, pid.m_Value, pid.m_ID,
                      (unsigned)pid.m_TeamID, (unsigned)pid.m_ShortID,
                      (unsigned long long)pid.m_IDMask,
                      headOff, toeOff, (unsigned long long)headTransform,
                      headChain ? 1 : 0, headDiag.failStage,
                      headWorld.x, headWorld.y, headWorld.z,
                      (unsigned long long)toeTransform,
                      toeChain ? 1 : 0, toeDiag.failStage,
                      toeWorld.x, toeWorld.y, toeWorld.z,
                      w2sHead.x, w2sHead.y, w2sToe.x, w2sToe.y,
                      dis, myLocationValid ? 1 : 0, boxHeight, boxWidth,
                      (unsigned long)nameLen);
            }

            if (strcmp(reason, "ok") != 0) continue;

            countObject++;

            ESPBox espBox;
            espBox.pos.x = x;
            espBox.pos.y = y;
            espBox.pos.z = 0.0f;
            espBox.width = boxWidth;
            espBox.height = boxHeight;
            
            NSValue *val = [NSValue valueWithBytes:&espBox objCType:@encode(ESPBox)];
            [boxesMutable addObject:val];
            [labelsMutable addObject:@{ @"name": Name ?: @"", @"hp": @(CurHP), @"maxhp": @(MaxHP) }];
        }
      }
    }
    lastFrameBoxCount = countObject;

    if (countObject == 0) {
        [self updateStatusText:[NSString stringWithFormat:
            @"In match\nview=%.0fx%.0f bones=%d\n%d found, 0 boxes (cam=0x%llx %s, myLoc=%s, teamF=%d, name0=%d)\n"
            @"skip: self=%d inv=%d team=%d headNode=%d toeNode=%d headPos=%d toePos=%d w2s=%d dist=%d h=%d",
            viewWidth, viewHeight, ESPIsBoneResolved() ? 1 : 0,
            coutValue, (unsigned long long)camMatrixOffset,
            camMatrixValid ? "ok" : "INVALID",
            myLocationValid ? "ok" : "bad",
            teamFilterUsable ? 1 : 0, nameEmpty,
            selfSkips, invalidSkips, teamSkips, headNodeFails, toeNodeFails,
            headPosFails, toePosFails, w2sFails, distSkips, boxHeightSkips]];
    } else {
        [self updateStatusText:@""];
    }

    static int lastLoggedBoxes = -1;
    if (diagDue || countObject != lastLoggedBoxes) {
        lastLoggedBoxes = countObject;
        int boneHead = 0, boneToe = 0;
        ESPGetResolvedBoneOffsets(&boneHead, &boneToe);
        NSLog(@"[Flork] summary players=%d boxes=%d self=%d inv=%d team=%d(name0=%d) "
              @"headNode=%d toeNode=%d headPos=%d toePos=%d w2s=%d dist=%d h=%d "
              @"camOff=0x%llx camValid=%d myLoc=%d boneOff=(0x%x,0x%x) "
              @"localId(ok=%d,v=0x%x,t=%u,s=%u) teamF=%d same=%d",
              coutValue, countObject, selfSkips, invalidSkips, teamSkips, nameEmpty,
              headNodeFails, toeNodeFails, headPosFails, toePosFails,
              w2sFails, distSkips, boxHeightSkips,
              (unsigned long long)camMatrixOffset, camMatrixValid ? 1 : 0,
              myLocationValid ? 1 : 0, boneHead, boneToe,
              localIdOk ? 1 : 0, localId.m_Value, (unsigned)localId.m_TeamID,
              (unsigned)localId.m_ShortID, teamFilterUsable ? 1 : 0,
              localTeamMatches);
    }

    static int lastCountObject = -1;
    if (countObject != lastCountObject) {
        lastCountObject = countObject;
        NSLog(@"[Flork] Count: %d", countObject);
    }
    
    [self setBoxes:boxesMutable labels:labelsMutable];
    [self setNeedsDisplay];
}


@end
