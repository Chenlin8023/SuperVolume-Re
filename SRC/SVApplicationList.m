// SVApplicationList.m — 应用白名单页（占位实现：方法表/语义已定案，体 TODO）
// 真值：decompiled/SuperVolumePrefs.arm64.c（viewDidLoad @0x4000 / save @0x5c70 /
//       slide @0x7be4 / didSelectRow @0x7e2c …20 方法全集见 strings/SuperVolumePrefs.methods.txt）
// 行为定案：列表=已安装 app（名称/bundle 搜索过滤）；点行勾选；save →
//   写 com.xx.superVolume 域 apps=[{bundle,name,level,mix}]（≤128 去重）→
//   notify_post(com.xx.superVolume/changed) → SVInjectionSync 原子重写 TweakInject filter
// 【改动 C】footer 已在 SVRootListController.m 补"待连接"语义说明

#import "SVRootListController.h"
#import "SuperVolume.h"
#import <notify.h>

@implementation SVApplicationList

- (void)viewDidLoad {
    [super viewDidLoad];
    // TODO 转写 @0x4000：UITableView + UISearchController("搜索应用名称或 Bundle ID")
    self.title = @"APP 生效设置";
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    // 占位期自证：页面能进且明确告知"列表未转写"，不让人误判成空白故障
    UILabel *notice = [[UILabel alloc] init];
    notice.text = @"白名单应用列表尚未转写（二期）。\n已保存的白名单仍然生效，此处暂不可增删。";
    notice.numberOfLines = 0;
    notice.textAlignment = NSTextAlignmentCenter;
    notice.font = [UIFont systemFontOfSize:15];
    notice.textColor = UIColor.secondaryLabelColor;
    notice.translatesAutoresizingMaskIntoConstraints = NO;
    [self.tableView addSubview:notice];
    [NSLayoutConstraint activateConstraints:@[
        [notice.centerXAnchor constraintEqualToAnchor:self.tableView.centerXAnchor],
        [notice.centerYAnchor constraintEqualToAnchor:self.tableView.centerYAnchor],
        [notice.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.tableView.leadingAnchor constant:32],
        [notice.trailingAnchor constraintLessThanOrEqualToAnchor:self.tableView.trailingAnchor constant:-32],
    ]];
}

// UISearchResultsUpdating（声明于 SVApplicationList.h；完整过滤二期 @0x5514 转写）
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
}

// TODO 转写 @0x5c70
- (void)save {
    // apps 规范化（复用 _SVSavedApps 同规则：≤128/去重/bundle≤179）→ CFPreferences 写 apps
    // → CFPreferencesAppSynchronize → notify_post(SV_NOTIF_CHANGED)
}

// TODO @0x7e2c 勾选/取消；@0x7be4/@0x7dc4 默认音量滑条侧滑；@0x60b4 行数；
// @0x62f8 cell（图标+名称+勾选态+默认音量副标题）；@0x5514 搜索过滤

@end
