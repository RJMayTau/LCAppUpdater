# LCAppUpdater

[English](README.md) · [简体中文](README.zh-CN.md) · [更新日志](CHANGELOG.md)

> 个人研究、自用的 Vibe Coding 作品，不是正式发行版，也不承诺兼容性、稳定性或长期维护。

LCAppUpdater 是给 [LiveContainer](https://github.com/LiveContainer/LiveContainer)
写的宿主侧源管理与更新插件。把 `LCAppUpdater.dylib` 注入 LiveContainer
**自身**后，可以检查已安装应用的更新、浏览软件源、管理 JSON 源和 GitHub
仓库源、管理插件（Tweaks），并把安装交给 LiveContainer 的原生安装流程。

- 最新正式版：**1.5.22** · 开发版：**1.5.23-beta.1**
- 系统要求：iOS 15+，arm64 · 许可：MIT

## 功能

四个标签页：**已安装 / 软件源 / 插件 / 设置**。没有单独的「更新」页，也没有
「全部更新」——可更新应用在「已安装」页筛选后逐个更新。

- **已安装**：列出全部已安装应用，顶部胶囊按全部 / 可更新 / 已是最新 /
  未匹配筛选，支持搜索、排序与列表 / 3 列 / 4 列 / 卡片布局。上滑时胶囊行
  动画隐藏，下滑恢复；搜索框常驻。点进应用可看详情、版本历史、绑定更新源、
  重装或卸载。
- **软件源**：浏览所有 JSON 源和 GitHub 仓库源中的应用。顶部源胶囊切换
  全部 / 单个源；布局与排序（默认 / 最近更新 / 名称 A-Z）和已安装页一致，
  同样支持上滑隐藏胶囊行。源加载失败或使用缓存时会标出状态。
- **先下载、后确认**：更新或安装时先把 IPA 下载到本地（显示进度，可暂停 /
  继续 / 取消；校验大小，GitHub 源还校验 SHA-256），再弹确认窗（图标、
  旧 → 新版本、大小 / 日期、更新日志），确认后才交给 LiveContainer 安装。
  取消则下载保留在归档中；重装或回退到已下载的版本不用重复下载。
- **下载管理在设置页**：「设置 → 下载」管理已归档的 IPA（每个应用保留
  0/1/2/3 份，默认 2 份；总量上限 2 GB），可安装、左滑删除。保留 0 份时
  仅在确认安装成功后自动删除。
- **插件（Tweaks）**：管理全局与各 App 分组的插件：启用 / 停用、重命名、
  删除、导入（`.dylib` / `.deb` / `.framework`、直链或 GitHub 仓库）、
  每个插件单独的更新源、检查更新、更新前备份与回退、重新签名。
- **设置**：源管理、插件更新（含接收测试版更新开关）、GitHub 授权、
  下载管理、悬浮按钮显示页面、配置备份 / 恢复（GitHub Token 永不进备份）、
  诊断日志。
- **悬浮按钮**：LiveContainer「应用」页上的紧凑图标按钮（可改为仅「源」页
  或两页都显示），可拖动吸附边缘，有更新时显示合并数字角标。按钮不可隐藏；
  长按 LiveContainer 底部标签栏是备用入口。
- **插件自更新**：检查 `RainHuih/LCAppUpdater`（固定，不可改），下载后校验
  （arm64 Mach-O、大小、SHA-256），原子替换并重新签名，然后提示重启
  LiveContainer。
- **多语言**：界面跟随系统语言，支持简体中文和英语，其他语言回退到英语。

## 安装

1. 从 [Releases](https://github.com/RainHuih/LCAppUpdater/releases) 下载
   `LCAppUpdater.dylib`（或自行编译，见下）。
2. 打开 LiveContainer 的 **Tweaks（模块）** 页，把 dylib 导入**全局** Tweaks
   根目录（不要只放到某个 App 的子文件夹）。
3. 点 Tweaks 页的**签名**，用当前 LiveContainer 证书签名。
4. 打开 LiveContainer **设置**，连点底部版本号 **5 次**进入 Developer
   Settings，打开**向 LiveContainer 加载模块**
   （`Load Tweaks to LiveContainer Itself` / `LCLoadTweaksToSelf`）。
5. **彻底退出** LiveContainer 再重新打开。「应用」页应出现悬浮按钮，点按
   打开四标签界面。

注意：打开「向 LiveContainer 加载模块」后，**全局 Tweaks 目录里所有合格
模块都会加载进 LC 主界面**。不兼容的模块可能导致 LC 无法启动；遇到时用
系统「文件」App 进入 LiveContainer 容器的 `Documents/Tweaks/`，删除或改名
（加 `.disabled` 后缀）出问题的 dylib 即可恢复。

## 使用

- **打开插件**：点悬浮按钮（或长按底部标签栏）。默认进入「已安装」页，
  有更新时自动切到可更新筛选。
- **更新应用**：「已安装 → 可更新」里点更新，先下载 IPA，再在确认窗确认，
  由 LiveContainer 完成安装（选「替换」保留应用数据）。安装后角标自动刷新。
- **添加源**：「设置 → 源管理」点右上角 `+`（或从空白的「软件源」页添加）。
  粘贴 JSON 地址或 GitHub 仓库链接，类型自动识别，添加前有预览确认。
- **绑定更新源**：未匹配的已安装应用可在其管理页绑定到软件源中的应用或
  GitHub 仓库，更新检查更准确。
- **GitHub Token（可选）**：「设置 → GitHub 授权」。fine-grained token
  （私有仓库至少需要 Contents: Read）可避免匿名 API 限流。Token 保存在
  LiveContainer 的 `UserDefaults`（不是钥匙串），不会进入配置备份。
- **更新插件自身**：「设置 → 插件更新 → 检查插件更新」，安装后重启
  LiveContainer 生效。

## 软件源格式

支持两类应用源：

- **JSON 源**：AltStore 风格的源 JSON，与 LiveContainer 自带的「源」标签页
  共用同一份列表（存于 `LCAltStoreSourceURLs`）。最小结构：

  ```json
  {
    "name": "My Source",
    "apps": [
      {
        "name": "Example",
        "bundleIdentifier": "com.example.app",
        "versions": [
          {
            "version": "1.0.0",
            "date": "2026-01-01",
            "downloadURL": "https://example.com/Example-1.0.0.ipa",
            "size": 12345678,
            "localizedDescription": "What changed."
          }
        ]
      }
    ]
  }
  ```

  `subtitle`、`iconURL`、`developerName` 等可选字段有则使用。下载链接只
  允许 http/https（本地文件仅限本地 JSON 源）。

- **GitHub 仓库源**：添加 `owner/repo`、`https://github.com/owner/repo`
  或其 `/releases` 链接即可。带 `.ipa` / `.tipa` 资源的 Release 会成为可
  安装版本；一个 Release 有多个 IPA 时分别列出。仅由本插件管理。

插件更新源（在「插件」页为每个插件单独设置）支持 GitHub 仓库（可选资源
名）、`.dylib` 直链和 `.deb` 直链。

## 测试版渠道

「设置 → 插件更新 → **接收测试版更新**」开关（默认关）。打开后自更新会
接收 GitHub prerelease 测试版（如 `1.5.23-beta.1`）；关闭只接收正式版。
测试版用于验证新功能，稳定性可能不如正式版。

## 编译

需要 macOS + Xcode（iPhoneOS SDK），无法在 Linux 上交叉编译。也可以用
GitHub Actions：推送到 GitHub 仓库后，在 **Build LCAppUpdater dylib**
工作流的 Artifacts 中下载 `LCAppUpdater-dylib`（推送 `v*` 标签还会把
dylib 挂到对应 Release 上）。

```bash
git clone https://github.com/RainHuih/LCAppUpdater.git
cd LCAppUpdater
sh Build/build.sh        # 产物：dist/LCAppUpdater.dylib
sh Tests/run_tests.sh    # 运行单元测试
```

生成的 dylib 未签名，导入 LiveContainer 后需用 LC 证书签名（见「安装」）。

## 更新日志

版本历史与各版更新说明见 [CHANGELOG.md](CHANGELOG.md)。

## 许可

[MIT](LICENSE)。本项目为个人作品，公开主要用于备份与记录；使用前请自行
备份数据并评估风险。
