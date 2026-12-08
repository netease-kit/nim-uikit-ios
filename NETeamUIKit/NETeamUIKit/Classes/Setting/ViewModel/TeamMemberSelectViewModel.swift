//// Copyright (c) 2022 NetEase, Inc. All rights reserved.
// Use of this source code is governed by a MIT license that can be
// found in the LICENSE file.

import NEChatKit
import NEChatUIKit
import NIMSDK
import UIKit

@objc
public protocol TeamMemberSelectViewModelDelegate: NSObjectProtocol {
  func didNeedRefresh()
}

@objcMembers
class TeamMemberSelectViewModel: NSObject, NETeamListener, NETeamChatUserCacheListener {
  /// 群API单例
  let teamRepo = TeamRepo.shared
  /// 选中成员数据
  var datas = [NESelectTeamMember]()

  var showDatas = [NESelectTeamMember]()
  /// 群信息
  var teamInfoModel: NETeamInfoModel?
  /// 代理
  weak var delegate: TeamMemberSelectViewModelDelegate?
  /// 当前选中的数据
  var selectDic = [String: NETeamMemberInfoModel]() // key 值为用户 id
  /// 是否正在发送请求
  var isRequest = false
  /// 当前搜索结果对应的共享 matcher 结果
  private(set) var searchResults = [String: NETeamMemberSearchResult]()
  /// 成员资料是否仍在按批次补齐
  private(set) var isLoadingMembers = false
  private(set) var memberLoadError: NSError?
  var showAllMembers = false
  /// 管理员account id 存放
  var managerSet = Set<String>()

  /// NIMSDK 的 Repo completion 可能在回调线程返回；状态写入与 UI 刷新统一收敛到主线程。
  private func runOnMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  override init() {
    super.init()
    teamRepo.addTeamListener(self)
    NETeamUserManager.shared.addListener(self)
    NotificationCenter.default.addObserver(self, selector: #selector(didTapHeader), name: NENotificationName.didTapHeader, object: nil)
  }

  deinit {
    teamRepo.removeTeamListener(self)
    NETeamUserManager.shared.removeListener(self)
  }

  // 点击消息发送者头像
  /// 拉取最新用户信息后刷新消息发送者信息
  /// - Parameter noti: 通知对象
  open func didTapHeader(_ noti: Notification) {
    if let user = noti.object as? NEUserWithFriend,
       let accid = user.user?.accountId {
      if NETeamUserManager.shared.isCurrentMember(accid) {
        var isDidFind = false
        for model in showDatas {
          if let accountId = model.member?.nimUser?.user?.accountId, accountId == accid {
            model.member?.nimUser = user
            isDidFind = true
          }
        }
        if isDidFind == true {
          delegate?.didNeedRefresh()
        }
      }
    }
  }

  /// 群信息(包含群成员)
  /// - Parameter teamId: 群id
  /// - Parameter completion: 完成回调
  open func getTeamInfo(_ teamId: String,
                        _ showAllMembers: Bool,
                        _ completion: @escaping (NSError?) -> Void) {
    if isRequest == true {
      return
    }
    weak var weakSelf = self
    isRequest = true
    isLoadingMembers = true
    memberLoadError = nil
    self.showAllMembers = showAllMembers
    teamRepo.getTeamInfo(teamId) { team, error in
      if let err = error {
        weakSelf?.isRequest = false
        weakSelf?.isLoadingMembers = false
        weakSelf?.memberLoadError = err
        completion(err)
      } else {
        let teamInfo = NETeamInfoModel()
        teamInfo.team = team
        if NETeamUserManager.shared.getTeamInfo()?.teamId == teamId,
           var members = NETeamUserManager.shared.getAllTeamMemberModels(),
           team?.memberCount == members.count {
          if !showAllMembers {
            members.removeAll { model in
              if let account = model.teamMember?.accountId ?? model.nimUser?.user?.accountId {
                if NEAIUserManager.shared.isAIUser(account) {
                  return true
                }
              }
              return false
            }
          }
          weakSelf?.runOnMain {
            teamInfo.users = members
            weakSelf?.teamInfoModel = teamInfo
            weakSelf?.datas.removeAll()
            weakSelf?.showDatas.removeAll()
            weakSelf?.getData(showAllMembers)
            weakSelf?.isRequest = false
            weakSelf?.isLoadingMembers = false
            weakSelf?.memberLoadError = nil
            completion(nil)
          }
        } else {
          NETeamUserManager.shared.getAllTeamMembers(
            teamId,
            .TEAM_MEMBER_ROLE_QUERY_TYPE_ALL,
            progress: { [weak self] progress in
              guard let self, progress.teamId == teamId else { return }
              self.isLoadingMembers = progress.phase == .loading
              self.memberLoadError = progress.error
              guard progress.phase == .loading || progress.phase == .finished else {
                self.delegate?.didNeedRefresh()
                return
              }
              let snapshot = NETeamInfoModel()
              snapshot.team = team
              snapshot.users = progress.members.filter { model in
                guard !showAllMembers,
                      let accountId = model.teamMember?.accountId else { return true }
                return !NEAIUserManager.shared.isAIUser(accountId)
              }
              self.teamInfoModel = snapshot
              self.datas.removeAll()
              self.showDatas.removeAll()
              self.getData(showAllMembers, pruneSelection: progress.phase == .finished)
              self.delegate?.didNeedRefresh()
            }
          ) { _ in
            weakSelf?.isRequest = false
            guard NETeamUserManager.shared.getTeamInfo()?.teamId == teamId,
                  let members = NETeamUserManager.shared.getAllTeamMemberModels() else {
              weakSelf?.isLoadingMembers = false
              completion(weakSelf?.memberLoadError)
              return
            }
            teamInfo.users = members.filter { model in
              guard !showAllMembers,
                    let accountId = model.teamMember?.accountId else { return true }
              return !NEAIUserManager.shared.isAIUser(accountId)
            }
            weakSelf?.teamInfoModel = teamInfo
            weakSelf?.datas.removeAll()
            weakSelf?.showDatas.removeAll()
            weakSelf?.getData(showAllMembers)
            weakSelf?.isLoadingMembers = false
            weakSelf?.memberLoadError = nil
            completion(nil)
          }
        }
      }
    }
  }

  /// 获取选择器数据
  open func getData(_ showAllMembers: Bool) {
    getData(showAllMembers, pruneSelection: true)
  }

  private func getData(_ showAllMembers: Bool, pruneSelection: Bool) {
    var temFilters = Set<String>()
    for (key, _) in selectDic {
      temFilters.insert(key)
    }
    managerSet.removeAll()

    teamInfoModel?.users.forEach { [weak self] userModel in
      if let uid = userModel.teamMember?.accountId ?? userModel.nimUser?.user?.accountId {
        temFilters.remove(uid)
      }
      if !showAllMembers,
         let uid = userModel.teamMember?.accountId {
        if uid == IMKitClient.instance.account() {
          return
        }
        if uid == self?.teamInfoModel?.team?.ownerAccountId {
          return
        }
        if userModel.teamMember?.memberRole == .TEAM_MEMBER_ROLE_MANAGER {
          self?.managerSet.insert(uid)
          self?.selectDic.removeValue(forKey: uid)
          return
        }
      }
      let selectMember = NESelectTeamMember()
      selectMember.member = userModel
      self?.datas.append(selectMember)
      self?.showDatas.append(selectMember)
    }
    if pruneSelection {
      for uid in temFilters {
        selectDic.removeValue(forKey: uid)
      }
    }
    for member in datas {
      if let accid = member.member?.teamMember?.accountId {
        if selectDic.contains(where: { (key: String, value: NETeamMemberInfoModel) in
          key == accid
        }) {
          member.isSelected = true
        }
      }
    }
  }

  open func onTeamMemberUpdate(_ accountId: String) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamMemberUpdate(accountId)
      }
      return
    }
    if let tid = teamInfoModel?.team?.teamId {
      print("memberCacheDidChange tid \(tid)")
      weak var weakSelf = self
      getTeamInfo(tid, showAllMembers) { error in
        if error == nil {
          self.delegate?.didNeedRefresh()
        } else {
          NEALog.infoLog(TeamMemberSelectViewModel.className(), desc: #function + "memberCacheDidChange get team info error \(error?.localizedDescription ?? ""))")
        }
      }
    }
  }

  /// 搜索所有数据
  /// - Parameter searchText: 搜索关键字
  open func searchAllData(_ searchText: String) -> [NESelectTeamMember] {
    searchResults.removeAll()
    let result = datas.filter { model in
      guard let match = searchResult(searchText, for: model),
            let accountId = model.member?.teamMember?.accountId else { return false }
      searchResults[accountId] = match
      return true
    }
    return result
  }

  /// 所有展示数据
  /// - Parameter searchText: 搜索关键字
  open func searchShowData(_ searchText: String) -> [NESelectTeamMember] {
    let result = showDatas.filter { findContainStr(searchText, $0) }
    return result
  }

  /// 判断选择器对象是否包含搜索字段
  open func findContainStr(_ text: String, _ selectModel: NESelectTeamMember) -> Bool {
    searchResult(text, for: selectModel) != nil
  }

  open func searchResult(_ text: String, for selectModel: NESelectTeamMember) -> NETeamMemberSearchResult? {
    NETeamMemberSearchMatcher.result(
      keyword: text,
      teamNick: selectModel.member?.teamMember?.teamNick,
      friendAlias: selectModel.member?.nimUser?.friend?.alias,
      userNickname: selectModel.member?.nimUser?.user?.name,
      accountId: selectModel.member?.teamMember?.accountId ?? selectModel.member?.nimUser?.user?.accountId
    )
  }

  open func currentSearchResult(for selectModel: NESelectTeamMember) -> NETeamMemberSearchResult? {
    guard let accountId = selectModel.member?.teamMember?.accountId else {
      return nil
    }
    return searchResults[accountId]
  }

  open func resetSearchResults() {
    searchResults.removeAll()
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

  /// 群成员更新回调
  /// - Parameter teamMembers: 群成员列表
  open func onTeamMemberInfoUpdated(_ teamMembers: [V2NIMTeamMember]) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.onTeamMemberInfoUpdated(teamMembers)
      }
      return
    }
    onTeamMemberChanged(teamMembers)
  }

  /// 群成员变更统一处理
  /// - Parameter teamMembers: 群成员
  func onTeamMemberChanged(_ members: [V2NIMTeamMember]) {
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
        break
      }
    }

    if isCurrentTeam == true {
      if let tid = teamInfoModel?.team?.teamId {
        getTeamInfo(tid, showAllMembers) { [weak self] error in
          if error == nil {
            self?.delegate?.didNeedRefresh()
          }
        }
      }
    }
  }

  /// 获取群成员
  /// - Parameter queryType:  查询类型
  /// - Parameter teamModel：群信息对象
  /// - Parameter completion:  完成后的回调
  open func getTeamMembers(_ teamInfo: NETeamInfoModel,
                           _ queryType: V2NIMTeamMemberRoleQueryType,
                           _ completion: @escaping (NSError?, NETeamInfoModel?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", teamid:\(teamInfo.team?.teamId ?? "")")
    guard let teamId = teamInfo.team?.teamId else {
      return
    }

    weak var weakSelf = self

    if let members = NETeamUserManager.shared.getAllTeamMemberModels() {
      teamInfo.users = members
      completion(nil, teamInfo)
      NEALog.infoLog(TeamMemberSelectViewModel.className(), desc: "load team member from cache success.")
      return
    }

    var memberLists = [V2NIMTeamMember]()

    weakSelf?.getSelectMemberInfos(teamId, nil, &memberLists, queryType) { ms, error in
      if let e = error {
        NEALog.infoLog(ModuleName + " " + TeamMemberSelectViewModel.className(), desc: "CALLBACK fetchTeamMember \(String(describing: error))")
        completion(e, nil)
      } else {
        if let members = ms {
          weakSelf?.splitSelectMembers(members, teamInfo, 150) { error, model in
            completion(error, model)
          }
        } else {
          completion(error, teamInfo)
        }
      }
    }
  }

  /// 分页查询群成员信息
  /// - Parameter members:          要查询的群成员列表
  /// - Parameter model :           群信息
  /// - Parameter maxSizeByPage:    单页最大查询数量
  /// - Parameter completion:       完成后的回调
  open func splitSelectMembers(_ members: [V2NIMTeamMember],
                               _ model: NETeamInfoModel,
                               _ maxSizeByPage: Int = 150,
                               _ completion: @escaping (NSError?, NETeamInfoModel?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", members.count:\(members.count)")
    var remaind = [[V2NIMTeamMember]]()
    remaind.append(contentsOf: members.chunk(maxSizeByPage))
    fetchSelectUsersInfo(&remaind, model, completion)
  }

  /// 从云信服务器批量获取用户资料
  ///   - Parameter remainUserIds: 用户集合
  ///   - Parameter model： 群信息
  ///   - Parameter completion: 成功回调
  open func fetchSelectUsersInfo(_ remainUserIds: inout [[V2NIMTeamMember]],
                                 _ model: NETeamInfoModel,
                                 _ completion: @escaping (NSError?, NETeamInfoModel?) -> Void) {
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", remainUserIds.count:\(remainUserIds.count)")
    guard let members = remainUserIds.first else {
      runOnMain { completion(nil, model) }
      return
    }

    let accids = members.map(\.accountId)
    var temArray = remainUserIds
    weak var weakSelf = self

    ContactRepo.shared.getUserWithFriend(accountIds: accids) { infos, v2Error in
      if let err = v2Error {
        DispatchQueue.main.async { completion(err as NSError, model) }
      } else {
        if let users = infos {
          for index in 0 ..< members.count {
            let memberInfoModel = NETeamMemberInfoModel()
            memberInfoModel.teamMember = members[index]
            if users.count > index {
              let user = users[index]
              memberInfoModel.nimUser = user
            }
            model.users.append(memberInfoModel)
          }
        }
        temArray.removeFirst()
        weakSelf?.fetchSelectUsersInfo(&temArray, model, completion)
      }
    }
  }

  /// 获取群成员
  /// - Parameter teamId:  群ID
  /// - Parameter completion:  完成回调
  open func getSelectMemberInfos(_ teamId: String, _ nextToken: String? = nil, _ memberList: inout [V2NIMTeamMember], _ queryType: V2NIMTeamMemberRoleQueryType, _ completion: @escaping ([V2NIMTeamMember]?, NSError?) -> Void) {
    let option = V2NIMTeamMemberQueryOption()
    option.limit = 1000
    option.onlyChatBanned = false
    option.direction = .QUERY_DIRECTION_ASC
    option.roleQueryType = queryType
    if let token = nextToken {
      option.nextToken = token
    } else {
      option.nextToken = ""
    }
    var temMemberLists = memberList
    teamRepo.getTeamMemberList(teamId, .TEAM_TYPE_NORMAL, option) { [weak self] result, error in
      if let err = error {
        completion(nil, err)
      } else {
        if let members = result?.memberList {
          temMemberLists.append(contentsOf: members)
        }
        if let finished = result?.finished {
          if finished == true {
            completion(temMemberLists, nil)
          } else {
            self?.getSelectMemberInfos(teamId, result?.nextToken, &temMemberLists, queryType, completion)
          }
        }
      }
    }
  }
}
