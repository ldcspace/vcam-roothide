// VCamRootListController.m -- Settings pane (PreferenceLoader)
//
// A convenience surface only. The companion app is the authoritative UI and can
// do everything this pane can plus media import and per-app selection. This
// pane exists so the common toggles are reachable from Settings without
// leaving whatever the user was doing.

#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>

#import "../Shared/VCamConfig.h"
#import "../Shared/VCamHUDBridge.h"
#import "../Shared/VCamBootGuard.h"
#import "../Shared/VCamTypes.h"

@interface VCamRootListController : PSListController
@end

@implementation VCamRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [[VCamConfig shared] load];
}

// -- Preference bridging -------------------------------------------------
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = specifier.properties[@"key"] ?: specifier.identifier;
    if (!key) return specifier.properties[@"default"];

    id value = [[VCamConfig shared] objectForKey:key];
    return value ?: specifier.properties[@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = specifier.properties[@"key"] ?: specifier.identifier;
    if (!key) return;

    VCamConfig *cfg = [VCamConfig shared];
    [cfg setObject:value forKey:key];
    [cfg commit];   // writes the plist, republishes shared state, notifies

    // Media and audio paths need the daemon to reopen its reader.
    if ([key isEqualToString:@kVCamPrefSourcePath] ||
        [key isEqualToString:@kVCamPrefAudioPath]) {
        vcam_notify_post(kVCamNotifyMediaChanged);
    }

    // HUD visibility is a live request, not just a stored flag.
    if ([key isEqualToString:@kVCamPrefHUDEnabled]) {
        [[VCamHUDBridge shared] requestHUDVisible:[value boolValue]];
    }
}

// -- Actions -------------------------------------------------------------
- (void)checkHUD {
    __weak typeof(self) weakSelf = self;
    [[VCamHUDBridge shared] probeWithCompletion:^(VCamHUDAvailability a) {
        NSString *message;
        switch (a) {
            case VCamHUDAvailabilityAvailable:
                message = @"SpringBoard HUD 已安装且有响应。";
                break;
            case VCamHUDAvailabilityUnavailable:
                message = @"HUD 没有响应。所有功能仍可在「Wam Bam 虚拟相机」App 里使用，那里有完整的控制项，打开 App 就能操作虚拟相机。"
                           ""
                           ""
                           "";
                break;
            default:
                message = @"无法确定 HUD 状态。";
                break;
        }
        [weakSelf alert:@"HUD 状态" message:message];
    }];
}

- (void)clearKillSwitch {
    if (!vcam_bootguard_is_killed()) {
        [self alert:@"熔断开关"
            message:@"熔断开关当前未触发，无需清除。"];
        return;
    }

    UIAlertController *a = [UIAlertController
        alertControllerWithTitle:@"清除熔断开关"
                         message:@"这会在下次启动时重新允许注入相机守护进程。只在已经处理掉崩溃原因之后才清除。"
                                  ""
                                  ""
                  preferredStyle:UIAlertControllerStyleAlert];

    [a addAction:[UIAlertAction actionWithTitle:@"取消"
                                          style:UIAlertActionStyleCancel
                                        handler:nil]];

    __weak typeof(self) weakSelf = self;
    [a addAction:[UIAlertAction actionWithTitle:@"清除"
                                          style:UIAlertActionStyleDestructive
                                        handler:^(UIAlertAction *x) {
        vcam_bootguard_clear_killed();
        [weakSelf alert:@"完成"
                message:@"熔断开关已清除。respring 或重启后生效。"];
    }]];

    [self presentViewController:a animated:YES completion:nil];
}

- (void)openApp {
    // PreferenceLoader bundles live inside Preferences, which cannot use
    // UIApplication openURL directly, so go through the shared-application
    // workspace the same way other Settings panes do.
    Class ws = NSClassFromString(@"LSApplicationWorkspace");
    if (ws) {
        id workspace = [ws performSelector:@selector(defaultWorkspace)];
        SEL open = NSSelectorFromString(@"openApplicationWithBundleID:");
        if ([workspace respondsToSelector:open]) {
            #pragma clang diagnostic push
            #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [workspace performSelector:open
                            withObject:@"com.yiffysec.wambamvcam.app"];
            #pragma clang diagnostic pop
            return;
        }
    }
    [self alert:@"打开 App"
        message:@"桌面上的「Wam Bam 虚拟相机」里可以做素材导入、"
                 ""];
}

- (void)alert:(NSString *)title message:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *a = [UIAlertController
            alertControllerWithTitle:title message:message
                      preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
    });
}

@end
