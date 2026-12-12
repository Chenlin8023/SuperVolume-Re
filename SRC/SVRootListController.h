// SVRootListController.h / SVApplicationList.h — 设置面板类（体 TODO：
// 真值 decompiled/SuperVolumePrefs.arm64.c，方法表已复原，方法地址见行注释）

#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

// theos 的 Preferences 头未暴露这个框架方法（设备 runtime 上存在）：
// 注意：PSListController 在 iOS 17 上【没有】initWithStyle:（.ips 实锤 unrecognized selector），
// 原版 SVApplicationList 的父类是 UITableViewController（原版导入 _OBJC_METACLASS_$_UITableViewController），
// initWithStyle: 由它提供。
@interface PSListController (SVFrameworkExtras)
- (id)controllerForSpecifier:(PSSpecifier *)specifier;
@end

@interface SVRootListController : PSListController
// @0x8364 readHUDOpacity:        → _SVHUDBackgroundOpacity 同源（prefs 二进制内自实现一份）
// @0x8718 setHUDOpacity:specifier: → 写 hudBackgroundOpacity + /changed + appearanceChanged
// @0x8be0 readHUDSeconds:        → hudDismissSeconds
// @0x8ef0 setHUDSeconds:specifier: → 写 hudDismissSeconds + /changed
// @0x937c controllerForSpecifier: → SVApplications 行跳 SVApplicationList
// @0x946c specifiers:            → 代码构建：总开关 / HUD外观(不透明度70%说明) / HUD自动关闭
//                                  (1-120秒默认5) / 双指下滑手势(横屏开关) / 应用与控制 / 说明
// @0x9d8c viewDidLoad            → 标题/页脚长说明（__ustring 0xda1a 大段文案）
// @0xa728 viewDidLayoutSubviews
- (id)readHUDOpacity:(id)specifier;
- (void)setHUDOpacity:(id)value specifier:(id)specifier;
- (id)readHUDSeconds:(id)specifier;
- (void)setHUDSeconds:(id)value specifier:(id)specifier;
- (id)controllerForSpecifier:(id)specifier;
- (NSArray *)specifiers;
@end

@interface SVApplicationList : UITableViewController <UISearchResultsUpdating, UITableViewDelegate, UITableViewDataSource>
// initWithStyle: 继承自 UITableViewController（原版 @0x937c 传 style=2）
// @0x4000 viewDidLoad            → 列表+搜索 UISearchController
// @0x5514 updateSearchResultsForSearchController:
// @0x5c70 save                   → 写 apps 键(≤128 去重) + notify_post(/changed) → daemon 重写 filter
// @0x7be4 slide: / 0x7dc4 finishSlide:  → 行侧滑（默认音量 %.0f%% 编辑）
// @0x7e2c tableView:didSelectRowAtIndexPath: → 勾选/取消
// 20 方法全集见 strings/SuperVolumePrefs.methods.txt
@property (nonatomic, copy) NSArray *applications;   // @0x815c/0x8180
@property (nonatomic, copy) NSArray *visibleApps;    // @0x81bc/0x81e0
@property (nonatomic, copy) NSSet *selected;         // @0x821c/0x8240
@property (nonatomic, strong) UISearchController *search; // @0x827c/0x82a0
- (void)save;
- (void)updateSearchResultsForSearchController:(UISearchController *)sc;
@end

// 面板可读文案（__ustring @0xd6a2-0xdd28，全量见 analysis/.../strings/SuperVolumePrefs.arm64.txt 段）
// 注意：面板二进制是独立 Mach-O，构建时单独 ldid -S + PAC 补丁（AGENTS 硬规则 1）
