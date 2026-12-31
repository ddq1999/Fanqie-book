# FanqieShell

番茄小说网页阅读器套壳 App（WKWebView 加载 `fanqiecli.com` 移动端）。

## 特性
- **沉浸式屏幕适配**：自动同步网页背景色至顶部状态栏 / 灵动岛区域，支持浅色 / 深色 / 羊皮纸护眼主题自动切换与状态栏文字反色；`UILaunchScreen` 原生全屏适配，底部交由网页 `safe-area-inset-bottom` 处理。
- **本地书架与阅读历史**：右侧悬浮书架按钮（可拖动并自动贴边记忆位置），自动同步 `fanqiecli.com` 的阅读记录（突破网页 12 本限制），支持手动加入书架、置顶、搜索、封面与章节进度展示、一键续读。
- **Codemagic 构建**：使用仓库内 `codemagic.yaml`（`build-unsigned-ipa`）自动构建未签名 IPA，下载后用全能签签名安装。

本地生成工程：`brew install xcodegen && xcodegen generate`
