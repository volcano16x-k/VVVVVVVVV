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

#define ESP_MAT_CAND_MAX 16
#define ESP_MAT_SCAN_MAX 0x2000

static bool ESPMatFinite(const float m[16])
{
    for (int i = 0; i < 16; i++) {
        if (!std::isfinite(m[i]) || fabsf(m[i]) > 1000000.0f) return false;
    }
    return true;
}

static float ESPMatDet3(const float m[16])
{
    return m[0] * (m[5] * m[10] - m[9] * m[6])
         - m[4] * (m[1] * m[10] - m[9] * m[2])
         + m[8] * (m[1] * m[6] - m[5] * m[2]);
}

// Column-major 3x3 orthonormal columns + affine bottom row [0,0,0,1].
// Unity worldToCameraMatrix has det = -1 (z flipped); cameraToWorld has det = +1.
static bool ESPLooksLikeAffineOrtho(const float m[16])
{
    if (!ESPMatFinite(m)) return false;
    if (fabsf(m[3]) > 0.002f || fabsf(m[7]) > 0.002f ||
        fabsf(m[11]) > 0.002f || fabsf(m[15] - 1.0f) > 0.002f) return false;
    const float n0 = sqrtf(m[0] * m[0] + m[1] * m[1] + m[2] * m[2]);
    const float n1 = sqrtf(m[4] * m[4] + m[5] * m[5] + m[6] * m[6]);
    const float n2 = sqrtf(m[8] * m[8] + m[9] * m[9] + m[10] * m[10]);
    if (fabsf(n0 - 1.0f) > 0.03f || fabsf(n1 - 1.0f) > 0.03f ||
        fabsf(n2 - 1.0f) > 0.03f) return false;
    const float d01 = m[0] * m[4] + m[1] * m[5] + m[2] * m[6];
    const float d02 = m[0] * m[8] + m[1] * m[9] + m[2] * m[10];
    const float d12 = m[4] * m[8] + m[5] * m[9] + m[6] * m[10];
    if (fabsf(d01) > 0.03f || fabsf(d02) > 0.03f || fabsf(d12) > 0.03f) return false;
    return true;
}

// Standard perspective projection matrix in Unity's column-major layout.
static bool ESPLooksLikeProjection(const float m[16])
{
    if (!ESPMatFinite(m)) return false;
    if (fabsf(fabsf(m[11]) - 1.0f) > 0.02f) return false;
    if (fabsf(m[15]) > 0.01f) return false;
    if (fabsf(m[3]) > 0.01f || fabsf(m[7]) > 0.01f) return false;
    if (fabsf(m[0]) < 0.001f || fabsf(m[5]) < 0.001f) return false;
    if (fabsf(m[1]) > 0.01f || fabsf(m[4]) > 0.01f) return false;
    if (fabsf(m[8]) > 0.01f || fabsf(m[9]) > 0.01f) return false;
    if (fabsf(m[12]) > 0.2f || fabsf(m[13]) > 0.2f) return false;
    if (fabsf(m[10]) + fabsf(m[14]) < 0.0001f) return false;
    return true;
}

// Combined view-projection matrix: clip.w row (memory m[3], m[7], m[11]) is
// the unit camera forward vector in world space. This matches WorldToScreen().
static bool ESPMatrixCanProject(const float m[16])
{
    if (!ESPMatFinite(m)) return false;
    const float l = sqrtf(m[3] * m[3] + m[7] * m[7] + m[11] * m[11]);
    if (!(l > 0.8f && l < 1.25f)) return false;
    int nz = 0;
    for (int i = 0; i < 16; i++) if (fabsf(m[i]) > 0.000001f) nz++;
    if (nz < 6) return false;
    if (fabsf(m[0]) + fabsf(m[1]) + fabsf(m[4]) + fabsf(m[5]) < 0.0001f) return false;
    return true;
}

static bool ESPLooksLikeCombinedVP(const float m[16])
{
    if (!ESPMatrixCanProject(m)) return false;
    if (ESPLooksLikeProjection(m)) return false;
    return true;
}

static void ESPMultiply4x4(const float a[16], const float b[16], float out[16])
{
    float t[16];
    for (int c = 0; c < 4; c++) {
        for (int r = 0; r < 4; r++) {
            float s = 0.0f;
            for (int k = 0; k < 4; k++) s += a[k * 4 + r] * b[c * 4 + k];
            t[c * 4 + r] = s;
        }
    }
    memcpy(out, t, sizeof(t));
}

// Generic inverse of an affine orthonormal matrix (column-major).
static void ESPInvertAffineOrtho(const float m[16], float inv[16])
{
    float t[16];
    memset(t, 0, sizeof(t));
    for (int r = 0; r < 3; r++) {
        for (int c = 0; c < 3; c++) {
            t[c * 4 + r] = m[r * 4 + c];
        }
    }
    const float tx = m[12], ty = m[13], tz = m[14];
    for (int r = 0; r < 3; r++) {
        t[3 * 4 + r] = -(t[0 * 4 + r] * tx + t[1 * 4 + r] * ty + t[2 * 4 + r] * tz);
    }
    t[3] = 0.0f; t[7] = 0.0f; t[11] = 0.0f; t[15] = 1.0f;
    memcpy(inv, t, sizeof(t));
}

// View variants built from a stored affine matrix:
//   0 = raw matrix (typically Unity worldToCameraMatrix, det -1)
//   1 = inverse matrix (D3D-style worldToCamera / cameraToWorld inverse)
//   2 = inverse with z row negated (Unity worldToCamera from cameraToWorld)
static void ESPBuildViewVariant(const float rawView[16], int variant, float outView[16])
{
    if (variant == 0) {
        memcpy(outView, rawView, sizeof(float) * 16);
        return;
    }
    ESPInvertAffineOrtho(rawView, outView);
    if (variant == 2) {
        for (int col = 0; col < 4; col++) outView[col * 4 + 2] = -outView[col * 4 + 2];
    }
}

static bool ESPProjectPointXY(const float m[16], const Vector3 &p,
                              float viewW, float viewH, float *outX, float *outY)
{
    const float w = m[3] * p.x + m[7] * p.y + m[11] * p.z + m[15];
    if (!std::isfinite(w) || w <= 0.05f) return false;
    const float cx = (m[0] * p.x + m[4] * p.y + m[8] * p.z + m[12]) / w;
    const float cy = (m[1] * p.x + m[5] * p.y + m[9] * p.z + m[13]) / w;
    if (!std::isfinite(cx) || !std::isfinite(cy)) return false;
    if (outX) *outX = (0.5f + 0.5f * cx) * viewW;
    if (outY) *outY = (0.5f - 0.5f * cy) * viewH;
    return true;
}

// Checks that a candidate matrix projects the local player inside a generous
// on-screen margin. Wrong cameras (UI camera, stale/inverse matrix) reject.
static bool ESPLocalPointOnScreen(const float m[16], const Vector3 *localPos,
                                  bool localPosValid, float viewW, float viewH)
{
    if (!localPosValid || localPos == NULL) return false;
    float sx = 0.0f, sy = 0.0f;
    if (!ESPProjectPointXY(m, *localPos, viewW, viewH, &sx, &sy)) return false;
    if (viewW <= 0.0f || viewH <= 0.0f) return true;
    return sx >= -viewW * 0.25f && sx <= viewW * 1.25f &&
           sy >= -viewH * 0.25f && sy <= viewH * 1.25f;
}

static bool ESPReadTargetString(uint64_t addr, char *out, size_t outSize)
{
    if (out == NULL || outSize == 0) return false;
    out[0] = '\0';
    if (!isVaildPtr((long)addr)) return false;
    const size_t limit = outSize - 1;
    size_t pos = 0;
    while (pos < limit) {
        char chunk[16];
        size_t want = limit - pos;
        if (want > sizeof(chunk)) want = sizeof(chunk);
        bool ok = false;
        while (want >= 1) {
            if (_read(addr + pos, chunk, (int)want)) { ok = true; break; }
            want /= 2;
        }
        if (!ok) { out[pos] = '\0'; return pos > 0; }
        for (size_t i = 0; i < want; i++) {
            const char c = chunk[i];
            if (c == '\0') { out[pos] = '\0'; return true; }
            out[pos++] = c;
            if (pos >= limit) { out[pos] = '\0'; return true; }
        }
    }
    out[pos] = '\0';
    return true;
}

static void ESPClassStructName(uint64_t klass, char *buf, size_t n)
{
    if (buf == NULL || n == 0) return;
    buf[0] = '\0';
    if (!isVaildPtr((long)klass)) return;
    uint64_t np = ReadAddr<uint64_t>(klass + 0x10);
    if (!isVaildPtr((long)np)) return;
    if (!ESPReadTargetString(np, buf, n)) buf[0] = '\0';
}

static void ESPClassNameOf(uint64_t obj, char *buf, size_t n)
{
    if (buf == NULL || n == 0) return;
    buf[0] = '\0';
    if (!isVaildPtr((long)obj)) return;
    uint64_t k = ReadAddr<uint64_t>(obj);
    ESPClassStructName(k, buf, n);
}

static bool ESPObjectHasClass(uint64_t obj, const char *want)
{
    char buf[64];
    ESPClassNameOf(obj, buf, sizeof(buf));
    return buf[0] != '\0' && strcmp(buf, want) == 0;
}

static float gMatrixBuf[16];
static bool gMatCacheValid = false;
static bool gMatPickedWithLocal = false;

static char gDiagFacadeCls[64] = {0};
static char gDiagGameCls[64] = {0};
static char gDiagMatchCls[64] = {0};
static char gDiagMgrCls[64] = {0};
static char gDiagMgr20Cls[64] = {0};
static char gDiagMgr28Cls[64] = {0};
static uint64_t gDiagMgrOff = 0;
static int gDiagCamHits = 0, gDiagProjMats = 0, gDiagViewMats = 0, gDiagVpMats = 0;
static int gDiagNatValid = 0, gDiagLocalHit = 0, gDiagMatMode = 0, gDiagViewVariant = 0;

static uint64_t gMatCamObj = 0;
static uint64_t gMatVpOff = 0, gMatViewOff = 0, gMatProjOff = 0;
static int gMatMode = 0; // 1 = combined VP at native+VpOff, 2 = Projection * View
static int gMatViewVariant = 0;

typedef struct {
    uint64_t offs[ESP_MAT_CAND_MAX];
    int count;
} ESPMatrixOffsets;

typedef struct {
    ESPMatrixOffsets vp;
    ESPMatrixOffsets view;
    ESPMatrixOffsets proj;
} ESPNativeMatrixScan;

typedef struct {
    int mode;
    int viewVariant;
    uint64_t vpOff;
    uint64_t viewOff;
    uint64_t projOff;
    uint64_t nat;
    uint64_t camObj;
    bool localHit;
} ESPCameraMatrixPick;

static unsigned int ESPDiagHashU32(unsigned int h, uint64_t v)
{
    h ^= (unsigned int)(v & 0xffffffffu); h *= 16777619u;
    h ^= (unsigned int)(v >> 32); h *= 16777619u;
    return h;
}

static unsigned int ESPDiagHashStr(unsigned int h, const char *s)
{
    if (s == NULL) return h;
    while (*s) {
        h ^= (unsigned char)*s++;
        h *= 16777619u;
    }
    return h;
}

static void ESPAddMatrixOffset(ESPMatrixOffsets *list, uint64_t off)
{
    for (int i = 0; i < list->count; i++) {
        const uint64_t d = list->offs[i] > off ? list->offs[i] - off : off - list->offs[i];
        if (d < 16) return;
    }
    if (list->count < ESP_MAT_CAND_MAX) list->offs[list->count++] = off;
}

static void ESPClassifyNativeMatrix(const float m[16], ESPNativeMatrixScan *scan, uint64_t off)
{
    if (ESPLooksLikeProjection(m)) {
        ESPAddMatrixOffset(&scan->proj, off);
    } else if (ESPLooksLikeAffineOrtho(m)) {
        const float det = ESPMatDet3(m);
        if (fabsf(fabsf(det) - 1.0f) < 0.05f) {
            ESPAddMatrixOffset(&scan->view, off);
        }
    } else if (ESPLooksLikeCombinedVP(m)) {
        ESPAddMatrixOffset(&scan->vp, off);
    }
}

static void ESPScanNativeMatrices(uint64_t nat, ESPNativeMatrixScan *scan)
{
    memset(scan, 0, sizeof(*scan));
    // Batch the scan into 0x400-byte chunks (with a 0x40-byte overlap so a
    // 16-float matrix starting at the chunk boundary is still contiguous).
    // One VM read per chunk instead of ~2000 16-byte reads per camera.
    unsigned char buf[0x440];
    const uint64_t scanEnd = ESP_MAT_SCAN_MAX + 0x40;
    for (uint64_t chunk = 0; chunk < scanEnd; chunk += 0x400) {
        uint64_t want = scanEnd - chunk;
        if (want > sizeof(buf)) want = sizeof(buf);
        if (want < 0x40) break;
        const bool batchOk = _read(nat + chunk, buf, (int)want);
        const uint64_t lastOff = (chunk + 0x400 <= ESP_MAT_SCAN_MAX) ? (chunk + 0x400) : ESP_MAT_SCAN_MAX;
        for (uint64_t off = chunk; off <= lastOff; off += 4) {
            float m[16];
            if (batchOk) {
                memcpy(m, buf + (size_t)(off - chunk), sizeof(m));
            } else if (!_read(nat + off, m, sizeof(m))) {
                continue;
            }
            ESPClassifyNativeMatrix(m, scan, off);
        }
    }
}

static bool ESPTryCameraObjectMatrix(uint64_t camObj, const char *tag,
                                     const Vector3 *localPos, bool localPosValid,
                                     float viewW, float viewH,
                                     ESPCameraMatrixPick *pick, float outMatrix[16])
{
    memset(pick, 0, sizeof(*pick));
    if (!ESPObjectHasClass(camObj, "Camera")) return false;
    const uint64_t nat = ReadAddr<uint64_t>(camObj + 0x10);
    if (!isVaildPtr((long)nat)) return false;
    pick->camObj = camObj;
    pick->nat = nat;
    gDiagNatValid++;

    ESPNativeMatrixScan scan;
    ESPScanNativeMatrices(nat, &scan);
    gDiagProjMats += scan.proj.count;
    gDiagViewMats += scan.view.count;
    gDiagVpMats += scan.vp.count;

    unsigned int scanHash = 2166136261u;
    scanHash = ESPDiagHashU32(scanHash, (uint64_t)scan.proj.count);
    scanHash = ESPDiagHashU32(scanHash, (uint64_t)scan.view.count);
    scanHash = ESPDiagHashU32(scanHash, (uint64_t)scan.vp.count);
    for (int i = 0; i < scan.proj.count; i++) scanHash = ESPDiagHashU32(scanHash, scan.proj.offs[i]);
    for (int i = 0; i < scan.view.count; i++) scanHash = ESPDiagHashU32(scanHash, scan.view.offs[i]);
    for (int i = 0; i < scan.vp.count; i++) scanHash = ESPDiagHashU32(scanHash, scan.vp.offs[i]);
    static uint64_t sLastScanNat = 0;
    static unsigned int sLastScanHash = 0;
    if (sLastScanNat != nat || sLastScanHash != scanHash) {
        sLastScanNat = nat;
        sLastScanHash = scanHash;
        NSLog(@"[Flork] native scan %s cam=0x%llx nat=0x%llx proj=%d@0x%llx view=%d@0x%llx vp=%d@0x%llx",
              tag, (unsigned long long)camObj, (unsigned long long)nat,
              scan.proj.count, (unsigned long long)(scan.proj.count ? scan.proj.offs[0] : 0),
              scan.view.count, (unsigned long long)(scan.view.count ? scan.view.offs[0] : 0),
              scan.vp.count, (unsigned long long)(scan.vp.count ? scan.vp.offs[0] : 0));
        for (int i = 1; i < scan.proj.count; i++)
            NSLog(@"[Flork]   proj[%d]=0x%llx", i, (unsigned long long)scan.proj.offs[i]);
        for (int i = 1; i < scan.view.count; i++)
            NSLog(@"[Flork]   view[%d]=0x%llx", i, (unsigned long long)scan.view.offs[i]);
        for (int i = 1; i < scan.vp.count; i++)
            NSLog(@"[Flork]   vp[%d]=0x%llx", i, (unsigned long long)scan.vp.offs[i]);
    }

    bool haveFallback = false;
    float fallback[16];
    ESPCameraMatrixPick fallbackPick;
    memset(&fallbackPick, 0, sizeof(fallbackPick));
    fallbackPick.camObj = camObj;
    fallbackPick.nat = nat;

    // 1) Direct combined view-projection matrices stored in the native Camera.
    for (int i = 0; i < scan.vp.count; i++) {
        const uint64_t off = scan.vp.offs[i];
        float m[16];
        if (!_read(nat + off, m, sizeof(m)) || !ESPLooksLikeCombinedVP(m)) continue;
        if (ESPLocalPointOnScreen(m, localPos, localPosValid, viewW, viewH)) {
            pick->mode = 1;
            pick->vpOff = off;
            pick->localHit = true;
            memcpy(outMatrix, m, sizeof(m));
            return true;
        }
        if (!haveFallback) {
            haveFallback = true;
            memcpy(fallback, m, sizeof(m));
            fallbackPick.mode = 1;
            fallbackPick.vpOff = off;
        }
    }

    // 2) Compose Projection * View. Canonical Unity conventions are tried
    //    first, then generic inverse/flip-z variants for other storage layouts.
    for (int vi = 0; vi < scan.view.count; vi++) {
        const uint64_t voff = scan.view.offs[vi];
        float rawView[16];
        if (!_read(nat + voff, rawView, sizeof(rawView)) || !ESPLooksLikeAffineOrtho(rawView)) continue;
        const float det = ESPMatDet3(rawView);
        if (fabsf(fabsf(det) - 1.0f) > 0.05f) continue;
        int order[3];
        if (det > 0.0f) { order[0] = 2; order[1] = 0; order[2] = 1; }
        else { order[0] = 0; order[1] = 1; order[2] = 2; }
        for (int oi = 0; oi < 3; oi++) {
            const int variant = order[oi];
            float view[16];
            ESPBuildViewVariant(rawView, variant, view);
            for (int pi = 0; pi < scan.proj.count; pi++) {
                const uint64_t poff = scan.proj.offs[pi];
                float pm[16];
                if (!_read(nat + poff, pm, sizeof(pm)) || !ESPLooksLikeProjection(pm)) continue;
                float vp[16];
                ESPMultiply4x4(pm, view, vp);
                if (!ESPMatrixCanProject(vp)) continue;
                if (ESPLocalPointOnScreen(vp, localPos, localPosValid, viewW, viewH)) {
                    pick->mode = 2;
                    pick->viewVariant = variant;
                    pick->viewOff = voff;
                    pick->projOff = poff;
                    pick->localHit = true;
                    memcpy(outMatrix, vp, sizeof(vp));
                    return true;
                }
                if (!haveFallback) {
                    haveFallback = true;
                    memcpy(fallback, vp, sizeof(fallback));
                    fallbackPick.mode = 2;
                    fallbackPick.viewVariant = variant;
                    fallbackPick.viewOff = voff;
                    fallbackPick.projOff = poff;
                }
            }
        }
    }

    if (haveFallback) {
        *pick = fallbackPick;
        memcpy(outMatrix, fallback, sizeof(fallback));
        return true;
    }

    static uint64_t sLastSampleNat = 0;
    if (sLastSampleNat != nat) {
        sLastSampleNat = nat;
        float s100[4] = {0}, sD8[4] = {0}, s140[4] = {0};
        bool ok100 = _read(nat + 0x100, s100, sizeof(s100));
        bool okD8 = _read(nat + 0xD8, sD8, sizeof(sD8));
        bool ok140 = _read(nat + 0x140, s140, sizeof(s140));
        NSLog(@"[Flork] nat samples %s nat=0x%llx 0x100(ok=%d)=%.3f %.3f %.3f %.3f "
              @"0xD8(ok=%d)=%.3f %.3f %.3f %.3f 0x140(ok=%d)=%.3f %.3f %.3f %.3f",
              tag, (unsigned long long)nat, ok100 ? 1 : 0, s100[0], s100[1], s100[2], s100[3],
              okD8 ? 1 : 0, sD8[0], sD8[1], sD8[2], sD8[3],
              ok140 ? 1 : 0, s140[0], s140[1], s140[2], s140[3]);
    }
    return false;
}

static bool ESPValidateCachedMatrix(const Vector3 *localPos, bool localPosValid,
                                    float viewW, float viewH)
{
    if (!gMatCacheValid || gMatCamObj == 0) return false;
    const uint64_t nat = ReadAddr<uint64_t>(gMatCamObj + 0x10);
    if (!isVaildPtr((long)nat)) return false;
    float vp[16];
    if (gMatMode == 1) {
        if (!_read(nat + gMatVpOff, vp, sizeof(vp)) || !ESPLooksLikeCombinedVP(vp)) return false;
    } else if (gMatMode == 2) {
        float rawView[16], pm[16];
        if (!_read(nat + gMatViewOff, rawView, sizeof(rawView)) ||
            !_read(nat + gMatProjOff, pm, sizeof(pm))) return false;
        if (!ESPLooksLikeAffineOrtho(rawView) || !ESPLooksLikeProjection(pm)) return false;
        const float det = ESPMatDet3(rawView);
        if (fabsf(fabsf(det) - 1.0f) > 0.05f) return false;
        float view[16];
        ESPBuildViewVariant(rawView, gMatViewVariant, view);
        ESPMultiply4x4(pm, view, vp);
        if (!ESPMatrixCanProject(vp)) return false;
    } else {
        return false;
    }
    if (gMatPickedWithLocal && localPosValid && localPos != NULL &&
        !ESPLocalPointOnScreen(vp, localPos, true, viewW, viewH)) {
        return false;
    }
    memcpy(gMatrixBuf, vp, sizeof(gMatrixBuf));
    return true;
}

static void ESPStoreMatrixPick(const ESPCameraMatrixPick *pick, const float matrix[16],
                               const Vector3 *localPos, bool localPosValid,
                               float viewW, float viewH, uint64_t *outOff, bool *outValid)
{
    gMatCamObj = pick->camObj;
    gMatMode = pick->mode;
    gMatViewVariant = pick->viewVariant;
    gMatVpOff = pick->vpOff;
    gMatViewOff = pick->viewOff;
    gMatProjOff = pick->projOff;
    gMatPickedWithLocal = pick->localHit;
    memcpy(gMatrixBuf, matrix, sizeof(gMatrixBuf));
    gMatCacheValid = true;
    if (outOff) *outOff = (pick->mode == 1) ? pick->vpOff : pick->projOff;
    if (outValid) *outValid = true;
    gDiagMatMode = pick->mode;
    gDiagViewVariant = pick->viewVariant;
    gDiagLocalHit = pick->localHit ? 1 : 0;

    float lx = 0.0f, ly = 0.0f;
    if (localPosValid && localPos != NULL) {
        ESPProjectPointXY(matrix, *localPos, viewW, viewH, &lx, &ly);
    }
    static uint64_t sLogCam = 0;
    static int sLogMode = -1, sLogVariant = -1;
    static uint64_t sLogVp = 0, sLogView = 0, sLogProj = 0;
    if (sLogCam == pick->camObj && sLogMode == pick->mode &&
        sLogVariant == pick->viewVariant &&
        sLogVp == pick->vpOff && sLogView == pick->viewOff && sLogProj == pick->projOff) {
        return;
    }
    sLogCam = pick->camObj; sLogMode = pick->mode; sLogVariant = pick->viewVariant;
    sLogVp = pick->vpOff; sLogView = pick->viewOff; sLogProj = pick->projOff;
    NSLog(@"[Flork] MATRIX OK cam=0x%llx nat=0x%llx mode=%d vv=%d vp=0x%llx view=0x%llx proj=0x%llx "
          @"localHit=%d local=(%.1f,%.1f) "
          @"m=[%.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f]",
          (unsigned long long)pick->camObj, (unsigned long long)pick->nat,
          pick->mode, pick->viewVariant, (unsigned long long)pick->vpOff,
          (unsigned long long)pick->viewOff, (unsigned long long)pick->projOff,
          pick->localHit ? 1 : 0, lx, ly,
          matrix[0], matrix[1], matrix[2], matrix[3], matrix[4], matrix[5], matrix[6], matrix[7],
          matrix[8], matrix[9], matrix[10], matrix[11], matrix[12], matrix[13], matrix[14], matrix[15]);
}

static void ESPAddCameraCandidate(uint64_t *cams, char tags[][40], int *count,
                                  uint64_t p, const char *tag)
{
    if (!isVaildPtr((long)p) || *count >= ESP_MAT_CAND_MAX) return;
    for (int i = 0; i < *count; i++) if (cams[i] == p) return;
    cams[*count] = p;
    snprintf(tags[*count], 40, "%s", tag);
    (*count)++;
}

static void ESPLogDiagState(long long facadeRVA, uint64_t facadeClass, uint64_t staticBlock,
                            uint64_t currentGame, uint64_t currentMatchGame, uint64_t matchGame,
                            uint64_t mg, uint64_t mgrE0, const char *clsE0,
                            uint64_t mgrD8, const char *clsD8)
{
    unsigned int h = 2166136261u;
    h = ESPDiagHashU32(h, (uint64_t)facadeRVA);
    h = ESPDiagHashU32(h, facadeClass);
    h = ESPDiagHashU32(h, staticBlock);
    h = ESPDiagHashU32(h, currentGame);
    h = ESPDiagHashU32(h, currentMatchGame);
    h = ESPDiagHashU32(h, matchGame);
    h = ESPDiagHashU32(h, mg);
    h = ESPDiagHashU32(h, mgrE0);
    h = ESPDiagHashU32(h, mgrD8);
    h = ESPDiagHashStr(h, clsE0);
    h = ESPDiagHashStr(h, clsD8);
    h = ESPDiagHashStr(h, gDiagFacadeCls);
    h = ESPDiagHashStr(h, gDiagGameCls);
    h = ESPDiagHashStr(h, gDiagMatchCls);
    static unsigned int sLastHash = 0;
    static CFAbsoluteTime sLastLog = 0;
    const CFAbsoluteTime now = CACurrentMediaTime();
    if (sLastHash == h && now - sLastLog < 5.0) return;
    sLastHash = h;
    sLastLog = now;
    NSLog(@"[Flork] facade rva=0x%llx class=0x%llx(%s) static=0x%llx "
          @"game=%s(0x%llx) match=%s(0x%llx) arg=0x%llx mg=0x%llx "
          @"+E0=0x%llx(%s) +D8=0x%llx(%s)",
          (unsigned long long)facadeRVA, (unsigned long long)facadeClass, gDiagFacadeCls,
          (unsigned long long)staticBlock, gDiagGameCls, (unsigned long long)currentGame,
          gDiagMatchCls, (unsigned long long)currentMatchGame, (unsigned long long)matchGame,
          (unsigned long long)mg, (unsigned long long)mgrE0, clsE0,
          (unsigned long long)mgrD8, clsD8);
}

static void ESPCollectManagerCameras(uint64_t mgr, uint64_t *camCand,
                                     char camTag[][40], int *camCount)
{
    for (uint64_t bo = 0x8; bo <= 0x600; bo += 8) {
        uint64_t p = ReadAddr<uint64_t>(mgr + bo);
        if (!isVaildPtr((long)p)) continue;
        char cls[64] = {0};
        ESPClassNameOf(p, cls, sizeof(cls));
        if (strcmp(cls, "Camera") == 0) {
            gDiagCamHits++;
            char tag[40];
            snprintf(tag, sizeof(tag), "mgr+0x%llx", (unsigned long long)bo);
            ESPAddCameraCandidate(camCand, camTag, camCount, p, tag);
            continue;
        }
        if (strstr(cls, "Camera") == NULL) continue;

        const size_t clsLen = strlen(cls);
        if (clsLen >= 2 && strcmp(cls + clsLen - 2, "[]") == 0) {
            const int len = ReadAddr<int>(p + 0x18);
            const uint64_t items = ReadAddr<uint64_t>(p + 0x20);
            if (len <= 0 || len > 16 || !isVaildPtr((long)items)) continue;
            for (int i = 0; i < len; i++) {
                uint64_t controller = ReadAddr<uint64_t>(items + 0x20 + 8 * i);
                if (!isVaildPtr((long)controller)) continue;
                char ccls[64] = {0};
                ESPClassNameOf(controller, ccls, sizeof(ccls));
                const bool isCamera = (strcmp(ccls, "Camera") == 0);
                if (isCamera) {
                    gDiagCamHits++;
                    char tag[40];
                    snprintf(tag, sizeof(tag), "mgr+0x%llx[%d]", (unsigned long long)bo, i);
                    ESPAddCameraCandidate(camCand, camTag, camCount, controller, tag);
                    continue;
                }
                // CameraControllerBase stores its Camera at +0x30; scan the
                // element regardless of subclass name since some controller
                // subclasses are obfuscated/not named *Camera*.
                for (uint64_t o2 = 0x10; o2 <= 0x80; o2 += 8) {
                    uint64_t q = ReadAddr<uint64_t>(controller + o2);
                    if (!ESPObjectHasClass(q, "Camera")) continue;
                    gDiagCamHits++;
                    char tag[40];
                    snprintf(tag, sizeof(tag), "mgr+0x%llx[%d]+0x%llx",
                             (unsigned long long)bo, i, (unsigned long long)o2);
                    ESPAddCameraCandidate(camCand, camTag, camCount, q, tag);
                }
            }
        } else {
            for (uint64_t o2 = 0x10; o2 <= 0x80; o2 += 8) {
                uint64_t q = ReadAddr<uint64_t>(p + o2);
                if (!ESPObjectHasClass(q, "Camera")) continue;
                gDiagCamHits++;
                char tag[40];
                snprintf(tag, sizeof(tag), "mgr+0x%llx/+0x%llx",
                         (unsigned long long)bo, (unsigned long long)o2);
                ESPAddCameraCandidate(camCand, camTag, camCount, q, tag);
            }
        }
    }
}

static float *ESPResolveViewMatrix(uint64_t matchGame, uint64_t camera,
                                   const Vector3 *localPos, bool localPosValid,
                                   float viewW, float viewH,
                                   uint64_t *outOff, bool *outValid)
{
    *outValid = false;
    if (outOff) *outOff = 0;

    if (gMatCacheValid) {
        if (ESPValidateCachedMatrix(localPos, localPosValid, viewW, viewH)) {
            if (outOff) *outOff = (gMatMode == 1) ? gMatVpOff : gMatProjOff;
            *outValid = true;
            gDiagMatMode = gMatMode;
            gDiagViewVariant = gMatViewVariant;
            gDiagLocalHit = gMatPickedWithLocal ? 1 : 0;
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

    gDiagFacadeCls[0] = 0;
    gDiagGameCls[0] = 0; gDiagMatchCls[0] = 0; gDiagMgrCls[0] = 0;
    gDiagMgr20Cls[0] = 0; gDiagMgr28Cls[0] = 0; gDiagMgrOff = 0;
    gDiagCamHits = 0; gDiagProjMats = 0; gDiagViewMats = 0; gDiagVpMats = 0;
    gDiagNatValid = 0; gDiagLocalHit = 0; gDiagMatMode = 0; gDiagViewVariant = 0;

    // GameFacade static path (verified at runtime: Il2CppClass name GameFacade):
    //   static_fields (+0xB8) +0x0 = CurrentGame, +0x8 = CurrentMatchGame
    // The true 1.135.1 dump (metadata v31 + UnityFramework) confirms:
    //   MatchGame +0xD8 = m_GRIDataPool, +0xE0 = m_CameraControllerManager
    //   EIJPMNHLIFK : DFJGMFPBCJG : GNFCCFLANDF : MatchGame
    //   CameraControllerManager +0x20/+0x28 = Camera, +0x40 = CameraControllerBase[]
    //   CameraControllerBase +0x30 = protected Camera
    // The old GameLogic CameraMain(+0xD8) reads GRIDataPool, so camera/matrix are
    // resolved here via +0xE0 with class verification and field-scan fallbacks.
    const uint64_t facadeRVA = ESPGetGameFacadeRVA();
    const uint64_t facadeClass = ReadAddr<uint64_t>(Moudule_Base + facadeRVA);
    ESPClassStructName(facadeClass, gDiagFacadeCls, sizeof(gDiagFacadeCls));
    const uint64_t staticBlock = ReadAddr<uint64_t>(facadeClass + 0xB8);
    const uint64_t currentGame = ReadAddr<uint64_t>(staticBlock + 0x0);
    const uint64_t currentMatchGame = ReadAddr<uint64_t>(staticBlock + 0x8);
    ESPClassNameOf(currentGame, gDiagGameCls, sizeof(gDiagGameCls));
    ESPClassNameOf(currentMatchGame, gDiagMatchCls, sizeof(gDiagMatchCls));

    uint64_t mg = isVaildPtr((long)currentMatchGame) ? currentMatchGame : matchGame;
    if (!isVaildPtr((long)mg)) mg = matchGame;
    const uint64_t mgrE0 = isVaildPtr((long)mg) ? ReadAddr<uint64_t>(mg + 0xE0) : 0;
    const uint64_t mgrD8 = isVaildPtr((long)mg) ? ReadAddr<uint64_t>(mg + 0xD8) : 0;
    char clsE0[64] = {0}, clsD8[64] = {0};
    ESPClassNameOf(mgrE0, clsE0, sizeof(clsE0));
    ESPClassNameOf(mgrD8, clsD8, sizeof(clsD8));
    ESPLogDiagState((long long)facadeRVA, facadeClass, staticBlock, currentGame,
                    currentMatchGame, matchGame, mg, mgrE0, clsE0, mgrD8, clsD8);

    uint64_t mgr = 0;
    if (strcmp(clsE0, "CameraControllerManager") == 0) {
        mgr = mgrE0; gDiagMgrOff = 0xE0;
    } else if (strcmp(clsD8, "CameraControllerManager") == 0) {
        mgr = mgrD8; gDiagMgrOff = 0xD8;
    }
    if (mgr == 0 && isVaildPtr((long)mg)) {
        for (uint64_t bo = 0x8; bo <= 0x1000; bo += 8) {
            uint64_t p = ReadAddr<uint64_t>(mg + bo);
            if (!isVaildPtr((long)p)) continue;
            char cls[64] = {0};
            ESPClassNameOf(p, cls, sizeof(cls));
            if (strcmp(cls, "CameraControllerManager") == 0) {
                mgr = p; gDiagMgrOff = bo;
                break;
            }
        }
    }
    if (mgr == 0) {
        if (isVaildPtr((long)mgrE0)) { mgr = mgrE0; gDiagMgrOff = 0xE0; }
        else if (isVaildPtr((long)mgrD8)) { mgr = mgrD8; gDiagMgrOff = 0xD8; }
    }
    if (isVaildPtr((long)mgr)) ESPClassNameOf(mgr, gDiagMgrCls, sizeof(gDiagMgrCls));

    const uint64_t c20 = isVaildPtr((long)mgr) ? ReadAddr<uint64_t>(mgr + 0x20) : 0;
    const uint64_t c28 = isVaildPtr((long)mgr) ? ReadAddr<uint64_t>(mgr + 0x28) : 0;
    ESPClassNameOf(c20, gDiagMgr20Cls, sizeof(gDiagMgr20Cls));
    ESPClassNameOf(c28, gDiagMgr28Cls, sizeof(gDiagMgr28Cls));
    static uint64_t sLastMgrLog = 0;
    static unsigned int sLastMgrHash = 0;
    unsigned int mgrHash = ESPDiagHashU32(2166136261u, mgr);
    mgrHash = ESPDiagHashU32(mgrHash, c20);
    mgrHash = ESPDiagHashU32(mgrHash, c28);
    mgrHash = ESPDiagHashStr(mgrHash, gDiagMgrCls);
    mgrHash = ESPDiagHashStr(mgrHash, gDiagMgr20Cls);
    mgrHash = ESPDiagHashStr(mgrHash, gDiagMgr28Cls);
    if (sLastMgrLog != mgr || sLastMgrHash != mgrHash) {
        sLastMgrLog = mgr; sLastMgrHash = mgrHash;
        NSLog(@"[Flork] mgr(+0x%llx)=0x%llx '%s' +20=0x%llx '%s' +28=0x%llx '%s'",
              (unsigned long long)gDiagMgrOff, (unsigned long long)mgr, gDiagMgrCls,
              (unsigned long long)c20, gDiagMgr20Cls,
              (unsigned long long)c28, gDiagMgr28Cls);
    }

    uint64_t camCand[ESP_MAT_CAND_MAX];
    char camTag[ESP_MAT_CAND_MAX][40];
    int camCount = 0;

    if (ESPObjectHasClass(camera, "Camera")) {
        gDiagCamHits++;
        ESPAddCameraCandidate(camCand, camTag, &camCount, camera, "arg");
    }
    if (ESPObjectHasClass(c20, "Camera")) {
        gDiagCamHits++;
        ESPAddCameraCandidate(camCand, camTag, &camCount, c20, "mgr+0x20");
    }
    if (ESPObjectHasClass(c28, "Camera")) {
        gDiagCamHits++;
        ESPAddCameraCandidate(camCand, camTag, &camCount, c28, "mgr+0x28");
    }
    if (isVaildPtr((long)mgr)) {
        ESPCollectManagerCameras(mgr, camCand, camTag, &camCount);
    }
    if (camCount == 0 && isVaildPtr((long)mg)) {
        for (uint64_t bo = 0x8; bo <= 0x1000; bo += 8) {
            uint64_t p = ReadAddr<uint64_t>(mg + bo);
            if (!ESPObjectHasClass(p, "Camera")) continue;
            gDiagCamHits++;
            char tag[40];
            snprintf(tag, sizeof(tag), "mg+0x%llx", (unsigned long long)bo);
            ESPAddCameraCandidate(camCand, camTag, &camCount, p, tag);
        }
    }
    if (camCount == 0 && isVaildPtr((long)staticBlock)) {
        for (uint64_t bo = 0x0; bo <= 0x400; bo += 8) {
            uint64_t p = ReadAddr<uint64_t>(staticBlock + bo);
            if (!ESPObjectHasClass(p, "Camera")) continue;
            gDiagCamHits++;
            char tag[40];
            snprintf(tag, sizeof(tag), "facade+0x%llx", (unsigned long long)bo);
            ESPAddCameraCandidate(camCand, camTag, &camCount, p, tag);
        }
    }

    bool haveFallback = false;
    ESPCameraMatrixPick fallbackPick;
    float fallbackMatrix[16];
    memset(&fallbackPick, 0, sizeof(fallbackPick));
    memset(fallbackMatrix, 0, sizeof(fallbackMatrix));

    for (int i = 0; i < camCount; i++) {
        ESPCameraMatrixPick pick;
        float m[16];
        if (!ESPTryCameraObjectMatrix(camCand[i], camTag[i], localPos, localPosValid,
                                      viewW, viewH, &pick, m)) continue;
        if (pick.localHit) {
            ESPStoreMatrixPick(&pick, m, localPos, localPosValid, viewW, viewH, outOff, outValid);
            return gMatrixBuf;
        }
        if (!haveFallback) {
            haveFallback = true;
            fallbackPick = pick;
            memcpy(fallbackMatrix, m, sizeof(fallbackMatrix));
        }
    }
    if (haveFallback) {
        ESPStoreMatrixPick(&fallbackPick, fallbackMatrix, localPos, localPosValid,
                           viewW, viewH, outOff, outValid);
        return gMatrixBuf;
    }

    static CFAbsoluteTime sLastUnresolvedLog = 0;
    if (now - sLastUnresolvedLog >= 2.0) {
        sLastUnresolvedLog = now;
        NSLog(@"[Flork] matrix unresolved mg=0x%llx mgr=0x%llx camHits=%d camCand=%d "
              @"natV=%d proj=%d view=%d vp=%d mode=%d/%d localHit=%d",
              (unsigned long long)mg, (unsigned long long)mgr, gDiagCamHits, camCount,
              gDiagNatValid, gDiagProjMats, gDiagViewMats, gDiagVpMats,
              gDiagMatMode, gDiagViewVariant, gDiagLocalHit);
    }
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
    float *matrix = ESPResolveViewMatrix(matchGame, camera,
                                         &myLocation, myLocationValid,
                                         (float)viewWidth, (float)viewHeight,
                                         &camMatrixOffset, &camMatrixValid);
    if (!camMatrixValid || !matrix) {
        [self updateStatusText:[NSString stringWithFormat:
            @"In match g=%s mg=%s\nmgr+0x%llx=%s 20=%s 28=%s\n"
             @"hits=%d nat=%d p/v/vp=%d/%d/%d mode=%d/%d loc=%d p=%d",
            gDiagGameCls[0] ? gDiagGameCls : "?", gDiagMatchCls[0] ? gDiagMatchCls : "?",
            (unsigned long long)gDiagMgrOff,
            gDiagMgrCls[0] ? gDiagMgrCls : "?",
            gDiagMgr20Cls[0] ? gDiagMgr20Cls : "?",
            gDiagMgr28Cls[0] ? gDiagMgr28Cls : "?",
            gDiagCamHits, gDiagNatValid,
            gDiagProjMats, gDiagViewMats, gDiagVpMats,
            gDiagMatMode, gDiagViewVariant, gDiagLocalHit, coutValue]];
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
