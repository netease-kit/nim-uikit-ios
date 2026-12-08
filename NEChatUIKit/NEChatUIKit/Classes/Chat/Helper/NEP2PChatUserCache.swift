// Copyright (c) 2022 NetEase, Inc. All rights reserved.
// Use of this source code is governed by a MIT license that can be
// found in the LICENSE file.

import Foundation
import NEChatKit
import NIMSDK

@objc
public protocol NEP2PChatUserCacheListener: NSObjectProtocol {
  /// 非好友单聊信息缓存更新
  /// - Parameter accountId: 用户 id
  @objc optional func onUserInfoUpdate(_ accountId: String)
}

/// 陌生人用户信息缓存，只缓存非好友单聊用户
@objcMembers
public class NEP2PChatUserCache: NSObject {
  public static let shared = NEP2PChatUserCache()

  /// 多代理容器
  private let multiDelegate = MultiDelegate<NEP2PChatUserCacheListener>(strongReferences: false)

  // 非好友列表,聊天页面销毁时同步清空
  public var noUserCache = [String: NEUserWithFriend]()

  /// 保护 noUserCache：资料变更回调在 SDK 回调线程写，UI 与消息解析多线程同步读。
  private let cacheLock = NSRecursiveLock()

  override private init() {
    super.init()
    ContactRepo.shared.addContactListener(self)
  }

  deinit {
    ContactRepo.shared.removeContactListener(self)
  }

  /// 添加代理
  /// - Parameter listener: 代理
  open func addListener(_ listener: NEP2PChatUserCacheListener) {
    multiDelegate.addDelegate(listener)
  }

  /// 移除代理
  /// - Parameter listener: 代理
  open func removeListener(_ listener: NEP2PChatUserCacheListener) {
    multiDelegate.removeDelegate(listener)
  }

  // 添加（更新）非好友信息
  @nonobjc
  open func updateUserInfo(_ user: V2NIMUser?) {
    guard let accid = user?.accountId else { return }
    cacheLock.lock()
    noUserCache[accid]?.user = user
    cacheLock.unlock()

    multiDelegate |> { delegate in
      delegate.onUserInfoUpdate?(accid)
    }
  }

  // 添加（更新）非好友信息
  @nonobjc
  open func updateUserInfo(_ user: NEUserWithFriend?) {
    guard let accid = user?.user?.accountId else { return }
    cacheLock.lock()
    noUserCache[accid] = user
    cacheLock.unlock()
  }

  /// 获取缓存的非好友信息
  open func getUserInfo(_ accountId: String) -> NEUserWithFriend? {
    cacheLock.lock()
    defer { cacheLock.unlock() }
    return noUserCache[accountId]
  }

  /// 删除非好友信息缓存
  open func removeUserInfo(_ accountId: String) {
    cacheLock.lock()
    defer { cacheLock.unlock() }
    if noUserCache[accountId] != nil {
      noUserCache.removeValue(forKey: accountId)
    }
  }

  /// 删除所有非好友信息缓存
  open func removeAllUserInfo() {
    cacheLock.lock()
    defer { cacheLock.unlock() }
    noUserCache.removeAll()
  }

  /// 获取缓存用户名字，p2p： 备注 > 昵称 > ID
  @nonobjc
  open func getShowName(_ userId: String,
                        _ showAlias: Bool = true) -> String {
    let user = getUserInfo(userId)
    return user?.showName(showAlias) ?? userId
  }

  @objc(updateUserInfoWithUser:)
  open func objc_updateUserInfo(withUser user: V2NIMUser?) {
    updateUserInfo(user)
  }

  @objc(updateUserInfoWithFriend:)
  open func objc_updateUserInfo(withFriend user: NEUserWithFriend?) {
    updateUserInfo(user)
  }

  @objc(getShowName:)
  open func objc_getShowName(_ userId: String) -> String {
    getShowName(userId)
  }

  @objc(getShowName:showAlias:)
  open func objc_getShowName(_ userId: String, showAlias: Bool) -> String {
    getShowName(userId, showAlias)
  }
}

// MARK: - NEContactListener

extension NEP2PChatUserCache: NEContactListener {
  /// 用户信息变更回调
  /// - Parameter users: 用户列表
  open func onUserProfileChanged(_ users: [V2NIMUser]) {
    for user in users {
      guard let accid = user.accountId else { break }

      cacheLock.lock()
      let cached = noUserCache[accid]
      cacheLock.unlock()
      if cached == nil {
        updateUserInfo(user)
      }
    }
  }
}
