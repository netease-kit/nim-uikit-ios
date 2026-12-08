<div align="vertical-center">
  <a href="https://deepwiki.com/netease-kit/nim-uikit-ios/1-overview">
    <img src="https://devin.ai/assets/deepwiki-badge.png" alt="Ask the Deepwiki" height="20"/>
  </a>
  <p>单击跳转查看 <a href="https://deepwiki.com/netease-kit/nim-uikit-ios/1-overview">DeepWiki</a> 源码解读。</p>
</div>

-------------------------------

网易云信即时通讯界面组件（简称 IM UIKit）是基于 [NIM SDK（网易云信 IM SDK）](https://doc.yunxin.163.com/messaging2/concept/DI0Nzc2NzA?platform=client) 开发的一款即时通讯 UI 组件库，包括聊天、会话、圈组、搜索、通讯录、群管理等组件。通过 IM UIKit，您可快速集成包含 UI 界面的即时通讯应用。

## 适用客群

IM UIKit 简化了基于 NIM SDK 的应用开发过程，适合需要快速集成和定制即时通讯功能的开发者和企业客户。它不仅能助您快速实现 UI 功能，也支持调用 NIM SDK 相应的接口实现即时通讯业务逻辑和数据处理。因此，您在使用 IM UIKit 时仅需关注自身业务或个性化扩展。

<img alt="image.png" src="https://yx-web-nosdn.netease.im/common/ca3caa267f692e518d391f07e805aac9/image.png" style="width:65%;border: 0px solid #BFBFBF;">

## 主要功能

IM UIKit 主要分为会话、群组、联系人等几个 UI 子组件，每个 UI 组件负责展示不同的内容。更多详情，请参考 [功能概览](https://doc.yunxin.163.com/messaging-uikit/concept/zMzMDQ2MTg?platform=client) 和 [UI 组件介绍](https://doc.yunxin.163.com/messaging-uikit/concept/TI3NTgyNDA?platform=client)。

<img alt="image.png" src="https://yx-web-nosdn.netease.im/common/2deec52ef5a09b7f279844945613e8cc/image.png" style="width:65%;border: 0px solid #BFBFBF;">

## 功能优势

### 组件解耦

IM UIKit 不同组件可相互独立运行使用。您可按需选择组件，将其快速集成到您的应用，实现相应的 UI 功能，减少无用依赖。

### 简洁易用

IM UIKit 的业务逻辑层与 UI 层相互独立。在 UI 层，您仅需关注视图展示和事件处理。IM UIKit 清晰的数据流转处理，让 UI 层代码更简洁易懂。

### 自定义能力

IM UIKit 支持在各 UI 组件的初始化过程中配置自定义 UI。同时提供 Controller 和 View 的能力封装，助您快速将 UI 功能添加到您的应用中。

### 业务逻辑处理

IM UIKit 业务逻辑层提供完善的业务逻辑处理能力。您无需关心 SDK 层不同接口间的复杂处理逻辑，业务逻辑层一个接口帮您搞定所有。

## 工作原理

IM UIKit 采用 （Model–View–ViewModel）MVVM 架构模型，实现 UI 展示与业务逻辑开发的相互独立。

<img alt="IMuikitDataFlow_iOS.png" src="https://yx-web-nosdn.netease.im/common/4526057a8ef3f59f6c65c56c42991de9/IMuikitDataFlow_iOS.png" style="width:60%;border: 1px solid #BFBFBF;">

流程 | 说明
---- | ----
1 | IM UIKit 展示层的 UIViewController/View 向响应层的 ViewModel 发送请求。
2 | ViewModel 将请求经由业务逻辑层转发至 NIM SDK（网易云信 IM SDK）。
3 | NIM SDK 接收请求后触发回调，回调数据经由业务逻辑层和响应层发送至 UIViewController/View。
4 | UIViewController/View 将回调数据发送至 UITableViewDelegate 和 UItableViewDataSource。后两者根据需在界面上展示的不同实体的 identifier，判定具体的 UI 样式。例如，SDK 返回的回调数据为消息数据时，UITableViewDelegate 和 UItableViewDataSource 可通过消息数据中包含的代表消息类型的 Identifier，将消息在 UI 上展示为对应类型的样式。

## 组件架构

<img alt="app_structure_iOS.png" src="https://yx-web-nosdn.netease.im/common/455980c6d4cdf15bff3cd9e4666d84d4/app_structure_iOS.png" style="width:60%;border: 1px solid #BFBFBF;">

上图中：

- UIKit UI 层的 `NEContactUIKit`、`NEChatUIKit`、`NEConversationUIKit` 和 `NETeamUIKit`，对应上述工作原理图中的 UIViewController/View。
- UIKit UI 层的 `NEChatKit`，对应上述工作原理图中的 Repository。
- `NEBaseUIKit` 提供公共 UI，`NEAdaptiveUIKit` 提供自适应呈现容器；原独立 core/common 能力已合并到 `NEChatKit`。

## CocoaPods 集成

当前版本为 **Swift UIKit 10.9.79**，配套 **NEChatKit 10.9.79 / NIMSDK_LITE 10.11.5**，最低支持 **iOS 15.0**。以下为将在线二进制组件集成到已有 App 的 Podfile 示例：

```ruby
platform :ios, '15.0'
source 'https://cdn.cocoapods.org/'
# 云信 Spec 源（UI 组件发布于此），GitHub 与 Gitee 镜像选择一个即可
source 'https://github.com/netease-im/Specs.git'
# source 'https://gitee.com/netease-im/Specs.git'

target 'YourApp' do
  use_frameworks!

  pod 'NEChatKit', '10.9.79'
  pod 'NEChatUIKit', '10.9.79'
  pod 'NEContactUIKit', '10.9.79'
  pod 'NEConversationUIKit', '10.9.79' # 使用云端会话列表
  # pod 'NELocalConversationUIKit', '10.9.79' # 使用本地列表时替换上一项
  pod 'NETeamUIKit', '10.9.79'
  # pod 'NEAISearchKit', '10.9.79' # 按需启用 AI 划词搜索
  # pod 'NEAdaptiveUIKit', '10.9.79' # 宿主直接装配自适应外壳时显式声明

  # 可选：音视频通话。Special 规格沿用本项目的 IM SDK 依赖版本。
  # pod 'NERtcCallKit/NOS_Special', '4.8.8'
  # pod 'NERtcCallUIKit/NOS_Special', '4.8.8'
  # pod 'ZLPhotoBrowser', '4.7.4' # 使用 Demo 图片选择扩展时引入
end
```

将 `YourApp` 替换为已有 App target 名，执行 `pod install --repo-update`，然后打开 `.xcworkspace`。本次版本已发布到云信 Spec 仓库（GitHub / Gitee 镜像），安装前请先添加对应 source 并执行 `pod repo update`；若项目已有旧版锁定记录，可定向执行 `pod update NEChatKit NEChatUIKit NEContactUIKit NEConversationUIKit NETeamUIKit --repo-update`，并包含项目中其他需要升级的 UIKit 组件。

各 UI 组件会自动引入所需的基础库。国内默认使用 NOS；海外 FCS 集成应统一选择 UIKit 的 `/FCS`、`NEChatKit/FCS`，呼叫组件使用 `/FCS_Special`。`NIMSDK_LITE 10.11.5` 的存储规格为 `/NOS`、`/FCS`，没有 `/NOS_Special` 或 `/FCS_Special`。不要在同一工程中混用 NOS 与 FCS。

`NEAdaptiveUIKit` 随聊天组件安装；双栏和侧栏还需宿主接线，请参考[集成文档](https://doc.yunxin.163.com/messaging-uikit/guide/DU4NzAzNzQ?platform=iOS)。`NEMapKit` 未随本次 10.9.79 发布，Demo 默认不集成地图。圈组 QChat 使用独立版本，不跟随上述 IM UIKit 版本号。

## 运行源码 Demo

本仓库根目录的 `Podfile` 默认使用本地 UI 源码，`NEChatKit` 保持远端二进制依赖。运行：

```sh
pod install
open IMUIKitExample.xcworkspace
```

按 `IMUIKitExample/Main/AppKey.swift` 的占位说明填写自己的 AppKey、账号和 Token。若只在已有 App 中集成，请使用上面的在线 Podfile 示例；若切换本仓库 Demo 到在线组件，请同时注释同名 UI 组件的 `:path` 依赖，避免重复声明。

## 相关文档

- IM UIKit 的功能清单，请参考 [IM UIKit 功能概览](https://doc.yunxin.163.com/messaging-uikit/concept/zMzMDQ2MTg)。
- IM UIKit 的集成流程，请参考 [集成开发文档](https://doc.yunxin.163.com/messaging-uikit/guide/DU4NzAzNzQ?platform=iOS)。
- IM UIKit 已支持音视频通话，具体实现流程请参考 [实现音视频通话功能](https://doc.yunxin.163.com/messaging-uikit/guide/zIzMTgxNDk?platform=iOS)。
