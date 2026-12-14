// SVRootListController.m — 设置面板主页（复原自 decompiled/SuperVolumePrefs.arm64.c）
// specifiers @0x946c / readHUDOpacity @0x8364 / setHUDOpacity @0x8718 /
// readHUDSeconds @0x8be0 / setHUDSeconds @0x8ef0 / controllerForSpecifier @0x937c
// viewDidLoad @0x9d8c。改动 C：备注文案增补（待连接语义）+ 改动 A 后的描述更新。

#import "SVRootListController.h"
#import "SuperVolume.h"
#import "SVDiag.h"
#import <UIKit/UIKit.h>
#import <notify.h>

// prefs 二进制内自实现一份与 dylib 相同的 helper（独立 Mach-O，无共享符号）
// @0x8d08 / @0x8520
static id _SVRead(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key,
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
}
static float _SVHUDBackgroundOpacity(void) {
    id v = _SVRead(SV_KEY_HUD_OPACITY);
    double d = [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 70.0;
    if (isinf(d)) return 0.7f;
    return (float)(MIN(100.0, MAX(0.0, d)) / 100.0);
}
static double _SVHUDDismissSeconds(void) {
    id v = _SVRead(SV_KEY_HUD_SECONDS);
    double d = [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 5.0;
    if (isinf(d)) return 5.0;
    return MIN(120.0, MAX(1.0, d));
}

@implementation SVRootListController

// @0x9d8c
- (void)viewDidLoad {
    [super viewDidLoad];
    SVDiagSetTag(@"prefs");
    SVDiagLog(@"panel open enabled=%@ apps=%@", _SVRead(SV_KEY_ENABLED), _SVRead(SV_KEY_APPS));
    self.title = @"多路音频控制";
    self.view.tintColor = [UIColor colorWithRed:SV_TINT_R green:SV_TINT_G blue:SV_TINT_B alpha:1.0];
    UITableView *table = [self _SVSettingsTable:self.view];
    table.backgroundColor = UIColor.systemGroupedBackgroundColor;
    // 【本轮去除】原"呼出音量 HUD"头部按钮：音量键/双指/面板按钮三条呼出路径已实机通过，按钮冗余
}

// @0x9f9c — 递归找 view 树里的 UITableView
- (UITableView *)_SVSettingsTable:(UIView *)view {
    if ([view isKindOfClass:[UITableView class]]) return (UITableView *)view;
    for (UIView *v in view.subviews) {
        UITableView *t = [self _SVSettingsTable:v];
        if (t) return t;
    }
    return nil;
}

// 头部卡片按钮已按用户要求移除（2026-12-14）：音量键呼出（hardkey+SBVolumeControl+poll
// 三源）、桌面双指下滑均已实机通过，面板内按钮冗余。

// @0x946c — 面板行结构（PSFramework 原生 specifier，无 libprefs 依赖）
- (NSArray *)specifiers {
    if (_specifiers != nil) return _specifiers;  // PSListController 缓存语义（原版判 ivar；self.specifiers 会无限自递归——.ips 实锤 0x4354 栈溢出）
    NSMutableArray *specs = [NSMutableArray array];

    PSSpecifier *header = [PSSpecifier groupSpecifierWithName:@"多路音频控制"];
    [specs addObject:header];

    PSSpecifier *enabled = [PSSpecifier preferenceSpecifierNamed:@"总开关"
        target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:)
        detail:nil cell:PSSwitchCell edit:nil];
    [enabled setProperty:@YES forKey:@"default"];
    [enabled setProperty:SV_KEY_ENABLED forKey:@"key"];
    [enabled setProperty:SV_DOMAIN forKey:@"defaults"];
    [enabled setProperty:SV_NOTIF_CHANGED forKey:@"PostNotification"];
    [specs addObject:enabled];

    PSSpecifier *apps = [PSSpecifier preferenceSpecifierNamed:@"APP 生效设置"
        target:self set:nil get:nil detail:[SVApplicationList class]
        cell:PSLinkCell edit:nil];
    apps.identifier = @"SVApplications";
    [apps setProperty:[UIImage systemImageNamed:@"square.stack.3d.up.fill"] forKey:@"iconImage"];
    [specs addObject:apps];

    PSSpecifier *appsFooter = [PSSpecifier groupSpecifierWithName:@"HUD 外观"];
    // 【改动 C】应用列表语义备注（原版 footer @0xd85e 前的分组说明 + 新增待连接解释）
    [appsFooter setProperty:@"点按应用行勾选或取消，最多选择 128 项。后台自动同步注入名单，"
        @"通常需要几秒，无需重新打包。\n\n"
        @"勾选后胶囊显示「待连接」，表示该应用尚未加载插件：\n"
        @"· 首次勾选：完全退出并重开该应用即可生效\n"
        @"· 已重启仍显示：系统注入开关未放行该应用，或其音频引擎不在支持范围\n"
        @"· 取消勾选不会从运行中的进程卸载插件\n"
        @"· 应急止损：把上面的总开关关掉即可暂停注入所有应用（重开总开关后需重启应用）"
        forKey:@"footerText"];
    [specs addObject:appsFooter];

    PSSpecifier *opacityInput = [PSSpecifier preferenceSpecifierNamed:@"胶囊不透明度（%）"
        target:self set:@selector(setHUDOpacity:specifier:) get:@selector(readHUDOpacity:)
        detail:nil cell:PSEditTextCell edit:nil];
    opacityInput.identifier = @"SVHUDOpacityInput";
    [opacityInput setProperty:@70 forKey:@"default"];
    [opacityInput setProperty:@(UIKeyboardTypeNumberPad) forKey:@"keyboardType"];
    [specs addObject:opacityInput];

    // 动态滑条：拖动/输入即写偏好 + appearanceChanged → HUD 实时重渲染（免重开面板）
    PSSpecifier *opacitySlider = [PSSpecifier preferenceSpecifierNamed:@"胶囊不透明度"
        target:self set:@selector(setHUDOpacity:specifier:) get:@selector(readHUDOpacity:)
        detail:nil cell:PSSliderCell edit:nil];
    opacitySlider.identifier = @"SVHUDOpacitySlider";
    [opacitySlider setProperty:@0 forKey:@"min"];
    [opacitySlider setProperty:@100 forKey:@"max"];
    [opacitySlider setProperty:@YES forKey:@"showValue"];
    [opacitySlider setProperty:@NO forKey:@"isContinuous"];
    [specs addObject:opacitySlider];

    // 【re.7】卡片背景：暖色玻璃衬底；卡片外触摸仍全屏拦截
    PSSpecifier *backdropGroup = [PSSpecifier groupSpecifierWithName:@"卡片背景"];
    [backdropGroup setProperty:@"HUD 显示期间屏幕中部显示一张横向圆角玻璃卡片，"
        @"暖琥珀衬色浓度默认 40%；卡片外区域无可见遮罩。点卡片以外任意区域或卡片空白处关闭 HUD，"
        @"触摸不会穿透；点胶囊只续期不关闭。胶囊最多同屏显示 7 个，更多可左右滑动查看。"
        @"与「胶囊不透明度」独立：胶囊决定本体可读性，卡片决定衬底深浅（0=卡片隐形）。"
        forKey:@"footerText"];
    [specs addObject:backdropGroup];

    PSSpecifier *backdropInput = [PSSpecifier preferenceSpecifierNamed:@"卡片背景浓度（%）"
        target:self set:@selector(setHUDBackdrop:specifier:) get:@selector(readHUDBackdrop:)
        detail:nil cell:PSEditTextCell edit:nil];
    backdropInput.identifier = @"SVHUDBackdropInput";
    [backdropInput setProperty:@40 forKey:@"default"];
    [backdropInput setProperty:@(UIKeyboardTypeNumberPad) forKey:@"keyboardType"];
    [specs addObject:backdropInput];

    PSSpecifier *backdropSlider = [PSSpecifier preferenceSpecifierNamed:@"卡片背景"
        target:self set:@selector(setHUDBackdrop:specifier:) get:@selector(readHUDBackdrop:)
        detail:nil cell:PSSliderCell edit:nil];
    backdropSlider.identifier = @"SVHUDBackdropSlider";
    [backdropSlider setProperty:@0 forKey:@"min"];
    [backdropSlider setProperty:@100 forKey:@"max"];
    [backdropSlider setProperty:@YES forKey:@"showValue"];
    [backdropSlider setProperty:@NO forKey:@"isContinuous"];
    [specs addObject:backdropSlider];

    PSSpecifier *secondsGroup = [PSSpecifier groupSpecifierWithName:@"HUD 自动关闭"];
    [secondsGroup setProperty:@"1–120 秒，默认 5 秒。输入后收起键盘保存，或拖动滑块调整；"
        @"下次呼出面板生效。" forKey:@"footerText"];
    [specs addObject:secondsGroup];

    PSSpecifier *secondsInput = [PSSpecifier preferenceSpecifierNamed:@"关闭时间（秒）"
        target:self set:@selector(setHUDSeconds:specifier:) get:@selector(readHUDSeconds:)
        detail:nil cell:PSEditTextCell edit:nil];
    secondsInput.identifier = @"SVHUDDismissInput";
    [secondsInput setProperty:@"5" forKey:@"placeholder"];
    [secondsInput setProperty:@(UIKeyboardTypeNumberPad) forKey:@"keyboardType"];
    [specs addObject:secondsInput];

    PSSpecifier *secondsSlider = [PSSpecifier preferenceSpecifierNamed:@"自动关闭时间"
        target:self set:@selector(setHUDSeconds:specifier:) get:@selector(readHUDSeconds:)
        detail:nil cell:PSSliderCell edit:nil];
    secondsSlider.identifier = @"SVHUDDismissSlider";
    [secondsSlider setProperty:@1 forKey:@"min"];
    [secondsSlider setProperty:@120 forKey:@"max"];
    [secondsSlider setProperty:@YES forKey:@"showValue"];
    [secondsSlider setProperty:@NO forKey:@"isContinuous"];
    [specs addObject:secondsSlider];

    PSSpecifier *gestureGroup = [PSSpecifier groupSpecifierWithName:@"HUD 呼出"];
    [gestureGroup setProperty:@"双指下滑呼出默认启用，不需要时可用下方开关整体关闭。"
        @"「音量变化呼出」关闭后，音量键/控制中心调节系统音量不再弹出 HUD（只调音量）。"
        @"横屏默认关闭，避免游戏和横屏应用里误触。修改后立即生效。"
        forKey:@"footerText"];
    [specs addObject:gestureGroup];

    PSSpecifier *summon = [PSSpecifier preferenceSpecifierNamed:@"双指下滑呼出"
        target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:)
        detail:nil cell:PSSwitchCell edit:nil];
    [summon setProperty:SV_DOMAIN forKey:@"defaults"];
    [summon setProperty:SV_KEY_GESTURE_SUMMON forKey:@"key"];
    [summon setProperty:@YES forKey:@"default"];
    [summon setProperty:SV_NOTIF_CHANGED forKey:@"PostNotification"];
    [specs addObject:summon];

    PSSpecifier *volSummon = [PSSpecifier preferenceSpecifierNamed:@"音量变化呼出"
        target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:)
        detail:nil cell:PSSwitchCell edit:nil];
    [volSummon setProperty:SV_DOMAIN forKey:@"defaults"];
    [volSummon setProperty:SV_KEY_VOLUME_SUMMON forKey:@"key"];
    [volSummon setProperty:@YES forKey:@"default"];
    [volSummon setProperty:SV_NOTIF_CHANGED forKey:@"PostNotification"];
    [specs addObject:volSummon];

    PSSpecifier *landscape = [PSSpecifier preferenceSpecifierNamed:@"横屏（游戏）也启用"
        target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:)
        detail:nil cell:PSSwitchCell edit:nil];
    [landscape setProperty:SV_DOMAIN forKey:@"defaults"];
    [landscape setProperty:SV_KEY_LANDSCAPE forKey:@"key"];
    [landscape setProperty:@NO forKey:@"default"];
    [landscape setProperty:SV_NOTIF_GESTURE_CHANGED forKey:@"PostNotification"];
    [specs addObject:landscape];

    PSSpecifier *about = [PSSpecifier emptyGroupSpecifier];
    // 【改动 A 已反映】原版"音量键只控制系统音量" → 音量键现在也呼出面板；
    // 【改动 A】点空白处关闭、面板水平居中已加入说明；【改动 B】透明度说明保留
    [about setProperty:
        @"呼出方式\n"
        @"· 双指下滑（超过 70 点松开）：桌面或已勾选且已重启的应用内可用（可开关）\n"
        @"· 系统音量键/音量变化：按音量键呼出面板（可用「音量变化呼出」开关关闭，"
        @"关闭后音量键只调系统音量）\n"
        @"· 手势插件可发送 Darwin 通知 com.xx.superVolume/open\n"
        @"· 点卡片以外任意区域、卡片空白处，或点右上角 ✕ 关闭\n\n"
        @"面板读数\n"
        @"· 主百分比与填充表示应用独立增益；点击胶囊高度直接设置 0–100%，"
        @"上下拖动微调，双击静音\n"
        @"· 胶囊底部「系」数值单独实时显示系统音量；实际输出同时受两者影响\n"
        @"· 「待连接」表示应用尚未加载插件（见 APP 生效设置分组说明）\n\n"
        @"音频支持\n"
        @"· AVPlayer / AVAudioPlayer / AVSampleBufferAudioRenderer 路径"
        @"（YouTube、爱奇艺需实机验证）\n"
        @"· 混音不保证阻止应用主动暂停或后台挂起\n\n"
        @"背景板\n"
        @"· HUD 显示期间胶囊条下方衬一张圆角卡片：点卡片外任意区域或卡片空白处关闭 HUD，"
        @"触摸不会穿透到底层界面\n"
        @"· 点音量胶囊区域只续期显示时间，不会关闭；卡片浓度见上方「卡片背景」组，"
        @"胶囊本体浓度用「胶囊不透明度」，两者独立\n\n"
        @"诊断日志\n"
        @"· 运行日志在 /var/mobile/Library/SuperVolumeRe/diag.log"
        @"（各应用的事件汇入同一文件；超过 256KB 自动从头重新记录）\n"
        @"· 可用 Filza 等文件管理器取回，反馈问题时请附上"
        forKey:@"footerText"];
    [specs addObject:about];

    _specifiers = [specs mutableCopy];
    return _specifiers;
}

// @0x937c — PSListController 标准 get 语义
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    id def = [specifier propertyForKey:@"default"];
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
        (__bridge CFStringRef)SV_DOMAIN)) ?: def;
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    CFPreferencesSetValue((__bridge CFStringRef)key, (__bridge CFTypeRef)value,
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize((__bridge CFStringRef)SV_DOMAIN);
    notify_post(SV_NOTIF_CHANGED.UTF8String);
    SVDiagLog(@"prefs set key=%@ value=%@ readback=%@", key, value,
              CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                  (__bridge CFStringRef)SV_DOMAIN)));
}

// @0x937c — PSControlTableCell controlChanged: 链找接收者的必经之路；
// 缺这个方法总开关拨动即 unrecognized selector SIGABRT（.ips 120941 实锤）
- (id)controllerForSpecifier:(PSSpecifier *)specifier {
    if ([specifier.identifier isEqualToString:@"SVApplications"]) {
        return [[SVApplicationList alloc] initWithStyle:UITableViewStyleGrouped];
    }
    return [super controllerForSpecifier:specifier];
}

// @0x8364 — 滑条返 NSNumber(0-100)，输入框返字符串
- (id)readHUDOpacity:(PSSpecifier *)specifier {
    float v = _SVHUDBackgroundOpacity();
    if ([specifier.identifier isEqualToString:@"SVHUDOpacityInput"])
        return [@((NSInteger)(v * 100.0)) stringValue];
    return @(v * 100.0);
}

// @0x8718 — 输入框走 NSScanner 严格整数 0-100（失败 reload 回显），
// 写 CFPreferences + appearanceChanged + 双 specifier 同步刷新（动态滑条实时生效的关键）
- (void)setHUDOpacity:(id)value specifier:(PSSpecifier *)specifier {
    double v = 0;
    if ([specifier.identifier isEqualToString:@"SVHUDOpacityInput"]) {
        NSString *s = [[value description] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSScanner *sc = [NSScanner scannerWithString:s];
        NSInteger n = 0;
        if (![sc scanInteger:&n] || !sc.isAtEnd || n < 0 || n > 100) {
            [self reloadSpecifier:specifier];
            return;
        }
        v = n;
    } else {
        v = [value doubleValue];
        if (isinf(v)) return;
        v = MIN(100.0, MAX(0.0, v));
    }
    CFPreferencesSetValue((__bridge CFStringRef)SV_KEY_HUD_OPACITY, (__bridge CFTypeRef)@(v),
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize((__bridge CFStringRef)SV_DOMAIN);
    notify_post(SV_NOTIF_APPEARANCE_CHANGED.UTF8String);
    NSString *twin = [specifier.identifier isEqualToString:@"SVHUDOpacitySlider"]
        ? @"SVHUDOpacityInput" : @"SVHUDOpacitySlider";
    PSSpecifier *other = [self specifierForID:twin];
    if (other) [self reloadSpecifier:other];
}

// 【re.5】背景板遮罩（hudBackdropOpacity 0-100，默认 40；结构同 setHUDOpacity 双 specifier 同步）
- (id)readHUDBackdrop:(PSSpecifier *)specifier {
    id v = _SVRead(SV_KEY_BACKDROP_OPACITY);
    double d = 40.0;
    if ([v respondsToSelector:@selector(doubleValue)]) d = [v doubleValue];
    if (isinf(d)) d = 40.0;
    d = MIN(100.0, MAX(0.0, d));
    if ([specifier.identifier isEqualToString:@"SVHUDBackdropInput"])
        return [@((NSInteger)d) stringValue];
    return @(d);
}

- (void)setHUDBackdrop:(id)value specifier:(PSSpecifier *)specifier {
    double v = 0;
    if ([specifier.identifier isEqualToString:@"SVHUDBackdropInput"]) {
        NSString *s = [[value description] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSScanner *sc = [NSScanner scannerWithString:s];
        NSInteger n = 0;
        if (![sc scanInteger:&n] || !sc.isAtEnd || n < 0 || n > 100) {
            [self reloadSpecifier:specifier];
            return;
        }
        v = n;
    } else {
        v = [value doubleValue];
        if (isinf(v)) return;
        v = MIN(100.0, MAX(0.0, v));
    }
    CFPreferencesSetValue((__bridge CFStringRef)SV_KEY_BACKDROP_OPACITY, (__bridge CFTypeRef)@(v),
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize((__bridge CFStringRef)SV_DOMAIN);
    notify_post(SV_NOTIF_CHANGED.UTF8String);   // reloadSettings → HUD 可见时即重渲染背景板
    NSString *twin = [specifier.identifier isEqualToString:@"SVHUDBackdropSlider"]
        ? @"SVHUDBackdropInput" : @"SVHUDBackdropSlider";
    PSSpecifier *other = [self specifierForID:twin];
    if (other) [self reloadSpecifier:other];
}

// @0x8be0
- (id)readHUDSeconds:(PSSpecifier *)specifier {
    double v = _SVHUDDismissSeconds();
    if ([specifier.identifier isEqualToString:@"SVHUDDismissInput"])
        return [@((NSInteger)v) stringValue];
    return @(v);
}

// @0x8ef0 — 同 setHUDOpacity 结构，写 hudDismissSeconds + /changed（1–120 严格界内）
- (void)setHUDSeconds:(id)value specifier:(PSSpecifier *)specifier {
    double v = 0;
    if ([specifier.identifier isEqualToString:@"SVHUDDismissInput"]) {
        NSString *s = [[value description] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSScanner *sc = [NSScanner scannerWithString:s];
        NSInteger n = 0;
        if (![sc scanInteger:&n] || !sc.isAtEnd || n < 1 || n > 120) {
            [self reloadSpecifier:specifier];
            return;
        }
        v = n;
    } else {
        v = [value doubleValue];
        if (isinf(v)) return;
        v = MIN(120.0, MAX(1.0, v));
    }
    CFPreferencesSetValue((__bridge CFStringRef)SV_KEY_HUD_SECONDS, (__bridge CFTypeRef)@(v),
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize((__bridge CFStringRef)SV_DOMAIN);
    notify_post(SV_NOTIF_CHANGED.UTF8String);
    NSString *twin = [specifier.identifier isEqualToString:@"SVHUDDismissSlider"]
        ? @"SVHUDDismissInput" : @"SVHUDDismissSlider";
    PSSpecifier *other = [self specifierForID:twin];
    if (other) [self reloadSpecifier:other];
}

// @0xa728 viewDidLayoutSubviews（头部卡片宽度自适应，体 TODO .c:2254-2320）
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
}

@end
