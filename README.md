# X2GIF

原生 Apple（iPhone / iPad / macOS）通用 SwiftUI 应用：粘贴或分享 X (Twitter) 链接，自动区分 GIF 与视频并直接保存到系统相册；同时支持将相册视频一键转为适配微信发送的 GIF 动图。

## 核心功能

- **三种快捷触发方式**
  1. **App 内粘贴 & 自动填入剪贴板**：复制 X 链接后打开 App 自动识别并填入输入框（自动跳过已保存的历史链接），选好档位后点击“解析并保存”即可存入相册。
  2. **iOS 分享扩展 (`X2GIFShareExtension`)**：在 X App 中点击“分享” → 选择 **保存到 X2GIF**，无需切换 App 直接解析并存相册。
  3. **苹果“快捷指令” (`AppIntents`) & URL Scheme**：
     - 系统“快捷指令”中自带 **“保存 X 动图/视频到相册”** 动作；
     - 支持 `x2gif://save?url=<已编码链接>` 唤起自动保存。
- **智能区分 X 动图与视频 + 多媒体全量保存**
  - X 上的 **GIF (`animated_gif`)** 自动下载并转为真正的无限循环 `GIF89a` 动图保存到相册；
  - X 上的 **普通视频 (`video`)** 自动保存为高清 MP4 视频到相册（也支持一键二次转为微信 GIF）；
  - 单条推文包含多个 GIF 或视频时自动全部保存。
- **微信 GIF 自适应体积压缩**
  - **微信表情 (`≤1MB`)**：微信聊天自动播放、可直接添加为自定义表情（超限时自动阶梯降分辨率/帧率达标）；
  - **微信聊天 (`≤5MB`)**：高清动图可直接在微信发送；
  - **原画 (`不限大小`)**：最高 720px / 20fps 原画质。
- **相册视频转 GIF**
  - 选择相册或本地视频，直接整段转换（超过 10 秒自动截取前 10 秒），按微信档位自动压缩并保存到相册。
- **免登录为主 + 可选内置 X 账号登录**
  - 默认采用 FxTwitter / VxTwitter 双通道免登录解析，开箱即用；
  - 右上角提供内置 `WKWebView` X 登录入口（Cookie 仅存本机），遇到私密账号或年龄受限推文时自动启用登录态解析。
- **本地保存历史**
  - 支持在 App 内实时预览动图、查看尺寸与微信兼容状态、一键切换压缩档位重转，或直接调用系统分享转发到微信。

## 运行与安装

1. 使用 Xcode 打开 `X2GIF.xcodeproj`。
2. 在 `X2GIF` 与 `X2GIFShareExtension` 两个 Target 的 **Signing & Capabilities** 中选择你的 Apple ID / Development Team（如需真机安装，请将两者的 Bundle Identifier 修改为你的唯一前缀，例如 `com.yourname.x2gif` 与 `com.yourname.x2gif.ShareExtension`）。
3. 选择 iPhone / iPad 真机、模拟器或 `My Mac`，点击 Run（`⌘R`）即可运行。

## 命令行构建与测试

```bash
# iOS Simulator 构建（含 Share Extension）
xcodebuild -project X2GIF.xcodeproj -scheme X2GIF -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

# macOS 单元测试与真实 X 链接端到端测试
xcodebuild -project X2GIF.xcodeproj -scheme X2GIF -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```
