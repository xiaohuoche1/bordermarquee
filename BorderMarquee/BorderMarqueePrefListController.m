#import "BorderMarqueePrefListController.h"
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>

static NSUserDefaults *BMPrefsSuite(void) {
    return [[NSUserDefaults alloc] initWithSuiteName:@"com.jiboteng.bordermarquee"];
}

static UIColor *BMPreviewColor(NSInteger index) {
    CGFloat r = 0.15, g = 0.75, b = 1.00;
    switch (index) {
        case 1: r = 0.95; g = 0.20; b = 0.25; break;
        case 2: r = 1.00; g = 0.55; b = 0.10; break;
        case 3: r = 1.00; g = 0.85; b = 0.15; break;
        case 4: r = 0.20; g = 0.85; b = 0.35; break;
        case 5: r = 0.20; g = 0.55; b = 1.00; break;
        case 6: r = 0.65; g = 0.30; b = 0.95; break;
        case 7: r = 0.98; g = 0.45; b = 0.75; break;
        case 8: r = 0.10; g = 0.90; b = 0.80; break;
        case 9: r = 0.95; g = 0.95; b = 0.95; break;
        case 10: r = 0.90; g = 0.15; b = 0.55; break;
        default: break;
    }
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0];
}

/// 预览用的刘海凹口轮廓（几何与 SpringBoard 侧一致，但这里是独立实现，不引用 dylib 符号）
static UIBezierPath *BMPreviewNotchPath(CGRect R, CGFloat r, CGFloat nw, CGFloat d) {
    if (nw < 2.0 || d <= 0.0) {
        return [UIBezierPath bezierPathWithRoundedRect:R cornerRadius:r];
    }
    UIBezierPath *p = [UIBezierPath bezierPath];
    CGFloat x0 = CGRectGetMinX(R), x1 = CGRectGetMaxX(R);
    CGFloat y0 = CGRectGetMinY(R), y1 = CGRectGetMaxY(R);
    CGFloat mx = CGRectGetMidX(R);
    CGFloat a = (CGFloat)M_PI;
    [p moveToPoint:CGPointMake(mx - nw, y0 + d)];
    [p addLineToPoint:CGPointMake(mx + nw, y0 + d)];
    [p addLineToPoint:CGPointMake(mx + nw, y0)];
    [p addLineToPoint:CGPointMake(x1 - r, y0)];
    [p addArcWithCenter:CGPointMake(x1 - r, y0 + r) radius:r
            startAngle:-a / 2.0 endAngle:0.0 clockwise:YES];
    [p addLineToPoint:CGPointMake(x1, y1 - r)];
    [p addArcWithCenter:CGPointMake(x1 - r, y1 - r) radius:r
            startAngle:0.0 endAngle:a / 2.0 clockwise:YES];
    [p addLineToPoint:CGPointMake(x0 + r, y1)];
    [p addArcWithCenter:CGPointMake(x0 + r, y1 - r) radius:r
            startAngle:a / 2.0 endAngle:a clockwise:YES];
    [p addLineToPoint:CGPointMake(x0, y0 + r)];
    [p addArcWithCenter:CGPointMake(x0 + r, y0 + r) radius:r
            startAngle:a endAngle:3.0 * a / 2.0 clockwise:YES];
    [p addLineToPoint:CGPointMake(mx - nw, y0)];
    [p closePath];
    return p;
}

@interface BorderMarqueePrefListController () {
    UITableView *_bmTable;
    UIView *_bmHeader;
}
- (void)rebuildPreview;
- (void)openRepo;
- (void)bm_openURLList:(NSArray<NSString *> *)urls index:(NSUInteger)index;
- (void)showSelfCheck;
- (void)closeSelfCheckPanel;
@end

static NSString *const kBMLastSeenVersionKey = @"BMLastSeenVersion";
static NSString *const kBMCURRENTVersion = @"0.4.47";
static BOOL bmChangelogPresented = NO;

@implementation BorderMarqueePrefListController

- (id)specifiers {
    if (_specifiers == nil) {
        _specifiers = [[self loadSpecifiersFromPlistName:@"Root" target:self] mutableCopy];
        [self bm_applyVisibility];
    }
    return _specifiers;
}

/// 根据当前偏好决定每行是否显示；键缺失（分组行 / 按钮）一律保留。
/// 0.4.32 起设置页大幅精简，只剩「和当前灯效 / 开关有关」的行需要条件显隐。
- (BOOL)bm_shouldShowKey:(NSString *)key defs:(NSUserDefaults *)defs {
    if (key == nil) return YES;

    NSInteger mode = [defs integerForKey:@"BMMode"];
    // 单色类模式：呼吸 / 流星 / 霓虹 / 氛围 / 爆闪 / 静止
    BOOL singleColor = (mode == 1 || mode == 2 || mode == 3 || mode == 4 ||
                        mode == 5 || mode == 8 ||
                        mode == 13 || mode == 14 || mode == 15);

    if ([key isEqual:@"BMColor"]) return singleColor;
    if ([key isEqual:@"BMGradRainbow"]) return (mode == 0);
    if ([key isEqual:@"BMFlowScheme"]) return (mode == 6 || mode == 7);

    // 通知亮起时长：跟随「来通知亮一圈」
    if ([key isEqual:@"BMNotifySeconds"]) {
        id nf = [defs objectForKey:@"BMNotifyFlash"];
        return nf ? [nf boolValue] : YES;
    }
    // 夜间时段：只在开启夜间熄灭后出现
    if ([key isEqual:@"BMNightStart"] || [key isEqual:@"BMNightEnd"]) {
        return [defs boolForKey:@"BMNightEnabled"];
    }
    // 刘海宽度：只在开了「刘海屏灯带绕行」后出现
    if ([key isEqual:@"BMNotchWidth"]) {
        return [defs boolForKey:@"BMNotchWrap"];
    }
    // 灵动岛参数：岛环开关打开后才出现；活动间隙还要「加大间隙」开着
    if ([key isEqual:@"BMIslandScale"] || [key isEqual:@"BMIslandGap"] ||
        [key isEqual:@"BMIslandOffsetX"] || [key isEqual:@"BMIslandOffsetY"] ||
        [key isEqual:@"BMIslandAuto"]) {
        id ie = [defs objectForKey:@"BMIslandEnabled"];
        return ie ? [ie boolValue] : NO;
    }
    if ([key isEqual:@"BMIslandActGap"]) {
        id ie = [defs objectForKey:@"BMIslandEnabled"];
        if (!(ie ? [ie boolValue] : NO)) return NO;
        id au = [defs objectForKey:@"BMIslandAuto"];
        return au ? [au boolValue] : YES;
    }
    return YES;
}

- (void)bm_applyVisibility {
    @try {
        if (_specifiers == nil) return;
        NSUserDefaults *defs = BMPrefsSuite();
        NSMutableIndexSet *hidden = [NSMutableIndexSet indexSet];
        NSUInteger index = 0;
        for (PSSpecifier *spec in _specifiers) {
            NSString *key = [spec propertyForKey:@"key"];
            if (![self bm_shouldShowKey:key defs:defs]) {
                [hidden addIndex:index];
            }
            index++;
        }
        [_specifiers removeObjectsAtIndexes:hidden];

        // 去掉条目被全部隐藏后留下的空分组标题（连续分组 / 末尾分组）
        NSMutableArray *survive = [NSMutableArray array];
        PSSpecifier *pendingGroup = nil;
        BOOL groupHasRow = NO;
        for (PSSpecifier *spec in _specifiers) {
            NSString *cell = [spec propertyForKey:@"cell"];
            BOOL isGroup = [cell isEqual:@"PSGroupCell"];
            if (isGroup) {
                if (pendingGroup && groupHasRow) [survive addObject:pendingGroup];
                pendingGroup = spec;
                groupHasRow = NO;
            } else {
                if (pendingGroup) { [survive addObject:pendingGroup]; pendingGroup = nil; }
                groupHasRow = YES;
                [survive addObject:spec];
            }
        }
        if (pendingGroup && groupHasRow) [survive addObject:pendingGroup];
        [_specifiers setArray:survive];
    } @catch (id e) {
    }
}

/// 运行时安全取列表视图：PSListController 的 view 即其 UITableView；
/// 不同版本若结构不同，退回 KVC，整段包在 @try 内，避免未识别选择器把 Preferences 带崩。
- (UITableView *)bm_tableView {
    @try {
        if ([self.view isKindOfClass:[UITableView class]]) {
            return (UITableView *)self.view;
        }
        id v = [self valueForKey:@"tableView"];
        if ([v isKindOfClass:[UITableView class]]) {
            return (UITableView *)v;
        }
    } @catch (id e) {
    }
    return nil;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    @try {
        _bmTable = [self bm_tableView];
        [self rebuildPreview];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onPrefsChanged:)
                                                     name:NSUserDefaultsDidChangeNotification
                                                   object:nil];
    } @catch (id e) {
    }
}

/// 首次进入设置页（或版本变化后）自动弹一次更新内容
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (bmChangelogPresented) return;
    bmChangelogPresented = YES;
    @try {
        NSUserDefaults *defs = BMPrefsSuite();
        NSString *seen = [defs stringForKey:kBMLastSeenVersionKey];
        if ([seen isEqualToString:kBMCURRENTVersion]) return;
        [defs setObject:kBMCURRENTVersion forKey:kBMLastSeenVersionKey];
        [defs synchronize];
    } @catch (id e) {
    }
    [self performSelector:@selector(showChangelog) withObject:nil afterDelay:0.4];
}

- (void)onPrefsChanged:(NSNotification *)note {
    [self performSelectorOnMainThread:@selector(refreshAndPreview) withObject:nil waitUntilDone:NO];
}

- (void)refreshAndPreview {
    @try {
        [self reloadSpecifiers];
        [self bm_applyVisibility];
        _bmTable = [self bm_tableView];
        [self rebuildPreview];
    } @catch (id e) {
    }
}

- (void)resetDefaults:(id)sender {
    @try {
        NSUserDefaults *defs = BMPrefsSuite();
        NSDictionary<NSString *, id> *current = [defs dictionaryRepresentation];
        for (NSString *key in current.allKeys) {
            [defs removeObjectForKey:key];
        }
        [defs synchronize];
        [self reloadSpecifiers];
        [self bm_applyVisibility];
        _bmTable = [self bm_tableView];
        [self rebuildPreview];
    } @catch (id e) {
    }
}

/// 分组标题统一样式：紫色小字，和卡片里的强调色呼应
- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    @try {
        if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
            UITableViewHeaderFooterView *hv = (UITableViewHeaderFooterView *)view;
            hv.textLabel.textColor = [UIColor colorWithRed:0.45 green:0.33 blue:0.95 alpha:1.0];
            hv.textLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
        }
    } @catch (id e) {
    }
}

- (void)rebuildPreview {
    if (!_bmTable) return;
    @try {
        NSUserDefaults *defs = BMPrefsSuite();
        NSInteger mode = [defs integerForKey:@"BMMode"];
        id rb = [defs objectForKey:@"BMGradRainbow"];
        BOOL rainbow = rb ? [rb boolValue] : YES;
        NSInteger start = [defs integerForKey:@"BMGradStart"];
        NSInteger end = [defs integerForKey:@"BMGradEnd"];
        CGFloat width = [defs doubleForKey:@"BMWidth"];
        if (width < 1.0) width = 4.0;
        id br = [defs objectForKey:@"BMBrightness"];
        CGFloat brightness = br ? [br doubleValue] : 1.0;
        if (brightness < 0.2) brightness = 1.0;

        CGFloat tableWidth = _bmTable.bounds.size.width > 0 ? _bmTable.bounds.size.width : 320.0;
        UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tableWidth, 206.0)];
        header.backgroundColor = [UIColor clearColor];

        // 卡片容器：让预览像一张独立卡片，而不是裸线条浮在页面上
        UIView *card = [[UIView alloc] initWithFrame:CGRectInset(header.bounds, 12.0, 6.0)];
        card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        card.layer.cornerRadius = 16.0;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.layer.masksToBounds = YES;
        [header addSubview:card];

        // 灯带示意（亮度只作用在这一层，避免把下面的文字一起变暗）
        UIView *strip = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, card.bounds.size.width, 112.0)];
        strip.backgroundColor = [UIColor clearColor];
        strip.layer.opacity = brightness;
        strip.userInteractionEnabled = NO;
        [card addSubview:strip];

        CGRect rect = CGRectInset(strip.bounds, 24.0, 18.0);
        CAShapeLayer *mask = [CAShapeLayer layer];
        mask.fillColor = [UIColor clearColor].CGColor;
        mask.strokeColor = [UIColor whiteColor].CGColor;
        mask.lineWidth = width;
        mask.lineCap = kCALineCapRound;
        id nwv = [defs objectForKey:@"BMNotchWrap"];
        BOOL notchWrap = nwv ? [nwv boolValue] : NO;
        if (notchWrap) {
            CGFloat ratio = [defs objectForKey:@"BMNotchWidth"] ? [defs doubleForKey:@"BMNotchWidth"] : 38.0;
            if (!isfinite(ratio) || ratio < 25.0) ratio = 25.0;
            if (ratio > 60.0) ratio = 60.0;
            CGFloat half = MIN(rect.size.width * ratio / 200.0, rect.size.width / 2.0 - 22.0 - 2.0);
            CGFloat depth = MIN(26.0, rect.size.height * 0.34);
            mask.path = BMPreviewNotchPath(rect, 22.0, half, depth).CGPath;
        } else {
            mask.path = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:22.0].CGPath;
        }

        CAGradientLayer *gradient = [CAGradientLayer layer];
        gradient.frame = strip.bounds;
        gradient.mask = mask;
        if (mode == 6 || mode == 7 || mode == 9 || mode == 10 || mode == 11 || mode == 12) {
            // 流水灯：多色离散示意
            NSArray<UIColor *> *palette = @[
                BMPreviewColor(1), BMPreviewColor(2), BMPreviewColor(3),
                BMPreviewColor(4), BMPreviewColor(5), BMPreviewColor(6),
                BMPreviewColor(1)
            ];
            NSMutableArray<id> *cg = [NSMutableArray array];
            for (UIColor *c in palette) [cg addObject:(id)c.CGColor];
            gradient.colors = cg;
        } else if (rainbow) {
            gradient.colors = @[
                (id)[UIColor colorWithRed:0.95 green:0.20 blue:0.25 alpha:1.0].CGColor,
                (id)[UIColor colorWithRed:1.00 green:0.55 blue:0.10 alpha:1.0].CGColor,
                (id)[UIColor colorWithRed:1.00 green:0.85 blue:0.15 alpha:1.0].CGColor,
                (id)[UIColor colorWithRed:0.20 green:0.85 blue:0.35 alpha:1.0].CGColor,
                (id)[UIColor colorWithRed:0.20 green:0.75 blue:1.00 alpha:1.0].CGColor,
                (id)[UIColor colorWithRed:0.65 green:0.30 blue:0.95 alpha:1.0].CGColor,
                (id)[UIColor colorWithRed:0.95 green:0.20 blue:0.25 alpha:1.0].CGColor
            ];
        } else {
            gradient.colors = @[
                (id)BMPreviewColor(start).CGColor,
                (id)BMPreviewColor(end).CGColor
            ];
        }
        gradient.startPoint = CGPointMake(0.0, 0.15);
        gradient.endPoint = CGPointMake(1.0, 0.85);
        [strip.layer addSublayer:gradient];

        // 品牌行：色条 + 名称 + 当前参数摘要
        UIView *accent = [[UIView alloc] initWithFrame:CGRectMake(18.0, 124.0, 4.0, 30.0)];
        accent.backgroundColor = [UIColor colorWithRed:0.49 green:0.36 blue:1.00 alpha:1.0];
        accent.layer.cornerRadius = 2.0;
        [card addSubview:accent];

        UILabel *brand = [[UILabel alloc] initWithFrame:CGRectMake(30.0, 118.0,
                                                                  card.bounds.size.width - 48.0, 22.0)];
        brand.text = @"季伯灯";
        brand.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        brand.textColor = [UIColor labelColor];
        [card addSubview:brand];

        NSInteger secondsV = (NSInteger)[defs doubleForKey:@"BMNotifySeconds"];
        BOOL notifyOn = [defs objectForKey:@"BMNotifyFlash"] ? [defs boolForKey:@"BMNotifyFlash"] : YES;
        NSString *summary = [NSString stringWithFormat:@"灯带宽 %.0f pt · 亮度 %.0f%% · 来通知%@",
                             width, brightness * 100.0, notifyOn ? @"亮一圈" : @"不亮"];
        if (notifyOn && secondsV > 0) {
            summary = [summary stringByAppendingFormat:@"（%ld 秒）", (long)secondsV];
        }
        UILabel *detail = [[UILabel alloc] initWithFrame:CGRectMake(30.0, 140.0,
                                                                   card.bounds.size.width - 48.0, 18.0)];
        detail.text = summary;
        detail.font = [UIFont systemFontOfSize:11.5];
        detail.textColor = [UIColor secondaryLabelColor];
        detail.adjustsFontSizeToFitWidth = YES;
        detail.minimumScaleFactor = 0.8;
        [card addSubview:detail];

        _bmTable.tableHeaderView = header;
        _bmHeader = header;
    } @catch (id e) {
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}


#pragma mark - 更新内容

- (void)showChangelog {
    NSString *text =
        @"0.4.47\n"
        @"· 设置页每个滑条都加了名称和说明，不再是一排看不懂的滑杆\n"
        @"· 灵动岛参数精简：删掉活动态大小/左右/上下三个没用滑条，录屏/听歌只换间隙；补上一直缺的「岛环间隙」滑条\n\n"
        @"0.4.46\n"
        @"· 灵动岛长按展开成大卡片时，岛环跟着放大贴合大卡片（含圆角），不再缩在卡片中间\n"
        @"· 岛环展开/收起跟随提速到 0.5 秒内\n\n"
        @"0.4.45\n"
        @"· 修复部分机器「开了不显示」：灯带/岛环改挂自建窗口，不再被别的插件或系统窗口抢走\n"
        @"· 设置改完立即生效，不用注销（偏好改走通知同步）\n"
        @"· 录屏/听歌时岛环贴真实岛宽只外扩间隙，不再二次放大、下移\n"
        @"· 修复动画约每 5 秒跳回起点\n\n"
        @"0.4.44\n"
        @"· 自适应改成「活动态参数」：开关打开后，一录屏或一放歌，环就换成你自己设的大小 / 间隙 / 左右 / 上下\n"
        @"· 不再猜系统灵动岛有多宽——环跟随你的设置在岛两侧同步加长，岛撑宽也不会被压在里面\n"
        @"· 活动态与常规态之间 0.28 秒平滑过渡，不会瞬跳\n"
        @"· 自检新增「活动态是否生效」一行\n\n"
        @"0.4.43\n"
        @"· 岛体识别再加「深色胶囊特征」：不再只认类名含 Island 的视图，顶部近全黑或圆角≈半高的胶囊也认\n"
        @"· 扫描范围放开到所有可见窗口（原来只扫状态栏层以上，岛在普通窗口里就漏了），遍历预算提到 4200 节点\n"
        @"· 自检「岛体来源」后面补扫描计数（类名命中/形状命中），便于判断是没抓到还是被抓错\n\n"
        @"0.4.42\n"
        @"· 灵动岛环改用「真实岛体」几何：直接读系统灵动岛视图，录屏 / 实时活动 / 放歌把岛撑宽时环跟着走\n"
        @"· 不再按固定 126×37 推算，岛变宽变高环同步贴合，不会压在岛体里面\n"
        @"· 真实岛体读不到时自动回退到按屏宽推算，不影响非灵动岛机型\n"
        @"· 自检面板新增「岛体来源」一行（真实/推算 + 实测尺寸）\n\n"
        @"0.4.41\n"
        @"· 修好灵动岛「自适应避让」不生效：录屏改走「UIScreen 捕获 + 系统录屏指示窗」双路判定\n"
        @"· 听歌判定改为三路：其他 App 出声 / 已静音提示 / SpringBoard 媒体控制器正在播放\n"
        @"· 外扩幅度从固定 3–5pt 加大到默认 14pt 并可调（0–30pt），录屏整档、纯音频七成\n"
        @"· 自检面板新增「自适应避让」一行，直接显示录屏/听歌识别结果与当前外扩量\n\n"
        @"0.4.40\n"
        @"· 灵动岛环自适应：录屏、播放音频时自动往外让 3–5pt，不再压住系统指示与内容\n"
        @"· 灵动岛组新增「自适应避让」开关，可关掉改回固定间距\n\n"
        @"0.4.39\n"
        @"· 与季伯快捷联动：那边短柄面板展开时，这里亮一圈，收起立刻熄灭\n"
        @"· 联动走 Darwin 通知，未安装季伯快捷时完全不受影响\n\n"
        @"0.4.38\n"
        @"· 修复灯带挂到系统辅助窗口（触控可视化窗，层级 1e12）导致「开了看不见」\n"
        @"· 挂载窗口现在只挑真正的界面窗口，异常层级/辅助窗口一律跳过\n\n"
        @"0.4.37\n"
        @"· 新增「运行自检」：设置页里点开就能看清插件有没有真的跑起来\n"
        @"· 自检会列出 dylib 落在哪个目录、包是哪种架构、SpringBoard 是否已加载、窗口数与日志末尾\n"
        @"· 排查不生效不再需要终端敲命令，结论直接写在面板里\n\n"
        @"0.4.36\n"
        @"· 新增启动自检日志，方便排查个别机型/系统上不生效的问题\n"
        @"· 窗口枚举补上场景窗口，改善 iOS 17 上的灯带挂载\n\n"
        @"0.4.35\n"
        @"· 新增 3 种沿屏绕行的灯效：环绕跑马灯、双向对流、乒乓往返\n"
        @"· 关于组新增「添加作者源」，点一下直接跳 Sileo 添加源\n\n"
        @"0.4.34\n"
        @"· 新增「刘海屏灯带绕行」：灯带在刘海处下凹，绕着刘海走\n"
        @"· 新增「刘海宽度 25–60%」，按机型调整凹口宽窄\n"
        @"· 绕行开启时不再叠加整条下移，避免灯带被压太低\n\n"
        @"0.4.33\n"
        @"· 设置页新增「本版更新内容」入口，进入设置会自动提示一次\n"
        @"· 刘海调试：「避开刘海」开关，按屏幕实测安全区自动下移灯带\n"
        @"· 刘海调试：「顶部下移 0–80pt」滑条，可手动精调\n"
        @"· 插件详情简介按现有功能重写\n\n"
        @"0.4.32\n"
        @"· 修复来通知不亮：改为扫描全部窗口检测横幅，轮询降到 1 秒\n"
        @"· 新增「试一下通知灯效」，点一下即可验证链路\n"
        @"· 灵动岛环改为独立开关，全屏隐藏与常态条件都不再影响它\n"
        @"· 灵动岛支持大小 70–150%、左右 ±40pt 微调\n"
        @"· 设置页精简为 7 组，滑条标签统一标注范围与作用\n\n"
        @"0.4.30\n"
        @"· 新增灵动岛跑马灯\n"
        @"· 全新图标，设置页改为卡片式预览";

    UIViewController *vc = [[UIViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];

    UIControl *backdrop = [[UIControl alloc] initWithFrame:vc.view.bounds];
    backdrop.backgroundColor = [UIColor clearColor];
    [backdrop addTarget:self action:@selector(closeChangelogPanel)
       forControlEvents:UIControlEventTouchUpInside];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [vc.view addSubview:backdrop];

    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemBackgroundColor];
    card.layer.cornerRadius = 16.0;
    card.layer.masksToBounds = YES;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:card];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"更新内容";
    title.font = [UIFont boldSystemFontOfSize:17];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:title];

    UILabel *ver = [[UILabel alloc] init];
    ver.text = kBMCURRENTVersion;
    ver.font = [UIFont systemFontOfSize:12];
    ver.textColor = [UIColor secondaryLabelColor];
    ver.textAlignment = NSTextAlignmentCenter;
    ver.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:ver];

    UITextView *body = [[UITextView alloc] init];
    body.text = text;
    body.font = [UIFont systemFontOfSize:13];
    body.textColor = [UIColor labelColor];
    body.backgroundColor = [UIColor clearColor];
    body.editable = NO;
    body.scrollEnabled = YES;
    body.alwaysBounceVertical = YES;
    body.textContainerInset = UIEdgeInsetsMake(4.0, 2.0, 4.0, 2.0);
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:body];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"知道了" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:15];
    [close addTarget:self action:@selector(closeChangelogPanel)
    forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:close];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:300.0],

        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:16.0],
        [title.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [title.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],

        [ver.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2.0],
        [ver.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [ver.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],

        [body.topAnchor constraintEqualToAnchor:ver.bottomAnchor constant:8.0],
        [body.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12.0],
        [body.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12.0],
        [body.heightAnchor constraintEqualToConstant:320.0],

        [close.topAnchor constraintEqualToAnchor:body.bottomAnchor constant:6.0],
        [close.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [close.heightAnchor constraintEqualToConstant:40.0],
        [close.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10.0],
    ]];

    [body setContentOffset:CGPointZero animated:NO];
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)closeChangelogPanel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - 赞助 / QQ 群

/// 弹出赞助面板：半透明蒙层 + 圆角卡片 + 收款码
- (void)showSponsor {
    UIViewController *vc = [[UIViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];

    UIControl *backdrop = [[UIControl alloc] initWithFrame:vc.view.bounds];
    backdrop.backgroundColor = [UIColor clearColor];
    [backdrop addTarget:self action:@selector(closeSponsorPanel)
       forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:backdrop];

    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemBackgroundColor];
    card.layer.cornerRadius = 16.0;
    card.layer.masksToBounds = YES;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:card];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"赞助一下（喝杯饮料）";
    title.font = [UIFont boldSystemFontOfSize:17];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:title];

    UIImage *qrImage = [UIImage imageNamed:@"SponsorQR.png"
                                  inBundle:[NSBundle bundleForClass:[self class]]
             compatibleWithTraitCollection:nil];
    UIImageView *qr = [[UIImageView alloc] initWithImage:qrImage];
    qr.contentMode = UIViewContentModeScaleAspectFit;
    qr.layer.cornerRadius = 8.0;
    qr.layer.masksToBounds = YES;
    qr.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:qr];

    UILabel *hint = [[UILabel alloc] init];
    hint.text = qrImage ? @"微信扫一扫上面的二维码即可赞助，也可以截图后从相册选图付款"
                        : @"收款码图片缺失，请重新安装插件后再试";
    hint.font = [UIFont systemFontOfSize:13];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.numberOfLines = 0;
    hint.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:hint];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:15];
    [close addTarget:self action:@selector(closeSponsorPanel)
    forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:close];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:300.0],

        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:16.0],
        [title.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [title.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],

        [qr.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12.0],
        [qr.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [qr.widthAnchor constraintEqualToConstant:200.0],
        [qr.heightAnchor constraintEqualToConstant:272.0],

        [hint.topAnchor constraintEqualToAnchor:qr.bottomAnchor constant:10.0],
        [hint.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20.0],
        [hint.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20.0],

        [close.topAnchor constraintEqualToAnchor:hint.bottomAnchor constant:6.0],
        [close.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [close.heightAnchor constraintEqualToConstant:40.0],
        [close.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10.0],
    ]];

    [self presentViewController:vc animated:YES completion:nil];
}

- (void)closeSponsorPanel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

/// 添加作者源：优先 Sileo，其次 Zebra，最后退回网页
- (void)openRepo {
    NSString *repo = @"https://xiaohuoche1.github.io/jibo-repo/";
    NSArray<NSString *> *candidates = @[
        [NSString stringWithFormat:@"sileo://source/%@", repo],
        [NSString stringWithFormat:@"zbra://sources/add/%@", repo],
        repo
    ];
    [self bm_openURLList:candidates index:0];
}

/// 依次尝试候选 URL，前一个打不开就试下一个
- (void)bm_openURLList:(NSArray<NSString *> *)urls index:(NSUInteger)index {
    if (index >= urls.count) return;
    NSURL *u = [NSURL URLWithString:urls[index]];
    if (!u) {
        [self bm_openURLList:urls index:index + 1];
        return;
    }
    [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:^(BOOL ok) {
        if (!ok) [self bm_openURLList:urls index:index + 1];
    }];
}

/// 加入 QQ 群：优先群名片深链，失败退回网页
- (void)joinQQGroup {
    NSURL *qq = [NSURL URLWithString:@"mqqapi://card/show_pslcard?src_type=internal"
                                     @"&version=1&uin=934601686&card_type=group&source=qrcode"];
    if (qq) {
        [[UIApplication sharedApplication] openURL:qq options:@{} completionHandler:^(BOOL ok) {
            if (!ok) {
                NSURL *web = [NSURL URLWithString:@"https://qun.qq.com/"];
                if (web) [[UIApplication sharedApplication] openURL:web
                                                            options:@{}
                                                  completionHandler:nil];
            }
        }];
    }
}

/// 发一条测试通知给 SpringBoard 侧，用它验证通知灯效（不依赖真实的微信 / 短信通知）
static BOOL BMPostTestNotify(void) {
    const char *paths[] = {"/usr/lib/libnotify.dylib", "/usr/lib/libnotify.so", "/usr/lib/libSystem.B.dylib"};
    for (int i = 0; i < 3; i++) {
        void *h = dlopen(paths[i], RTLD_LAZY);
        if (!h) continue;
        int (*post)(const char *) = (int (*)(const char *))dlsym(h, "notify_post");
        if (post) {
            post("com.jiboteng.bordermarquee.test");
            return YES;
        }
    }
    return NO;
}

- (void)testNotify {
    BOOL ok = BMPostTestNotify();
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"通知灯效测试"
                                                              message:(ok ? @"已发出测试信号，回到桌面等 1–2 秒，边框应整圈亮起后自动收起。\n\n如果没反应：把「来通知亮一圈」关掉再打开一次，再点这个按钮。"
                                                                           : @"测试通道不可用，请直接发一条微信消息验证。")
                                                       preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - 运行自检

static NSString *BMSelfMark(BOOL ok) { return ok ? @"✔" : @"✘"; }

/// 读 Mach-O 头部判断切片（只读前 8 字节，Prefs 进程也安全）
static NSString *BMSelfArch(NSString *path) {
    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!h) return @"无法读取";
    NSData *head = [h readDataOfLength:8];
    [h closeFile];
    if (head.length < 8) return @"读取失败";
    const uint8_t *p = head.bytes;
    uint32_t be = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
    if (be == 0xcafebabeu) {
        uint32_t n = ((uint32_t)p[4] << 24) | ((uint32_t)p[5] << 16) | ((uint32_t)p[6] << 8) | (uint32_t)p[7];
        return [NSString stringWithFormat:@"双切片 fat（%u 个架构）", (unsigned)n];
    }
    uint32_t le = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
    if (le == 0xfeedfacfu) {
        uint32_t cpu = (uint32_t)p[4] | ((uint32_t)p[5] << 8) | ((uint32_t)p[6] << 16) | ((uint32_t)p[7] << 24);
        if (cpu == 0x0100000cu) return @"单切片 arm64";
        if (cpu == 0x8100000cu) return @"单切片 arm64e";
        return [NSString stringWithFormat:@"单切片 cpu=0x%x", cpu];
    }
    return @"未知格式";
}

- (NSString *)bm_selfCheckText {
    NSString *rootlessP = @"/var/jb/Library/MobileSubstrate/DynamicLibraries/BorderMarquee.dylib";
    NSString *roothideP = @"/var/containers/Bundle/tweaksupport/Library/MobileSubstrate/DynamicLibraries/BorderMarquee.dylib";
    NSString *realRootP = @"/Library/MobileSubstrate/DynamicLibraries/BorderMarquee.dylib";
    NSFileManager *fm = [NSFileManager defaultManager];

    BOOL hasJB  = [fm fileExistsAtPath:@"/var/jb"];
    BOOL hasRL  = [fm fileExistsAtPath:rootlessP];
    BOOL hasRH  = [fm fileExistsAtPath:roothideP];
    BOOL hasRR  = [fm fileExistsAtPath:realRootP];

    NSUserDefaults *d = BMPrefsSuite();
    [d synchronize];
    double beat     = [d doubleForKey:@"BMBeat"];
    double loadTime = [d doubleForKey:@"BMLoadTime"];
    NSInteger pid   = [d integerForKey:@"BMLoadPID"];
    NSInteger loads = [d integerForKey:@"BMLoadCount"];
    NSString *sbVer = [d stringForKey:@"BMLoadVersion"];
    NSInteger wins  = [d integerForKey:@"BMWinCount"];
    NSString *winCls= [d stringForKey:@"BMWinClass"];
    double winLvl   = [d doubleForKey:@"BMWinLevel"];
    BOOL attached   = [d boolForKey:@"BMAttached"];
    BOOL islandVis  = [d boolForKey:@"BMIslandVisible"];
    double topSafe  = [d doubleForKey:@"BMDeviceTopSafe"];
    id autoObj      = [d objectForKey:@"BMAutoOn"];
    BOOL autoOn     = autoObj ? [d boolForKey:@"BMAutoOn"] : YES;
    BOOL autoRec    = [d boolForKey:@"BMAutoRec"];
    BOOL autoPlay   = [d boolForKey:@"BMAutoPlay"];
    double autoExtra= [d doubleForKey:@"BMAutoExtra"];
    BOOL islandReal = [d boolForKey:@"BMIslandReal"];
    double islandW   = [d doubleForKey:@"BMIslandSizeW"];
    double islandH   = [d doubleForKey:@"BMIslandSizeH"];
    NSString *scan   = [d stringForKey:@"BMIslandScan"];
    BOOL actNow      = [d boolForKey:@"BMIslandActNow"];
    id enObj        = [d objectForKey:@"BMEnabledNow"];
    BOOL enabledNow = enObj ? [d boolForKey:@"BMEnabledNow"] : NO;
    double age      = (beat > 0.0) ? (CFAbsoluteTimeGetCurrent() - beat) : -1.0;
    BOOL loaded     = (age >= 0.0 && age < 20.0);

    NSString *logPath = @"/var/mobile/Library/BorderMarquee/debug.log";
    BOOL hasLog = [fm fileExistsAtPath:logPath];
    NSString *tail = @"（无日志文件）";
    if (hasLog) {
        NSString *all = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil];
        NSArray *lines = [all componentsSeparatedByString:@"\n"];
        NSMutableArray *pick = [NSMutableArray array];
        for (NSString *l in lines) if (l.length) [pick addObject:l];
        NSUInteger n = pick.count;
        NSUInteger from = n > 8 ? n - 8 : 0;
        tail = [[pick subarrayWithRange:NSMakeRange(from, n - from)] componentsJoinedByString:@"\n"];
        if (!tail.length) tail = @"（日志为空）";
    }

    NSString *verdict;
    if (loaded) {
        if (attached)
            verdict = @"插件已在 SpringBoard 里运行，灯带正在显示。\n如果屏幕上还是看不见：多半是被别的插件的高层窗口盖住，或灯带宽度/亮度调得太小。";
        else
            verdict = @"插件已在 SpringBoard 里运行，但灯带当前被条件藏起来了。\n依次检查：启用开关、常态显示是不是「仅充电/仅通知」、显示范围、夜间熄灭时段、全屏 App 隐藏、是不是锁屏状态。改完不用注销，1 秒内生效。";
    } else {
        if (hasRR && !hasRL && !hasRH)
            verdict = @"文件落在真实根 /Library —— 这是隐根包被装进了无根越狱，注入器只会读 /var/jb，所以永远不会加载。\n处理：卸载后改装有根（rootless）包。";
        else if (hasRL)
            verdict = @"文件落点正确（/var/jb），但 SpringBoard 没有上报心跳 —— 说明注入器没有把本插件注进 SpringBoard。\n处理：先注销（respring）一次再看；仍然没有心跳，说明这套越狱没在给 SpringBoard 注入，与插件本身无关。";
        else if (hasRH)
            verdict = @"文件在隐根目录（tweaksupport）—— 这是隐根环境。\n处理：改装有隐根（roothide）包。";
        else
            verdict = @"三个位置都没有 dylib —— 包没有真正装到系统里（可能安装失败或被卸载）。\n处理：重新安装一次再回来看这里。";
    }

    NSString *arch = hasRL ? BMSelfArch(rootlessP) : (hasRH ? BMSelfArch(roothideP) : (hasRR ? BMSelfArch(realRootP) : @"—"));
    NSString *loadAgo = @"—";
    if (loadTime > 0.0) {
        double ago = CFAbsoluteTimeGetCurrent() - loadTime;
        if (ago < 3600.0) loadAgo = [NSString stringWithFormat:@"%.0f 秒前", ago];
        else loadAgo = [NSString stringWithFormat:@"%.0f 分钟前", ago / 60.0];
    }

    NSMutableString *t = [NSMutableString string];
    [t appendFormat:@"设置页版本 %@\n\n", kBMCURRENTVersion];
    [t appendString:@"【文件落点】\n"];
    [t appendFormat:@"%@ /var/jb/…/BorderMarquee.dylib（无根）\n", BMSelfMark(hasRL)];
    [t appendFormat:@"%@ tweaksupport/…/BorderMarquee.dylib（隐根）\n", BMSelfMark(hasRH)];
    [t appendFormat:@"%@ /Library/…/BorderMarquee.dylib（真实根，属错装）\n", BMSelfMark(hasRR)];
    [t appendFormat:@"%@ /var/jb 目录存在\n", BMSelfMark(hasJB)];
    [t appendFormat:@"实际包架构：%@\n\n", arch];

    [t appendString:@"【SpringBoard 侧】\n"];
    [t appendFormat:@"心跳：%@\n", loaded ? [NSString stringWithFormat:@"✔ 正常（%.0f 秒前）", age] : (age < 0 ? @"✘ 从未上报" : [NSString stringWithFormat:@"✘ 已停（%.0f 秒前）", age])];
    [t appendFormat:@"加载次数：%ld 次，最近一次 %@\n", (long)loads, loadAgo];
    [t appendFormat:@"进程 PID：%ld，上报版本：%@\n", (long)pid, sbVer ?: @"—"];
    [t appendFormat:@"窗口数：%ld，顶层：%@（level %.0f）\n", (long)wins, winCls ?: @"—", winLvl];
    [t appendFormat:@"灯带正在显示：%@，岛环正在显示：%@，开关读数：%@，顶部安全区 %.0f\n",
        BMSelfMark(attached), BMSelfMark(islandVis),
        enObj ? (enabledNow ? @"开" : @"关") : @"—", topSafe];
    [t appendFormat:@"自适应避让：%@，录屏=%@ 听歌=%@，当前外扩 %.0fpt\n\n",
        autoOn ? @"开" : @"关",
        autoRec ? @"识别到" : @"未识别",
        autoPlay ? @"识别到" : @"未识别",
        autoExtra];
    [t appendFormat:@"岛体来源：%@，实测 %.0f×%.0f（扫描 类名/形状=%@）\n\n",
        islandReal ? @"真实灵动岛" : @"按屏宽推算",
        islandW, islandH, scan ?: @"—"];
    [t appendFormat:@"活动态参数：%@\n\n", actNow ? @"✔ 已生效（识别到录屏/音乐）" : @"未生效（没录屏也没放歌）"];

    [t appendFormat:@"【日志末尾】%@\n%@\n\n", hasLog ? logPath : @"（文件不存在）", tail];
    [t appendString:@"【结论】\n"];
    [t appendString:verdict];
    return t;
}

- (void)showSelfCheck {
    NSString *text = [self bm_selfCheckText];

    UIViewController *vc = [[UIViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];

    UIControl *backdrop = [[UIControl alloc] initWithFrame:vc.view.bounds];
    backdrop.backgroundColor = [UIColor clearColor];
    [backdrop addTarget:self action:@selector(closeSelfCheckPanel)
       forControlEvents:UIControlEventTouchUpInside];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [vc.view addSubview:backdrop];

    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemBackgroundColor];
    card.layer.cornerRadius = 16.0;
    card.layer.masksToBounds = YES;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:card];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"运行自检";
    title.font = [UIFont boldSystemFontOfSize:17];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:title];

    UITextView *body = [[UITextView alloc] init];
    body.text = text;
    body.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    body.textColor = [UIColor labelColor];
    body.backgroundColor = [UIColor clearColor];
    body.editable = NO;
    body.scrollEnabled = YES;
    body.alwaysBounceVertical = YES;
    body.textContainerInset = UIEdgeInsetsMake(4.0, 2.0, 4.0, 2.0);
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:body];

    UIButton *copy = [UIButton buttonWithType:UIButtonTypeSystem];
    [copy setTitle:@"复制" forState:UIControlStateNormal];
    copy.titleLabel.font = [UIFont systemFontOfSize:15];
    [copy addTarget:self action:@selector(copySelfCheck:) forControlEvents:UIControlEventTouchUpInside];
    copy.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:copy];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:15];
    [close addTarget:self action:@selector(closeSelfCheckPanel) forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:close];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:330.0],

        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:16.0],
        [title.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [title.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],

        [body.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:10.0],
        [body.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12.0],
        [body.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12.0],
        [body.heightAnchor constraintEqualToConstant:400.0],

        [copy.topAnchor constraintEqualToAnchor:body.bottomAnchor constant:6.0],
        [copy.centerXAnchor constraintEqualToAnchor:card.centerXAnchor constant:-44.0],
        [copy.heightAnchor constraintEqualToConstant:40.0],

        [close.topAnchor constraintEqualToAnchor:body.bottomAnchor constant:6.0],
        [close.centerXAnchor constraintEqualToAnchor:card.centerXAnchor constant:44.0],
        [close.heightAnchor constraintEqualToConstant:40.0],

        [card.bottomAnchor constraintEqualToAnchor:close.bottomAnchor constant:10.0],
    ]];

    [body setContentOffset:CGPointZero animated:NO];
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)copySelfCheck:(id)sender {
    [UIPasteboard generalPasteboard].string = [self bm_selfCheckText];
}

- (void)closeSelfCheckPanel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
