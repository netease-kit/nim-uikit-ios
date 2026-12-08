// Copyright (c) 2022 NetEase, Inc. All rights reserved.
// Use of this source code is governed by a MIT license that can be
// found in the LICENSE file.

import Foundation
import NEChatKit
import NIMSDK

/// 群聊缓存代理，包含群信息更新和群成员更新
/// 群成员更新包含自己
@objc
public protocol NETeamChatUserCacheListener: NETeamListener {
  /// 群信息更新
  /// - Parameter teamId: 群 id
  @objc optional func onTeamInfoUpdate(_ teamId: String)

  /// 群成员更新
  /// - Parameter accountId: 用户 id
  @objc optional func onTeamMemberUpdate(_ accountId: String)
}

/// 群聊缓存类，缓存群成员信息和非好友用户信息
@objcMembers
public class NETeamUserManager: NSObject {
  public static let shared = NETeamUserManager()
  let teamRepo = TeamRepo.shared
  let contactRepo = ContactRepo.shared

  /// 多代理容器
  private let multiDelegate = MultiDelegate<NETeamChatUserCacheListener>(strongReferences: false)

  // 群ID
  private var tid: String?

  // 当前群信息,可空
  private var currentTeam: V2NIMTeam?
  private var refreshGeneration = UUID()

  // 群成员信息
  private var teamMemberCache = [String: V2NIMTeamMember]()
  private var teamMemberOrder = [String]()

  // 非好友的用户信息
  private var userInfoCache = [String: NEUserWithFriend]()
  /// 统一保护 teamMemberCache / teamMemberOrder / userInfoCache：
  /// NIMSDK 在回调线程写缓存，UI 与消息解析在多线程同步读，不加锁会出现
  /// 「枚举期间集合被修改」与并发写损坏。使用递归锁允许嵌套读写。
  private let cacheLock = NSRecursiveLock()

  private func withCacheLock<T>(_ operation: () -> T) -> T {
    cacheLock.lock()
    defer { cacheLock.unlock() }
    return operation()
  }

  /// 写入非好友用户资料，避免较早发起的异步查询覆盖较新的资料变更通知
  @discardableResult
  private func storeUserInfo(_ userWithFriend: NEUserWithFriend,
                             notify: Bool) -> Bool {
    guard let user = userWithFriend.user,
          let accid = user.accountId else {
      return false
    }

    let didStore = withCacheLock {
      if let cachedUser = userInfoCache[accid]?.user,
         user.updateTime < cachedUser.updateTime {
        return false
      }

      userInfoCache[accid] = userWithFriend
      return true
    }

    guard didStore else { return false }
    if notify {
      multiDelegate |> { delegate in
        delegate.onTeamMemberUpdate?(accid)
      }
    }
    return true
  }

  // 是否已经拉取了所有群成员
  private var haveLoadAllMembers = false

  override private init() {
    super.init()
    teamRepo.addTeamListener(self)
    contactRepo.addContactListener(self)
  }

  deinit {
    teamRepo.removeTeamListener(self)
    contactRepo.removeContactListener(self)
  }

  /// 添加代理
  /// - Parameter listener: 代理
  open func addListener(_ listener: NETeamChatUserCacheListener) {
    multiDelegate.addDelegate(listener)
  }

  /// 移除代理
  /// - Parameter listener: 代理
  open func removeListener(_ listener: NETeamChatUserCacheListener) {
    multiDelegate.removeDelegate(listener)
  }

  /// 加载缓存
  /// - Parameter teamId: 群 id
  open func loadData(_ teamId: String) {
    removeAllTeamInfo()
    tid = teamId

    // 获取群信息
    teamRepo.getTeamInfo(teamId) { [weak self] team, error in
      self?.updateTeamInfo(team)
    }

    // 获取自己的群成员信息
    teamRepo.getTeamMember(teamId, .TEAM_TYPE_NORMAL, IMKitClient.instance.account()) { [weak self] teamMember, error in
      self?.updateTeamMemberInfo(teamMember)
    }

    DispatchQueue.global().async { [weak self] in
      NEALog.infoLog(NETeamUserManager.className() + " [Performance]", desc: #function + " start, timestamp: \(Date().timeIntervalSince1970)")
      self?.getAllTeamMembers(teamId, .TEAM_MEMBER_ROLE_QUERY_TYPE_ALL) { _ in
        NEALog.infoLog(NETeamUserManager.className() + " [Performance]", desc: #function + " onSuccess, timestamp: \(Date().timeIntervalSince1970)")
      }
    }
  }

  /// Invalidate pending refresh results without changing the confirmed cache.
  open func invalidateTeamInfoRefresh(_ teamId: String) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in self?.invalidateTeamInfoRefresh(teamId) }
      return
    }
    guard tid == teamId else { return }
    refreshGeneration = UUID()
  }

  @objc(refreshTeamInfoAndSelfMember:completion:)
  open func refreshTeamInfoAndSelfMember(_ teamId: String,
                                         completion: @escaping () -> Void) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.refreshTeamInfoAndSelfMember(teamId, completion: completion)
      }
      return
    }
    guard !teamId.isEmpty, tid == teamId else {
      completion()
      return
    }

    let group = DispatchGroup()
    refreshGeneration = UUID()
    let generation = refreshGeneration
    let accountId = IMKitClient.instance.account()

    group.enter()
    teamRepo.getTeamInfoFromCloud(teamId: teamId, teamType: .TEAM_TYPE_NORMAL) { [weak self] team, error in
      DispatchQueue.main.async {
        if let self, self.refreshGeneration == generation,
           IMKitClient.instance.account() == accountId, error == nil, let team {
          self.updateTeamInfo(team)
        }
        group.leave()
      }
    }

    if !accountId.isEmpty {
      group.enter()
      teamRepo.getTeamMember(teamId, .TEAM_TYPE_NORMAL, accountId) { [weak self] teamMember, error in
        DispatchQueue.main.async {
          if let self, self.refreshGeneration == generation,
             IMKitClient.instance.account() == accountId, error == nil, let teamMember {
            self.updateTeamMemberInfo(teamMember, true)
          }
          group.leave()
        }
      }
    }

    group.notify(queue: .main) {
      completion()
    }
  }

  /// 更新当前群信息
  /// - Parameter team: 群信息
  open func updateTeamInfo(_ team: V2NIMTeam?) {
    guard let teamId = team?.teamId, teamId == tid else { return }
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", teamId: \(teamId)")
    currentTeam = team

    multiDelegate |> { delegate in
      delegate.onTeamInfoUpdate?(teamId)
    }
  }

  /// 更新群成员信息
  /// - Parameter teamMember: 群成员信息
  /// - Parameter notify: 是否需要通知
  @nonobjc
  open func updateTeamMemberInfo(_ teamMember: V2NIMTeamMember?,
                                 _ notify: Bool = true) {
    guard let teamMember = teamMember, teamMember.teamId == tid else {
      return
    }

    let accid = teamMember.accountId
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", accountId:\(accid)")
    withCacheLock {
      if teamMemberCache[accid] == nil {
        teamMemberOrder.append(accid)
      }
      teamMemberCache[accid] = teamMember
    }

    if notify {
      multiDelegate |> { delegate in
        delegate.onTeamMemberUpdate?(accid)
      }
    }
  }

  // 添加（更新）非好友信息
  @nonobjc
  open func updateUserInfo(user: V2NIMUser?) {
    guard let accid = user?.accountId else { return }
    let cachedUserInfo = getUserInfo(accid)
    guard cachedUserInfo != nil || withCacheLock({ teamMemberCache[accid] != nil }),
          let user = user else { return }

    let userWithFriend = NEUserWithFriend(user: user,
                                          friend: cachedUserInfo?.friend)
    storeUserInfo(userWithFriend, notify: true)
  }

  // 添加（更新）非好友信息
  @nonobjc
  open func updateUserInfo(userWithFriend: NEUserWithFriend?) {
    guard let userWithFriend = userWithFriend else { return }
    storeUserInfo(userWithFriend, notify: true)
  }

  /// 获取缓存的群聊信息
  open func getTeamInfo() -> V2NIMTeam? {
    currentTeam
  }

  /// 获取缓存的群成员信息
  open func getTeamMemberInfo(_ accountId: String) -> V2NIMTeamMember? {
    withCacheLock { teamMemberCache[accountId] }
  }

  /// 判断是否是当前群成员
  open func isCurrentMember(_ accountId: String) -> Bool {
    withCacheLock { teamMemberCache[accountId] != nil }
  }

  /// 判断是否是当前群主
  open func isOwner(_ accountId: String) -> Bool {
    currentTeam?.ownerAccountId == accountId
  }

  /// 获取缓存的所有群成员信息
  open func getAllTeamMembers() -> [V2NIMTeamMember]? {
    if haveLoadAllMembers {
      return orderedTeamMembers()
    }
    return nil
  }

  /// 获取缓存的所有群成员信息
  open func getAllTeamMemberModels() -> [NETeamMemberInfoModel]? {
    if haveLoadAllMembers {
      // 一次性取好友缓存快照，避免循环中每个成员各自加锁（N 次 sync → 1 次 sync）
      let friendCache = NEFriendUserCache.shared.friendCache ?? [:]
      let userInfoCache = withCacheLock { self.userInfoCache }
      var teamMemberInfoModels = [NETeamMemberInfoModel]()
      for member in orderedTeamMembers() {
        let accid = member.accountId
        let model = NETeamMemberInfoModel()
        model.teamMember = member
        model.nimUser = NEAIUserManager.shared.getNEUserById(accid)
          ?? friendCache[accid]
          ?? userInfoCache[accid]
        teamMemberInfoModels.append(model)
      }

      return teamMemberInfoModels.isEmpty ? nil : teamMemberInfoModels
    }
    return nil
  }

  /// 获取缓存的非好友用户信息
  open func getUserInfo(_ accountId: String) -> NEUserWithFriend? {
    withCacheLock { userInfoCache[accountId] }
  }

  /// 删除群成员信息缓存
  open func removeTeamMemberInfo(_ accountId: String) {
    withCacheLock {
      if teamMemberCache[accountId] != nil {
        teamMemberCache.removeValue(forKey: accountId)
        teamMemberOrder.removeAll { $0 == accountId }
      }
    }
  }

  /// 删除所有信息缓存
  open func removeAllTeamInfo() {
    refreshGeneration = UUID()
    tid = nil
    currentTeam = nil
    withCacheLock {
      userInfoCache.removeAll()
      teamMemberCache.removeAll()
      teamMemberOrder.removeAll()
    }
    haveLoadAllMembers = false
  }

  /// 获取缓存群成员名字，team: 备注 > 群昵称 > 昵称 > ID
  @nonobjc
  open func getShowName(_ accountId: String,
                        _ showAlias: Bool = true) -> String {
    // 数字人直接返回
    if let aiUser: NEUserWithFriend = NEAIUserManager.shared.getNEUserById(accountId) {
      return aiUser.showName() ?? accountId
    }

    // 非好友缓存
    var fullName = getUserInfo(accountId)?.showName() ?? NEP2PChatUserCache.shared.getShowName(accountId)

    // 好友缓存
    if NEFriendUserCache.shared.isFriend(accountId) {
      fullName = NEFriendUserCache.shared.getShowName(accountId, showAlias)
    }

    // 群成员缓存
    if let teamMember = withCacheLock({ teamMemberCache[accountId] }) {
      if teamMember.accountId == accountId {
        if let teamNick = teamMember.teamNick, !teamNick.isEmpty {
          fullName = teamNick
        }

        if showAlias,
           let friend = NEFriendUserCache.shared.getFriendInfo(accountId),
           let alias = friend.friend?.alias,
           !alias.isEmpty {
          fullName = alias
        }

        return fullName
      }
    }
    return fullName
  }

  /// 获取群成员信息和用户信息
  /// - Parameters:
  ///   - accountIds: 成员 id 列表
  ///   - notify: 是否需要通知
  ///   - completion: 完成回调
  open func getTeamMembers(_ accountIds: [String],
                           _ notify: Bool = true,
                           _ completion: @escaping () -> Void) {
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", teamId: \(String(describing: tid))")

    var loadUserIds = Set<String>() // 需要查询用户信息的ID
    var loadMemberIds = Set<String>() // 需要查询群成员信息的ID
    let group = DispatchGroup()

    for userId in accountIds {
      if !NEAIUserManager.shared.isAIUser(userId),
         !NEFriendUserCache.shared.isFriend(userId),
         getUserInfo(userId) == nil {
        loadUserIds.insert(userId)
      }

      if withCacheLock({ teamMemberCache[userId] == nil }), !NEAIUserManager.shared.isAIUser(userId) {
        loadMemberIds.insert(userId)
      }
    }

    // 先查询用户信息(陌生人)
    if !loadUserIds.isEmpty {
      let loadUserIdChunks = Array(loadUserIds).chunk(150)
      for loadUserIdChunk in loadUserIdChunks {
        group.enter()
        ContactRepo.shared.getUserListFromCloud(accountIds: loadUserIdChunk) { [weak self] users, error in
          users?.forEach { self?.storeUserInfo($0, notify: true) }
          group.leave()
        }
      }
    }

    guard let tid = tid else {
      NEALog.errorLog(ModuleName + " " + className(), desc: #function + ", teamId is nil")
      completion()
      return
    }

    // 再查询群成员信息
    if !loadMemberIds.isEmpty {
      group.enter()
      TeamRepo.shared.getTeamMemberListByIds(tid, .TEAM_TYPE_NORMAL, Array(loadMemberIds)) { [weak self] teamMembers, error in
        for teamMember in teamMembers ?? [] {
          if teamMember.inTeam {
            self?.updateTeamMemberInfo(teamMember, notify)
          }
        }

        group.leave()
      }
    }

    group.notify(queue: .main) {
      completion()
    }
  }

  /// 获取所有群成员信息和用户信息
  /// - Parameter teamId:  群id
  /// - Parameter queryType:  查询类型
  /// - Parameter completion:  完成后的回调
  open func getAllTeamMembers(_ teamId: String,
                              _ queryType: V2NIMTeamMemberRoleQueryType = .TEAM_MEMBER_ROLE_QUERY_TYPE_ALL,
                              _ completion: @escaping ([NEUserWithFriend]) -> Void) {
    getAllTeamMembers(teamId, queryType, progress: nil, completion: completion)
  }

  /// 获取所有群成员信息和用户信息，并在每个用户资料批次完成后发送累计进度。
  /// 群成员元数据仍按原有串行链路一次性获取，progress 只反映资料补齐进度。
  open func getAllTeamMembers(_ teamId: String,
                              _ queryType: V2NIMTeamMemberRoleQueryType = .TEAM_MEMBER_ROLE_QUERY_TYPE_ALL,
                              progress: ((NETeamMemberLoadProgress) -> Void)?,
                              completion: @escaping ([NEUserWithFriend]) -> Void) {
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", teamid:\(teamId)")
    NEALog.infoLog(className() + " [Performance]", desc: #function + " start, timestamp: \(Date().timeIntervalSince1970)")
    var memberLists = [V2NIMTeamMember]()
    weak var weakSelf = self
    getAllTeamMemberWithMaxLimit(teamId, nil, &memberLists, queryType) { members, error in
      guard let manager = weakSelf else {
        DispatchQueue.main.async {
          completion([])
        }
        return
      }
      NEALog.infoLog(NETeamUserManager.className() + " [Performance]", desc: #function + " onSuccess, count:\(members?.count ?? 0), timestamp: \(Date().timeIntervalSince1970)")
      if let err = error {
        NEALog.errorLog(ModuleName + " " + NETeamUserManager.className(), desc: #function + ", err:\(err.localizedDescription)")
        let failed = NETeamMemberLoadProgress(
          teamId: teamId,
          members: [],
          totalCount: 0,
          phase: .failed,
          error: err
        )
        DispatchQueue.main.async {
          progress?(failed)
          if progress != nil {
            completion([])
          }
        }
      } else {
        if let teamMembers = members {
          let isCurrentTeam = manager.tid == teamId
          if isCurrentTeam {
            var seenAccountIds = Set<String>()
            let order = teamMembers.compactMap { member -> String? in
              seenAccountIds.insert(member.accountId).inserted ? member.accountId : nil
            }
            manager.withCacheLock {
              manager.teamMemberOrder = order
            }
          }
          var notFriendMembers = [String]()
          var readyAccountIds = Set<String>()
          for member in teamMembers {
            if isCurrentTeam {
              manager.withCacheLock {
                manager.teamMemberCache[member.accountId] = member
              }
            }
            let hasCachedProfile = NEFriendUserCache.shared.isFriend(member.accountId)
              || manager.getUserInfo(member.accountId) != nil
              || NEAIUserManager.shared.isAIUser(member.accountId)
            if hasCachedProfile {
              readyAccountIds.insert(member.accountId)
            } else {
              notFriendMembers.append(member.accountId)
            }
          }

          manager.splitMembers(
            notFriendMembers,
            150,
            teamMembers: teamMembers,
            readyAccountIds: readyAccountIds,
            progress: progress,
            teamId: teamId,
            completion: completion
          )
        } else {
          let failed = NETeamMemberLoadProgress(
            teamId: teamId,
            members: [],
            totalCount: 0,
            phase: .failed,
            error: NSError(domain: "NETeamUserManager", code: -1)
          )
          DispatchQueue.main.async {
            progress?(failed)
            if progress != nil {
              completion([])
            }
          }
        }
      }
    }
  }

  /// 获取群成员(使用最大分页参数，防止触发频控)
  /// - Parameter teamId:  群ID
  /// - Parameter completion:  完成回调
  open func getAllTeamMemberWithMaxLimit(_ teamId: String, _ nextToken: String? = nil, _ memberList: inout [V2NIMTeamMember], _ queryType: V2NIMTeamMemberRoleQueryType, _ completion: @escaping ([V2NIMTeamMember]?, NSError?) -> Void) {
    NEALog.infoLog(className(), desc: #function + " teamId : \(teamId)")
    let option = V2NIMTeamMemberQueryOption()
    option.direction = .QUERY_DIRECTION_ASC
    option.limit = 2000
    option.onlyChatBanned = false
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
            self?.getAllTeamMemberWithMaxLimit(teamId, result?.nextToken, &temMemberLists, queryType, completion)
          }
        }
      }
    }
  }

  /// 分页查询群成员信息
  /// - Parameter members:          要查询的群成员列表
  /// - Parameter model :           群信息
  /// - Parameter maxSizeByPage:    单页最大查询数量
  /// - Parameter completion:       完成后的回调
  private func splitMembers(_ members: [String],
                            _ maxSizeByPage: Int = 150,
                            teamMembers: [V2NIMTeamMember],
                            readyAccountIds: Set<String>,
                            progress: ((NETeamMemberLoadProgress) -> Void)?,
                            teamId: String,
                            completion: @escaping ([NEUserWithFriend]) -> Void) {
    NEALog.infoLog(ModuleName + " " + className(), desc: #function + ", members.count:\(members.count)")
    let remaind = members.chunk(maxSizeByPage)
    let memberUsers = [NEUserWithFriend]()
    NEALog.infoLog(className() + " [Performance]", desc: "fetchTeamMemberUserInfos start, timestamp: \(Date().timeIntervalSince1970)")

    let publish: (NETeamMemberLoadPhase, Set<String>, NSError?) -> Void = { [weak self] phase, readyIds, error in
      guard let self else { return }
      let models = self.progressModels(for: teamMembers, readyAccountIds: readyIds)
      let update = NETeamMemberLoadProgress(
        teamId: teamId,
        members: models,
        totalCount: teamMembers.count,
        phase: phase,
        error: error
      )
      DispatchQueue.main.async {
        progress?(update)
      }
    }

    publish(.loading, readyAccountIds, nil)

    weak var weakSelf = self
    DispatchQueue.global().async {
      weakSelf?.fetchTeamMemberUserInfos(
        remaind,
        memberUsers,
        readyAccountIds: readyAccountIds,
        publish: publish,
        teamMembers: teamMembers,
        teamId: teamId,
        progress: progress,
        completion: completion
      )
    }
  }

  /// 从云信服务器批量获取用户资料
  ///   - Parameter remainUserIds:  用户集合
  ///   - Parameter completion:    成功回调
  private func fetchTeamMemberUserInfos(_ remainUserIds: [[String]],
                                        _ memberUsers: [NEUserWithFriend],
                                        readyAccountIds: Set<String>,
                                        publish: @escaping (NETeamMemberLoadPhase, Set<String>, NSError?) -> Void,
                                        teamMembers: [V2NIMTeamMember],
                                        teamId: String,
                                        progress: ((NETeamMemberLoadProgress) -> Void)?,
                                        completion: @escaping ([NEUserWithFriend]) -> Void) {
    guard let members = remainUserIds.first else {
      if tid == teamId {
        haveLoadAllMembers = true
      }
      NEALog.infoLog(className() + " [Performance]", desc: #function + " onSuccess, timestamp: \(Date().timeIntervalSince1970)")
      publish(.finished, readyAccountIds.union(teamMembers.map(\.accountId)), nil)
      DispatchQueue.main.async {
        completion(memberUsers)
      }
      return
    }

    let nextChunks = Array(remainUserIds.dropFirst())
    var nextMemberUsers = memberUsers
    weak var weakSelf = self

    contactRepo.getUserListFromCloud(accountIds: members) { [weak self] users, v2Error in
      guard let self else {
        DispatchQueue.main.async {
          completion([])
        }
        return
      }
      if let err = v2Error {
        NEALog.errorLog(ModuleName + " " + NETeamUserManager.className(), desc: #function + "err:\(err.localizedDescription)")
        publish(.failed, readyAccountIds, err)
        DispatchQueue.main.async {
          if progress != nil {
            completion(memberUsers)
          }
        }
      } else {
        if let users = users {
          for user in users {
            if user.user?.accountId != nil {
              self.storeUserInfo(user, notify: false)
              nextMemberUsers.append(user)
            }
          }
        }
        var nextReadyIds = readyAccountIds
        nextReadyIds.formUnion(members)
        publish(.loading, nextReadyIds, nil)
        weakSelf?.fetchTeamMemberUserInfos(
          nextChunks,
          nextMemberUsers,
          readyAccountIds: nextReadyIds,
          publish: publish,
          teamMembers: teamMembers,
          teamId: teamId,
          progress: progress,
          completion: completion
        )
      }
    }
  }

  private func progressModels(for teamMembers: [V2NIMTeamMember],
                              readyAccountIds: Set<String>) -> [NETeamMemberInfoModel] {
    let friendCache = NEFriendUserCache.shared.friendCache ?? [:]
    let userInfoCache = withCacheLock { self.userInfoCache }
    var includedAccountIds = Set<String>()
    return teamMembers.compactMap { member in
      guard readyAccountIds.contains(member.accountId),
            includedAccountIds.insert(member.accountId).inserted else {
        return nil
      }
      let model = NETeamMemberInfoModel()
      model.teamMember = member
      model.nimUser = NEAIUserManager.shared.getNEUserById(member.accountId)
        ?? friendCache[member.accountId]
        ?? userInfoCache[member.accountId]
      return model
    }
  }

  private func orderedTeamMembers() -> [V2NIMTeamMember] {
    withCacheLock {
      var included = Set<String>()
      let ordered = teamMemberOrder.compactMap { accountId -> V2NIMTeamMember? in
        guard let member = teamMemberCache[accountId] else { return nil }
        included.insert(accountId)
        return member
      }
      let remaining = teamMemberCache.values
        .filter { !included.contains($0.accountId) }
        .sorted { $0.accountId < $1.accountId }
      return ordered + remaining
    }
  }

  @objc(updateTeamMemberInfo:)
  open func objc_updateTeamMemberInfo(_ teamMember: V2NIMTeamMember?) {
    updateTeamMemberInfo(teamMember)
  }

  @objc(updateTeamMemberInfo:notify:)
  open func objc_updateTeamMemberInfo(_ teamMember: V2NIMTeamMember?, notify: Bool) {
    updateTeamMemberInfo(teamMember, notify)
  }

  @objc(updateUserInfoWithUser:)
  open func objc_updateUserInfo(withUser user: V2NIMUser?) {
    updateUserInfo(user: user)
  }

  @objc(updateUserInfoWithFriend:)
  open func objc_updateUserInfo(withFriend userWithFriend: NEUserWithFriend?) {
    updateUserInfo(userWithFriend: userWithFriend)
  }

  @objc(getShowName:)
  open func objc_getShowName(_ accountId: String) -> String {
    getShowName(accountId)
  }

  @objc(getShowName:showAlias:)
  open func objc_getShowName(_ accountId: String, showAlias: Bool) -> String {
    getShowName(accountId, showAlias)
  }

  @objc(getTeamMembers:notify:completion:)
  open func objc_getTeamMembers(_ accountIds: [String],
                                notify: Bool,
                                completion: @escaping () -> Void) {
    getTeamMembers(accountIds, notify, completion)
  }

  @objc(getAllTeamMembers:queryType:completion:)
  open func objc_getAllTeamMembers(_ teamId: String,
                                   queryType: V2NIMTeamMemberRoleQueryType,
                                   completion: @escaping ([NEUserWithFriend]) -> Void) {
    getAllTeamMembers(teamId, queryType, completion)
  }

  @objc(getAllTeamMembers:queryType:progress:completion:)
  open func objc_getAllTeamMembers(_ teamId: String,
                                   queryType: V2NIMTeamMemberRoleQueryType,
                                   progress: ((NETeamMemberLoadProgress) -> Void)?,
                                   completion: @escaping ([NEUserWithFriend]) -> Void) {
    getAllTeamMembers(teamId, queryType, progress: progress, completion: completion)
  }
}

// MARK: - NEContactListener

extension NETeamUserManager: NEContactListener {
  /// 好友信息缓存更新（包含好友信息和用户信息）
  /// - Parameter changeType: 操作类型
  /// - Parameter contacts: 好友列表
  open func onContactChange(_ changeType: NEContactChangeType, _ contacts: [NEUserWithFriend]) {
    for contact in contacts {
      if let accid = contact.user?.accountId {
        // 好友被删除，则信息缓存移至 userInfoCache
        if changeType == .deleteFriend, withCacheLock({ teamMemberCache[accid] != nil }) {
          contact.friend = nil
          updateUserInfo(userWithFriend: contact)
          continue
        }

        if getUserInfo(accid) != nil ||
          (withCacheLock({ teamMemberCache[accid] != nil }) && !NEFriendUserCache.shared.isFriend(accid)) {
          updateUserInfo(user: contact.user)
        } else if withCacheLock({ teamMemberCache[accid] != nil }),
                  NEFriendUserCache.shared.isFriend(accid) {
          multiDelegate |> { delegate in
            delegate.onTeamMemberUpdate?(accid)
          }
        }
      }
    }
  }
}

// MARK: - NETeamListener

extension NETeamUserManager: NETeamListener {
  /// 群组信息更新回调
  /// - Parameter team: 群组对象
  open func onTeamInfoUpdated(_ team: V2NIMTeam) {
    if team.teamId == tid {
      updateTeamInfo(team)
    }
  }

  /// 群组成员加入回调
  /// - Parameter teamMembers: 群成员
  open func onTeamMemberJoined(_ teamMembers: [V2NIMTeamMember]) {
    guard let tid else { return }
    var notFriendMembers = [String]()
    var readyAccountIds = Set<String>()
    let currentMembers = teamMembers.filter { $0.teamId == tid }
    for member in currentMembers {
      updateTeamMemberInfo(member)
      if NEFriendUserCache.shared.isFriend(member.accountId)
        || getUserInfo(member.accountId) != nil
        || NEAIUserManager.shared.isAIUser(member.accountId) {
        readyAccountIds.insert(member.accountId)
      } else {
        notFriendMembers.append(member.accountId)
      }
    }

    splitMembers(
      notFriendMembers,
      teamMembers: currentMembers,
      readyAccountIds: readyAccountIds,
      progress: nil,
      teamId: tid
    ) { [weak self] userFirends in
      for userFirend in userFirends {
        self?.storeUserInfo(userFirend, notify: true)
      }
    }
  }

  /// 群组成员信息变更回调
  /// - Parameter teamMembers: 群成员
  open func onTeamMemberInfoUpdated(_ teamMembers: [V2NIMTeamMember]) {
    for member in teamMembers {
      if member.teamId == tid {
        updateTeamMemberInfo(member)
      }
    }
  }

  /// 群组成员退出回调
  /// - Parameter teamMembers: 群成员列表
  open func onTeamMemberLeft(_ teamMembers: [V2NIMTeamMember]) {
    for member in teamMembers {
      if member.teamId == tid {
        removeTeamMemberInfo(member.accountId)
      }
    }
  }

  /// 群组成员被踢回调
  /// - Parameter operatorAccountId: 操作者用户id
  /// - Parameter teamMembers: 群成员列表
  open func onTeamMemberKicked(_ operatorAccountId: String, teamMembers: [V2NIMTeamMember]) {
    for member in teamMembers {
      if member.teamId == tid {
        removeTeamMemberInfo(member.accountId)
      }
    }
  }
}
