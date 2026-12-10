// VCamFloatingHUD.m -- see header. One pill, shared by SpringBoard and apps.
#import "VCamFloatingHUD.h"
#import "VCamConfig.h"
#import "VCamTypes.h"
#import <objc/runtime.h>
#include <math.h>

// =========================================================================
//  Window -- passes touches through everywhere except the control cluster
// =========================================================================
@interface VCamHUDWindow : UIWindow
@end

@implementation VCamHUDWindow

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    [self configure];
    return self;
}

- (instancetype)initWithWindowScene:(UIWindowScene *)scene {
    if (!(self = [super initWithWindowScene:scene])) return nil;
    [self configure];
    return self;
}

- (void)configure {
    self.windowLevel     = UIWindowLevelAlert + 1000;
    self.backgroundColor = UIColor.clearColor;
    self.opaque          = NO;
    self.clipsToBounds    = YES;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self) ? nil : hit;   // outside the pill -> fall through
}

@end

// =========================================================================
//  View controller -- the controls
// =========================================================================
@interface VCamHUDViewController : UIViewController
- (void)refresh;
@end

@implementation VCamHUDViewController {
    UIButton *_toggleBtn;
    UIButton *_pauseBtn;
    UIButton *_mirrorBtn;
    UIButton *_cameraBtn;
    UIButton *_pickerBtn;
    UIButton *_zoomInBtn;
    UIButton *_zoomOutBtn;
    UIButton *_panUpBtn;
    UIButton *_panDownBtn;
    UIButton *_panLeftBtn;
    UIButton *_panRightBtn;
    UIButton *_muteBtn;
    UIView   *_indicator;
    UILabel  *_statusLabel;
    CGPoint   _panStartOrigin;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.view.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78];
    self.view.layer.cornerRadius   = 14;
    self.view.layer.masksToBounds  = YES;
    self.view.layer.borderColor    = [[UIColor whiteColor] colorWithAlphaComponent:0.22].CGColor;
    self.view.layer.borderWidth    = 0.5;

    _indicator = [[UIView alloc] initWithFrame:CGRectMake(9, 9, 9, 9)];
    _indicator.layer.cornerRadius  = 4.5;
    _indicator.layer.masksToBounds = YES;
    _indicator.backgroundColor     = [UIColor systemGrayColor];
    [self.view addSubview:_indicator];

    _statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(23, 4, 90, 20)];
    _statusLabel.font      = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    _statusLabel.textColor = [UIColor whiteColor];
    _statusLabel.text      = @"虚拟相机";
    [self.view addSubview:_statusLabel];

    _toggleBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _toggleBtn.frame              = CGRectMake(6, 28, 108, 32);
    _toggleBtn.layer.cornerRadius = 8;
    _toggleBtn.titleLabel.font    = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
    [_toggleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [_toggleBtn addTarget:self action:@selector(toggleTapped)
         forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_toggleBtn];

    _pauseBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _pauseBtn.frame              = CGRectMake(6, 64, 52, 32);
    _pauseBtn.layer.cornerRadius = 7;
    _pauseBtn.backgroundColor    = [[UIColor systemOrangeColor] colorWithAlphaComponent:0.85];
    _pauseBtn.titleLabel.font    = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    [_pauseBtn setTitle:@"II" forState:UIControlStateNormal];
    [_pauseBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [_pauseBtn addTarget:self action:@selector(pauseTapped)
        forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_pauseBtn];

    _mirrorBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _mirrorBtn.frame              = CGRectMake(62, 64, 52, 32);
    _mirrorBtn.layer.cornerRadius = 7;
    _mirrorBtn.backgroundColor    = [[UIColor systemPurpleColor] colorWithAlphaComponent:0.85];
    _mirrorBtn.titleLabel.font    = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    [_mirrorBtn setTitle:@"⇄" forState:UIControlStateNormal];
    [_mirrorBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [_mirrorBtn addTarget:self action:@selector(mirrorTapped)
         forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_mirrorBtn];

    // Camera scope -- cycles Both / Back / Front. Always visible: it both chooses
    // which camera the vcam replaces and is the quickest lever if one camera's
    // path misbehaves in an app.
    _cameraBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _cameraBtn.frame              = CGRectMake(6, 100, 108, 32);
    _cameraBtn.layer.cornerRadius = 7;
    _cameraBtn.backgroundColor    = [[UIColor systemTealColor] colorWithAlphaComponent:0.85];
    _cameraBtn.titleLabel.font    = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
    [_cameraBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [_cameraBtn addTarget:self action:@selector(cameraTapped)
         forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_cameraBtn];

    // Colour picker toggle. Off by default; the ring only exists while this is
    // on, and the daemon skips tinting entirely when it is off.
    _pickerBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _pickerBtn.frame              = CGRectMake(6, 136, 108, 32);
    _pickerBtn.layer.cornerRadius = 7;
    _pickerBtn.titleLabel.font    = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
    [_pickerBtn setTitle:@"取色" forState:UIControlStateNormal];
    [_pickerBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [_pickerBtn addTarget:self action:@selector(pickerTapped)
         forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_pickerBtn];

    // Framing: zoom and pan, big enough to hit without looking. Every button
    // here is at least 52x32 and steps by a visible amount (0.1 zoom, 0.05 pan)
    // so a press has an immediate, obvious effect on the injected frame.
    _zoomInBtn  = [self framingButton:@"放大"  frame:CGRectMake(6, 172, 52, 32)
                               action:@selector(zoomInTapped)];
    _zoomOutBtn = [self framingButton:@"缩小"  frame:CGRectMake(62, 172, 52, 32)
                               action:@selector(zoomOutTapped)];
    _panUpBtn   = [self framingButton:@"↑"     frame:CGRectMake(6, 208, 52, 32)
                               action:@selector(panUpTapped)];
    _panDownBtn = [self framingButton:@"↓"     frame:CGRectMake(62, 208, 52, 32)
                               action:@selector(panDownTapped)];
    _panLeftBtn = [self framingButton:@"←"     frame:CGRectMake(6, 244, 52, 32)
                               action:@selector(panLeftTapped)];
    _panRightBtn = [self framingButton:@"→"    frame:CGRectMake(62, 244, 52, 32)
                                action:@selector(panRightTapped)];

    // Mute, full width below the others. Shown only in Microphone audio mode;
    // the window grows to make room (see -refresh). Starts hidden.
    _muteBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _muteBtn.frame              = CGRectMake(6, 280, 108, 32);
    _muteBtn.layer.cornerRadius = 6;
    _muteBtn.titleLabel.font    = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    [_muteBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [_muteBtn addTarget:self action:@selector(muteTapped)
       forControlEvents:UIControlEventTouchUpInside];
    _muteBtn.hidden = YES;
    [self.view addSubview:_muteBtn];

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.view addGestureRecognizer:pan];

    UILongPressGestureRecognizer *hold =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                       action:@selector(handleHold:)];
    hold.minimumPressDuration = 0.8;
    [self.view addGestureRecognizer:hold];

    [self refresh];
}

- (void)refresh {
    VCamSharedState st;
    vcam_shm_read(&st);

    if (st.enabled && !st.paused) {
        _indicator.backgroundColor   = [UIColor systemGreenColor];
        _toggleBtn.backgroundColor   = [UIColor systemGreenColor];
        [_toggleBtn setTitle:@"开" forState:UIControlStateNormal];
        _statusLabel.text            = @"生效中";
    } else if (st.enabled && st.paused) {
        _indicator.backgroundColor   = [UIColor systemOrangeColor];
        _toggleBtn.backgroundColor   = [UIColor systemOrangeColor];
        [_toggleBtn setTitle:@"暂停中" forState:UIControlStateNormal];
        _statusLabel.text            = @"真实相机";
    } else {
        _indicator.backgroundColor   = [UIColor systemGrayColor];
        _toggleBtn.backgroundColor   = [UIColor systemBlueColor];
        [_toggleBtn setTitle:@"关" forState:UIControlStateNormal];
        _statusLabel.text            = @"虚拟相机";
    }

    _pauseBtn.alpha  = st.enabled ? 1.0 : 0.35;
    _mirrorBtn.alpha = st.enabled ? 1.0 : 0.35;
    _mirrorBtn.layer.borderWidth = st.mirrorH ? 1.5 : 0.0;
    _mirrorBtn.layer.borderColor = [UIColor whiteColor].CGColor;

    switch ((VCamCameraScope)st.cameraScope) {
        case VCamCameraBack:  [_cameraBtn setTitle:@"相机：后置"  forState:UIControlStateNormal]; break;
        case VCamCameraFront: [_cameraBtn setTitle:@"相机：前置" forState:UIControlStateNormal]; break;
        case VCamCameraBoth:
        default:              [_cameraBtn setTitle:@"相机：前后"  forState:UIControlStateNormal]; break;
    }
    _cameraBtn.alpha = st.enabled ? 1.0 : 0.35;

    // Picker toggle: pink when the ring is live, dim grey when it is off.
    BOOL tintOn = st.tintEnabled != 0;
    _pickerBtn.backgroundColor = tintOn
        ? [[UIColor systemPinkColor] colorWithAlphaComponent:0.9]
        : [[UIColor darkGrayColor] colorWithAlphaComponent:0.55];
    _pickerBtn.titleLabel.alpha = tintOn ? 1.0 : 0.8;

    BOOL micMode = (st.audioMode == VCamAudioMicrophone);
    _muteBtn.hidden = !micMode;
    if (micMode) {
        BOOL muted = (st.audioMuted != 0);
        [_muteBtn setTitle:(muted ? @"麦克风已静音" : @"麦克风开")
                  forState:UIControlStateNormal];
        _muteBtn.backgroundColor = muted
            ? [UIColor systemRedColor]
            : [[UIColor systemGreenColor] colorWithAlphaComponent:0.85];
        _muteBtn.alpha = st.enabled ? 1.0 : 0.35;
    }

    UIWindow *win = self.view.window;
    if (win) {
        CGFloat wantH = micMode ? 318 : 282;
        if (fabs(win.frame.size.height - wantH) > 0.5) {
            CGRect f = win.frame;
            f.size.height = wantH;
            win.frame = f;
        }
    }
}

- (void)toggleTapped {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    BOOL next = !cfg.enabled;
    cfg.paused  = NO;
    cfg.enabled = next;        // commits the plist and republishes shared state
    [self refresh];
    [self haptic:UIImpactFeedbackStyleMedium];
}

- (void)pauseTapped {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    if (!cfg.enabled) return;
    cfg.paused = !cfg.paused;
    [self refresh];
    [self haptic:UIImpactFeedbackStyleLight];
}

- (void)mirrorTapped {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    cfg.mirrorH = !cfg.mirrorH;
    [self refresh];
    [self haptic:UIImpactFeedbackStyleLight];
}

- (void)pickerTapped {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    cfg.tintEnabled = !cfg.tintEnabled;   // commits and republishes
    [self refresh];
    [self haptic:UIImpactFeedbackStyleLight];
}

// -- framing ----------------------------------------------------------------
- (UIButton *)framingButton:(NSString *)title
                      frame:(CGRect)frame
                     action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = frame;
    b.layer.cornerRadius = 7;
    b.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.8];
    b.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:b];
    return b;
}

- (void)zoomInTapped  { [self stepZoom:+0.1f]; }
- (void)zoomOutTapped { [self stepZoom:-0.1f]; }
- (void)panUpTapped   { [self stepPanX:0.0f dy:+0.05f]; }
- (void)panDownTapped { [self stepPanX:0.0f dy:-0.05f]; }
- (void)panLeftTapped { [self stepPanX:-0.05f dy:0.0f]; }
- (void)panRightTapped{ [self stepPanX:+0.05f dy:0.0f]; }

- (void)stepZoom:(float)delta {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    // 0.5x shrinks the media inside the frame (black margins); 4x is the upper
    // clamp. Below 0.5 the picture is too small to be useful.
    cfg.zoom = fminf(fmaxf(cfg.zoom + delta, 0.5f), 4.0f);
    [self refresh];
    [self haptic:UIImpactFeedbackStyleLight];
}

- (void)stepPanX:(float)dx dy:(float)dy {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    // Pan needs slack to move into. At 1x the source crop (which is where pan
    // acts above 1x) has none, so a press would look broken; lift the zoom just
    // far enough that both axes have room.
    if (cfg.zoom <= 1.0f) cfg.zoom = 1.15f;
    if (dx != 0.0f) cfg.panX = fminf(fmaxf(cfg.panX + dx, -1.0f), 1.0f);
    if (dy != 0.0f) cfg.panY = fminf(fmaxf(cfg.panY + dy, -1.0f), 1.0f);
    [self refresh];
    [self haptic:UIImpactFeedbackStyleLight];
}

- (void)muteTapped {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    if (cfg.audioMode != VCamAudioMicrophone) return;   // mute is mic-only
    cfg.audioMuted = !cfg.audioMuted;
    [self refresh];
    [self haptic:UIImpactFeedbackStyleMedium];
}

- (void)cameraTapped {
    VCamConfig *cfg = [VCamConfig shared];
    [cfg reload];
    cfg.cameraScope = (VCamCameraScope)((cfg.cameraScope + 1) % 3);  // Both->Back->Front
    [self refresh];
    [self haptic:UIImpactFeedbackStyleLight];
}

- (void)haptic:(UIImpactFeedbackStyle)style {
    UIImpactFeedbackGenerator *g =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [g impactOccurred];
}

// Long-press hides the pill until it is explicitly turned back on.
- (void)handleHold:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    VCamConfig *cfg = [VCamConfig shared];
    cfg.hudEnabled = NO;
    [[VCamFloatingHUD shared] refresh];
}

- (void)handlePan:(UIPanGestureRecognizer *)g {
    UIWindow *win = self.view.window;
    if (!win) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        _panStartOrigin = win.frame.origin;
        return;
    }

    CGPoint t = [g translationInView:win];
    CGRect f  = win.frame;
    f.origin.x = _panStartOrigin.x + t.x;
    f.origin.y = _panStartOrigin.y + t.y;

    CGRect screen = UIScreen.mainScreen.bounds;
    f.origin.x = MAX(0, MIN(f.origin.x, screen.size.width  - f.size.width));
    f.origin.y = MAX(0, MIN(f.origin.y, screen.size.height - f.size.height));
    win.frame  = f;

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled) {
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        [ud setDouble:f.origin.x forKey:@"VCamHUDX"];
        [ud setDouble:f.origin.y forKey:@"VCamHUDY"];
    }
}

@end

// =========================================================================
//  Manager
// =========================================================================
@implementation VCamFloatingHUD {
    VCamHUDWindow *_window;
    BOOL           _suppressed;
    int            _sceneRetries;
}

+ (instancetype)shared {
    static VCamFloatingHUD *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[self alloc] init]; });
    return s;
}

- (BOOL)isPresented { return _window != nil; }

- (UIWindowScene *)resolveScene:(UIWindowScene *)scene {
    if (scene) return scene;
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if ([s isKindOfClass:UIWindowScene.class] &&
                s.activationState == UISceneActivationStateForegroundActive) {
                return (UIWindowScene *)s;
            }
        }
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if ([s isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)s;
        }
    }
    return nil;
}

- (void)presentInScene:(UIWindowScene *)scene {
    @try {
        if (_window) { [self refresh]; return; }

        CGRect screen = UIScreen.mainScreen.bounds;
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        CGFloat x = [ud objectForKey:@"VCamHUDX"] ? [ud doubleForKey:@"VCamHUDX"]
                                                   : screen.size.width - 132;
        CGFloat y = [ud objectForKey:@"VCamHUDY"] ? [ud doubleForKey:@"VCamHUDY"] : 64;
        // A saved position from the 88x115 pill can leave the taller one hanging
        // off the bottom of the screen.
        x = fminf(fmaxf(x, 0), fmaxf(0, screen.size.width  - 120));
        y = fminf(fmaxf(y, 0), fmaxf(0, screen.size.height - 290));
        CGRect frame = CGRectMake(x, y, 120, 282);  // -refresh grows it for mic mode

        UIWindowScene *s = [self resolveScene:scene];
        // Right after a respring SpringBoard's window scene may not be connected
        // yet; a scene-less window is invisible on modern iOS. Retry for a while
        // rather than creating a window that can never be seen.
        if (!s && !scene && _sceneRetries < 20) {
            _sceneRetries++;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self presentInScene:nil]; });
            return;
        }
        if (s) {
            _window = [[VCamHUDWindow alloc] initWithWindowScene:s];
            _window.frame = frame;
        } else {
            _window = [[VCamHUDWindow alloc] initWithFrame:frame];
        }
        _window.rootViewController = [[VCamHUDViewController alloc] init];
        _window.hidden = NO;

        VCamLogI("VCamHUD: window created at (%.0f, %.0f)", x, y);
        [self applyVisibility];
    } @catch (NSException *ex) {
        VCamLogE("VCamHUD: present threw %{public}@", ex.reason);
        _window = nil;
    }
}

- (void)dismiss {
    @try {
        _window.hidden = YES;
        _window.rootViewController = nil;
        _window = nil;
    } @catch (NSException *ex) {
        VCAM_UNUSED(ex);
        _window = nil;
    }
}

- (void)refresh {
    if (!_window) return;
    [self applyVisibility];
}

- (void)applyVisibility {
    if (!_window) return;
    VCamSharedState st;
    vcam_shm_read(&st);

    // A freshly installed build bumps the shared-state version. SpringBoard is
    // still running the previous dylib until the next respring, so its reads
    // come back as zeros -- which used to hide the pill for good and look like
    // "the HUD stopped working". Fall back to the durable config in that case.
    BOOL enabled = st.hudEnabled != 0;
    if (!vcam_shm_version_ok()) {
        [[VCamConfig shared] reload];
        enabled = [VCamConfig shared].hudEnabled;
    }
    BOOL shouldShow = enabled && !_suppressed;
    _window.hidden = !shouldShow;
    if (shouldShow) {
        [(VCamHUDViewController *)_window.rootViewController refresh];
    }
}

- (void)setSuppressed:(BOOL)suppressed {
    _suppressed = suppressed;
    [self applyVisibility];
}

@end
