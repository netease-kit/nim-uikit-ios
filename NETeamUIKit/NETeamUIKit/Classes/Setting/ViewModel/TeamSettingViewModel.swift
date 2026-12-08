// Copyright (c) 2022 NetEase, Inc. All rights reserved.
// Use of this source code is governed by a MIT license that can be
// found in the LICENSE file.

import Foundation
import NEChatKit
import NEChatUIKit
import NIMSDK
import UIKit

@objc
public protocol TeamSettingViewModelDelegate: NSObjectProtocol {
  func didClickChangeNick()
  func didClickHistoryMessage()
  func didNeedRefreshUI()
  func didError(_ error: NSError)
  func didClickMark()
  func didClickTeamManage()
  func didShowNoNetworkToast()
}

@objcMembers
open class TeamSettingViewModel: NSObject, NETeamListener {
  /// 分区区域数据
  public var sectionData = [SettingSectionModel]()

  public var searchResultInfos: [HistoryMessageModel]?
  /// 群信息(包含群成员列表)
  public var teamInfoModel: NETeamInfoModel?
  /// 群模块接口单例
  public let teamRepo = TeamRepo.shared
  /// 通讯录接口单例
  public let contactRepo = ContactRepo.shared
  /// 当前用户的群成员信息
  public var memberInTeam: V2NIMTeamMember?
  /// 群设置代理
  public weak var delegate: TeamSettingViewModelDelegate?

  private let className = "TeamSettingViewModel"
  /// 群类型
  public var teamSettingType: TeamSettingType = .Discuss
  /// 群对应的会话信息
  public var conversation: V2NIMBaseConversation?
  /// 会话API单例
  public var conversationRepo = ConversationRepo.shared
  public var localConversationRepo = LocalConversationRepo.shared
  /// 是否获取过群设置数据
  public var isRequestSettingData = false

  /// 群成员
  public var allMembersDic = [String: V2NIMTeamMember]()

  override public init() {
    super.init()
    teamRepo.addTeamListener(self)
    if NIMSDK.shared().v2Option?.enableV2CloudConversation == false {
      localConversationRepo.addLocalConversationListener(self)
    } else {
      conversationRepo.addConversationListener(self)
    }
    NotificationCenter.default.addObserver(self, selector: #selector(didTapHeader), name: NENotificationName.didTapHeader, object: nil)

    let teamInfo = NETeamInfoModel()
    teamInfo.team = NETeamUserManager.shared.getTeamInfo()
    teamInfoModel = teamInfo
  }

  /// 点击消息发送者头像
  /// 拉取最新用户信息后刷新消息发送者信息
  /// - Parameter noti: 通知对象
  func didTapHeader(_ noti: Notification) {
    if let user = noti.object as? NEUserWithFriend,
       let accid = user.user?.accountId {
      if NETeamUserManager.shared.isCurrentMember(accid) {
        var isDidFind = false
        teamInfoModel?.users.forEach { model in
          if let accountId = model.nimUser?.user?.accountId, accountId == accid {
            model.nimUser = user
            isDidFind = true
          }
        }
        if isDidFind == true {
          delegate?.didNeedRefreshUI()
        }
      }
    }
  }

  func clear() {
    teamRepo.removeTeamListener(self)
    if NIMSDK.shared().v2Option?.enableV2CloudConversation == false {
      localConversationRepo.removeLocalConversationListener(self)
    } else {
      conversationRepo.removeConversationListener(self)
    }
  }

  /// NIMSDK 的 Repo completion 可能在回调线程返回；状态写入与 UI 刷新统一收敛到主线程。
  private func runOnMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  func getData() {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)
    sectionData.removeAll()
    sectionData.append(getTwoSection())
    print("current team type : ", teamInfoModel?.team?.teamType.rawValue as Any)
    if let type = teamInfoModel?.team?.teamType, type == .TEAM_TYPE_NORMAL {
      if teamInfoModel?.team?.serverExtension?.contains(discussTeamKey) == true {
        return
      }
      sectionData.append(getThreeSection())
    }
  }

  // 头像 成员列表
  open func getOneSection() -> SettingSectionModel {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)
    let model = SettingSectionModel()
    let cellModel = SettingCellModel()
    cellModel.type = SettingCellType.SettingHeaderCell.rawValue
    cellModel.rowHeight = 160
    cellModel.cornerType = .topLeft.union(.topRight).union(.bottomLeft).union(.bottomRight)
    model.cellModels.append(cellModel)
    return model
  }

  // 标记 历史记录 消息提醒
  open func getTwoSection() -> SettingSectionModel {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)

    let model = SettingSectionModel()
    weak var weakSelf = self

    // 标记
    if IMKitConfigCenter.shared.enablePinMessage {
      let mark = SettingCellModel()
      mark.cellName = localizable("mark")
      mark.type = SettingCellType.SettingArrowCell.rawValue
      mark.cellClick = {
        weakSelf?.delegate?.didClickMark()
      }
      model.cellModels.append(mark)
    }

    // 历史记录
    let history = SettingCellModel()
    history.cellName = chatLocalizable("historical_record")
    history.type = SettingCellType.SettingArrowCell.rawValue
    history.cellClick = {
      weakSelf?.delegate?.didClickHistoryMessage()
    }
    model.cellModels.append(history)

    // 开启消息提醒
    let remind = SettingCellModel()
    remind.cellName = localizable("message_remind")
    remind.type = SettingCellType.SettingSwitchCell.rawValue
    model.cellModels.append(remind)

    if let tid = weakSelf?.teamInfoModel?.team?.teamId {
      let mode = teamRepo.getTeamMuteStatus(tid)
      if mode == .TEAM_MESSAGE_MUTE_MODE_OFF {
        remind.switchOpen = true
      }
    }

    remind.swichChange = { isOpen in
      if NEChatDetectNetworkTool.shareInstance.manager?.isReachable == false {
        remind.switchOpen = !isOpen
        weakSelf?.delegate?.didShowNoNetworkToast()
        weakSelf?.delegate?.didNeedRefreshUI()
        return
      }
      if let tid = weakSelf?.teamInfoModel?.team?.teamId {
        if isOpen == true {
          weakSelf?.teamRepo.setTeamMuteStatus(tid, .TEAM_TYPE_NORMAL, .TEAM_MESSAGE_MUTE_MODE_OFF) { error in
            if let err = error {
              weakSelf?.delegate?.didNeedRefreshUI()
              weakSelf?.delegate?.didError(err)
            } else {
              remind.switchOpen = false
            }
          }
        } else {
          weakSelf?.teamRepo.setTeamMuteStatus(tid, .TEAM_TYPE_NORMAL, .TEAM_MESSAGE_MUTE_MODE_ON) { error in
            if let err = error {
              weakSelf?.delegate?.didNeedRefreshUI()
              weakSelf?.delegate?.didError(err)
            } else {
              remind.switchOpen = true
            }
          }
        }
      }
    }

    // 聊天置顶
    let setTop = SettingCellModel()
    setTop.cellName = localizable("session_set_top")
    setTop.type = SettingCellType.SettingSwitchCell.rawValue
    model.cellModels.append(setTop)

    if let currentConversation = conversation {
      setTop.switchOpen = currentConversation.stickTop
    }

    // 置顶
    setTop.swichChange = { isOpen in
      if NEChatDetectNetworkTool.shareInstance.manager?.isReachable == false {
        setTop.switchOpen = !isOpen
        weakSelf?.delegate?.didShowNoNetworkToast()
        weakSelf?.delegate?.didNeedRefreshUI()
        return
      }

      if let teamId = weakSelf?.teamInfoModel?.team?.teamId, let conversationId = V2NIMConversationIdUtil.teamConversationId(teamId) {
        if NIMSDK.shared().v2Option?.enableV2CloudConversation == false {
          weakSelf?.localConversationRepo.setStickTop(conversationId, isOpen) { error in
            NEALog.infoLog(TeamSettingViewModel.className(), desc: #function + (isOpen ? "addStickTop" : "removeStickTop") + " error : \(error?.localizedDescription ?? "") ")
            if let err = error {
              weakSelf?.delegate?.didNeedRefreshUI()
              weakSelf?.delegate?.didError(err)
            } else {
              setTop.switchOpen = isOpen
            }
          }
        } else {
          weakSelf?.conversationRepo.setStickTop(conversationId, isOpen) { error in
            NEALog.infoLog(TeamSettingViewModel.className(), desc: #function + (isOpen ? "addStickTop" : "removeStickTop") + " error : \(error?.localizedDescription ?? "") ")
            if let err = error {
              weakSelf?.delegate?.didNeedRefreshUI()
              weakSelf?.delegate?.didError(err)
            } else {
              setTop.switchOpen = isOpen
            }
          }
        }
      }
    }

    // 群昵称
    if isNormalTeam() == false {
      let nick = SettingCellModel()
      nick.cellName = localizable("team_nick")
      nick.type = SettingCellType.SettingArrowCell.rawValue
      nick.cellClick = {
        weakSelf?.delegate?.didClickChangeNick()
      }
      model.cellModels.append(nick)
    }

    model.setCornerType()
    return model
  }

  // 群昵称 群禁言
  open func getThreeSection() -> SettingSectionModel {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)
    let model = SettingSectionModel()
    weak var weakSelf = self

    let forbiddenWords = SettingCellModel()
    forbiddenWords.cellName = localizable("team_no_speak")
    forbiddenWords.type = SettingCellType.SettingSwitchCell.rawValue

    if let chatBanndedMode = teamInfoModel?.team?.chatBannedMode {
      if chatBanndedMode == .TEAM_CHAT_BANNED_MODE_BANNED_ALL || chatBanndedMode == .TEAM_CHAT_BANNED_MODE_BANNED_NORMAL {
        forbiddenWords.switchOpen = true
      } else {
        forbiddenWords.switchOpen = false
      }
    }

    forbiddenWords.swichChange = { isOpen in
      if NEChatDetectNetworkTool.shareInstance.manager?.isReachable == false {
        forbiddenWords.switchOpen = !isOpen
        weakSelf?.delegate?.didShowNoNetworkToast()
        weakSelf?.delegate?.didNeedRefreshUI()
        return
      }
      if let tid = weakSelf?.teamInfoModel?.team?.teamId {
        weakSelf?.teamRepo.setTeamChatBannedMode(tid, .TEAM_TYPE_NORMAL, isOpen ? .TEAM_CHAT_BANNED_MODE_BANNED_NORMAL : .TEAM_CHAT_BANNED_MODE_NONE) { error in
          print("update mute error : ", error as Any)
          if let err = error {
            forbiddenWords.switchOpen = !isOpen
            weakSelf?.delegate?.didNeedRefreshUI()
            weakSelf?.delegate?.didError(err)
          } else {
            forbiddenWords.switchOpen = isOpen
          }
        }
      }
    }

    // 群管理
    let teamManager = SettingCellModel()
    teamManager.cellName = localizable("manage_team")
    teamManager.type = SettingCellType.SettingArrowCell.rawValue
    teamManager.cellClick = {
      weakSelf?.delegate?.didClickTeamManage()
    }

    if isOwner() {
      model.cellModels.append(forbiddenWords)
    }

    if isOwner() || isManager() {
      model.cellModels.append(teamManager)
    }
    model.setCornerType()
    return model
  }

  /// 获取群(内部获取群成员)
  /// - Parameter teamId: 群id
  /// - Parameter completion: 回调
  open func getTeamWithMembers(_ teamId: String, _ completion: @escaping (NSError?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function + ", teamId:\(teamId)")
    weak var weakSelf = self
    if isRequestSettingData == true {
      return
    }

    NEALog.infoLog(className() + " [Performance]", desc: #function + " first page start, timestamp: \(Date().timeIntervalSince1970)")
    getTeamInfoWithSomeMembers(teamId) { error, finished in
      NEALog.infoLog(TeamSettingViewModel.className() + " [Performance]", desc: #function + " first page onSuccess, timestamp: \(Date().timeIntervalSince1970)")
      weakSelf?.runOnMain {
        weakSelf?.isRequestSettingData = false
        if error == nil {
          weakSelf?.getData()
        }
        completion(error)
      }
    }
  }

  /// 获取所有群成员信息并缓存
  /// - Parameter teamId:  群id
  /// - Parameter queryType:  查询类型
  /// - Parameter completion:  完成后的回调
  open func getAllTeamMemberInfos(_ teamId: String,
                                  _ queryType: V2NIMTeamMemberRoleQueryType,
                                  _ completion: @escaping (NSError?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", teamid:\(teamId)")
    if NETeamUserManager.shared.getAllTeamMemberModels() != nil {
      NEALog.infoLog(className(), desc: "load team member from cache success.")
      completion(nil)
    }
  }

  /// 获取群信息(只获取第一页群成员)
  open func getTeamInfoWithSomeMembers(_ teamId: String, _ completion: @escaping (NSError?, Bool?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function + ", teamId:\(teamId)")
    weak var weakSelf = self
    if let cid = V2NIMConversationIdUtil.teamConversationId(teamId) {
      if NIMSDK.shared().v2Option?.enableV2CloudConversation == false {
        localConversationRepo.getConversation(cid) { conversation, error in
          if error == nil {
            weakSelf?.conversation = conversation
          }
          weakSelf?.teamRepo.getTeamInfo(teamId) { team, error in
            if let err = error {
              completion(err, false)
            } else {
              let teamInfo = NETeamInfoModel()
              teamInfo.team = team
              weakSelf?.teamInfoModel = teamInfo
              let option = V2NIMTeamMemberQueryOption()
              option.nextToken = ""
              option.limit = 20
              option.direction = .QUERY_DIRECTION_ASC
              option.onlyChatBanned = false
              option.roleQueryType = .TEAM_MEMBER_ROLE_QUERY_TYPE_ALL

              weakSelf?.teamRepo.getTeamMemberList(teamId, .TEAM_TYPE_NORMAL, option) { result, error in
                if let members = result?.memberList {
                  weakSelf?.getUserInfo(members) { error, models in
                    weakSelf?.runOnMain {
                      if let err = error {
                        completion(err, result?.finished)
                      } else {
                        if let users = models {
                          weakSelf?.teamInfoModel?.users = users
                        }
                        completion(nil, result?.finished)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      } else {
        conversationRepo.getConversation(cid) { conversation, error in
          if error == nil {
            weakSelf?.conversation = conversation
          }
          weakSelf?.teamRepo.getTeamInfo(teamId) { team, error in
            if let err = error {
              completion(err, false)
            } else {
              let teamInfo = NETeamInfoModel()
              teamInfo.team = team
              weakSelf?.teamInfoModel = teamInfo
              let option = V2NIMTeamMemberQueryOption()
              option.nextToken = ""
              option.limit = 20
              option.direction = .QUERY_DIRECTION_ASC
              option.onlyChatBanned = false
              option.roleQueryType = .TEAM_MEMBER_ROLE_QUERY_TYPE_ALL

              weakSelf?.teamRepo.getTeamMemberList(teamId, .TEAM_TYPE_NORMAL, option) { result, error in
                if let members = result?.memberList {
                  weakSelf?.getUserInfo(members) { error, models in
                    weakSelf?.runOnMain {
                      if let err = error {
                        completion(err, result?.finished)
                      } else {
                        if let users = models {
                          weakSelf?.teamInfoModel?.users = users
                        }
                        completion(nil, result?.finished)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  /// 根据成员信息获取用户信息
  open func getUserInfo(_ members: [V2NIMTeamMember], _ completion: @escaping (NSError?, [NETeamMemberInfoModel]?) -> Void) {
    var accids = [String]()
    var memberModels = [NETeamMemberInfoModel]()
    for member in members {
      accids.append(member.accountId)
      let model = NETeamMemberInfoModel()
      model.teamMember = member
      memberModels.append(model)
    }

    ContactRepo.shared.getUserWithFriend(accountIds: accids) { users, v2Error in
      if v2Error != nil {
        completion(nil, memberModels)
      } else {
        var dic = [String: NEUserWithFriend]()
        if let us = users {
          for user in us {
            if let accid = user.user?.accountId {
              dic[accid] = user
            }
          }
          for model in memberModels {
            if let accid = model.teamMember?.accountId {
              if let user = dic[accid] {
                model.nimUser = user
              }
            }
          }
          completion(nil, memberModels)
        }
      }
    }
  }

  /// 解散群聊
  /// - Parameter teamId : 群id
  /// - Parameter completion: 完成回调
  open func dismissTeam(_ teamId: String, _ completion: @escaping (NSError?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function + ", teamId:\(teamId)")
    teamRepo.dismissTeam(teamId, .TEAM_TYPE_NORMAL, completion)
  }

  /// 退出群
  /// - Parameter teamId: 群id
  /// - Parameter completion: 完成回调
  open func leaveTeam(_ teamId: String, _ completion: @escaping (NSError?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function + ", teamId:\(teamId)")
    teamRepo.leaveTeam(teamId, .TEAM_TYPE_NORMAL, completion)
  }

  /// 取消置顶
  /// - Parameter completion: 完成回调
  open func removeStickTop(_ completion: @escaping (NSError?)
    -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)
    if let teamId = teamInfoModel?.team?.teamId, let conversationId = V2NIMConversationIdUtil.teamConversationId(teamId) {
      if NIMSDK.shared().v2Option?.enableV2CloudConversation == false {
        localConversationRepo.setStickTop(conversationId, false) { error in
          completion(error)
        }
      } else {
        conversationRepo.setStickTop(conversationId, false) { error in
          completion(error)
        }
      }
    }
  }

  /// 获取当前用户在群中的信息
  /// - Parameter userId: 用户id
  /// - Parameter teamId: 群id
  /// - Parameter completion: 完成回调
  open func getCurrentMember(_ userId: String, _ teamId: String?, completion: @escaping (V2NIMTeamMember?, NSError?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className, desc: #function + ", userId:\(userId)")
    if let tid = teamId {
      teamRepo.getTeamMember(tid, .TEAM_TYPE_NORMAL, userId) { [weak self] member, error in
        if let currentMember = member {
          self?.memberInTeam = currentMember
          completion(currentMember, nil)
        } else {
          completion(member, error)
        }
      }
    }
  }

  /// 判断是不是创建者
  open func isOwner() -> Bool {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)
    return NETeamUserManager.shared.isOwner(IMKitClient.instance.account())
  }

  /// 是不是管理员
  open func isManager() -> Bool {
    if let currentTeamMebmer = memberInTeam {
      if currentTeamMebmer.memberRole == .TEAM_MEMBER_ROLE_MANAGER {
        return true
      }
    }
    return false
  }

  open func sampleMemberId(arr: [NETeamMemberInfoModel], owner: String) -> String? {
    let sortArr = arr.sorted { model1, model2 in
      (model1.teamMember?.joinTime ?? 0) < (model2.teamMember?.joinTime ?? 0)
    }

    for model in sortArr {
      if let accid = model.teamMember?.accountId,
         accid != owner,
         !NEAIUserManager.shared.isAIUser(accid) {
        return model.teamMember?.accountId
      }
    }
    return owner
  }

  /// 移交群主
  /// - Parameter completion: 完成回调
  open func transferTeamOwner(_ completion: @escaping (Error?) -> Void) {
    if isOwner() == false {
      completion(NSError(domain: "imuikit", code: -1, userInfo: [NSLocalizedDescriptionKey: "not team manager"]))
      return
    }

    guard var members = teamInfoModel?.users, let teamId = teamInfoModel?.team?.teamId else {
      completion(NSError(domain: "imuikit", code: -1, userInfo: [NSLocalizedDescriptionKey: "team info error"]))
      return
    }
    // 移除数字人
    members.removeAll { model in
      if let accountId = model.nimUser?.user?.accountId {
        if NEAIUserManager.shared.isAIUser(accountId) {
          return true
        }
      }
      return false
    }
    var userId = IMKitClient.instance.account()
    if members.count == 1 {
      dismissTeam(teamId, completion)
      return
    } else if let sampleOwnerId = sampleMemberId(arr: members, owner: userId) {
      userId = sampleOwnerId
    }

    if userId == IMKitClient.instance.account() {
      dismissTeam(teamId, completion)
      return
    }
    teamRepo.transferTeam(teamId, .TEAM_TYPE_NORMAL, userId, true) { error in
      completion(error)
    }
  }

  /// 是不是普通群
  open func isNormalTeam() -> Bool {
    NEALog.infoLog(ModuleName + " " + className, desc: #function)
    if teamInfoModel?.team?.serverExtension?.contains(discussTeamKey) == true {
      return true
    }
    return false
  }

  /// 群信息更改回调
  /// - Parameter team: 群信息类
  open func onTeamInfoUpdated(_ team: V2NIMTeam) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamInfoUpdated(team)
      }
      return
    }
    if let tid = teamInfoModel?.team?.teamId, tid == team.teamId {
      teamInfoModel?.team = team
      getData()
      delegate?.didNeedRefreshUI()
    }
  }

  /// 群成员离开回调
  /// - Parameter teamMembers: 群成员
  open func onTeamMemberLeft(_ teamMembers: [V2NIMTeamMember]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamMemberLeft(teamMembers)
      }
      return
    }
    onTeamMemberChanged(teamMembers)
  }

  /// 群成员被踢回调
  /// - Parameter operatorAccountId: 操作者id
  /// - Parameter teamMembers: 群成员
  open func onTeamMemberKicked(_ operatorAccountId: String, teamMembers: [V2NIMTeamMember]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamMemberKicked(operatorAccountId, teamMembers: teamMembers)
      }
      return
    }
    onTeamMemberChanged(teamMembers)
  }

  /// 群成员加入回调
  /// - Parameter teamMembers: 群成员
  open func onTeamMemberJoined(_ teamMembers: [V2NIMTeamMember]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamMemberJoined(teamMembers)
      }
      return
    }
    onTeamMemberChanged(teamMembers)
  }

  /// 群信息同步完成回调
  open func onTeamSyncFinished() {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamSyncFinished()
      }
      return
    }
    NEALog.infoLog(className(), desc: #function + " team setting viewmo model onTeamSyncFinished ")
    if let tid = teamInfoModel?.team?.teamId {
      weak var weakSelf = self
      getCurrentMember(IMKitClient.instance.account(), tid) { member, error in
        weakSelf?.getTeamInfoWithSomeMembers(tid) { error, finished in
          if error == nil {
            weakSelf?.getData()
            weakSelf?.delegate?.didNeedRefreshUI()
          }
        }
      }
    }
  }

  /// 群成员更新回调
  /// - Parameter teamMembers: 群成员列表
  open func onTeamMemberInfoUpdated(_ teamMembers: [V2NIMTeamMember]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamMemberInfoUpdated(teamMembers)
      }
      return
    }
    weak var weakSelf = self
    for member in teamMembers {
      if let currentTid = teamInfoModel?.team?.teamId, currentTid == member.teamId, member.accountId == IMKitClient.instance.account() {
        weakSelf?.memberInTeam = member
        break
      }
    }

    onTeamMemberChanged(teamMembers)
  }

  /// 离开群回调
  /// - Parameter team: 群信息
  /// - Parameter isKicked: 是否被踢
  open func onTeamLeft(_ team: V2NIMTeam, isKicked: Bool) {}

  /// 群成员变更统一处理
  /// - Parameter teamMembers: 群成员
  public func onTeamMemberChanged(_ members: [V2NIMTeamMember]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamMemberChanged(members)
      }
      return
    }
    var isCurrentTeam = false
    for member in members {
      if let currentTid = teamInfoModel?.team?.teamId, currentTid == member.teamId {
        isCurrentTeam = true
      }

      if member.accountId == IMKitClient.instance.account(), let teamId = teamInfoModel?.team?.teamId {
        getCurrentMember(IMKitClient.instance.account(), teamId) { [weak self] member, error in
          NEALog.infoLog(TeamSettingViewModel.className(), desc: "current member : \(self?.memberInTeam?.yx_modelToJSONString() ?? "")")
        }
      }
    }

    if isCurrentTeam == true {
      guard let tid = teamInfoModel?.team?.teamId else {
        return
      }
      weak var weakSelf = self
      getTeamWithMembers(tid) { error in
        if error == nil {
          weakSelf?.delegate?.didNeedRefreshUI()
        }
      }
    }
  }

  /// 邀请用户
  /// - Parameter members: 用户id数组
  /// - Parameter teamId: 群id
  /// - Parameter completion: 完成回调
  open func inviteUsers(_ members: [String], _ teamId: String, _ completion: @escaping (NSError?, [V2NIMTeamMember]?) -> Void) {
    teamRepo.inviteTeamMembers(teamId, .TEAM_TYPE_NORMAL, members) { error, members in
      completion(error, members)
    }
  }
}

// MARK: - NEConversationListener

extension TeamSettingViewModel: NEConversationListener {
  /// 会话变更
  /// - Parameter conversations: 会话
  open func onConversationChanged(_ conversations: [V2NIMConversation]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onConversationChanged(conversations)
      }
      return
    }
    if let currentConversation = conversation {
      for changeConversation in conversations {
        if currentConversation.conversationId == changeConversation.conversationId {
          let didChangeStickTop = currentConversation.stickTop != changeConversation.stickTop
          conversation = changeConversation
          if didChangeStickTop {
            getData()
            delegate?.didNeedRefreshUI()
          }
          break
        }
      }
    }
  }
}

// MARK: - NELocalConversationListener

extension TeamSettingViewModel: NELocalConversationListener {
  /// 会话变更
  /// - Parameter conversations: 会话
  public func onLocalConversationChanged(_ conversations: [V2NIMLocalConversation]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onLocalConversationChanged(conversations)
      }
      return
    }
    if let currentConversation = conversation {
      for changeConversation in conversations {
        if currentConversation.conversationId == changeConversation.conversationId {
          let didChangeStickTop = currentConversation.stickTop != changeConversation.stickTop
          conversation = changeConversation
          if didChangeStickTop {
            getData()
            delegate?.didNeedRefreshUI()
          }
          break
        }
      }
    }
  }
}
