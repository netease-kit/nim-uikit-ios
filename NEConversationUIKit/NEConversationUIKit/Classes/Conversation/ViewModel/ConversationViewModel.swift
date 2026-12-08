// Copyright (c) 2022 NetEase, Inc. All rights reserved.
// Use of this source code is governed by a MIT license that can be
// found in the LICENSE file.

import Foundation
import NEBaseUIKit
import NEChatKit
import NIMSDK

@objc
public protocol ConversationViewModelDelegate: NSObjectProtocol {
  func reloadData()
  func reloadTableView()
  /// 底部加载更多状态变更
  func loadMoreStateChange(_ finish: Bool)
}

public typealias ConversationCallBack = (NSError?, Bool?) -> Void

@objcMembers
open class ConversationViewModel: NSObject, NEConversationListener, NETeamListener, NEChatListener, NEContactListener, NEIMKitClientListener, AIUserPinListener, AIUserChangeListener {
  public weak var delegate: ConversationViewModelDelegate?
  private let className = "ConversationViewModel"
  private var networkBroken = false // 网络断开标志

  /// 会话API单例
  public let conversationRepo = ConversationRepo.shared

  /// 会话列表起始索引
  public var offset: Int64 = 0

  /// 会话列表分页大小
  public var page = 50

  /// SDK 分页结果是否已全部拉取，与会话同步状态独立。
  public private(set) var paginationFinished = false

  /// 会话列表
  public var conversationListData = [NEConversationListModel]()

  /// AI 数字人列表
  public var aiUserListData = [NEAIUserModel]()

  /// 所有会话数据记录
  public var conversationDic = [String: NEConversationListModel]()

  /// 是否同步完成
  public var syncFinished = false {
    didSet {
      print("syncFinished ", syncFinished)
    }
  }

  /// 回调
  public var callBack: ConversationCallBack?

  /// 单聊账号 id
  var p2pAccountIds = Set<String>()

  /// （单聊会话）在线状态记录，[单聊会话 id: 是否在线]
  public var onlineStatusDic = [String: Bool]()

  // Conversation callbacks and list snapshots can arrive in either order. Keep
  // all list state on the main queue and remember live updates that happened
  // after a snapshot request started so an older response cannot overwrite them.
  private var conversationStateVersion: UInt64 = 0
  private var conversationEventVersions = [String: UInt64]()
  private var deletedConversationEventVersions = [String: UInt64]()

  override public init() {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)
    super.init()
    NotificationCenter.default.addObserver(self, selector: #selector(atMessageChange), name: Notification.Name(AtMessageChangeNoti), object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(deleteConversationNoti), name: NENotificationName.deleteConversationNotificationName, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(robotDidRemove), name: NEAIRobotManager.robotDidRemoveNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(robotDisplayInfoDidChange), name: NEAIRobotManager.robotDisplayInfoDidChangeNotification, object: nil)
    conversationRepo.addConversationListener(self)
    ChatRepo.shared.addChatListener(self)
    TeamRepo.shared.addTeamListener(self)
    ContactRepo.shared.addContactListener(self)
    IMKitClient.instance.addLoginListener(self)
    NEAIUserPinManager.shared.addPinManagerListener(self)
    NEAIUserManager.shared.addAIUserChangeListener(listener: self)

    if IMKitConfigCenter.shared.enableOnlineStatus {
      SubscribeRepo.shared.addListener(self)
    }
  }

  deinit {
    NEALog.infoLog(ModuleName + className(), desc: #function)
    NotificationCenter.default.removeObserver(self)
    conversationRepo.removeConversationListener(self)
    ChatRepo.shared.removeChatListener(self)
    TeamRepo.shared.removeTeamListener(self)
    ContactRepo.shared.removeContactListener(self)
    IMKitClient.instance.removeLoginListener(self)
    NEAIUserPinManager.shared.removePinManagerListener(self)
    NEAIUserManager.shared.removeAIUserChangeListener(listener: self)

    if IMKitConfigCenter.shared.enableOnlineStatus {
      unsubscribeOnlineStatus()
      SubscribeRepo.shared.removeListener(self)
    }
  }

  open func atMessageChange() {
    NEALog.infoLog(className(), desc: "atMessageChange")
    delegate?.reloadTableView()
  }

  open func deleteConversationNoti(_ noti: NSNotification) {
    if let conversationId = noti.object as? String {
      weak var weakSelf = self
      conversationRepo.deleteConversation(conversationId) { error in
        NEALog.infoLog(weakSelf?.className() ?? "", desc: #function + " deleteConversationNoti \(error?.localizedDescription ?? "") ")
      }
    }
  }

  @objc
  private func robotDidRemove(_ notification: Notification) {
    guard let accountId = notification.object as? String,
          let conversationId = V2NIMConversationIdUtil.p2pConversationId(accountId) else {
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.conversationDic[conversationId] != nil else {
        return
      }
      self.delegate?.reloadTableView()
    }
  }

  @objc
  private func robotDisplayInfoDidChange(_ notification: Notification) {
    guard let accountIds = notification.object as? [String] else { return }
    executeOnMain { [weak self] in
      guard let self, accountIds.contains(where: { accountId in
        guard let conversationId = V2NIMConversationIdUtil.p2pConversationId(accountId) else { return false }
        return self.conversationDic[conversationId] != nil
      }) else { return }
      self.delegate?.reloadTableView()
    }
  }

  open func getAIUserList() {
    if IMKitConfigCenter.shared.enableAIUser {
      NEAIUserManager.shared.getAIUserList()
    }
  }

  private func executeOnMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  /// 分页获取会话列表
  open func getConversationListByPage(_ completion: @escaping (NSError?, Bool?) -> Void) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.getConversationListByPage(completion)
      }
      return
    }

    if syncFinished == false {
      callBack = completion
    }

    NEALog.infoLog(className() + " [Performance]", desc: #function + " start, syncFinished:\(syncFinished), timestamp: \(Date().timeIntervalSince1970)")
    let requestVersion = conversationStateVersion
    conversationRepo.getConversationList(offset, page) { [weak self] conversations, offset, finished, error in
      NEALog.infoLog((self?.className() ?? "") + " [Performance]", desc: #function + " onSuccess, syncFinished:\(self?.syncFinished ?? false), count: \(conversations?.count ?? 0), timestamp: \(Date().timeIntervalSince1970)")
      guard let self else {
        completion(error, finished)
        return
      }

      DispatchQueue.main.async {
        guard error == nil else {
          completion(error, finished)
          return
        }

        if let set = offset {
          // 更新索引
          self.offset = set
        }

        self.paginationFinished = finished ?? false

        let pageConversations = conversations ?? []
        self.applyConversationSnapshot(pageConversations, requestVersion: requestVersion)
        pageConversations.forEach { conversation in
          if V2NIMConversationIdUtil.conversationType(conversation.conversationId) == .CONVERSATION_TYPE_P2P,
             let accountId = V2NIMConversationIdUtil.conversationTargetId(conversation.conversationId) {
            self.p2pAccountIds.insert(accountId)
          }
        }

        // 订阅单聊在线状态
        if IMKitConfigCenter.shared.enableOnlineStatus {
          self.subscribeOnlineStatus(Array(self.p2pAccountIds), notifyOnCachedChange: false)
        }

        self.delegate?.reloadTableView()
        completion(error, finished)

        // 单聊会话主动拉取用户信息，避免用户信息缺失影响会话展示。
        // 资料回填仍受同一请求版本保护，不能覆盖期间到达的新会话状态。
        let p2pAccountIds = self.p2pAccountIds
        let backfillRequestVersion = self.conversationStateVersion
        DispatchQueue.global().async { [weak self] in
          guard let self else { return }
          let nonFriendIds = p2pAccountIds.filter { !NEFriendUserCache.shared.isFriend($0) }
          guard !nonFriendIds.isEmpty else { return }
          NEFriendUserCache.shared.loadShowName(Array(nonFriendIds)) { [weak self] _ in
            guard let self else { return }
            let conversationIds = nonFriendIds.compactMap { V2NIMConversationIdUtil.p2pConversationId($0) }
            // 账号 id 可能反解不出会话 id（空串/非法 target），空数组会让 SDK 报
            // `invalid param: conversationIds is empty`，这里与同文件 :748 保持一致直接跳过。
            guard !conversationIds.isEmpty else {
              return
            }
            self.conversationRepo.getConversationListByIds(conversationIds) { [weak self] conversations, _ in
              guard let self, let conversations else { return }
              DispatchQueue.main.async {
                self.applyConversationSnapshot(conversations, requestVersion: backfillRequestVersion)
                self.delegate?.reloadTableView()
              }
            }
          }
        }
      }
    }
  }

  /// 添加或者更新会话
  /// - Parameter conversation 会话对象
  open func addOrUpdateConversationData(_ conversation: V2NIMConversation,
                                        _ isAdd: Bool = false) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.addOrUpdateConversationData(conversation, isAdd)
      }
      return
    }
    recordConversationUpdate(conversation.conversationId)
    mergeConversationData(conversation)
  }

  private func mergeConversationData(_ conversation: V2NIMConversation) {
    if let cacheModel = conversationDic[conversation.conversationId] {
      let sortOrderChanged = cacheModel.conversation?.sortOrder != conversation.sortOrder
      cacheModel.conversation = conversation

      // Keep the existing row position for presentation-only updates. Reinsert only
      // when the SDK changed ordering (for example, a new message or pin change).
      if NEAdaptiveDeviceGate.isAdaptiveHostActive && !sortOrderChanged { return }
      conversationListData.removeAll(where: {
        if let sid = $0.conversation?.conversationId, sid == conversation.conversationId {
          return true
        }
        return false
      })
      compareToInsert(cacheModel)
    } else {
      let model = NEConversationListModel()
      model.conversation = conversation
      conversationDic[conversation.conversationId] = model
      compareToInsert(model)
    }
  }

  private func applyConversationSnapshot(_ conversations: [V2NIMConversation], requestVersion: UInt64) {
    for conversation in conversations where canApplySnapshot(conversation, requestVersion: requestVersion) {
      mergeConversationData(conversation)
    }
  }

  private func canApplySnapshot(_ conversation: V2NIMConversation, requestVersion: UInt64) -> Bool {
    let conversationId = conversation.conversationId
    if conversationEventVersions[conversationId, default: 0] > requestVersion {
      return false
    }
    if deletedConversationEventVersions[conversationId, default: 0] > requestVersion {
      return false
    }
    return true
  }

  private func recordConversationUpdate(_ conversationId: String) {
    conversationStateVersion &+= 1
    conversationEventVersions[conversationId] = conversationStateVersion
    deletedConversationEventVersions.removeValue(forKey: conversationId)
  }

  private func recordConversationDeletion(_ conversationId: String) {
    conversationStateVersion &+= 1
    conversationEventVersions[conversationId] = conversationStateVersion
    deletedConversationEventVersions[conversationId] = conversationStateVersion
  }

  /// 插入会话
  /// - Parameter cacheModel: 会话模型
  open func compareToInsert(_ cacheModel: NEConversationListModel) {
    for (index, model) in conversationListData.enumerated() {
      if shouldInsert(cacheModel, before: model) {
        conversationListData.insert(cacheModel, at: index)
        return
      }
    }

    conversationListData.append(cacheModel)
  }

  @nonobjc
  private func shouldInsert(_ lhsModel: NEConversationListModel,
                            before rhsModel: NEConversationListModel) -> Bool {
    ConversationListSort.comesBefore(lhsModel, rhsModel)
  }

  /// 删除会话
  ///  - Parameter conversation 会话对象
  ///  - Parameter completion 完成回调
  open func deleteConversation(_ conversation: V2NIMConversation, _ completion: @escaping (NSError?) -> Void) {
    conversationRepo.deleteConversation(conversation.conversationId) { error in
      if let err = error {
        completion(err)
      } else {
        // 通知界面刷新
        completion(nil)
      }
    }
  }

  /// 添加置顶
  /// - Parameter conversation 会话对象
  /// - Parameter completion 完成回调
  open func addStickTop(conversation: V2NIMConversation,
                        _ completion: @escaping (NSError?)
                          -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function + ", sessionId:" + conversation.conversationId)
    conversationRepo.setStickTop(conversation.conversationId, true) { error in
      completion(error)
    }
  }

  /// 取消置顶
  /// - Parameter conversation 会话对象
  /// - Parameter completion 完成回调
  open func removeStickTop(conversation: V2NIMConversation,
                           _ completion: @escaping (NSError?)
                             -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function + ", sessionId:" + conversation.conversationId)
    conversationRepo.setStickTop(conversation.conversationId, false) { error in
      completion(error)
    }
  }

  open func onMuteListChanged() {
    delegate?.reloadTableView()
  }

  open func updateUserInfo(_ model: NEConversationListModel, _ user: NEUserWithFriend, _ conversation: V2NIMConversation) {
    addOrUpdateConversationData(conversation)
  }

  open func updateTeamInfo(_ model: NEConversationListModel, _ team: V2NIMTeam, _ conversation: V2NIMConversation) {
    addOrUpdateConversationData(conversation)
  }

  // 创建会话回调
  open func onConversationCreated(_ conversation: V2NIMConversation) {
    executeOnMain { [weak self] in
      guard let self else { return }
      NEALog.infoLog(ModuleName + " " + self.className, desc: #function + ", did add session targetId:" + conversation.conversationId)
      self.recordConversationUpdate(conversation.conversationId)
      if self.checkDismissTeamNoti(conversation) {
        return
      }

      self.mergeConversationData(conversation)

      // 订阅单聊在线状态
      if IMKitConfigCenter.shared.enableOnlineStatus,
         V2NIMConversationIdUtil.conversationType(conversation.conversationId) == .CONVERSATION_TYPE_P2P,
         let accountId = V2NIMConversationIdUtil.conversationTargetId(conversation.conversationId),
         !accountId.isEmpty {
        self.p2pAccountIds.insert(accountId)
        self.subscribeOnlineStatus([accountId], notifyOnCachedChange: false)
      }

      self.delegate?.reloadTableView()
      self.refreshConversationNameIfNeeded(conversation)
    }
  }

  /// 新建单聊会话时，首次名称可能暂时为账号 ID。查询用户资料后重新绑定会话数据。
  private func refreshConversationNameIfNeeded(_ conversation: V2NIMConversation) {
    guard conversation.type == .CONVERSATION_TYPE_P2P,
          let accountId = V2NIMConversationIdUtil.conversationTargetId(conversation.conversationId),
          conversation.name == accountId else {
      return
    }

    NEFriendUserCache.shared.loadShowName([accountId]) { [weak self] users in
      guard let self,
            users?.contains(where: { $0.user?.accountId == accountId }) == true else {
        return
      }

      self.conversationRepo.getConversationListByIds([conversation.conversationId]) { [weak self] conversations, _ in
        guard let self,
              let refreshedConversation = conversations?.first else {
          return
        }
        DispatchQueue.main.async {
          guard let model = self.conversationDic[refreshedConversation.conversationId] else {
            return
          }
          model.conversation = refreshedConversation
          self.delegate?.reloadTableView()
        }
      }
    }
  }

  /// 会话变更
  /// - Parameter conversations 会话列表
  open func onConversationChanged(_ conversations: [V2NIMConversation]) {
    executeOnMain { [weak self] in
      guard let self else { return }
      for conversation in conversations {
        self.recordConversationUpdate(conversation.conversationId)
        if let manager = NEAtMessageManager.instance {
          if conversation.unreadCount == 0, manager.isAtCurrentUser(conversationId: conversation.conversationId) {
            NEAtMessageManager.instance?.clearAtRecord(conversation.conversationId)
          }
        }

        if self.checkDismissTeamNoti(conversation) {
          continue
        }
        self.mergeConversationData(conversation)
      }

      self.delegate?.reloadTableView()
    }
  }

  open func onConversationUnreadCountCleared(_ conversationIds: [String]) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      for conversationId in conversationIds {
        guard let model = self.conversationDic[conversationId] else { continue }
        model.markUnreadCountCleared()
        if model.unreadCount == 0 {
          NEAtMessageManager.instance?.clearAtRecord(conversationId)
        }
      }
      self.delegate?.reloadTableView()
    }
  }

  /// 多端同步会话已读时间后，按已读时间覆盖 SDK 缓存中的旧未读数。
  open func onConversationReadTimeUpdated(_ conversationId: String, _ readTime: TimeInterval) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self,
            let model = self.conversationDic[conversationId] else { return }
      model.markUnreadCountCleared(through: readTime)
      if model.unreadCount == 0 {
        NEAtMessageManager.instance?.clearAtRecord(conversationId)
      }
      self.delegate?.reloadTableView()
    }
  }

  /// 会话删除
  /// - Parameter conversationIds: 会话id列表
  open func onConversationDeleted(_ conversationIds: [String]) {
    executeOnMain { [weak self] in
      guard let self else { return }
      var removeFlagSet = Set<String>()
      for id in conversationIds {
        self.recordConversationDeletion(id)
        removeFlagSet.insert(id)
        self.conversationDic.removeValue(forKey: id)
      }
      self.conversationListData.removeAll(where: {
        if let sid = $0.conversation?.conversationId, removeFlagSet.contains(sid) {
          return true
        }
        return false
      })
      self.delegate?.reloadTableView()
    }
  }

  /// 检查会话是否包含解散通知的变更
  /// - Parameter conversation: 会话
  open func checkDismissTeamNoti(_ conversation: V2NIMConversation) -> Bool {
    if IMKitConfigCenter.shared.enableDismissTeamDeleteConversation == false {
      return false
    }

    if conversation.type != V2NIMConversationType.CONVERSATION_TYPE_TEAM {
      return false
    }
    // 解散、退出群聊
    let targetId = conversation.conversationId

    if conversation.lastMessage?.messageType == V2NIMMessageType.MESSAGE_TYPE_NOTIFICATION {
      if let content = conversation.lastMessage?.attachment as? V2NIMMessageNotificationAttachment {
        if content.type == V2NIMMessageNotificationType.MESSAGE_NOTIFICATION_TYPE_TEAM_DISMISS ||
          (content.type == V2NIMMessageNotificationType.MESSAGE_NOTIFICATION_TYPE_TEAM_KICK &&
            content.targetIds?.contains(IMKitClient.instance.account()) == true) ||
          (content.type == V2NIMMessageNotificationType.MESSAGE_NOTIFICATION_TYPE_TEAM_LEAVE &&
            IMKitClient.instance.isMe(conversation.lastMessage?.messageRefer.senderId)) {
          // 群聊被解散
          // 被踢出群聊
          // 主动退出群聊
          NEALog.infoLog(
            ModuleName + " " + className,
            desc: #function + "didAdd team dismiss or leave noti " + targetId
          )
          conversationRepo.deleteConversation(targetId) { error in
          }

          recordConversationDeletion(targetId)
          // 移除置顶
          conversationDic.removeValue(forKey: targetId)
          conversationListData.removeAll { model in
            if model.conversation?.conversationId == targetId {
              return true
            }
            return false
          }
          delegate?.reloadTableView()
          return true
        }
      }
    }
    return false
  }

  /// 加入群回调
  /// - Parameter team: 群信息
  open func onTeamJoined(_ team: V2NIMTeam) {}

  /// 建群回调
  /// - Parameter team: 群信息
  open func onTeamCreated(_ team: V2NIMTeam) {}

  open func onTeamLeft(_ team: V2NIMTeam, isKicked: Bool) {
    NEALog.infoLog(className(), desc: "conversation onTeamLeft team id: \(team.teamId) team name : \(team.name) isKicked : \(isKicked)")
    if let cid = V2NIMConversationIdUtil.teamConversationId(team.teamId) {
      didDeleteConversation(cid)
    }
  }

  /// 群解散回调
  /// - Parameter team: 群信息
  open func onTeamDismissed(_ team: V2NIMTeam) {
    NEALog.infoLog(className(), desc: "onTeamDismissed team id : \(team.teamId) team name: \(team.name)")
    if IMKitConfigCenter.shared.enableDismissTeamDeleteConversation {
      if let cid = V2NIMConversationIdUtil.teamConversationId(team.teamId) {
        didDeleteConversation(cid)
      }
    }
  }

  open func didDeleteConversation(_ cid: String) {
    if IMKitConfigCenter.shared.enableDismissTeamDeleteConversation == false {
      return
    }
    conversationRepo.deleteConversation(cid) { [weak self] error in
      if let err = error {
        NEALog.infoLog(self?.className() ?? " ", desc: "onTeamDismissed delete conversation error : \(err.localizedDescription)")
      } else {
        self?.executeOnMain { [weak self] in
          guard let self else { return }
          self.recordConversationDeletion(cid)
          self.conversationDic.removeValue(forKey: cid)
          self.conversationListData.removeAll { model in
            if model.conversation?.conversationId == cid {
              return true
            }
            return false
          }
          self.delegate?.reloadTableView()
        }
      }
    }
  }

  open func onConversationSyncStarted() {
    executeOnMain { [weak self] in
      self?.syncFinished = false
    }
  }

  open func onConversationSyncFinished() {
    executeOnMain { [weak self] in
      guard let self else { return }
      NEALog.infoLog(self.className() + "[Performance]", desc: #function + "  timestamp: \(Date().timeIntervalSince1970)")

      /// 设置同步完成标识
      self.syncFinished = true

      let completion = self.callBack
      self.callBack = nil
      NEALog.infoLog(self.className() + "[Performance]", desc: #function + " refreshConversationDatas")
      self.refreshConversationDatas(completion)
    }
  }

  /// 登录连接状态回调
  /// - Parameter status: 连接状态
  open func onConnectStatus(_ status: V2NIMConnectStatus) {
    if status == .CONNECT_STATUS_WAITING {
      networkBroken = true
    }

    if status == .CONNECT_STATUS_CONNECTED, networkBroken {
      networkBroken = false
      DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: DispatchWorkItem(block: { [weak self] in
        // 断网重连后不会重发标记回调，需要手动拉取
        if self?.callBack == nil {
          NEALog.infoLog(self?.className() ?? "", desc: #function + " retrieveConversationDatas")
          self?.retrieveConversationDatas()
        }
      }))
    }
  }

  /// 登录状态变更回调
  /// - Parameter status: 登录状态
  open func onLoginStatus(_ status: V2NIMLoginStatus) {
    // 账号切换（退出登录）时清空在线状态缓存，防止旧账号的离线状态数据污染新账号的会话列表
    if status == .LOGIN_STATUS_LOGOUT {
      executeOnMain { [weak self] in
        guard let self else { return }
        self.syncFinished = false
        self.callBack = nil
        self.offset = 0
        self.paginationFinished = false
        self.p2pAccountIds.removeAll()
        self.onlineStatusDic.removeAll()
        self.conversationStateVersion = 0
        self.conversationEventVersions.removeAll()
        self.deletedConversationEventVersions.removeAll()
      }
    }
  }

  /// 发生重连的情况重新获取数据
  open func retrieveConversationDatas() {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.retrieveConversationDatas()
      }
      return
    }
    refreshConversationDatas()
  }

  private func refreshConversationDatas(_ completion: ConversationCallBack? = nil) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.refreshConversationDatas(completion)
      }
      return
    }

    var limit = 0
    if conversationDic.count > page {
      limit = conversationDic.count
    } else {
      limit = page
    }
    let requestVersion = conversationStateVersion
    conversationRepo.getConversationList(0, limit) { [weak self] conversations, offset, finished, error in
      guard let self else {
        completion?(error, finished)
        return
      }

      DispatchQueue.main.async {
        if error == nil {
          self.paginationFinished = finished ?? false
          if let set = offset {
            // 更新索引
            self.offset = set
          }

          let preservedModels = self.conversationListData.filter { model in
            guard let conversationId = model.conversation?.conversationId else {
              return false
            }
            return self.conversationEventVersions[conversationId, default: 0] > requestVersion &&
              self.deletedConversationEventVersions[conversationId, default: 0] <= requestVersion
          }

          // 清理旧快照，但保留请求期间由实时事件更新过的会话。
          self.conversationListData.removeAll()
          self.conversationDic.removeAll()
          self.applyConversationSnapshot(conversations ?? [], requestVersion: requestVersion)
          for model in preservedModels {
            guard let conversation = model.conversation else { continue }
            self.conversationDic[conversation.conversationId] = model
            self.compareToInsert(model)
          }
          self.delegate?.reloadTableView()
          if let complete = finished {
            self.delegate?.loadMoreStateChange(complete)
          }
        }
        completion?(error, finished)
      }
    }
  }

  open func onFriendDeleted(_ accountId: String, deletionType: V2NIMFriendDeletionType) {
    refreshP2PConversations(for: [accountId])
  }

  open func onTeamSyncFinished() {
    delegate?.reloadTableView()
  }

  open func onConversationSyncFailed(_ error: V2NIMError) {
    NEALog.infoLog(className(), desc: "onConversationSyncFailed : \(error.desc)")
  }

  /// 好友信息缓存更新
  /// - Parameter friendInfo: 好友信息
  open func onFriendInfoChanged(_ friendInfo: V2NIMFriend) {
    NEALog.infoLog(className(), desc: "onFriendInfoUpdate : \(String(describing: friendInfo.accountId))")
    refreshP2PConversations(for: friendInfo.accountId.map { [$0] } ?? [])
  }

  open func onUserProfileChanged(_ users: [V2NIMUser]) {
    refreshP2PConversations(for: users.compactMap(\.accountId))
  }

  private func refreshP2PConversations(for accountIds: [String]) {
    let conversationIds = Array(Set(accountIds.compactMap { accountId -> String? in
      guard !accountId.isEmpty,
            let conversationId = V2NIMConversationIdUtil.p2pConversationId(accountId),
            conversationDic[conversationId] != nil else {
        return nil
      }
      return conversationId
    }))
    guard !conversationIds.isEmpty else { return }

    conversationRepo.getConversationListByIds(conversationIds) { [weak self] conversations, error in
      guard error == nil, let conversations, !conversations.isEmpty else { return }
      self?.executeOnMain { [weak self] in
        guard let self else { return }
        var didUpdate = false
        for conversation in conversations where self.conversationDic[conversation.conversationId] != nil {
          self.mergeConversationData(conversation)
          didUpdate = true
        }
        if didUpdate {
          self.delegate?.reloadTableView()
        }
      }
    }
  }

  // MARK: Pin Manager Listener

  open func userInfoDidChange() {
    NEALog.infoLog(className(), desc: #function + "" + "conversaion view model userInfoDidChange")
    getAIUserList()
  }

  open func onAIUserChanged(aiUsers: [V2NIMAIUser]) {
    if !IMKitConfigCenter.shared.enableAIUser {
      return
    }

    aiUserListData.removeAll()
    weak var weakSelf = self
    for aiUser in aiUsers {
      if NEAIUserPinManager.shared.checkoutUnPinAIUser(aiUser) == true {
        let model = NEAIUserModel()
        model.aiUser = aiUser
        weakSelf?.aiUserListData.append(model)
      }
    }
    delegate?.reloadTableView()
  }
}

// MARK: - NEEventListener

extension ConversationViewModel: NESubscribeListener {
  /// 订阅在线状态
  open func subscribeOnlineStatus(_ accoundIds: [String]) {
    guard Thread.isMainThread else {
      executeOnMain { [weak self] in
        self?.subscribeOnlineStatus(accoundIds)
      }
      return
    }
    subscribeOnlineStatus(accoundIds, notifyOnCachedChange: true)
  }

  private func subscribeOnlineStatus(_ accountIds: [String], notifyOnCachedChange: Bool) {
    var subscribeList: [String] = []
    var didChange = false
    for accountId in accountIds {
      // AI 数字人（V2NIMAIUser，非机器人）跳过订阅，不展示在线状态
      if NEAIUserManager.shared.isAIUser(accountId) {
        continue
      }

      // 普通用户和机器人均走正常订阅流程：
      // 先看 NESubscribeManager 缓存是否已有最新状态，有则直接使用；
      // 否则发起订阅，等待 onUserStatusChanged 回调更新
      if let event = NESubscribeManager.shared.getSubscribeStatus(accountId),
         let conversationId = V2NIMConversationIdUtil.p2pConversationId(accountId) {
        let isOnline = NESubscribeManager.isOnline(event)
        if onlineStatusDic[conversationId] != isOnline {
          onlineStatusDic[conversationId] = isOnline
          didChange = true
        }
      } else {
        subscribeList.append(accountId)
      }
    }

    if notifyOnCachedChange, didChange {
      delegate?.reloadTableView()
    }

    if !subscribeList.isEmpty {
      NESubscribeManager.shared.subscribeUsersOnlineState(subscribeList) { error in
      }
    }
  }

  /// 取消订阅
  open func unsubscribeOnlineStatus() {
    let subscribeList = Array(p2pAccountIds)
    NESubscribeManager.shared.unSubscribeUsersOnlineState(subscribeList) { error in
    }
  }

  /// 用户状态变更
  /// - Parameter data: 用户状态列表
  public func onUserStatusChanged(_ data: [V2NIMUserStatus]) {
    executeOnMain { [weak self] in
      guard let self else { return }
      var needRefresh = false
      for status in data {
        // 遍历所有状态变更，不能 break，否则一批事件中只处理第一条
        if self.p2pAccountIds.contains(status.accountId),
           let conversationId = V2NIMConversationIdUtil.p2pConversationId(status.accountId) {
          let isOnline = NESubscribeManager.isOnline(status)
          if self.onlineStatusDic[conversationId] != isOnline {
            self.onlineStatusDic[conversationId] = isOnline
            needRefresh = true
          }
        }
      }

      if needRefresh {
        self.delegate?.reloadTableView()
      }
    }
  }
}
