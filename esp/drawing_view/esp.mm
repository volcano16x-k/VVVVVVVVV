#import "esp.h"
#import <cmath>

#define sWidth  [UIScreen mainScreen].bounds.size.width
#define sHeight [UIScreen mainScreen].bounds.size.height

@interface ESP_View ()
@property (nonatomic, strong) NSMutableArray<CALayer *> *layers;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) CADisplayLink *displayLinkDATA;
@property (nonatomic, strong) NSArray<NSValue *> *boxesData;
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

- (void)setBoxes:(NSArray<NSValue *> *)boxes
{
    _boxesData = [boxes copy];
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

        } else {
            layer.hidden = YES;
        }
    }
}

- (void)dealloc {
    [self.displayLink invalidate];
    [self.displayLinkDATA invalidate];
    self.displayLink = nil;
    self.displayLinkDATA = nil;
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
    Vector3 myLocation = getPositionExt(mainCameraTransform);
    
    static const int kPlayerListOffsets[] = {0x158, 0x160, 0x570};
    static int lastListOffset = 0;
    int listOffset = 0;
    uint64_t tValue = 0;
    int coutValue = 0;
    for (size_t c = 0; c < sizeof(kPlayerListOffsets) / sizeof(kPlayerListOffsets[0]); c++) {
        int candidateOffset = kPlayerListOffsets[c];
        uint64_t listObj = ReadAddr<uint64_t>(match + candidateOffset);
        if (!isVaildPtr((long)listObj)) continue;
        int count = ReadAddr<int>(listObj + 0x18);
        if (count <= 0 || count > 200) continue;
        uint64_t items = ReadAddr<uint64_t>(listObj + 0x10);
        if (!isVaildPtr((long)items)) continue;
        int arrLen = ReadAddr<int>(items + 0x18);
        if (arrLen <= 0) continue;
        if (arrLen < count) count = arrLen;
        listOffset = candidateOffset;
        tValue = items;
        coutValue = count;
        break;
    }
    if (listOffset == 0) {
        [self updateStatusText:@"In match\nPlayer list not found (tried 0x158, 0x160, 0x570)"];
        return;
    }
    if (listOffset != lastListOffset) {
        lastListOffset = listOffset;
        NSLog(@"[Flork] player list offset 0x%x", listOffset);
    }
    
    float *matrix = GetViewMatrix(camera);

    if (viewWidth > 0 && viewHeight > 0) {
        for (int i = 0; i < coutValue; i++) {
            uint64_t PawnObject = ReadAddr<uint64_t>(tValue + 0x20 + 8 * i);
            if (!isVaildPtr(PawnObject)) continue;

            bool isLocalTeam = isLocalTeamMate(myPawnObject, PawnObject);
            if (isLocalTeam) continue;
            
            NSString *Name = GetNickName(PawnObject);
            if (Name.length == 0) continue;

            int CurHP = get_CurHP(PawnObject);
            int MaxHP = get_MaxHP(PawnObject);
            (void)CurHP;
            (void)MaxHP;

            Vector3 HeadLocation     = getPositionExt(getHead(PawnObject));
            HeadLocation.y           += 0.2f;

            Vector3 RightToePos      = getPositionExt(getRightToeNode(PawnObject));
            
            Vector3 w2sHeadLocation  = WorldToScreen(HeadLocation, matrix, viewWidth, viewHeight);
            Vector3 w2sRightToePos   = WorldToScreen(RightToePos, matrix, viewWidth, viewHeight);

            if (!std::isfinite(w2sHeadLocation.x) || !std::isfinite(w2sHeadLocation.y) ||
                !std::isfinite(w2sRightToePos.x) || !std::isfinite(w2sRightToePos.y)) {
                continue;
            }
            
            float dis = Vector3::Distance(myLocation, HeadLocation);
            if (!std::isfinite(dis) || dis > 220.0f) continue;

            float boxHeight = fabsf(w2sHeadLocation.y - w2sRightToePos.y);
            float boxWidth = boxHeight * 0.5f;
            if (!std::isfinite(boxHeight) || boxHeight < 2.0f || boxHeight > viewHeight * 4.0f) continue;

            float x = w2sHeadLocation.x - boxWidth * 0.5f;
            float y = w2sHeadLocation.y;
            if (!std::isfinite(x) || !std::isfinite(y)) continue;
            
            countObject++;

            ESPBox espBox;
            espBox.pos.x = x;
            espBox.pos.y = y;
            espBox.pos.z = 0.0f;
            espBox.width = boxWidth;
            espBox.height = boxHeight;
            
            NSValue *val = [NSValue valueWithBytes:&espBox objCType:@encode(ESPBox)];
            [boxesMutable addObject:val];
        }
    }

    if (countObject == 0) {
        if (coutValue <= 0) {
            [self updateStatusText:@"In match\nNo players in list yet"];
        } else {
            [self updateStatusText:[NSString stringWithFormat:@"In match\n%d players in list; none drawable yet (bones/names/distance)", coutValue]];
        }
    } else {
        [self updateStatusText:@""];
    }

    static int lastCountObject = -1;
    if (countObject != lastCountObject) {
        lastCountObject = countObject;
        NSLog(@"[Flork] Count: %d", countObject);
    }
    
    self.boxes = boxesMutable;
    [self setNeedsDisplay];
}


@end
