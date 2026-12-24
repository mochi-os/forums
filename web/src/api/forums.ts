// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { createAppClient, STALL, type TransferProgress } from '@mochi/web'
import endpoints from '@/api/endpoints'
import type {
  CreateCommentRequest,
  CreateCommentResponse,
  DeleteCommentRequest,
  DeleteCommentResponse,
  EditCommentRequest,
  EditCommentResponse,
  VoteCommentRequest,
  VoteCommentResponse,
} from '@/api/types/comments'
import type {
  CommunitiesAddResponse,
  CommunitiesImportResponse,
  CommunityFound,
  CommunityJoined,
  ConnectedAccount,
  CreateForumRequest,
  CreateForumResponse,
  InfoClassResponse,
  InfoEntityResponse,
  ListForumsResponse,
  RecommendationsResponse,
  SearchForumsParams,
  SearchForumsResponse,
  SubscribeForumResponse,
  UnsubscribeForumResponse,
  ViewForumParams,
  ViewForumResponse,
  GetAccessParams,
  GetAccessResponse,
  SetAccessRequest,
  SetAccessResponse,
  RevokeAccessRequest,
  RevokeAccessResponse,
  ListMembersResponse,
  RemoveMemberResponse,
  ProbeForumRequest,
  ProbeForumResponse,
  NotificationKind,
  NotificationSettingsResponse,
} from '@/api/types/forums'
import type {
  GetModerationSettingsParams,
  GetModerationSettingsResponse,
  SaveModerationSettingsRequest,
  SaveModerationSettingsResponse,
  GetModerationQueueParams,
  GetModerationQueueResponse,
  GetModerationLogParams,
  GetModerationLogResponse,
  GetReportsParams,
  GetReportsResponse,
  ResolveReportRequest,
  ResolveReportResponse,
  GetRestrictionsParams,
  GetRestrictionsResponse,
  RestrictUserRequest,
  RestrictUserResponse,
  UnrestrictUserRequest,
  UnrestrictUserResponse,
  RemovePostRequest,
  RemovePostResponse,
  RestorePostRequest,
  RestorePostResponse,
  ApprovePostRequest,
  ApprovePostResponse,
  LockPostRequest,
  LockPostResponse,
  UnlockPostRequest,
  UnlockPostResponse,
  PinPostRequest,
  PinPostResponse,
  UnpinPostRequest,
  UnpinPostResponse,
  ReportPostRequest,
  ReportPostResponse,
  RemoveCommentRequest,
  RemoveCommentResponse,
  RestoreCommentRequest,
  RestoreCommentResponse,
  ApproveCommentRequest,
  ApproveCommentResponse,
  ReportCommentRequest,
  ReportCommentResponse,
} from '@/api/types/moderation'
import type {
  CreatePostRequest,
  CreatePostResponse,
  DeletePostRequest,
  DeletePostResponse,
  EditPostRequest,
  EditPostResponse,
  ViewPostParams,
  ViewPostResponse,
  VotePostRequest,
  VotePostResponse,
  FollowPostResponse,
} from '@/api/types/posts'

const client = createAppClient({ appName: 'forums' })

const omitUndefined = (
  params?: Record<string, string | number | boolean | undefined>
): Record<string, string> => {
  if (!params) return {}
  return Object.fromEntries(
    Object.entries(params)
      .filter(([, value]) => value !== undefined)
      .map(([key, value]) => [key, String(value)])
  )
}

export interface PublishState {
  published: boolean
  // Whether the server hosts accounts on the fediverse, which a community
  // needs; a published one is shown, to be withdrawn, even when it does not.
  offered?: boolean
  // The community's permanent id on the fediverse, and its address as people
  // write it (@name@domain).
  address: string
  identifier: string
  domains: string[]
  handles: Array<{ name: string; domain: string }>
}

// A call whose address is built from an id is async, so an id the endpoint
// table refuses rejects the call as a failed request would, rather than
// throwing out of an effect or an event handler.
const forumsApi = {
  // Forums
  listForums: (sort?: string) =>
    client.get<ListForumsResponse>(endpoints.forums.list, {
      params: sort ? { sort } : undefined,
    }),

  getForumInfo: async (forumId: string) =>
    client.get<InfoEntityResponse>(endpoints.forums.forumInfo(forumId)),

  getForumsInfo: () => client.get<InfoClassResponse>(endpoints.forums.info),

  viewForum: async (params: ViewForumParams) =>
    client.get<ViewForumResponse>(endpoints.forums.posts(params.forum), {
      params: omitUndefined({
        limit: params.limit,
        before: params.before,
        cursor: params.cursor,
        server: params.server,
        sort: params.sort,
        tag: params.tag,
      }),
    }),

  createForum: (payload: CreateForumRequest) =>
    client.post<CreateForumResponse>(endpoints.forums.create, payload),

  searchForums: (params: SearchForumsParams) =>
    client.get<SearchForumsResponse>(endpoints.forums.search, {
      params: { search: params.search },
    }),

  getRecommendations: () =>
    client.get<RecommendationsResponse>(endpoints.forums.recommendations),

  // Communities on other networks, through a linked Lemmy account
  listAccounts: (capability: string) =>
    client.get<ConnectedAccount[]>(endpoints.forums.accounts, {
      params: { capability },
    }),

  // These three wait on the account's server: reading its pages, importing
  // its settings within a budget, following and reading a community. No limit
  // of the client's own, since the server always answers, and a limit shorter
  // than its work reported a failure for a step that went on to finish.
  addCommunities: (account: string) =>
    client.post<CommunitiesAddResponse, { account: string }>(
      endpoints.forums.communitiesAdd,
      { account },
      { timeout: 0 }
    ),

  importCommunities: (account: string) =>
    client.post<CommunitiesImportResponse, { account: string }>(
      endpoints.forums.communitiesImport,
      { account },
      { timeout: 0 }
    ),

  // The networks the server hosts accounts on
  getNetworks: () =>
    client.get<{ data: { networks: string[] } }>(endpoints.forums.networks),

  // A community on another server, by !name@host or its address, as Find
  // shows it before it is joined
  lookupCommunity: (address: string) =>
    client.get<{ data: CommunityFound }>(endpoints.forums.communitiesLookup, {
      params: { address },
    }),

  // A community on another server joined as one of the user's hosted
  // fediverse accounts, by !name@host or its address
  joinCommunity: (address: string, account: string) =>
    client.post<
      { data: CommunityJoined },
      { address: string; account: string }
    >(endpoints.forums.communitiesJoin, { address, account }, { timeout: 0 }),

  // Block a person by their address, a community by its address or a server
  // by its domain
  addBlock: (target: string) =>
    client.post<{ data: Record<string, never> }, { target: string }>(
      endpoints.forums.blocksAdd,
      { target }
    ),

  setSensitive: async (forumId: string, sensitive: boolean) =>
    client.post<{ data: { sensitive: number } }, { sensitive: string }>(
      endpoints.forums.sensitiveSet(forumId),
      { sensitive: sensitive ? '1' : '0' }
    ),

  probeForum: (params: ProbeForumRequest) =>
    client.post<ProbeForumResponse>(endpoints.forums.probe, {
      url: params.url,
    }),

  subscribeForum: async (forumId: string, server?: string, peer?: string) =>
    client.post<SubscribeForumResponse>(endpoints.forums.subscribe(forumId), {
      forum: forumId,
      server,
      peer,
    }),

  // Produce a mochi://<peer>/<forum> share link for a forum the caller owns.
  shareForum: async (forumId: string) =>
    client.post<{ data: { link: string; peer: string; forum: string } }>(
      endpoints.forums.share(forumId),
      {}
    ),

  unsubscribeForum: async (forumId: string) =>
    client.post<UnsubscribeForumResponse>(
      endpoints.forums.unsubscribe(forumId),
      {}
    ),

  // Posts
  createPost: (
    payload: CreatePostRequest,
    onProgress?: (event: TransferProgress) => void
  ) => {
    const formData = new FormData()
    formData.append('forum', payload.forum)
    formData.append('title', payload.title)
    formData.append('body', payload.body)
    if (payload.url) formData.append('url', payload.url)
    if (payload.sensitive) formData.append('sensitive', '1')
    if (payload.language) formData.append('language', payload.language)
    if (payload.attachments) {
      payload.attachments.forEach((file) => formData.append('files', file))
      // Per-file captions, aligned with the attachments' order
      if (payload.captions?.some((caption) => caption)) {
        formData.append('captions', JSON.stringify(payload.captions))
      }
    }
    if (payload.id) formData.append('id', payload.id)
    // Safe to send again under its id, so its answer is waited for no longer
    // than a connection gone silent deserves.
    return client.post<CreatePostResponse>(
      endpoints.forums.postCreate,
      formData,
      {
        timeout: 0,
        idle: STALL,
        answer: payload.id ? STALL : undefined,
        onUploadProgress: onProgress,
      }
    )
  },

  viewPost: async (params: ViewPostParams) =>
    client.get<ViewPostResponse>(
      endpoints.forums.post.view(params.forum, params.post),
      {
        params: omitUndefined({
          server: params.server,
          listed: params.listed,
        }),
      }
    ),

  votePost: async (payload: VotePostRequest) =>
    client.post<VotePostResponse>(
      endpoints.forums.post.vote(payload.forum, payload.post, payload.vote),
      {}
    ),

  editPost: async (
    payload: EditPostRequest,
    onProgress?: (event: TransferProgress) => void
  ) => {
    const formData = new FormData()
    formData.append('title', payload.title)
    formData.append('body', payload.body)
    if (payload.url !== undefined) formData.append('url', payload.url)
    if (payload.sensitive !== undefined)
      formData.append('sensitive', payload.sensitive ? '1' : '0')
    if (payload.language !== undefined)
      formData.append('language', payload.language)
    if (payload.order) formData.append('order', JSON.stringify(payload.order))
    if (payload.attachments) {
      payload.attachments.forEach((file) => formData.append('files', file))
    }
    // Caption edits, keyed by attachment id or "new:N" placeholder
    if (payload.captions && Object.keys(payload.captions).length > 0) {
      formData.append('captions', JSON.stringify(payload.captions))
    }
    // An edit that adds no files sets the post as it says, so sending it
    // again does nothing twice: its answer is waited for no longer than a
    // connection gone silent deserves. One that adds files would add them
    // again.
    return client.post<EditPostResponse>(
      endpoints.forums.post.edit(payload.forum, payload.post),
      formData,
      {
        timeout: 0,
        idle: STALL,
        answer: payload.attachments?.length ? undefined : STALL,
        onUploadProgress: onProgress,
      }
    )
  },

  deletePost: async (payload: DeletePostRequest) =>
    client.post<DeletePostResponse>(
      endpoints.forums.post.delete(payload.forum, payload.post),
      {}
    ),

  // Comments
  createComment: async (
    payload: CreateCommentRequest & { files?: File[]; mentions?: string[] },
    onProgress?: (event: TransferProgress) => void
  ) => {
    const formData = new FormData()
    formData.append('forum', payload.forum)
    formData.append('post', payload.post)
    formData.append('body', payload.body)
    if (payload.parent) formData.append('parent', payload.parent)
    if (payload.attachment) formData.append('attachment', payload.attachment)
    // The people picked in the composer, by id: the server tells them, not
    // whoever shares their name. An empty list is sent too: it names no one.
    if (payload.mentions)
      formData.append('mentions', JSON.stringify(payload.mentions))
    if (payload.files) {
      for (const file of payload.files) {
        formData.append('files', file)
      }
    }
    if (payload.id) formData.append('id', payload.id)
    return client.post<CreateCommentResponse>(
      endpoints.forums.comment.create(payload.forum, payload.post),
      formData,
      {
        headers: { 'Content-Type': undefined },
        timeout: 0,
        idle: STALL,
        // Safe to send again under its id (see createPost).
        answer: payload.id ? STALL : undefined,
        onUploadProgress: onProgress,
      }
    )
  },

  voteComment: async (payload: VoteCommentRequest) =>
    client.post<VoteCommentResponse>(
      endpoints.forums.comment.vote(
        payload.forum,
        payload.post,
        payload.comment,
        payload.vote
      ),
      {}
    ),

  // Body only: action_comment_edit forwards {id, body} to the forum owner and
  // ignores anything else, so an order or file part would be silently dropped.
  editComment: async (
    payload: EditCommentRequest & { mentions?: string[] }
  ) => {
    const formData = new FormData()
    formData.append('body', payload.body)
    // Sent only when the edit names its people: they replace those stored.
    if (payload.mentions)
      formData.append('mentions', JSON.stringify(payload.mentions))
    return client.post<EditCommentResponse>(
      endpoints.forums.comment.edit(
        payload.forum,
        payload.post,
        payload.comment
      ),
      formData,
      { timeout: 0 }
    )
  },

  deleteComment: async (payload: DeleteCommentRequest) =>
    client.post<DeleteCommentResponse>(
      endpoints.forums.comment.delete(
        payload.forum,
        payload.post,
        payload.comment
      ),
      {}
    ),

  // Access Control
  getAccess: async (params: GetAccessParams) =>
    client.get<GetAccessResponse>(endpoints.forums.access(params.forum)),

  setAccess: async (payload: SetAccessRequest) =>
    client.post<SetAccessResponse>(endpoints.forums.accessSet(payload.forum), {
      target: payload.user,
      level: payload.level,
    }),

  revokeAccess: async (payload: RevokeAccessRequest) =>
    client.post<RevokeAccessResponse>(
      endpoints.forums.accessRevoke(payload.forum),
      { target: payload.user }
    ),

  // Members
  listMembers: async (forumId: string) =>
    client.get<ListMembersResponse>(endpoints.forums.members(forumId)),

  removeMember: async (forumId: string, member: string) =>
    client.post<RemoveMemberResponse>(endpoints.forums.membersSave(forumId), {
      remove: member,
    }),

  // Management. token is the step-up's proof, which deleting a forum published
  // as a community asks for.
  deleteForum: async (forumId: string, token?: string) =>
    client.post<{ data: Record<string, never> }>(
      endpoints.forums.delete(forumId),
      token ? { token } : {}
    ),

  renameForum: async (forumId: string, name: string) =>
    client.post<{ data: { success: boolean } }>(
      endpoints.forums.rename(forumId),
      { forum: forumId, name }
    ),

  // The forum as a community on the fediverse (phase 20): whether it is
  // published and at what address, with the domains a name may be taken on.
  getPublish: async (forumId: string) =>
    client.get<{ data: PublishState }>(endpoints.forums.publish(forumId)),

  setPublish: async (forumId: string, name: string, domain: string) =>
    client.post<{ data: PublishState }>(endpoints.forums.publishSet(forumId), {
      forum: forumId,
      name,
      domain,
    }),

  // token is the step-up's proof: the community goes with what it published
  // and its followers.
  clearPublish: async (forumId: string, token: string) =>
    client.post<{ data: PublishState }>(
      endpoints.forums.publishClear(forumId),
      { forum: forumId, token }
    ),

  getBanner: async (forumId: string) =>
    client.get<{ data: { banner: string } }>(
      endpoints.forums.bannerGet(forumId)
    ),

  setBanner: async (forumId: string, banner: string) =>
    client.post<{ data: { success: boolean } }>(
      endpoints.forums.bannerSet(forumId),
      { forum: forumId, banner }
    ),

  // Search
  searchUsers: async (query: string) => {
    const formData = new URLSearchParams()
    formData.append('search', query)
    return client.post<{
      data: { results: Array<{ id: string; name: string }> }
    }>(endpoints.users.search, formData, {
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    })
  },

  searchMembers: async (
    forumId: string,
    query: string
  ): Promise<Array<{ id: string; name: string }>> => {
    const formData = new URLSearchParams()
    formData.append('q', query)
    const result = await client.post<{
      data: { members: Array<{ id: string; name: string }> }
    }>(endpoints.forums.membersSearch(forumId), formData, {
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    })
    return result.data?.members ?? []
  },

  // The body as the server answers it ({data: {groups}}): client.get returns
  // the body unchanged, so wrapping it again hid the list one level down.
  listGroups: () =>
    client.get<{
      data: {
        groups: Array<{ id: string; name: string; description?: string }>
      }
    }>(endpoints.groups.list),

  // Moderation
  getModerationSettings: async (params: GetModerationSettingsParams) =>
    client.get<GetModerationSettingsResponse>(
      endpoints.forums.moderation.settings(params.forum)
    ),

  saveModerationSettings: async (payload: SaveModerationSettingsRequest) => {
    const { forum, ...settings } = payload
    const formData = new URLSearchParams()
    Object.entries(settings).forEach(([key, value]) => {
      formData.append(key, String(value))
    })
    return client.post<SaveModerationSettingsResponse>(
      endpoints.forums.moderation.settingsSave(forum),
      formData,
      {
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      }
    )
  },

  getModerationQueue: async (params: GetModerationQueueParams) =>
    client.get<GetModerationQueueResponse>(
      endpoints.forums.moderation.queue(params.forum)
    ),

  getModerationLog: async (params: GetModerationLogParams) =>
    client.get<GetModerationLogResponse>(
      endpoints.forums.moderation.log(params.forum),
      {
        params: omitUndefined({
          limit: params.limit,
          before: params.before,
        }),
      }
    ),

  getReports: async (params: GetReportsParams) =>
    client.get<GetReportsResponse>(
      endpoints.forums.moderation.reports(params.forum),
      {
        params: omitUndefined({ status: params.status }),
      }
    ),

  resolveReport: async (payload: ResolveReportRequest) =>
    client.post<ResolveReportResponse>(
      endpoints.forums.moderation.resolveReport(payload.forum, payload.report),
      { action: payload.action }
    ),

  getRestrictions: async (params: GetRestrictionsParams) =>
    client.get<GetRestrictionsResponse>(
      endpoints.forums.restrictions(params.forum)
    ),

  restrictUser: async (payload: RestrictUserRequest) => {
    const { forum, ...data } = payload
    return client.post<RestrictUserResponse>(
      endpoints.forums.restrict(forum),
      data
    )
  },

  unrestrictUser: async (payload: UnrestrictUserRequest) =>
    client.post<UnrestrictUserResponse>(
      endpoints.forums.unrestrict(payload.forum),
      { user: payload.user }
    ),

  removePost: async (payload: RemovePostRequest) =>
    client.post<RemovePostResponse>(
      endpoints.forums.postModeration.remove(payload.forum, payload.post),
      { reason: payload.reason }
    ),

  restorePost: async (payload: RestorePostRequest) =>
    client.post<RestorePostResponse>(
      endpoints.forums.postModeration.restore(payload.forum, payload.post),
      {}
    ),

  approvePost: async (payload: ApprovePostRequest) =>
    client.post<ApprovePostResponse>(
      endpoints.forums.postModeration.approve(payload.forum, payload.post),
      {}
    ),

  lockPost: async (payload: LockPostRequest) =>
    client.post<LockPostResponse>(
      endpoints.forums.postModeration.lock(payload.forum, payload.post),
      {}
    ),

  unlockPost: async (payload: UnlockPostRequest) =>
    client.post<UnlockPostResponse>(
      endpoints.forums.postModeration.unlock(payload.forum, payload.post),
      {}
    ),

  followPost: async (forumId: string, postId: string, following: boolean) =>
    client.post<FollowPostResponse>(
      following
        ? endpoints.forums.postModeration.follow(forumId, postId)
        : endpoints.forums.postModeration.unfollow(forumId, postId)
    ),

  pinPost: async (payload: PinPostRequest) =>
    client.post<PinPostResponse>(
      endpoints.forums.postModeration.pin(payload.forum, payload.post),
      {}
    ),

  unpinPost: async (payload: UnpinPostRequest) =>
    client.post<UnpinPostResponse>(
      endpoints.forums.postModeration.unpin(payload.forum, payload.post),
      {}
    ),

  reportPost: async (payload: ReportPostRequest) =>
    client.post<ReportPostResponse>(
      endpoints.forums.postModeration.report(payload.forum, payload.post),
      { reason: payload.reason, details: payload.details }
    ),

  removeComment: async (payload: RemoveCommentRequest) =>
    client.post<RemoveCommentResponse>(
      endpoints.forums.commentModeration.remove(
        payload.forum,
        payload.post,
        payload.comment
      ),
      { reason: payload.reason }
    ),

  restoreComment: async (payload: RestoreCommentRequest) =>
    client.post<RestoreCommentResponse>(
      endpoints.forums.commentModeration.restore(
        payload.forum,
        payload.post,
        payload.comment
      ),
      {}
    ),

  approveComment: async (payload: ApproveCommentRequest) =>
    client.post<ApproveCommentResponse>(
      endpoints.forums.commentModeration.approve(
        payload.forum,
        payload.post,
        payload.comment
      ),
      {}
    ),

  reportComment: async (payload: ReportCommentRequest) =>
    client.post<ReportCommentResponse>(
      endpoints.forums.commentModeration.report(
        payload.forum,
        payload.post,
        payload.comment
      ),
      { reason: payload.reason, details: payload.details }
    ),

  getRssToken: (entity: string, mode: 'posts' | 'all') =>
    client.post<{ data: { token: string } }>(endpoints.forums.rssToken, {
      entity,
      mode,
    }),
  revokeRssToken: (entity: string) =>
    client.post<{ data: { ok: boolean } }>(endpoints.forums.rssTokenRevoke, {
      entity,
    }),

  // Tags
  addPostTag: async (forumId: string, postId: string, label: string) => {
    const res = await client.post<{
      data: { id: string; label: string; qid?: string }
    }>(endpoints.forums.postTagsAdd(forumId, postId), { label })
    return res.data
  },

  setAiSettings: async (forumId: string, mode: string, account: string) => {
    const formData = new URLSearchParams()
    formData.append('mode', mode)
    formData.append('account', account)
    return client.post(
      endpoints.forums.aiSettings(forumId),
      formData.toString(),
      {
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      }
    )
  },

  // The owner's AI settings: the custom prompts and their defaults, and the
  // forum's mode and account, which the forum row leaves out (absent from a
  // server that does not send them).
  getAiPrompts: async (
    forumId: string
  ): Promise<{
    prompts: Record<string, string>
    defaults: Record<string, string>
    mode?: string
    account?: string
  }> => {
    const res = await client.get<{
      data: {
        prompts: Record<string, string>
        defaults: Record<string, string>
        mode?: string
        account?: string
      }
    }>(endpoints.forums.aiPromptsGet(forumId))
    return res.data
  },

  setAiPrompt: async (forumId: string, type: string, prompt: string) => {
    const formData = new URLSearchParams()
    formData.append('type', type)
    formData.append('prompt', prompt)
    return client.post(
      endpoints.forums.aiPromptsSet(forumId),
      formData.toString(),
      {
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      }
    )
  },

  // Interest/scoring
  adjustTagInterest: async (
    forumId: string,
    qid: string,
    direction: 'up' | 'down' | 'remove'
  ) => client.post(endpoints.forums.tagInterest(forumId), { qid, direction }),

  clearNotifications: async (forumId: string) =>
    client.post(endpoints.forums.notificationsClear(forumId)),

  getNotifications: async (forumId: string) =>
    client.get<NotificationSettingsResponse>(
      endpoints.forums.notifications(forumId)
    ),

  setNotification: async (
    forumId: string,
    kind: NotificationKind,
    enabled: boolean
  ) =>
    client.post<NotificationSettingsResponse>(
      endpoints.forums.notificationsSet(forumId),
      { kind, enabled: enabled ? 'true' : 'false' }
    ),

  setDefaultSort: (sort: string) => {
    const formData = new URLSearchParams()
    formData.append('sort', sort)
    return client.post(endpoints.forums.sortSet, formData.toString(), {
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    })
  },

  setForumSort: async (forumId: string, sort: string) => {
    const formData = new URLSearchParams()
    formData.append('sort', sort)
    return client.post(
      endpoints.forums.forumSortSet(forumId),
      formData.toString(),
      {
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      }
    )
  },
}

export default forumsApi
