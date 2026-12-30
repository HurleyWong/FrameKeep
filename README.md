# 拾影 · FrameKeep

用 SwiftUI 和 PhotoKit 编写的 iPhone、iPad 照片整理工具。可以从最近拍的照片开始，也可以打乱顺序，看看几年前的今天。

<p align="center">
  <img src="Docs/Deck.jpg" width="31%" alt="整理照片与相簿快捷入口">
  <img src="Docs/Memories.jpg" width="31%" alt="随机回顾、往年今日与月份">
  <img src="Docs/Albums.jpg" width="31%" alt="分类与系统相簿">
</p>

上图来自 iOS 18.5 模拟器的演示模式。项目使用 iOS 27.2 SDK 构建，iOS 26 及以上会采用系统 Liquid Glass 导航与交互控件。较早版本使用系统背景和标准按钮。

## 第一次运行

1. 使用 Xcode 27.2 打开 `FrameKeep.xcodeproj`。工程包含共享的 `FrameKeep` Scheme，无需安装第三方依赖。
2. 选择 iOS 18.0 或更高版本的 iPhone 或 iPad 模拟器，按 ⌘R。
3. 选择 **先试试演示照片**，即可用 8 张内置样片体验完整的整理流程。演示的操作仅存在内存中。可在整理页右上角的设置里重置演示或连接系统图库。
4. 要在自己的设备运行，在 **Signing & Capabilities** 选择自己的开发团队。如签名提示标识符不可用，将 App 的 Bundle Identifier 改为团队可用的唯一值。

## 使用方法

| 入口或动作 | 效果 |
| --- | --- |
| 左滑 / 待删除 | 加入本机待删除清单，可以恢复。 |
| 右滑 / 保留 | 记为已处理，从整理队列中移除，仍能在回顾和相簿里看到。 |
| 上滑 / 跳过 | 暂时略过，当前队列结束时可以重新查看。 |
| 轻点相簿 | 加入系统相簿并保留。加号用于创建相簿，创建后点选新相簿即可归类。 |
| 双击 / 爱心 | 切换系统收藏状态，留在当前照片。 |
| 轻点照片 / 双指张开 | 打开全屏预览，普通照片可捏合缩放和拖动。支持视频、实况照片和动态 GIF。 |
| 轻点日期 / 双指捏合 | 打开同一天的照片和视频，点任一项即可从该项开始整理。 |
| 左上角对比 | 上下对照按时间相邻的两项，可将其中一项标为待删除。 |
| 撤销 | 逆序撤销保留、加入待删除、归类或收藏。最多保留本次打开期间最近 100 条操作。 |

**整理** 支持从新到旧或从旧到新，按照片、最近 30 天、视频、截屏、实况、收藏或未归入相簿筛选。重置保留记录不会修改系统相簿、收藏或待删除清单。

**回顾** 提供随机回顾、往年今日与按月回顾。已保留的项目仍可以回顾。日期按设备当前时区归类。

**相簿** 集中展示媒体类型和可写入的系统相簿。可以搜索相簿名，在网格中长按预览，或从某张照片开始逐项整理。

**待删除** 支持多选、全选、长按预览和恢复。选中项目并点删除后，拾影会再次询问，随后通过 PhotoKit 请求系统删除。取消或失败时，清单会保留。**成功删除会影响图库中的原件和所有相簿，也可能随 iCloud 照片同步到其他设备。** 拾影不能撤销系统删除。需要找回时，请检查系统照片中的「最近删除」。

## 数据和权限

- 点击「打开我的照片」才会请求读写权限。部分访问下只展示获准的项目，系统可能限制普通相簿的读取或写入。可在设置中调整授权范围。
- 保留记录和待删除清单以 PhotoKit 本地标识符保存于应用沙盒的 `Application Support/review-v1.json`，使用原子写入和文件保护。删除应用会丢失这些本地记录。演示模式与正式图库隔离。
- 无需账号，没有分析 SDK 或自建照片服务器。系统可按需从 iCloud 下载媒体，使用移动网络时可能产生流量。应用会监听图库变化，并在回到前台时刷新。
- 「未归入相簿」按应用可读取、可写入的相簿成员计算。相邻对比按照时间顺序排列，不进行视觉相似度识别。
- 动态图预览限制在 240 帧以内，并对解码尺寸设置上限。超出限制时可查看静态画面。

## 工程结构

| 路径 | 用途 |
| --- | --- |
| [FrameKeepApp.swift](FrameKeep/FrameKeepApp.swift) | 启动、权限、标签页、设置 |
| [Model/Media.swift](FrameKeep/Model/Media.swift) | 媒体、筛选、手势判定和整理记录 |
| [Model/Library.swift](FrameKeep/Model/Library.swift) | 可观察状态、撤销、进度保存和错误处理 |
| [Model/PhotoService.swift](FrameKeep/Model/PhotoService.swift) | PhotoKit 查询、变更观察和系统写入 |
| [Views](FrameKeep/Views) | 整理卡片、回顾、相簿、待删除与播放器 |
| [FrameKeepTests](FrameKeepTests) / [FrameKeepUITests](FrameKeepUITests) | 单元测试与界面回归测试 |
| [Samples](FrameKeep/Samples) | 由内置图像生成工具制作的演示照片，详见[生成提示词](Docs/Samples.md) |

## 构建与测试

在仓库根目录运行以下命令验证未签名的设备构建。

```sh
xcodebuild -project FrameKeep.xcodeproj -scheme FrameKeep \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

选择本机已安装的模拟器运行测试，或在 Xcode 中按 ⌘U。

```sh
xcrun simctl list devices available
xcodebuild -project FrameKeep.xcodeproj -scheme FrameKeep \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro,OS=18.5' \
  -parallel-testing-enabled NO test
```

界面测试通过 Debug 启动参数 `-samples` 使用内置照片。仓库中的自动化用例不会向系统照片提交删除请求。真机验收建议使用专门的测试图库，覆盖部分授权、iCloud 下载、视频与实况照片播放、深色外观、动态字体和跨设备同步。

### 验证记录

- Xcode 27.2、iOS 27.2 SDK 的未签名 Release 设备构建通过。
- iPhone 16 Pro、iOS 18.5 模拟器通过 8 项单元测试和 4 项界面测试。
- 在独立的测试模拟器中，另行验证了系统照片授权、创建相簿、归类与撤销、收藏与撤销、待删除清单持久化、取消系统删除、确认删除及重启后的图库状态。修改系统图库的验收脚本未纳入常规测试。
- 当前未在 iOS 27 运行环境或实体设备上验收。系统玻璃效果、实况照片、视频、iCloud 和部分授权仍需在这些环境中复核。

## 设计参考

交互参考 [Slidebox](https://apps.apple.com/cn/app/id984305203) 的快捷归类和对比，以及[去留](https://apps.apple.com/cn/app/id6746814283) 的随机回顾和回到拍摄日。界面和图标独立设计。系统控件与照片访问分别参考 Apple 的 [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass)、[材质指南](https://developer.apple.com/design/human-interface-guidelines/materials) 与 [PhotoKit 示例](https://developer.apple.com/documentation/photokit/browsing-and-modifying-photo-albums)。
