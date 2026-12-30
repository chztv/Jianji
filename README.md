# 笺记 Jianji

一个面向 macOS 13+ 的**本地 Markdown 书签**菜单栏 App，采用 Shiori 2.0 兼容的纯文本存储格式，无账号、无云端、无第三方服务依赖。

> 为什么做它：Shiori 2.0 需要 macOS 26+，而本 App 可在 macOS 13 上原生运行；保留同样的 `YYYY.md` 书签文件结构，可直接用任何文本编辑器读写。

## 功能

- **全局快捷键**（Carbon 注册，无需辅助功能权限）：默认 `⌥Space` 搜索书签、`⌥⇧Space` 新增书签；在「偏好设置 → General」点击按钮后按任意组合键即可自定义。
- **Chrome 当前标签预填**：在浏览器前台按新增快捷键，自动读取活动标签的 URL 与标题（首次使用需在「系统设置 → 隐私与安全性 → 自动化」允许笺记控制 Chrome）。也支持 Safari / Arc / Brave / Edge / Vivaldi。
- **标签胶囊输入**：`,` / `，` 即时生成胶囊，Tab / Return 提交，空输入按 Backspace 删除最后一个标签；`+` 弹出「Yours / New」标签推荐。
- **搜索**：支持标题、URL、标签、缩写（如 `tyid`），按本地使用频率加权排序；结果右键可打开 Chrome / 无痕窗口 / Safari / 默认浏览器、复制 URL、在编辑器打开对应 MD 行、切换稍后读、删除。搜索窗口按结果数自动伸缩，按 `Esc` 隐藏。
- **外观**：跟随系统 / 浅色 / 深色；可切换是否显示 Dock 图标。
- **私密与稍后读**：`Private`、`To Read` 标记，支持 Private URL 通配符规则自动勾选 Private。
- **多目录与导入**：Sources 中可管理多个 Markdown 书签目录，并支持从 Pinboard HTML 导入。

## 数据格式

默认书签目录：`~/Library/Application Support/Shiori Bookmarks`

按年份分卷 `2026.md`、`2026-part-02.md`（约 200 条或 1MB 分卷），格式与 Shiori 2.0 兼容：

````markdown
---
shiori_format_version: 1
---
# Bookmarks

## [Typography and interface design](<https://example.com/design>)

```yaml shiori
tags: ["design", "reading"]
created: "2026-12-30T15:00:00+08:00"
private: false
read_later: false
```

Notes 支持任意 Markdown。
````

- 未知元数据字段会原样保留。
- 同一 URL 重复保存时原地更新，保留原 `created`。
- 使用频率记录保存在 `~/Library/Application Support/Jianji/usage.json`，不污染 Markdown 文件。

## 安装

直接下载 [Releases](https://github.com/chztv/Jianji/releases) 中的 `Jianji.zip`，解压后把 `笺记.app` 拖到 `/Applications` 即可（universal 二进制，Apple Silicon 与 Intel 均可，需 macOS 13+）。

如果是从浏览器下载的，Gatekeeper 可能提示「无法验证开发者」（本项目使用 ad-hoc 签名，未购买 Apple Developer ID）。任选其一：

1. 在 Finder 中**右键点击 `笺记.app` → 打开**，点「打开」确认；
2. 或终端执行：

```bash
xattr -dr com.apple.quarantine "/Applications/笺记.app"
```

首次运行后菜单栏出现「笺记」图标，按 `⌥Space` 搜索、`⌥⇧Space` 新增。若首次新增书签时 URL/Title 为空，请到「系统设置 → 隐私与安全性 → 自动化」允许笺记控制 Chrome（表单里也有直达按钮）。

## 从源码编译

需要 Xcode 命令行工具（`xcode-select --install`），无需第三方依赖：

```bash
./build.sh
```

脚本会编译 arm64 + x86_64 通用二进制、写入固定 ad-hoc 签名 `local.jianji.app`，并在 `dist/Jianji.zip` 生成可分发压缩包。

目录结构：

```text
Sources/         SwiftUI + AppKit 源码、Info.plist、Jianji.icns
Engine/          shiori_md.py（Python 标准库，Markdown 书签读写与搜索核心）
build.sh         一键编译与打包
```

## 关于跨电脑使用

`Jianji.zip` 解压后一般可直接在另一台 macOS 13+ 电脑上运行，但注意：

- **Gatekeeper**：从网页下载会带隔离属性，需右键打开或移除 `com.apple.quarantine`（见上）；通过 AirDrop / U 盘 / 本地拷贝通常不会触发。
- **自动化授权**：每台电脑首次读取 Chrome 当前标签时都要单独授权一次。
- **设置不跨机同步**：快捷键、外观、目录等偏好存于各机本地；书签本身是纯 Markdown，把 `~/Library/Application Support/Shiori Bookmarks` 同步/复制到新电脑即可继续使用。
- **升级后重新授权**：ad-hoc 签名的哈希随二进制变化，重新编译后 TCC 可能要求重新授权 Chrome；若需要完全免提示分发，建议用 Developer ID 签名并公证（Notarization）。

## 协议

[MIT](LICENSE)
