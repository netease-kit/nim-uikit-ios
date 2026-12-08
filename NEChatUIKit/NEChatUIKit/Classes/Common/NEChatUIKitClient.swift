
// Copyright (c) 2022 NetEase, Inc. All rights reserved.
// Use of this source code is governed by a MIT license that can be
// found in the LICENSE file.

import NEChatKit
import NIMSDK
import UIKit

@objc
@objcMembers
open class NEChatUIKitClient: NSObject {
  public static let instance = NEChatUIKitClient()
  private var customRegisterDic = [String: UITableViewCell.Type]()
  public var moreAction = [NEMoreItemModel]()

  override public init() {
    let photo = NEMoreItemModel()
    photo.image = UIImage.ne_imageNamed(name: "fun_chat_photo")
    photo.title = chatLocalizable("chat_photo")
    photo.type = .photo
    moreAction.append(photo)

    let picture = NEMoreItemModel()
    picture.image = UIImage.ne_imageNamed(name: "chat_takePicture")
    picture.title = chatLocalizable("chat_takePicture")
    picture.type = .takePicture
    moreAction.append(picture)

//    let location = NEMoreItemModel()
//    location.image = UIImage.ne_imageNamed(name: "chat_location")
//    location.title = chatLocalizable("chat_location")
//    location.type = .location
//    moreAction.append(location)

    let file = NEMoreItemModel()
    file.image = UIImage.ne_imageNamed(name: "chat_file")
    file.title = chatLocalizable("chat_file")
    file.type = .file
    moreAction.append(file)

    if XKitServiceManager.getInstance().serviceIsRegister("NERtcCallUIKit") == true {
      let rtc = NEMoreItemModel()
      rtc.image = UIImage.ne_imageNamed(name: "chat_rtc")
      rtc.title = chatLocalizable("chat_rtc")
      rtc.type = .rtc
      moreAction.append(rtc)
    }

    if IMKitConfigCenter.shared.enableAIUser == true {
      let translate = NEMoreItemModel()
      translate.image = UIImage.ne_imageNamed(name: "chat_input_translation")
      translate.title = chatLocalizable("chat_translate")
      translate.type = .translate
      moreAction.append(translate)
    }

    // if IMKitConfigCenter.shared.enableAIChatHelper == true {
    //   let aiChat = NEMoreItemModel()
    //   aiChat.image = UIImage.ne_imageNamed(name: "fun_chat_aiChat")
    //   aiChat.title = chatLocalizable("ai_chat_title")
    //   aiChat.type = .aiChat
    //   moreAction.append(aiChat)
    // }
  }

  /// 获取更多面板数据
  /// - Returns: 返回更多操作数据
  @nonobjc
  open func getMoreActionData(sessionType: V2NIMConversationType, _ viewController: ChatViewController) -> [NEMoreItemModel] {
    // CallKit 可能在 ChatUIKit 单例初始化之后才完成注册，且不同组件可能持有独立的服务管理器。
    // 只要 CallKit 已链接或已完成注册，就在最终菜单生成时补齐音视频入口。
    let callUIKitAvailable = NSClassFromString("NERtcCallUIKit") != nil ||
      XKitServiceManager.getInstance().serviceIsRegister("NERtcCallUIKit")
    if callUIKitAvailable,
       moreAction.contains(where: { $0.type == .rtc }) == false {
      let rtc = NEMoreItemModel()
      rtc.image = UIImage.ne_imageNamed(name: "chat_rtc")
      rtc.title = chatLocalizable("chat_rtc")
      rtc.type = .rtc
      moreAction.append(rtc)
    }

    var more = [NEMoreItemModel]()
    for model in moreAction {
      if model.type != .rtc {
        more.append(model)
      } else if sessionType == .CONVERSATION_TYPE_P2P {
        more.append(model)
      }
    }

    if let chatInputMenu = ChatUIConfig.shared.chatInputMenu {
      chatInputMenu(viewController, &more)
    }

    return more
  }

  /// 新增聊天页针对自定义消息的cell扩展，以及现有cell样式覆盖
  open func regsiterCustomCell(_ registerDic: [String: UITableViewCell.Type]) {
    for (key, value) in registerDic {
      NEALog.infoLog(keyCustomMessage, desc: #function + "type: \(key), cell: \(value.className())")
      customRegisterDic[key] = value
    }
  }

  open func getRegisterCustomCell() -> [String: UITableViewCell.Type] {
    customRegisterDic
  }

  /// 获取图片资源
  /// - Parameter imageName  图片名称
  /// - Returns  图片资源
  @nonobjc
  open func getImageSource(imageName: String) -> UIImage? {
    chatUIKitLoader.loadImage(imageName)
  }

  /// 获取多语言
  /// - Parameter key  多语言key
  /// - Returns  多语言
  @nonobjc
  open func getLanguage(key: String) -> String? {
    chatUIKitLoader.localizable(key)
  }

  @objc(getMoreActionDataWithSessionType:viewController:)
  open func objc_getMoreActionData(withSessionType sessionType: V2NIMConversationType,
                                   viewController: ChatViewController) -> [NEMoreItemModel] {
    getMoreActionData(sessionType: sessionType, viewController)
  }

  @objc(getImageSourceWithImageName:)
  open func objc_getImageSource(withImageName imageName: String) -> UIImage? {
    getImageSource(imageName: imageName)
  }

  @objc(getLanguageWithKey:)
  open func objc_getLanguage(withKey key: String) -> String? {
    getLanguage(key: key)
  }
}
