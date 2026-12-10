// VCamDiagnosticsViewController.m -- What the daemon is actually doing
#import "VCamDiagnosticsViewController.h"
#import "../Shared/VCamDiagnostics.h"
#import "../Shared/VCamSharedState.h"
#import "../Shared/VCamConfig.h"
#import "../Shared/VCamTypes.h"
#import "../Shared/VCamPaths.h"

#include <signal.h>
#include <errno.h>

// -- A single displayed line ----------------------------------------------
@interface VCamDiagRow : NSObject
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *value;
@property (nonatomic, copy) NSString *note;     // shown in a second line
@property (nonatomic, strong) UIColor *valueColor;
@end
@implementation VCamDiagRow
+ (VCamDiagRow *)label:(NSString *)l value:(NSString *)v {
    VCamDiagRow *r = [VCamDiagRow new];
    r.label = l; r.value = v;
    return r;
}
+ (VCamDiagRow *)label:(NSString *)l value:(NSString *)v
                  note:(NSString *)n color:(UIColor *)c {
    VCamDiagRow *r = [VCamDiagRow new];
    r.label = l; r.value = v; r.note = n; r.valueColor = c;
    return r;
}
@end

@interface VCamDiagSection : NSObject
@property (nonatomic, copy) NSString *header;
@property (nonatomic, copy) NSString *footer;
@property (nonatomic, copy) NSArray<VCamDiagRow *> *rows;
+ (VCamDiagSection *)header:(NSString *)h footer:(NSString *)f
                       rows:(NSArray *)rows;
@end
@implementation VCamDiagSection
+ (VCamDiagSection *)header:(NSString *)h footer:(NSString *)f
                       rows:(NSArray *)rows {
    VCamDiagSection *s = [VCamDiagSection new];
    s.header = h; s.footer = f; s.rows = rows;
    return s;
}
@end

// -- Hook table -----------------------------------------------------------
typedef struct { uint32_t bit; const char *name; const char *covers; } VCamHookInfo;

static const VCamHookInfo kHooks[] = {
    { kVCamHookEmit,         "BWNodeOutput",                     "每一帧；也是兜底路线" },
    { kVCamHookImageQueue,   "BWImageQueueSinkNode",             "进程内投递" },
    { kVCamHookRemoteQueue,  "BWRemoteQueueSinkNode",            "第三方 App" },
    { kVCamHookPhotoEncoder, "BWPhotoEncoderNode",               "拍照" },
    { kVCamHookStillImage,   "BWStillImageSampleBufferSinkNode", "静态图投递" },
    { kVCamHookStillScaler,  "BWStillImageScalerNode",           "拍照缩放" },
    { kVCamHookVideoComp,    "BWVideoCompressorNode",            "录像" },
    { kVCamHookAudioConv,    "BWAudioConverterNode",             "麦克风音频" },
    { kVCamHookDiscovered,   "发现的 sink",                 "运行时类发现" },
};

@interface VCamDiagnosticsViewController ()
@property (nonatomic, copy) NSArray<VCamDiagSection *> *sections;
@property (nonatomic, strong) NSTimer *refreshTimer;
@end

@implementation VCamDiagnosticsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"诊断";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"复制"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(copyReport)];
    [self rebuild];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Counters move at 30Hz; twice a second is plenty to watch them climb.
    self.refreshTimer =
        [NSTimer scheduledTimerWithTimeInterval:0.5
                                        repeats:YES
                                          block:^(NSTimer *t) { [self rebuild]; }];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
}

// -- Model ---------------------------------------------------------------
- (void)rebuild {
    vcam_shm_open();

    VCamDiagnostics d;
    vcam_diag_read(&d);

    VCamSharedState st;
    vcam_shm_read(&st);

    uint32_t attempted = atomic_load(&d.hooksAttempted);
    uint32_t installed = atomic_load(&d.hooksInstalled);
    uint64_t seen      = atomic_load(&d.framesSeen);
    uint64_t replaced  = atomic_load(&d.framesReplaced);
    uint64_t driven    = atomic_load(&d.framesDriven);
    uint32_t tier      = atomic_load(&d.activeTier);
    uint32_t variants  = atomic_load(&d.variantCount);
    uint32_t renders   = atomic_load(&d.renders);
    uint32_t cacheHits = atomic_load(&d.cacheHits);
    uint32_t declined  = atomic_load(&d.declinedFormat);
    uint32_t iosVer    = atomic_load(&d.iosVersion);
    uint32_t lastErr   = atomic_load(&d.lastError);
    uint32_t pid       = atomic_load(&d.daemonPid);

    NSMutableArray<VCamDiagSection *> *out = [NSMutableArray array];

    // ---- Daemon ------------------------------------------------------
    BOOL daemonAlive = (pid != 0) && (kill((pid_t)pid, 0) == 0 || errno == EPERM);

    // The breadcrumb is the key to telling the failure modes apart. The daemon
    // drops it to a plain plist the moment its constructor runs -- before shared
    // memory, which is the thing most likely to fail. So:
    //   no breadcrumb        -> the dylib never loaded into cameracaptured
    //   breadcrumb step<live -> it loaded but stalled (step says where)
    // Unlike the live diagnostics, this survives a shared-memory failure,
    // because it does not live in shared memory.
    NSDictionary *crumb =
        [NSDictionary dictionaryWithContentsOfFile:VCamBreadcrumbPath()];
    NSString *crumbStep = crumb[@"step"];
    NSString *crumbProc = crumb[@"process"];
    NSTimeInterval crumbAge =
        crumb ? ([NSDate date].timeIntervalSince1970 - [crumb[@"at"] doubleValue]) : -1;

    NSString *loadState;
    UIColor  *loadColor;
    NSString *daemonFooter;
    if (daemonAlive) {
        loadState = @"是"; loadColor = UIColor.systemGreenColor;
        daemonFooter = nil;
    } else if (crumb) {
        // The dylib definitely loaded -- it wrote this. It just did not finish.
        loadState = [NSString stringWithFormat:@"已加载，卡在「%@」",
                     crumbStep ?: @"?"];
        loadColor = UIColor.systemOrangeColor;
        if ([crumbStep isEqualToString:@"shm-failed"]) {
            daemonFooter = @"dylib 已注入相机守护进程，但打不开共享内存——这是共享文件的沙盒/权限问题，不是注入失败。这正是切换到越狱根路径要解决的情况；如果仍看到它，说明守护进程完全够不到那个文件。"
                            ""
                            ""
                            ""
                            ""
                            "";
        } else if ([crumbStep isEqualToString:@"killswitch"]) {
            daemonFooter = @"dylib 已加载，但开机熔断开关处于触发状态。在主界面「安全」里清除它。"
                            "";
        } else {
            daemonFooter = @"dylib 已注入并启动，但没走到运行状态。上面那一步显示它走到哪里。"
                            "";
        }
    } else {
        loadState = @"否"; loadColor = UIColor.systemRedColor;
        daemonFooter = @"没有任何迹象表明 dylib 进过 cameracaptured——既没有实时上报，也没有启动面包屑。相机 App 打开时守护进程会重启；如果打开相机后这里仍是「否」，说明注入根本没发生。装完做一次用户态重启通常能解决。"
                        ""
                        ""
                        ""
                        "";
    }

    NSMutableArray<VCamDiagRow *> *daemonRows = [NSMutableArray arrayWithObject:
        [VCamDiagRow label:@"dylib 已加载"
                     value:loadState
                      note:(crumb && !daemonAlive && crumbProc)
                             ? [NSString stringWithFormat:@"在 %@，%.0f 秒前",
                                 crumbProc, crumbAge]
                             : nil
                     color:loadColor]];

    [daemonRows addObjectsFromArray:@[
        [VCamDiagRow label:@"实时上报"
                     value:daemonAlive ? @"是" : @"否"
                      note:nil
                     color:daemonAlive ? UIColor.systemGreenColor : nil],
        [VCamDiagRow label:@"进程号" value:pid ? [NSString stringWithFormat:@"%u", pid]
                                                : @"—"],
        [VCamDiagRow label:@"iOS"
                     value:iosVer ? [NSString stringWithFormat:@"%u.%u",
                                      iosVer >> 16, iosVer & 0xFFFF]
                                  : @"—"],
        [VCamDiagRow label:@"投递档位"
                     value:[NSString stringWithFormat:@"%u — %s",
                             tier, vcam_diag_tier_name(tier)]
                      note:tier == VCamTierSinkHooks
                             ? nil
                             : @"已从首选路径降级"
                     color:tier == VCamTierSinkHooks ? nil
                                                     : UIColor.systemOrangeColor],
        [VCamDiagRow label:@"最近错误"
                     value:[NSString stringWithFormat:@"%s",
                             vcam_diag_error_name(lastErr)]
                      note:nil
                     color:lastErr == VCamDiagErrorNone ? nil
                                                        : UIColor.systemRedColor],
    ]];

    [out addObject:[VCamDiagSection header:@"相机守护进程"
                                    footer:daemonFooter
                                      rows:daemonRows]];

    // ---- Frames ------------------------------------------------------
    // The headline numbers. Seen with nothing replaced AND nothing declined is
    // the symptom of a real interception failure; declined frames are a
    // deliberate, safe pass-through of a format we will not fake.
    uint64_t declinedCount = atomic_load(&d.framesDeclined);
    uint64_t delivered = replaced + driven;
    BOOL substituting  = delivered > 0;
    NSString *framesFooter;
    if (!st.enabled) {
        framesFooter = @"VCam 已关闭，不应有替换发生。";
    } else if (st.paused) {
        framesFooter = @"VCam 已暂停，真实相机画面正在透传。";
    } else if (seen == 0) {
        framesFooter = @"完全没有看到相机帧。让本页保持可见，然后打开一个相机 App，计数应该开始增长。"
                        ""
                        "";
    } else if (!substituting && declinedCount > 0) {
        framesFooter = @"这个 App 向相机请求了我们不做的一种像素格式（常见于 10-bit HDR 或深度格式），这些帧被原样透传而不是伪造，所以它显示真实相机而不是崩溃。Declined 计的就是这些帧。"
                        ""
                        ""
                        ""
                        "";
    } else if (!substituting) {
        framesFooter = @"帧在流，但没有一帧是我们的、也没有一帧被拒——这是真正的拦截失败。看下面的 hook 表。"
                        ""
                        "";
    } else {
        framesFooter = @"Replaced 是 sink 处发生的替换数；Driven 是图停摆时由我们自己的定时器推出去的帧；Declined 是故意透传的帧数。"
                        ""
                        "";
    }

    [out addObject:[VCamDiagSection header:@"帧" footer:framesFooter rows:@[
        [VCamDiagRow label:@"收到"     value:[self formatCount:seen]],
        [VCamDiagRow label:@"已替换"
                     value:[self formatCount:replaced]
                      note:nil
                     color:substituting ? UIColor.systemGreenColor
                                        : (seen && st.enabled && !st.paused && !declinedCount
                                            ? UIColor.systemRedColor : nil)],
        [VCamDiagRow label:@"主动推送"   value:[self formatCount:driven]],
        [VCamDiagRow label:@"已透传"
                     value:[self formatCount:declinedCount]
                      note:nil
                     color:declinedCount ? UIColor.systemOrangeColor : nil],
    ]]];

    // ---- Hooks -------------------------------------------------------
    NSMutableArray<VCamDiagRow *> *hookRows = [NSMutableArray array];
    int installedCount = 0, attemptedCount = 0;

    for (size_t i = 0; i < VCAM_ARRAY_SIZE(kHooks); i++) {
        BOOL wasAttempted = (attempted & kHooks[i].bit) != 0;
        BOOL isInstalled  = (installed & kHooks[i].bit) != 0;
        if (isInstalled)  installedCount++;
        if (wasAttempted) attemptedCount++;

        NSString *state;
        UIColor  *color;
        if (isInstalled)        { state = @"已安装"; color = UIColor.systemGreenColor; }
        else if (wasAttempted)  { state = @"失败";    color = UIColor.systemOrangeColor; }
        else                    { state = @"此类不存在";    color = UIColor.secondaryLabelColor; }

        [hookRows addObject:[VCamDiagRow label:@(kHooks[i].name)
                                         value:state
                                          note:@(kHooks[i].covers)
                                         color:color]];
    }

    // "4 of 6" is more useful than "4": the denominator is how many of these
    // classes exist on this iOS release at all.
    [out addObject:[VCamDiagSection
        header:[NSString stringWithFormat:@"Hook — 已装 %d / %d",
                 installedCount, attemptedCount]
        footer:@"「此类不存在」表示该类在这版 iOS 上根本没有，其中几项本就如此；"
                "「失败」表示类在，但方法签名和已知的对不上——这一项值得上报。"
          rows:hookRows]];

    // ---- Rendering ---------------------------------------------------
    NSString *declinedStr = @"无";
    if (declined) {
        char fourcc[5] = {
            (char)((declined >> 24) & 0xFF), (char)((declined >> 16) & 0xFF),
            (char)((declined >>  8) & 0xFF), (char)( declined        & 0xFF), 0
        };
        for (int i = 0; i < 4; i++) {
            if (fourcc[i] < 32 || fourcc[i] > 126) fourcc[i] = '?';
        }
        declinedStr = @(fourcc);
    }

    [out addObject:[VCamDiagSection
        header:@"渲染"
        footer:@"客户端要求的每种输出尺寸，每源帧只渲染一次并缓存，所以缓存命中数应远大于渲染次数。Declined format 是我们做不出来的格式，值得上报。"
                ""
                ""
          rows:@[
        [VCamDiagRow label:@"复用尺寸数" value:[NSString stringWithFormat:@"%u", variants]],
        [VCamDiagRow label:@"渲染次数"       value:[self formatCount:renders]],
        [VCamDiagRow label:@"缓存命中"    value:[self formatCount:cacheHits]],
        // The shape the client actually negotiated. Media prepared at this exact
        // size avoids a second rescale, which is what degrades a KYC clip.
        [VCamDiagRow label:@"客户端请求"
                     value:atomic_load(&d.lastReqWidth)
                             ? [NSString stringWithFormat:@"%ux%u  %c%c%c%c",
                                atomic_load(&d.lastReqWidth),
                                atomic_load(&d.lastReqHeight),
                                (char)((atomic_load(&d.lastReqFormat) >> 24) & 0xFF),
                                (char)((atomic_load(&d.lastReqFormat) >> 16) & 0xFF),
                                (char)((atomic_load(&d.lastReqFormat) >> 8) & 0xFF),
                                (char)( atomic_load(&d.lastReqFormat)        & 0xFF)]
                             : @"—"],
        [VCamDiagRow label:@"被拒格式"
                     value:declinedStr
                      note:nil
                     color:declined ? UIColor.systemOrangeColor : nil],
    ]]];

    // ---- Configuration echo -----------------------------------------
    // Read back from shared memory rather than the plist, so this confirms what
    // the daemon is actually seeing rather than what the app believes.
    [out addObject:[VCamDiagSection
        header:@"守护进程看到的设置"
        footer:@"从共享内存读回，所以这就是守护进程实际看到的配置，而不是 App 自己的。"
                ""
          rows:@[
        [VCamDiagRow label:@"已启用"   value:st.enabled ? @"是" : @"否"],
        [VCamDiagRow label:@"已暂停"    value:st.paused  ? @"是" : @"否"],
        [VCamDiagRow label:@"素材类型"    value:st.sourceType == VCamSourceVideo ? @"视频"
                                            : st.sourceType == VCamSourcePhoto ? @"照片"
                                            : @"无"],
        [VCamDiagRow label:@"按 App"   value:st.perAppEnabled ? @"是" : @"否"],
        [VCamDiagRow label:@"客户端放行"
                     value:st.perAppEnabled ? (st.clientAllowed ? @"是" : @"否")
                                            : @"不适用（全局）"],
        [VCamDiagRow label:@"HUD 存活" value:st.hudAlive ? @"是" : @"否"],
        // These three are read back from the hot path, so they show what the
        // daemon applies rather than what the sliders say.
        [VCamDiagRow label:@"缩放"
                     value:[NSString stringWithFormat:@"%.2f×", st.zoom]],
        [VCamDiagRow label:@"平移 X/Y"
                     value:[NSString stringWithFormat:@"%.2f / %.2f", st.panX, st.panY]],
    ]]];

    // ---- Colour picker ------------------------------------------------
    // "已着色帧" is the number that settles the argument: it is bumped inside
    // the render path right after the colour matrix runs, so zero there while
    // the picker is on means the tint never reached a frame.
    {
        NSString *modeName = st.tintMode == VCamTintModeTricolor ? @"三色"
                           : st.tintMode == VCamTintModeBias     ? @"补光"
                           : st.tintMode == VCamTintModeTest     ? @"测试（整帧偏红）"
                           : @"跟随";
        NSString *tintColor = st.tintEnabled
            ? [NSString stringWithFormat:@"#%02X%02X%02X", st.tintR, st.tintG, st.tintB]
            : @"—";
        [out addObject:[VCamDiagSection
            header:@"取色"
            footer:@"「已着色帧」由守护进程在每次跑完色彩矩阵后加一。取色开着而它一直是 0，说明着色没进到渲染路径；它在涨但画面没变，说明是 sink 把帧丢了。"
              rows:@[
            [VCamDiagRow label:@"取色开关" value:st.tintEnabled ? @"开" : @"关"],
            [VCamDiagRow label:@"模式"     value:modeName],
            [VCamDiagRow label:@"强度"
                         value:[NSString stringWithFormat:@"%u%%",
                                (unsigned)(st.tintAmount * 100u / 255u)]],
            [VCamDiagRow label:@"采样色"   value:tintColor],
            [VCamDiagRow label:@"已着色帧"
                         value:[self formatCount:atomic_load(&d.framesTinted)]
                          note:nil
                         color:atomic_load(&d.framesTinted) ? UIColor.systemGreenColor
                                                            : UIColor.secondaryLabelColor],
        ]]];
    }

    // ---- Capture graph ----------------------------------------------
    // Nodes the daemon found. The ones flagged recording-related ([*]) and not
    // marked hooked are the candidates for why a recorded clip still captures
    // the real camera. Full list is in Copy.
    NSString *graph = [NSString stringWithContentsOfFile:VCamGraphDumpPath()
                                                encoding:NSUTF8StringEncoding
                                                   error:nil];
    if (graph.length) {
        NSMutableArray<VCamDiagRow *> *graphRows = [NSMutableArray array];
        NSUInteger total = 0;
        for (NSString *line in [graph componentsSeparatedByString:@"\n"]) {
            if (![line hasPrefix:@"["]) continue;   // skip comments/blanks
            total++;
            if (![line containsString:@"[*]"]) continue;   // show recording-ish
            // "[R][ ][*] BWSomeNode" -> flags + name
            NSRange sp = [line rangeOfString:@" "];
            if (sp.location == NSNotFound) continue;
            NSString *flags = [line substringToIndex:sp.location];
            NSString *name  = [[line substringFromIndex:sp.location + 1]
                               stringByTrimmingCharactersInSet:
                                   NSCharacterSet.whitespaceCharacterSet];
            BOOL nodeRenders = [flags hasPrefix:@"[R]"];
            [graphRows addObject:
                [VCamDiagRow label:name
                             value:nodeRenders ? @"渲染" : @"—"
                              note:nil
                             color:nodeRenders ? nil : UIColor.secondaryLabelColor]];
        }
        if (graphRows.count == 0) {
            [graphRows addObject:[VCamDiagRow label:@"没有与录制相关的节点"
                                             value:@""]];
        }
        [out addObject:[VCamDiagSection
            header:[NSString stringWithFormat:@"采集节点图 — %lu 个节点",
                     (unsigned long)total]
            footer:@"本机找到的与录制相关的节点。标了「渲染」但还没挂 hook 的节点，很可能就是录像里仍是真实相机的原因。点「复制」可以拿到完整节点列表。"
                    ""
                    ""
                    ""
              rows:graphRows]];
    }

    self.sections = out;
    [self.tableView reloadData];
}

- (NSString *)formatCount:(uint64_t)n {
    static NSNumberFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSNumberFormatter new];
        f.numberStyle = NSNumberFormatterDecimalStyle;
    });
    return [f stringFromNumber:@(n)];
}

// -- Copy a report -------------------------------------------------------
- (void)copyReport {
    NSMutableString *s = [NSMutableString string];
    [s appendString:@"Wam Bam 虚拟相机 诊断\n"];
    [s appendFormat:@"App 版本 %@\n\n",
        NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"?"];

    for (VCamDiagSection *sec in self.sections) {
        [s appendFormat:@"== %@ ==\n", sec.header];
        for (VCamDiagRow *r in sec.rows) {
            [s appendFormat:@"  %-22s %@\n", r.label.UTF8String, r.value];
        }
        [s appendString:@"\n"];
    }

    // The full capture-graph dump -- every node, not just the recording-related
    // ones shown on screen -- so the whole graph can be read off one copy.
    NSString *graph = [NSString stringWithContentsOfFile:VCamGraphDumpPath()
                                                encoding:NSUTF8StringEncoding
                                                   error:nil];
    if (graph.length) {
        [s appendString:@"== 完整采集节点图 ==\n"];
        [s appendString:graph];
        [s appendString:@"\n"];
    }

    UIPasteboard.generalPasteboard.string = s;

    UIAlertController *a = [UIAlertController
        alertControllerWithTitle:@"已复制"
                         message:@"诊断已复制到剪贴板，配合机型和越狱信息一起发出来就行。"
                                  ""
                                  ""
                  preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好"
                                          style:UIAlertActionStyleDefault
                                        handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

// -- Table ---------------------------------------------------------------
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    return self.sections.count;
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    return self.sections[s].rows.count;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    return self.sections[s].header;
}
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    return self.sections[s].footer;
}

- (UITableViewCell *)tableView:(UITableView *)tv
         cellForRowAtIndexPath:(NSIndexPath *)ip {
    VCamDiagRow *row = self.sections[ip.section].rows[ip.row];

    UITableViewCell *cell = [[UITableViewCell alloc]
        initWithStyle:row.note.length ? UITableViewCellStyleSubtitle
                                      : UITableViewCellStyleValue1
      reuseIdentifier:nil];

    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = row.label;

    if (row.note.length) {
        // Subtitle style puts the note under the label, so the value goes in an
        // accessory label on the right.
        cell.detailTextLabel.text      = row.note;
        cell.detailTextLabel.font      =
            [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.detailTextLabel.numberOfLines = 0;

        UILabel *v = [[UILabel alloc] init];
        v.text      = row.value;
        v.font      = [UIFont monospacedDigitSystemFontOfSize:14
                                                       weight:UIFontWeightMedium];
        v.textColor = row.valueColor ?: UIColor.secondaryLabelColor;
        [v sizeToFit];
        cell.accessoryView = v;
    } else {
        cell.detailTextLabel.text      = row.value;
        cell.detailTextLabel.font      =
            [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = row.valueColor ?: UIColor.secondaryLabelColor;
    }

    return cell;
}

@end
