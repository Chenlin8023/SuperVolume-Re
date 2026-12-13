// SVApplicationList.m — APP 生效设置页（完整复原自 decompiled/SuperVolumePrefs.arm64.c）
//   viewDidLoad @0x4000 + 后台扫描块 @0x4c54（LSApplicationWorkspace 全量应用）
//   updateSearchResults @0x5586 + 过滤/排序块 @0x58a8/0x5a44 + save @0x5c70 + _SVWrite @0x5ef0
//   表格数据源 @0x5fc0-0x62f8+ / slide: @0x7c88 / finishSlide: @0x7dc4 / didSelect @0x7e2c
//   文案取自 prefs __ustring 段（APP 生效设置/搜索应用名称或 Bundle ID/
//   已启用 %lu 个 · 当前列表 %lu 个/点按应用行勾选或取消…/默认音量 %.0f%%）
// 勾选 = selected[bundle] = @{bundle,name,level,mix} 可变字典；save = allKeys 排序后
// 按 key 序写出 apps 偏好并 post /changed（守护进程据此重写注入名单）。

#import "SVRootListController.h"
#import "SuperVolume.h"
#import "SVDiag.h"
#import <UIKit/UIKit.h>
#import <notify.h>
#import <dlfcn.h>
#import <objc/message.h>

// 本 Mach-O 自带 helper（原版 prefs 二进制同款，独立符号）
static id _SVLRead(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key,
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
}

// @0x5ef0 — 写偏好 + 同步 + post /changed
static void _SVLWrite(NSString *key, id value) {
    CFPreferencesSetValue((__bridge CFStringRef)key, (__bridge CFTypeRef)value,
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSynchronize((__bridge CFStringRef)SV_DOMAIN,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    notify_post(SV_NOTIF_CHANGED.UTF8String);
    SVDiagLog(@"whitelist saved count=%lu key=%@",
              (unsigned long)([value isKindOfClass:[NSArray class]] ? [(NSArray *)value count] : 0),
              key);
}

// @0xdf24 同款
static float _SVLClamp(float v) {
    if (isinf(v)) return 1.0f;
    return MIN(1.0f, MAX(0.0f, v));
}

// @0x4704 — apps 偏好规范化：≤128、去重、bundle≤179、level clamp、mix 默认 true
static NSArray *_SVLSavedApps(void) {
    id v = _SVLRead(SV_KEY_APPS);
    if (![v isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *item in v) {
        if (out.count > 0x7f) break;
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *bundle = item[@"bundle"];
        if (![bundle isKindOfClass:[NSString class]] || bundle.length == 0 || bundle.length > 0xb3)
            continue;
        if ([seen containsObject:bundle]) continue;
        [seen addObject:bundle];
        id name = item[@"name"];
        if (![name isKindOfClass:[NSString class]]) name = @"";
        id lv = item[@"level"];
        float level = 1.0f;
        if ([lv respondsToSelector:@selector(floatValue)])
            level = _SVLClamp([lv floatValue]);
        BOOL mix = item[@"mix"] ? [(NSNumber *)item[@"mix"] boolValue] : YES;
        [out addObject:@{@"bundle": bundle, @"name": name,
                         @"level": @(level), @"mix": @(mix)}];
    }
    return out;
}

// @0x7d3c 区 — 应用图标三级兜底（与 SVHUD.m 同源；prefs 独立 Mach-O 自带一份）
static UIImage *_SVLAppIcon(NSString *bundle) {
    SEL iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:iconSel]) {
        UIImage *img = ((id(*)(id, SEL, NSString *, id, CGFloat))objc_msgSend)
            ([UIImage class], iconSel, bundle, @0, [UIScreen mainScreen].scale);
        if (img) return img;
    }
    SEL proxySel = NSSelectorFromString(@"applicationProxyForIdentifier:");
    Class LSProxy = NSClassFromString(@"LSApplicationProxy");
    id proxy = nil;
    if (LSProxy && [LSProxy respondsToSelector:proxySel])
        proxy = ((id(*)(id, SEL, NSString *))objc_msgSend)(LSProxy, proxySel, bundle);
    SEL variantSel = NSSelectorFromString(@"iconDataForVariant:");
    if (proxy && [proxy respondsToSelector:variantSel]) {
        NSData *data = ((id(*)(id, SEL, NSInteger))objc_msgSend)(proxy, variantSel, 2);
        if (data.length > 0) {
            UIImage *img = [UIImage imageWithData:data];
            if (img) return img;
        }
    }
    return [UIImage systemImageNamed:@"app.fill"];
}

@interface SVApplicationList () {
    NSMutableArray *_applications;   // 全量安装应用 [{bundle,name}]（后台扫描，主线程落地）
    NSMutableArray *_visibleApps;    // 当前展示（搜索过滤 + 勾选优先排序后）
    NSMutableDictionary *_selMap;  // bundle → @{bundle,name,level,mix} 可变字典
    UISearchController *_search;
}
@end

@implementation SVApplicationList

// @0x4000
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"APP 生效设置";
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.sectionHeaderTopPadding = 14.0;
    self.tableView.rowHeight = 68.0;
    self.tableView.contentInset = UIEdgeInsetsMake(6.0, 0, 20.0, 0);
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;

    _selMap = [NSMutableDictionary dictionary];
    for (NSDictionary *e in _SVLSavedApps())
        _selMap[e[@"bundle"]] = [e mutableCopy];

    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.searchBar.placeholder = @"搜索应用名称或 Bundle ID";
    self.navigationItem.searchController = _search;
    self.definesPresentationContext = YES;
    self.view.tintColor = [UIColor colorWithRed:SV_TINT_R green:SV_TINT_G blue:SV_TINT_B alpha:1.0];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _applications = [NSMutableArray array];
    _visibleApps = [NSMutableArray array];

    // 后台全量扫描安装应用（LSApplicationWorkspace 私有 API，探测后调用）
    __weak typeof(self) wself = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *apps = [NSMutableArray array];
        Class ws = NSClassFromString(@"LSApplicationWorkspace");
        SEL wsSel = NSSelectorFromString(@"defaultWorkspace");
        id workspace = nil;
        if (ws && [ws respondsToSelector:wsSel])
            workspace = ((id(*)(id, SEL))objc_msgSend)(ws, wsSel);
        SEL allSel = NSSelectorFromString(@"allApplications");
        NSArray *proxies = nil;
        if (workspace && [workspace respondsToSelector:allSel])
            proxies = ((id(*)(id, SEL))objc_msgSend)(workspace, allSel);
        NSMutableSet *seen = [NSMutableSet set];
        for (id proxy in proxies) {
            SEL bidSel = NSSelectorFromString(@"applicationIdentifier");
            if (![proxy respondsToSelector:bidSel]) continue;
            NSString *bundle = ((id(*)(id, SEL))objc_msgSend)(proxy, bidSel);
            SEL nameSel = NSSelectorFromString(@"localizedName");
            NSString *name = @"";
            if ([proxy respondsToSelector:nameSel])
                name = ((id(*)(id, SEL))objc_msgSend)(proxy, nameSel) ?: @"";
            if (bundle.length == 0 || [seen containsObject:bundle]
                || [bundle isEqualToString:@"com.apple.springboard"]
                || [bundle isEqualToString:@"com.apple.Preferences"]
                || [bundle isEqualToString:@"wiki.qaq.apelin"]) continue;
            [seen addObject:bundle];
            [apps addObject:@{@"bundle": bundle,
                              @"name": name.length ? name : bundle}];
        }
        [apps sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"name"] localizedCompare:b[@"name"]];
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(wself) sself = wself;
            if (!sself) return;
            sself->_applications = apps;
            [sself updateSearchResultsForSearchController:sself->_search];
        });
    });
}

// @0x5586 — 搜索过滤 + 勾选优先排序 + reload
- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
    NSString *text = sc.searchBar.text ?: @"";
    NSArray *result;
    if (text.length == 0) {
        result = _applications;
    } else {
        NSPredicate *p = [NSPredicate predicateWithBlock:^BOOL(NSDictionary *e, NSDictionary *b) {
            return ([e[@"name"] rangeOfString:text
                      options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound)
                || ([e[@"bundle"] rangeOfString:text
                      options:NSCaseInsensitiveSearch].location != NSNotFound);
        }];
        result = [_applications filteredArrayUsingPredicate:p];
    }
    result = [result sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL sa = _selMap[a[@"bundle"]] != nil, sb = _selMap[b[@"bundle"]] != nil;
        if (sa == sb) return [a[@"name"] localizedCompare:b[@"name"]];
        return sa ? NSOrderedAscending : NSOrderedDescending;
    }];
    _visibleApps = [result mutableCopy];
    [self.tableView reloadData];
    SVDiagLog(@"whitelist visible=%lu apps=%lu selected=%lu", (unsigned long)_visibleApps.count,
              (unsigned long)_applications.count, (unsigned long)_selMap.count);
}

// @0x5c70 — allKeys 排序后按序写出 + post /changed
- (void)save {
    NSArray *keys = [[_selMap allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *k in keys) {
        id e = _selMap[k];
        if (e) [out addObject:e];
    }
    _SVLWrite(SV_KEY_APPS, out);
}

// @0x5fc0 — "已启用 N 个 · 当前列表 M 个"
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)sec {
    return [NSString stringWithFormat:@"已启用 %lu 个 · 当前列表 %lu 个",
            (unsigned long)_selMap.count, (unsigned long)_visibleApps.count];
}

// @0x60b4
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)sec {
    return (NSInteger)_visibleApps.count;
}

// @0x6140 — 已勾选行高 154（带滑条），未勾选 84
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.row < 0 || (NSUInteger)ip.row >= _visibleApps.count) return 84.0;
    NSString *bundle = _visibleApps[ip.row][@"bundle"];
    return _selMap[bundle] ? 154.0 : 84.0;
}

// @0x6288 — 原版页脚（prefs __ustring 0x10478）
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)sec {
    return @"点按应用行勾选或取消，最多选择 128 项。后台自动同步注入名单，通常需要几秒，"
           @"无需重新打包。修改后请完全退出再打开目标应用；取消勾选不会从正在运行的进程中"
           @"卸载插件。系统注入开关仍需允许该应用加载插件；出现在列表不代表其音频引擎已获支持。";
}

// @0x62f8 — 行卡片：图标 + 名称/bundle + 勾选圈；已勾选追加「默认音量 N%」+ 滑条
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *e = _visibleApps[(NSUInteger)ip.row];
    NSString *bundle = e[@"bundle"];
    NSDictionary *sel = _selMap[bundle];

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                  reuseIdentifier:nil];
    cell.backgroundColor = UIColor.clearColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.tintColor = [UIColor colorWithRed:SV_TINT_R green:SV_TINT_G blue:SV_TINT_B alpha:1.0];

    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    card.layer.cornerRadius = 16.0;
    [cell.contentView addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
        [card.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
        [card.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:5.0],
        [card.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-5.0],
    ]];

    UIStackView *outer = [[UIStackView alloc] init];
    outer.axis = UILayoutConstraintAxisVertical;
    outer.spacing = 8.0;
    outer.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *inner = [[UIStackView alloc] init];
    inner.axis = UILayoutConstraintAxisHorizontal;
    inner.spacing = 12.0;
    inner.alignment = UIStackViewAlignmentCenter;

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"app.fill"]];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.layer.cornerRadius = 9.0;
    icon.clipsToBounds = YES;
    [icon setContentCompressionResistancePriority:750 forAxis:UILayoutConstraintAxisHorizontal];
    __weak UIImageView *wicon = icon;
    NSString *iconBundle = [bundle copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        UIImage *img = _SVLAppIcon(iconBundle);
        dispatch_async(dispatch_get_main_queue(), ^{
            [wicon setImage:img];
        });
    });
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:40.0],
        [icon.heightAnchor constraintEqualToConstant:40.0],
    ]];

    UIStackView *text = [[UIStackView alloc] init];
    text.axis = UILayoutConstraintAxisVertical;
    UILabel *name = [[UILabel alloc] init];
    name.text = e[@"name"];
    name.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    UILabel *bid = [[UILabel alloc] init];
    bid.text = bundle;
    bid.font = [UIFont systemFontOfSize:11.0];
    bid.textColor = UIColor.secondaryLabelColor;
    bid.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [text addArrangedSubview:name];
    [text addArrangedSubview:bid];
    [inner addArrangedSubview:icon];
    [inner addArrangedSubview:text];

    UIImageView *check = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:sel ? @"checkmark.circle.fill" : @"circle"]];
    check.tintColor = sel ? cell.tintColor : UIColor.tertiaryLabelColor;
    check.contentMode = UIViewContentModeScaleAspectFit;
    [NSLayoutConstraint activateConstraints:@[
        [check.widthAnchor constraintEqualToConstant:24.0],
        [check.heightAnchor constraintEqualToConstant:24.0],
    ]];
    [inner addArrangedSubview:check];
    [outer addArrangedSubview:inner];

    if (sel) {
        UILabel *pct = [[UILabel alloc] init];
        pct.text = [NSString stringWithFormat:@"默认音量 %.0f%%",
                    [(NSNumber *)sel[@"level"] floatValue] * 100.0f];
        pct.font = [UIFont systemFontOfSize:12.0];
        pct.tag = 900;
        UISlider *slider = [[UISlider alloc] init];
        slider.minimumValue = 0.0;
        slider.maximumValue = 1.0;
        slider.value = [(NSNumber *)sel[@"level"] floatValue];
        slider.accessibilityIdentifier = bundle;
        slider.accessibilityLabel = [NSString stringWithFormat:@"%@ 默认音量", e[@"name"] ?: bundle];
        [slider addTarget:self action:@selector(slide:) forControlEvents:UIControlEventValueChanged];
        [slider addTarget:self action:@selector(finishSlide:)
              forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchUpInside
                                         | UIControlEventTouchCancel];
        [outer addArrangedSubview:pct];
        [outer addArrangedSubview:slider];
    }

    [card addSubview:outer];
    [NSLayoutConstraint activateConstraints:@[
        [outer.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14.0],
        [outer.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14.0],
        [outer.topAnchor constraintEqualToAnchor:card.topAnchor constant:12.0],
        [outer.bottomAnchor constraintLessThanOrEqualToAnchor:card.bottomAnchor constant:-12.0],
    ]];
    return cell;
}

// @0x7c88 — 滑条实时：写 selected[bundle][level] + 刷新 tag 900 文本
- (void)slide:(UISlider *)slider {
    NSMutableDictionary *sel = _selMap[slider.accessibilityIdentifier];
    if (!sel) return;
    sel[@"level"] = @(slider.value);
    UILabel *pct = (UILabel *)[slider.superview viewWithTag:900];
    pct.text = [NSString stringWithFormat:@"默认音量 %.0f%%", slider.value * 100.0f];
}

// @0x7dc4 — 松手落盘
- (void)finishSlide:(UISlider *)slider {
    [self slide:slider];
    [self save];
}

// @0x7e2c — 勾选/取消（≤128）→ save → 重算可见列表
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:NO];
    NSDictionary *e = _visibleApps[(NSUInteger)ip.row];
    NSString *bundle = e[@"bundle"];
    if (_selMap[bundle]) {
        [_selMap removeObjectForKey:bundle];
    } else if (_selMap.count < SV_APPS_MAX) {
        NSMutableDictionary *entry = [@{@"bundle": bundle,
                                        @"name": e[@"name"] ?: @"",
                                        @"level": @1,
                                        @"mix": @YES} mutableCopy];
        _selMap[bundle] = entry;
    }
    [self save];
    [self updateSearchResultsForSearchController:_search];
}

@end
