# GlassAlert

把 iOS 系统弹窗（`UIAlertController`）换成 iOS 26 那种「液态玻璃」外观的越狱插件。

- 包名：`com.yu.glassalert`
- 注入：`com.apple.springboard`
- 目标：iOS 15 / 16，arm64 + arm64e，RootHide / rootless / rootful 三种打包方式
- 玻璃算法移植自 [dotdot911/Glassify](https://github.com/dotdot911/Glassify)（Apache-2.0），只取了它的数学，没有引入整套框架

## 效果

- 卡片背景 = 真实玻璃：Metal 单次渲染，SDF 连续圆角 + 边缘折射 + 模糊金字塔 + 内缘高光
- 卡片宽度 328pt（系统默认约 270pt）
- 两个按键改成底部并排胶囊：取消＝浅蓝、删除＝红，白字，无白边
- 系统自带的分隔线、材质层、原生底板全部隐藏

## 源码结构

```
Hooks/
  YuGlassAlertMain.m        运行时 swizzle _UIAlertControllerView 的
                            layoutSubviews / didMoveToWindow
Sources/
  YuGlassAlertMetal.m       Metal 渲染器：整屏抓帧 → 裁剪 → 玻璃着色 → 读回 CGImage
  YuGlassAlertMetal.h
  YuGlassAlert.metal        玻璃着色器（SDF / 折射 / 13-tap 下采样 / 高光）
  YuGlassAlertShaderSource.h  ↑ 由 tools/embed-shader.sh 生成，勿手改
  YuGlassAlertGlass.m       玻璃卡片的总调度：抓屏、缓存、层级摆放、兜底
  YuGlassAlertGlass.h
  YuGlassAlertLayout.m      按键胶囊与文字排版（颜色、位置、去分隔线）
  YuGlassAlertLayout.h
  YuGlassAlertLiquid.m      Core Animation 高光/描边（作为 Metal 失败时的装饰）
  YuGlassAlertLiquid.h
  YuGlassAlertConfig.m      偏好读取（Darwin 通知刷新）
  YuGlassAlertConfig.h
  YuGlassAlertPreferences.h 偏好文件读写
  YuGlassAlertPaths.h       rootful / rootless / roothide 路径适配
tools/
  embed-shader.sh           把 .metal 转成 C 字符串头文件
Headers/
  YuGlassAlertPrivate.h     私有类声明
```

## 工作流程

1. `_UIAlertControllerView` 第一次布局时，用 `_UICreateScreenUIImage()`（UIKitCore 私有接口）
   抓一张整屏图，降采样到 1px/pt 存起来——**必须在卡片画出来之前抓**，否则会拍到卡片自己。
2. 把系统底板压下去：卡片直系子视图里，含文字的提到 `zPosition 500`，其余压到 `100`；
   材质视图（`UIVisualEffectView` / 类名含背景关键字的）隐藏，`backgroundFilters` 清空。
3. 玻璃层放在 `zPosition 400`，用抓到的整屏图裁出卡片区域，交给 Metal 着色器渲染：
   - 连续圆角 SDF（supercircle，k≈1.5286649）
   - `lens()` 内外两层边缘折射
   - 13-tap 下采样金字塔 + `lodFor()` 渐进模糊
   - 内缘高光（key / fill 两个光瓣）+ face / bleed 颜色矩阵
   - 参数用 Glassify 对「Regular 玻璃」标定的那套值
4. 渲染结果读回 `CGImage` 贴到 `CALayer.contents`；Metal 不可用时退回 CoreImage，
   再不行退回系统 `UIVisualEffectView` 模糊。
5. 按键：找到 `_UIAlertControllerActionView`，读 `_action.style` 判断是否 destructive，
   设置胶囊底色（蓝 / 红）和白色文字；横向用 frame，纵向用平移 transform
   （系统的约束不受影响，所以不会被拉回去）。

## 构建

需要 Theos（推荐 roothide 版）+ iPhoneOS 16.x SDK：

```sh
export THEOS=/path/to/theos
sh build.sh roothide     # 或 rootless / rootful / all
```

产物在 `packages/`。`build.sh` 会先跑 `tools/embed-shader.sh` 重新生成着色器头文件。

CI：`.github/workflows/build.yml`，push 到 `main` 自动构建，并先用
`xcrun metal` 校验着色器能否编译。

## 已知问题

- 按键位置依赖系统 ActionView 的 frame/transform 行为，iOS 16.1 上仍需实机验证
- CoreImage 兜底路径在 SpringBoard 里可能拿不到软件渲染器（会再退到模糊兜底）