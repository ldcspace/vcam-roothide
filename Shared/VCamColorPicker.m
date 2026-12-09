// VCamColorPicker.m -- See the header. Two pieces: the ring view and a
// main-thread screen sampler driving it.

#import "VCamColorPicker.h"
#import "VCamConfig.h"
#import "VCamSharedState.h"
#import "VCamTypes.h"

#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <float.h>
#import <math.h>
#import <stdlib.h>

// -- sampling constants -----------------------------------------------------
enum { kVCamPatchSize = 6, kVCamBytesPerPixel = 4, kVCamBytesPerRow = 32 };
static const CFTimeInterval kVCamSampleInterval   = 1.0 / 15.0;
static const CFTimeInterval kVCamBackoffInterval  = 1.0 / 4.0;
static const CFTimeInterval kVCamBackoffDuration  = 5.0;
static NSString *const kVCamPickerXKey = @"VCamPickerX";
static NSString *const kVCamPickerYKey = @"VCamPickerY";

typedef struct {
    unsigned r, g, b, count;
} VCamPixelTotals;

typedef CGImageRef (*VCamGetScreenImage)(void);
typedef void *(*VCamCreateScreenUIImage)(void);

/// Create-rule capture, main thread only. Returns +1 or NULL.
static CGImageRef VCamCaptureScreen(void) CF_RETURNS_RETAINED {
    static VCamGetScreenImage getScreenImage;
    static VCamCreateScreenUIImage createScreenImage;
    static dispatch_once_t once;

    dispatch_once(&once, ^{
        getScreenImage    = (VCamGetScreenImage)dlsym(RTLD_DEFAULT, "UIGetScreenImage");
        createScreenImage = (VCamCreateScreenUIImage)dlsym(RTLD_DEFAULT,
                                                           "_UICreateScreenUIImage");
    });

    if (getScreenImage) {
        CGImageRef img = getScreenImage();
        if (img) return img;                       // already +1
    }
    if (createScreenImage) {
        // +1 UIImage; transfer ownership so ARC releases the backing surface.
        __attribute__((objc_precise_lifetime)) UIImage *ui =
            (__bridge_transfer UIImage *)createScreenImage();
        if (ui.CGImage) return CGImageRetain(ui.CGImage);
    }
    return NULL;
}

static CGContextRef VCamPatchContext(void) {
    static CGContextRef ctx;                       // main thread only, reused
    if (!ctx) {
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!space) return NULL;
        ctx = CGBitmapContextCreate(NULL, kVCamPatchSize, kVCamPatchSize, 8,
                                    kVCamBytesPerRow, space,
                                    kCGBitmapByteOrder32Little |
                                        kCGImageAlphaPremultipliedFirst);
        CGColorSpaceRelease(space);
        if (ctx) {
            CGContextSetBlendMode(ctx, kCGBlendModeCopy);
            CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
            CGContextSetShouldAntialias(ctx, NO);
        }
    }
    return ctx;
}

static BOOL VCamReadPatch(CGImageRef image, CGPoint point, VCamPixelTotals *out) {
    const size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    if (w < kVCamPatchSize || h < kVCamPatchSize) return NO;

    CGFloat x = round(point.x * (CGFloat)w - kVCamPatchSize / 2.0);
    CGFloat y = round(point.y * (CGFloat)h - kVCamPatchSize / 2.0);
    x = fmin(fmax(x, 0), (CGFloat)(w - kVCamPatchSize));
    y = fmin(fmax(y, 0), (CGFloat)(h - kVCamPatchSize));

    // Crop first: a 6x6 sub-image costs nothing, drawing the whole screen into a
    // 6x6 context costs millions of pixels per tick.
    CGImageRef patch = CGImageCreateWithImageInRect(
        image, CGRectMake(x, y, kVCamPatchSize, kVCamPatchSize));
    if (!patch) return NO;

    CGContextRef ctx = VCamPatchContext();
    if (ctx) {
        CGContextClearRect(ctx, CGRectMake(0, 0, kVCamPatchSize, kVCamPatchSize));
        CGContextDrawImage(ctx, CGRectMake(0, 0, kVCamPatchSize, kVCamPatchSize), patch);
    }
    CGImageRelease(patch);
    if (!ctx) return NO;

    const uint8_t *base = CGBitmapContextGetData(ctx);
    const size_t stride = CGBitmapContextGetBytesPerRow(ctx);
    for (size_t row = 0; row < kVCamPatchSize; ++row) {
        const uint8_t *p = base + row * stride;
        for (size_t col = 0; col < kVCamPatchSize; ++col, p += kVCamBytesPerPixel) {
            if (p[3] != 255) continue;             // skip the transparent hole
            out->b += p[0];
            out->g += p[1];
            out->r += p[2];
            ++out->count;
        }
    }
    return YES;
}

// -- ring -------------------------------------------------------------------

@interface VCamPickerRingView : UIView
@property (nonatomic, copy, nullable) void (^onPointChanged)(CGPoint normalized);
@property (nonatomic, copy, nullable) void (^onToggle)(BOOL enabled);
@property (nonatomic, copy, nullable) void (^onDismiss)(void);
@property (nonatomic, assign, getter=isOn) BOOL on;
@property (nonatomic, strong, nullable) UIColor *sampleColor;
- (void)restorePositionInParent:(UIView *)parent;
@end

@implementation VCamPickerRingView {
    CAShapeLayer *_outer;
    CAShapeLayer *_inner;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;

        _outer = [CAShapeLayer layer];
        _outer.fillColor = UIColor.clearColor.CGColor;
        _outer.strokeColor = UIColor.whiteColor.CGColor;
        _outer.lineWidth = 3.0;
        [self.layer addSublayer:_outer];

        _inner = [CAShapeLayer layer];
        _inner.fillColor = UIColor.clearColor.CGColor;
        _inner.strokeColor = UIColor.blackColor.CGColor;
        _inner.lineWidth = 3.0;
        [self.layer addSublayer:_inner];

        UIPanGestureRecognizer *pan =
            [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];

        UITapGestureRecognizer *tap =
            [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];

        UILongPressGestureRecognizer *hold =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleHold:)];
        hold.minimumPressDuration = 0.5;
        [self addGestureRecognizer:hold];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:
                             CGRectInset(self.bounds, 1.5, 1.5)];
    _outer.path = path.CGPath;
    _inner.path = [UIBezierPath bezierPathWithOvalInRect:
                       CGRectInset(self.bounds, 7, 7)].CGPath;
}

// A 60pt ring is still a small target once it is over a moving preview, so the
// touch area is padded out well beyond the drawn circle. The padding is
// invisible: the view has no background and the window passes every touch
// outside this rect straight through.
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return CGRectContainsPoint(CGRectInset(self.bounds, -18, -18), point);
}

- (void)setOn:(BOOL)on {
    _on = on;
    self.alpha = on ? 1.0 : 0.4;
}

- (void)setSampleColor:(UIColor *)color {
    _sampleColor = color;
    _outer.strokeColor = (color ?: UIColor.whiteColor).CGColor;
}

- (void)handlePan:(UIPanGestureRecognizer *)g {
    UIView *parent = self.superview;
    if (!parent) return;

    CGPoint t = [g translationInView:parent];
    CGPoint c = CGPointMake(self.center.x + t.x, self.center.y + t.y);
    [g setTranslation:CGPointZero inView:parent];

    const CGFloat half = self.bounds.size.width / 2.0;
    c.x = fmin(fmax(c.x, half), parent.bounds.size.width - half);
    c.y = fmin(fmax(c.y, half), parent.bounds.size.height - half);
    self.center = c;

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled) {
        CGPoint n = CGPointMake(c.x / parent.bounds.size.width,
                                c.y / parent.bounds.size.height);
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        [ud setDouble:n.x forKey:kVCamPickerXKey];
        [ud setDouble:n.y forKey:kVCamPickerYKey];
        if (self.onPointChanged) self.onPointChanged(n);
    }
}

- (void)handleTap:(UITapGestureRecognizer *)g {
    self.on = !self.isOn;
    if (self.onToggle) self.onToggle(self.on);
}

- (void)handleHold:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    if (self.onDismiss) self.onDismiss();
}

- (void)restorePositionInParent:(UIView *)parent {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    CGFloat nx = [ud objectForKey:kVCamPickerXKey] ? [ud doubleForKey:kVCamPickerXKey] : 0.86;
    CGFloat ny = [ud objectForKey:kVCamPickerYKey] ? [ud doubleForKey:kVCamPickerYKey] : 0.18;
    nx = fmin(fmax(nx, 0.06), 0.94);
    ny = fmin(fmax(ny, 0.06), 0.94);
    self.center = CGPointMake(nx * parent.bounds.size.width,
                              ny * parent.bounds.size.height);
}

@end

// -- window -----------------------------------------------------------------

@interface VCamPickerWindow : UIWindow
@property (nonatomic, weak, nullable) UIView *interactiveView;
@end

@implementation VCamPickerWindow

// Everything except the ring itself must pass through, or the window eats every
// touch on the screen.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *interactive = self.interactiveView;
    if (!interactive || interactive.hidden || interactive.alpha < 0.05) return nil;
    CGPoint p = [interactive convertPoint:point fromView:self];
    if ([interactive pointInside:p withEvent:event]) {
        return [super hitTest:point withEvent:event];
    }
    return nil;
}

@end

// -- manager ----------------------------------------------------------------

@implementation VCamColorPicker {
    VCamPickerWindow   *_window;
    VCamPickerRingView *_ring;
    CADisplayLink      *_link;
    BOOL                _sampling;
    CFTimeInterval      _lastAttempt;
    CFTimeInterval      _backoffUntil;
    NSUInteger          _failures;
    BOOL                _hasDelivered;
    VCamPixelTotals     _lastTotals;
    UIColor            *_sampledColor;
    CGPoint             _point;
}

+ (instancetype)shared {
    static VCamColorPicker *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[self alloc] init]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _point = CGPointMake(0.86, 0.18);
        _lastAttempt = -DBL_MAX;
        NSNotificationCenter *c = NSNotificationCenter.defaultCenter;
        [c addObserver:self selector:@selector(didEnterBackground:)
                 name:UIApplicationDidEnterBackgroundNotification object:nil];
        [c addObserver:self selector:@selector(didBecomeActive:)
                 name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    return self;
}

- (BOOL)isPresented { return _window != nil; }
- (UIColor *)sampledColor { return _sampledColor; }

- (void)refresh {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];

    if (!cfg.tintEnabled) {
        [self teardown];
        return;
    }
    [self present];
}

// -- window lifecycle -------------------------------------------------------

- (UIWindowScene *)activeScene {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class] &&
            s.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)s;
        }
    }
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)s;
    }
    return nil;
}

- (void)present {
    if (_window) {
        _window.hidden = NO;
        [_ring restorePositionInParent:_ring.superview ?: _window.rootViewController.view];
        return;
    }
    UIWindowScene *scene = [self activeScene];
    if (!scene) {
        // Right after a respring the scene may not be connected yet.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if ([VCamConfig shared].tintEnabled) [self present];
        });
        return;
    }

    _window = [[VCamPickerWindow alloc] initWithWindowScene:scene];
    _window.frame = UIScreen.mainScreen.bounds;
    _window.windowLevel = UIWindowLevelAlert + 1;
    _window.backgroundColor = UIColor.clearColor;
    _window.opaque = NO;
    _window.rootViewController = [[UIViewController alloc] init];
    _window.rootViewController.view.backgroundColor = UIColor.clearColor;

    _ring = [[VCamPickerRingView alloc] initWithFrame:CGRectMake(0, 0, 60, 60)];
    [_window.rootViewController.view addSubview:_ring];
    [_ring restorePositionInParent:_window.rootViewController.view];
    _window.interactiveView = _ring;

    __weak typeof(self) weakSelf = self;
    _ring.onPointChanged = ^(CGPoint n) {
        typeof(self) self2 = weakSelf;
        if (!self2) return;
        self2->_point = n;
        vcam_shm_set_picker_point((uint16_t)lrint(n.x * 65535.0),
                                  (uint16_t)lrint(n.y * 65535.0));
    };
    _ring.onToggle = ^(BOOL on) {
        VCamConfig *cfg = [VCamConfig shared];
        cfg.tintEnabled = on;
    };
    _ring.onDismiss = ^{
        VCamConfig *cfg = [VCamConfig shared];
        cfg.tintEnabled = NO;
    };

    _ring.on = YES;
    _window.hidden = NO;

    VCamSharedState st;
    vcam_shm_read(&st);
    _point = CGPointMake(st.pickerX / 65535.0, st.pickerY / 65535.0);
    if (st.pickerX == 0 && st.pickerY == 0) _point = CGPointMake(0.86, 0.18);

    vcam_shm_set_picker_point((uint16_t)lrint(_point.x * 65535.0),
                              (uint16_t)lrint(_point.y * 65535.0));
    [self start];
    VCamLogI("picker: presented at (%.2f, %.2f)", _point.x, _point.y);
}

- (void)teardown {
    [self stop];
    _ring = nil;
    _window.hidden = YES;
    _window = nil;
    vcam_shm_set_tint_color(0, 0, 0);
}

// -- sampling ---------------------------------------------------------------

- (void)start {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self start]; });
        return;
    }
    _sampling = YES;
    if (_link || !_window) return;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stop {
    _sampling = NO;
    [_link invalidate];
    _link = nil;
    _failures = 0;
    _backoffUntil = 0;
    _hasDelivered = NO;
}

- (void)didEnterBackground:(NSNotification *)n {
    (void)n;
    [_link invalidate];
    _link = nil;
}

- (void)didBecomeActive:(NSNotification *)n {
    (void)n;
    if (_sampling && _window && !_link) [self start];
}

static BOOL VCamTotalsDiffer(VCamPixelTotals a, VCamPixelTotals b) {
    if (a.count == 0 || b.count == 0) return YES;
    const int dr = (int)a.r * (int)b.count - (int)b.r * (int)a.count;
    const int dg = (int)a.g * (int)b.count - (int)b.g * (int)a.count;
    const int dbl = (int)a.b * (int)b.count - (int)b.b * (int)a.count;
    const int threshold = 2 * (int)a.count * (int)b.count;   // 2/255
    return abs(dr) >= threshold || abs(dg) >= threshold || abs(dbl) >= threshold;
}

- (void)tick:(CADisplayLink *)link {
    if (![NSThread isMainThread] || link != _link) return;

    const CFTimeInterval now = CACurrentMediaTime();
    if (_backoffUntil && now >= _backoffUntil) {
        _backoffUntil = 0;
        _failures = 0;
    }
    const CFTimeInterval interval = _backoffUntil ? kVCamBackoffInterval
                                                  : kVCamSampleInterval;
    if (now - _lastAttempt < interval) return;
    _lastAttempt = now;

    VCamPixelTotals totals = {0};
    CGImageRef screen = VCamCaptureScreen();
    if (!screen) {
        // Throttled: the backoff below is the rate limit, this only records it.
        if (++_failures == 1 || _failures == 3) {
            VCamLogE("picker: screen capture returned nothing (%lu)", (unsigned long)_failures);
        }
        if (!_backoffUntil && _failures >= 3) _backoffUntil = now + kVCamBackoffDuration;
        return;
    }
    const BOOL ok = VCamReadPatch(screen, _point, &totals);
    CGImageRelease(screen);
    if (!ok) {
        if (!_backoffUntil) _backoffUntil = now + kVCamBackoffDuration;
        return;
    }
    _failures = 0;
    if (totals.count == 0) return;

    if (_hasDelivered && !VCamTotalsDiffer(totals, _lastTotals)) return;
    _hasDelivered = YES;
    _lastTotals = totals;

    const float scale = 1.0f / (255.0f * (float)totals.count);
    const uint8_t r = (uint8_t)lrintf(totals.r * scale * 255.0f);
    const uint8_t g = (uint8_t)lrintf(totals.g * scale * 255.0f);
    const uint8_t b = (uint8_t)lrintf(totals.b * scale * 255.0f);

    vcam_shm_set_tint_color(r, g, b);
    _sampledColor = [UIColor colorWithRed:r / 255.0 green:g / 255.0
                                    blue:b / 255.0 alpha:1.0];
    _ring.sampleColor = _sampledColor;
}

@end
