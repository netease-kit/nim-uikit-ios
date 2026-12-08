//// Copyright (c) 2022 NetEase, Inc. All rights reserved.
// Use of this source code is governed by a MIT license that can be
// found in the LICENSE file.

import Foundation
import NEChatKit
import NIMSDK

@objcMembers
public class LocalConversationDeduplicationHelper: NSObject, NEIMKitClientListener {
  // 单例变量
  static let instance = LocalConversationDeduplicationHelper()
  // 最多缓存数量，可外部修改
  public var limit = 100
  // 撤回消息记录
  public var revokeMessageIds = Set<String>()

  /// 保护去重集合：登录状态回调在 NIMSDK 回调线程执行 `clearCache`，
  /// 去重判断在消息处理线程执行，并发读写 `Set` 会导致数据竞争。
  private let lock = NSRecursiveLock()

  override private init() {
    super.init()
    IMKitClient.instance.addLoginListener(self)
  }

  deinit {
    IMKitClient.instance.removeLoginListener(self)
  }

  open func onLoginStatus(_ status: V2NIMLoginStatus) {
    if status == .LOGIN_STATUS_LOGOUT {
      clearCache()
    }
  }

  open func onKickedOffline(_ detail: V2NIMKickedOfflineDetail) {
    clearCache()
  }

  open func clearCache() {
    lock.lock()
    defer { lock.unlock() }
    revokeMessageIds.removeAll()
  }

  // 是否已经保存过此撤回消息，防止重复保存本地撤回记录
  open func isRevokeMessageSaved(messageId: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if revokeMessageIds.contains(messageId) {
      return true
    }
    if revokeMessageIds.count > limit {
      revokeMessageIds.removeAll()
    }
    revokeMessageIds.insert(messageId)
    return false
  }
}
