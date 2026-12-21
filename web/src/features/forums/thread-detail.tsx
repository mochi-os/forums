// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useCallback, useMemo, useRef, useState, useEffect } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { useNavigate, useParams, useRouter } from '@tanstack/react-router'
import { useLingui } from '@lingui/react/macro'
import {
  Main,
  usePageTitle,
  toast,
  getErrorMessage,
  Card,
  CardContent,
  PageHeader,
  GeneralError,
  CommentBox,
  useAuthStore,
  useListAutoAnimate,
  findCommentTextInTree,
  countCommentTree,
  useDiscardGuard,
  absoluteRouteUrl,
  CommentThreadBack,
  CommentThreadProvider,
  findCommentInTree,
} from '@mochi/web'
import forumsApi from '@/api/forums'
import { communityHandle } from '@/lib/community'
import {
  useForumWebsocket,
  type ForumGoneReason,
} from '@/hooks/use-forum-websocket'
import {
  forumsKeys,
  usePostDetail,
  useVotePost,
  useVoteComment,
  useCreateComment,
  useEditPost,
  useDeletePost,
  useEditComment,
  useDeleteComment,
  useRemovePost,
  useRestorePost,
  useLockPost,
  useUnlockPost,
  useFollowPost,
  usePinPost,
  useUnpinPost,
  useRemoveComment,
  useRestoreComment,
  useApproveComment,
  useReportPost,
  useReportComment,
} from '@/hooks/use-forums-queries'
import { authorAssets } from '@/features/forums/author-assets'
import { forumPostEditOriginalFromPost } from '@/features/forums/edit-compare'
import { CommunityDestination } from './components/community-destination'
import { EditPostDialog } from './components/edit-post-dialog'
import { ForumBanner } from './components/forum-banner'
import { ForumGone } from './components/forum-gone'
import { ReportDialog } from './components/report-dialog'
import { AttachmentComments } from './components/thread/attachment-comments'
import { EmptyThreadState } from './components/thread/empty-thread-state'
import { ThreadComment } from './components/thread/thread-comment'
import { ThreadContent } from './components/thread/thread-content'
import { ThreadDetailSkeleton } from './components/thread/thread-detail-skeleton'

interface ThreadDetailProps {
  server?: string
  forumOverride?: string
  fromAllForums?: boolean
  /** A comment the thread is opened on, alone with its replies. */
  focusedComment?: string
}

export function ThreadDetail({
  server,
  forumOverride,
  fromAllForums = false,
  focusedComment,
}: ThreadDetailProps) {
  const { t } = useLingui()
  const navigate = useNavigate()
  const navigateThread = useNavigate({ from: '/$forum/$post' })
  const router = useRouter()
  const isLoggedIn = useAuthStore((state) => state.isAuthenticated)
  const { forum: urlForum = '', post: postId = '' } = useParams({
    strict: false,
  }) as {
    forum?: string
    post?: string
  }
  // Use forumOverride if provided (from domain context), otherwise use URL param
  const forum = forumOverride || urlForum
  const [commentBody, setCommentBody] = useState('')
  const [editPostDialogOpen, setEditPostDialogOpen] = useState(false)
  const [showReplyForm, setShowReplyForm] = useState(false)
  // The comment box owns its files and reports their count; the discard guard
  // reads it. The create-comment mutation is shared with every reply form in
  // the thread, so its isPending cannot stand in for "this form is sending".
  const [commentFileCount, setCommentFileCount] = useState(0)
  const [isSendingComment, setIsSendingComment] = useState(false)
  useEffect(() => {
    if (!showReplyForm) {
      setCommentFileCount(0)
      if (commentBody) setCommentBody('')
    }
    // Only the open/closed flip matters here; the values are read fresh.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [showReplyForm])
  const [replyingToComment, setReplyingToComment] = useState<string | null>(
    null
  )
  const [commentReplyBody, setCommentReplyBody] = useState('')
  const [replyFileCount, setReplyFileCount] = useState(0)
  const pendingReplyTarget = useRef<string | null>(null)

  const startReply = useCallback((commentId: string) => {
    setReplyingToComment(commentId)
    setReplyFileCount(0)
    const selected = window.getSelection()?.toString().trim()
    if (selected) {
      const quoted =
        selected
          .split('\n')
          .map((line: string) => `> ${line}`)
          .join('\n') + '\n\n'
      setCommentReplyBody(quoted)
    } else {
      setCommentReplyBody('')
    }
  }, [])

  const cancelReply = useCallback(() => {
    setReplyingToComment(null)
    setCommentReplyBody('')
    setReplyFileCount(0)
  }, [])

  const [reportPostDialogOpen, setReportPostDialogOpen] = useState(false)
  const [reportingCommentId, setReportingCommentId] = useState<string | null>(
    null
  )

  // Queries
  const {
    data: postData,
    isLoading,
    error: postError,
    refetch: refetchPost,
  } = usePostDetail(forum, postId, server)

  // One avatar address per author across the post and its whole comment
  // tree, shared by the inline thread and the lightbox's comments panel.
  const avatars = useMemo(() => {
    const data = postData?.data
    return data ? authorAssets([data.post], data.comments ?? []) : undefined
  }, [postData])

  // The gallery fills this with "open the lightbox on this attachment,
  // comments showing"; an anchored comment's image chip calls it.
  const lightboxOpener = useRef<((attachmentId: string) => void) | null>(null)
  // The comments are shown once the thread is held, after the hook must run.
  const [commentsListRef] = useListAutoAnimate<HTMLDivElement>({
    disabled: isLoading,
    count: postData?.data?.comments?.length ?? 0,
  })

  usePageTitle(postData?.data?.post?.title ?? t`Thread`)

  // Set when the owner removes this user from the forum, or deletes it, while
  // the page is open.
  const [gone, setGone] = useState<ForumGoneReason | null>(null)

  // Real-time updates via WebSocket
  useForumWebsocket(
    postData?.data?.forum?.fingerprint,
    postData?.data?.member?.id,
    undefined,
    undefined,
    setGone
  )

  const forumTitle = postData?.data?.forum?.name || t`Forum`
  const goBackToForumContext = () => {
    if (fromAllForums || !forum) {
      return navigate({ to: '/' })
    }
    return navigate({ to: '/$forum', params: { forum } })
  }

  // Mutations
  const votePostMutation = useVotePost(forum, postId)
  const voteCommentMutation = useVoteComment(forum, postId)
  const createCommentMutation = useCreateComment(forum, postId)
  // A draft thrown away takes its sends' ids with it: the comment box as it
  // closes, a reply as its box closes or another comment's opens.
  const { forget: forgetComment } = createCommentMutation
  useEffect(() => {
    if (!showReplyForm) forgetComment({})
  }, [showReplyForm, forgetComment])
  const replyDraft = useRef<string | null>(null)
  useEffect(() => {
    const previous = replyDraft.current
    if (previous && previous !== replyingToComment)
      forgetComment({ parent: previous })
    replyDraft.current = replyingToComment
  }, [replyingToComment, forgetComment])
  const editPostMutation = useEditPost(forum, postId)
  const deletePostMutation = useDeletePost(forum, () => {
    // Navigate back to previous forum context after deletion.
    void goBackToForumContext()
  })
  const editCommentMutation = useEditComment(forum, postId)
  const deleteCommentMutation = useDeleteComment(forum, postId)
  // Post moderation mutations
  const removePostMutation = useRemovePost(forum, postId)
  const restorePostMutation = useRestorePost(forum, postId)
  const lockPostMutation = useLockPost(forum, postId)
  const unlockPostMutation = useUnlockPost(forum, postId)
  const pinPostMutation = usePinPost(forum, postId)
  const followPostMutation = useFollowPost(forum, postId)
  const unpinPostMutation = useUnpinPost(forum, postId)
  // Comment moderation mutations
  const removeCommentMutation = useRemoveComment(forum, postId)
  const restoreCommentMutation = useRestoreComment(forum, postId)
  const approveCommentMutation = useApproveComment(forum, postId)
  // Report mutations
  const reportPostMutation = useReportPost(forum, postId)
  const reportCommentMutation = useReportComment(forum, postId)

  const { requestClose: requestCloseReplyForm, discardDialog } =
    useDiscardGuard({
      hasText: commentBody.trim().length > 0,
      hasFiles: commentFileCount > 0,
      onDiscard: () => setShowReplyForm(false),
      locked: isSendingComment,
    })

  // Opening another comment's reply box throws the current draft away, so it
  // asks first, exactly like closing the box does. The guard lives here rather
  // than in the comment because the comment being replied to is not the one
  // whose Reply button was clicked.
  const { requestClose: requestReplySwitch, discardDialog: replySwitchDialog } =
    useDiscardGuard({
      hasText: commentReplyBody.trim().length > 0,
      hasFiles: replyFileCount > 0,
      onDiscard: () => {
        const next = pendingReplyTarget.current
        pendingReplyTarget.current = null
        if (next) startReply(next)
        else cancelReply()
      },
    })

  const handleStartReply = useCallback(
    (commentId: string) => {
      if (replyingToComment && replyingToComment !== commentId) {
        pendingReplyTarget.current = commentId
        requestReplySwitch()
        return
      }
      startReply(commentId)
    },
    [replyingToComment, requestReplySwitch, startReply]
  )

  // A tag added is written into the post query, the one place the thread's
  // tags come from, so the tags the websocket brings later (the AI tagger's,
  // another moderator's, a removal) are shown too.
  const queryClient = useQueryClient()
  const handleTagAdded = useCallback(
    async (label: string) => {
      try {
        await forumsApi.addPostTag(forum, postId, label)
        await queryClient.invalidateQueries({
          queryKey: forumsKeys.post(forum, postId),
        })
      } catch (error) {
        toast.error(getErrorMessage(error, t`Failed to add tag`))
        throw error
      }
    },
    [forum, postId, queryClient, t]
  )

  const handleInterestUp = useCallback(
    async (qid: string) => {
      try {
        await forumsApi.adjustTagInterest(forum, qid, 'up')
        toast.success(t`Interest boosted`)
      } catch (error) {
        toast.error(getErrorMessage(error, t`Failed to adjust interest`))
      }
    },
    [forum, t]
  )

  const handleInterestDown = useCallback(
    async (qid: string) => {
      try {
        await forumsApi.adjustTagInterest(forum, qid, 'down')
        toast.success(t`Interest reduced`)
      } catch (error) {
        toast.error(getErrorMessage(error, t`Failed to adjust interest`))
      }
    },
    [forum, t]
  )

  const handleInterestRemove = useCallback(
    async (qid: string) => {
      try {
        await forumsApi.adjustTagInterest(forum, qid, 'remove')
        toast.success(t`Interest removed`)
      } catch (error) {
        toast.error(getErrorMessage(error, t`Failed to remove interest`))
      }
    },
    [forum, t]
  )

  // Rejects on failure so the box keeps its draft and attachments for Retry.
  // mentions: the people picked in the box, by id.
  const handleCommentSubmit = async (
    body: string,
    files: File[] | undefined,
    mentions: string[]
  ) => {
    setIsSendingComment(true)
    try {
      await createCommentMutation.mutateAsync({ body, files, mentions })
      setCommentBody('')
      setShowReplyForm(false)
    } finally {
      setIsSendingComment(false)
    }
  }

  const handleCommentReplySubmit = async (
    parentId: string,
    files: File[] | undefined,
    mentions: string[]
  ) => {
    if (!commentReplyBody.trim()) {
      toast.error(t`Please enter a reply`)
      return
    }
    // mutateAsync so the thread can keep the failed reply staged for a retry;
    // the mutation's own onError has already reported it.
    await createCommentMutation.mutateAsync({
      body: commentReplyBody,
      parent: parentId,
      files,
      mentions,
    })
    setCommentReplyBody('')
    setReplyingToComment(null)
  }

  const handleBack = () => {
    void goBackToForumContext()
  }

  if (gone) return <ForumGone reason={gone} />

  if (isLoading) {
    return (
      <>
        <PageHeader
          title={forumTitle}
          back={{ label: t`Back to forum`, onFallback: goBackToForumContext }}
        />
        <ThreadDetailSkeleton />
      </>
    )
  }

  if (postError) {
    return (
      <>
        <PageHeader
          title={forumTitle}
          back={{ label: t`Back to forum`, onFallback: goBackToForumContext }}
        />
        <Main className='space-y-4'>
          <GeneralError
            error={postError}
            minimal
            mode='inline'
            reset={() => {
              void refetchPost()
            }}
          />
        </Main>
      </>
    )
  }

  if (!postData?.data?.post) {
    return (
      <>
        <PageHeader
          title={forumTitle}
          back={{ label: t`Back to forum`, onFallback: goBackToForumContext }}
        />
        <Main className='space-y-4'>
          <Card className='shadow-md'>
            <CardContent className='py-12 text-center'>
              <EmptyThreadState onBack={handleBack} />
            </CardContent>
          </Card>
        </Main>
      </>
    )
  }

  const {
    post,
    comments = [],
    can_vote,
    can_comment,
    can_moderate = false,
    member,
    forum: forumData,
    following,
  } = postData.data
  const commentCount = comments.length
  const currentUserId = member?.id

  // Check if user can edit/delete post (author with comment access, or forum manager)
  const isPostAuthor = currentUserId === post.member
  const isForumManager = forumData?.can_manage === true
  const canEditPost = isForumManager || (can_comment && isPostAuthor)

  // Helper to check if user can edit a comment (author with comment access, or manager)
  const canEditComment = (commentMember: string) => {
    return isForumManager || (can_comment && currentUserId === commentMember)
  }

  const handleEditPost = (data: {
    title: string
    body: string
    url: string
    sensitive: boolean
    language: string
    order: string[]
    attachments: File[]
    captions: Record<string, string>
  }) => {
    editPostMutation.mutate(
      {
        ...data,
        original: forumPostEditOriginalFromPost(post),
      },
      {
        onSuccess: () => setEditPostDialogOpen(false),
      }
    )
  }

  const handleMuteAuthor = async (userId: string) => {
    try {
      await forumsApi.restrictUser({ forum, user: userId, type: 'muted' })
      toast.success(t`User muted`)
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to mute user`))
    }
  }

  // Block a person on another network by their address, or their server by
  // its domain: their posts and comments are hidden everywhere after.
  const handleBlock = async (target: string) => {
    try {
      await forumsApi.addBlock(target)
      toast.success(t`Blocked`)
      void refetchPost()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Could not block`))
    }
  }
  const remoteAuthor = (member: string) => /^https?:\/\//.test(member)
  const serverOf = (member: string) => {
    try {
      return new URL(member).hostname
    } catch {
      return ''
    }
  }

  const handleBanAuthor = async (userId: string) => {
    try {
      await forumsApi.restrictUser({ forum, user: userId, type: 'banned' })
      toast.success(t`User banned`)
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to ban user`))
    }
  }

  // Opening one comment is a navigation, so Back returns to the whole thread.
  const openComment = (commentId?: string) =>
    void navigateThread({
      search: (prev) => ({ ...prev, comment: commentId }),
    })
  const focused = focusedComment
    ? findCommentInTree(
        comments,
        focusedComment,
        (comment) => comment.id,
        (comment) => comment.children
      )
    : undefined

  // Everything a comment needs to reply, vote, edit, delete and moderate,
  // built once: the inline thread and the lightbox's comments panel both
  // render the SAME ThreadComment with these, so the panel is the post's
  // thread scoped to an image, not a second thread with fewer powers.
  const commentProps = {
    server,
    destination: postData?.data?.forum?.destination,
    avatars,
    postAuthor: post.member,
    shareUrl: (commentId: string) =>
      absoluteRouteUrl(router, {
        to: '/$forum/$post',
        params: { forum, post: postId },
        search: { server, comment: commentId },
      }),
    onOpenAttachment: (attachmentId: string) =>
      lightboxOpener.current?.(attachmentId),
    onSearchPeople: (q: string) => forumsApi.searchMembers(forum, q),
    onVote: (commentId: string, vote: 'up' | 'down' | '') =>
      voteCommentMutation.mutate({ commentId, vote }),
    canVote: can_vote,
    // As the post's own Reply: a locked thread takes no replies.
    canReply: can_comment && !post.locked,
    onReply: handleStartReply,
    replyingToId: replyingToComment,
    replyValue: commentReplyBody,
    onReplyChange: setCommentReplyBody,
    onReplySubmit: handleCommentReplySubmit,
    replyProgress: createCommentMutation.progress,
    onReplyCancel: cancelReply,
    onReplyFilesChange: setReplyFileCount,
    canEdit: canEditComment,
    // A promise the comment's editor waits on: it closes only once the edit
    // is saved, and keeps the text when the save fails.
    onEdit: (commentId: string, body: string, mentions?: string[]) =>
      editCommentMutation.mutateAsync({
        commentId,
        body,
        originalBody:
          findCommentTextInTree(comments, commentId, {
            getId: (c) => c.id,
            getText: (c) => c.body,
            getChildren: (c) => c.children,
          }) ?? '',
        mentions,
      }),
    onDelete: (commentId: string) => deleteCommentMutation.mutate(commentId),
    canModerate: can_moderate || isForumManager,
    onRemove: (commentId: string) =>
      removeCommentMutation.mutate({ commentId }),
    onRestore: (commentId: string) => restoreCommentMutation.mutate(commentId),
    onApprove: (commentId: string) => approveCommentMutation.mutate(commentId),
    onMuteAuthor:
      can_moderate || isForumManager
        ? (userId: string) => void handleMuteAuthor(userId)
        : undefined,
    onBanAuthor:
      can_moderate || isForumManager
        ? (userId: string) => void handleBanAuthor(userId)
        : undefined,
    onReport: can_vote
      ? (commentId: string) => setReportingCommentId(commentId)
      : undefined,
    onBlockAuthor: isLoggedIn
      ? (author: string) => void handleBlock(author)
      : undefined,
    onBlockServer: isLoggedIn
      ? (author: string) => {
          const server = serverOf(author)
          if (server) void handleBlock(server)
        }
      : undefined,
    currentUserId,
  }
  return (
    <>
      <PageHeader
        title={forumTitle}
        description={communityHandle(forumData?.handle)}
        back={{ label: t`Back to forum`, onFallback: goBackToForumContext }}
      />
      <Main className='space-y-4'>
        {forumData?.banner_html && (
          // Keyed by the forum's id, as on the forum's own page, so one
          // dismissal hides it on both.
          <ForumBanner
            bannerHtml={forumData.banner_html}
            forumId={forumData.id}
          />
        )}
        {/* Single post */}
        <Card className='gap-0 py-0 shadow-md md:py-0'>
          <CardContent className='p-4'>
            <div className='space-y-4'>
              <ThreadContent
                post={post}
                attachments={post.attachments}
                server={server}
                commentCount={(attachmentId) =>
                  countCommentTree(
                    comments.filter(
                      (comment) => comment.attachment === attachmentId
                    ),
                    (comment) => comment.children
                  )
                }
                renderComments={(attachmentId) => (
                  <AttachmentComments
                    comments={comments}
                    attachmentId={attachmentId}
                    commentProps={commentProps}
                    canComment={can_comment && !post.locked}
                    onAddComment={(body, files, attachment, mentions) =>
                      createCommentMutation.mutateAsync({
                        body,
                        files,
                        attachment,
                        mentions,
                      })
                    }
                    onDiscard={() =>
                      forgetComment({ attachment: attachmentId })
                    }
                  />
                )}
                openerRef={lightboxOpener}
                forumName={forumData?.name}
                showForumBadge={fromAllForums}
                onVote={(vote) => votePostMutation.mutate(vote)}
                canVote={can_vote}
                canReply={can_comment && !post.locked}
                onReply={() => setShowReplyForm(true)}
                canTag={isForumManager || can_moderate || isPostAuthor}
                isLoggedIn={isLoggedIn}
                onTagAdded={handleTagAdded}
                onInterestUp={handleInterestUp}
                onInterestDown={handleInterestDown}
                onInterestRemove={handleInterestRemove}
                canEdit={canEditPost}
                onEdit={() => setEditPostDialogOpen(true)}
                onDelete={() => deletePostMutation.mutate(postId)}
                canModerate={can_moderate || isForumManager}
                onRemove={() => removePostMutation.mutate(undefined)}
                onRestore={() => restorePostMutation.mutate()}
                onLock={() => lockPostMutation.mutate()}
                onUnlock={() => unlockPostMutation.mutate()}
                onPin={() => pinPostMutation.mutate()}
                onUnpin={() => unpinPostMutation.mutate()}
                following={following}
                onFollowChange={(value) => followPostMutation.mutate(value)}
                shareUrl={() =>
                  absoluteRouteUrl(router, {
                    to: '/$forum/$post',
                    params: { forum, post: postId },
                    search: { server },
                  })
                }
                onMuteAuthor={
                  can_moderate || isForumManager
                    ? () => void handleMuteAuthor(post.member)
                    : undefined
                }
                onBanAuthor={
                  can_moderate || isForumManager
                    ? () => void handleBanAuthor(post.member)
                    : undefined
                }
                onReport={
                  can_vote && !isPostAuthor
                    ? () => setReportPostDialogOpen(true)
                    : undefined
                }
                onBlockAuthor={
                  isLoggedIn && remoteAuthor(post.member)
                    ? () => void handleBlock(post.member)
                    : undefined
                }
                onBlockServer={
                  isLoggedIn &&
                  remoteAuthor(post.member) &&
                  serverOf(post.member)
                    ? () => void handleBlock(serverOf(post.member))
                    : undefined
                }
              />

              {/* Divider */}
              <div className='border-border/60 mt-6 border-t pt-4'>
                {/* Reply Form - shown above comments */}
                {showReplyForm && (
                  <CommunityDestination
                    destination={postData?.data?.forum?.destination}
                    className='mb-1'
                  />
                )}
                {showReplyForm && (
                  <CommentBox
                    kind='reply'
                    className='mb-4'
                    value={commentBody}
                    onValueChange={setCommentBody}
                    onSubmit={handleCommentSubmit}
                    onClose={requestCloseReplyForm}
                    onFilesChange={setCommentFileCount}
                    onSearchPeople={(q) => forumsApi.searchMembers(forum, q)}
                    progress={createCommentMutation.progress}
                    rows={3}
                    autoFocus
                  />
                )}

                {/* Comments List */}
                {commentCount > 0 ? (
                  <CommentThreadProvider
                    value={{ onContinue: openComment, focusedId: focused?.id }}
                  >
                    {focused && (
                      <CommentThreadBack onClick={() => openComment()} />
                    )}
                    <div className='divide-y-0' ref={commentsListRef}>
                      {(focused ? [focused] : comments).map((comment) => (
                        <ThreadComment
                          key={comment.id}
                          comment={comment}
                          {...commentProps}
                        />
                      ))}
                    </div>
                  </CommentThreadProvider>
                ) : null}
              </div>
            </div>
          </CardContent>
        </Card>

        {/* Edit Post Dialog */}
        <EditPostDialog
          post={post}
          open={editPostDialogOpen}
          onOpenChange={setEditPostDialogOpen}
          onSave={handleEditPost}
          isPending={editPostMutation.isPending}
          isError={editPostMutation.isError}
          progress={editPostMutation.progress}
        />

        {/* Report Post Dialog */}
        <ReportDialog
          open={reportPostDialogOpen}
          onOpenChange={setReportPostDialogOpen}
          onSubmit={(reason, details) => {
            reportPostMutation.mutate(
              { reason, details },
              { onSuccess: () => setReportPostDialogOpen(false) }
            )
          }}
          isPending={reportPostMutation.isPending}
          contentType='post'
        />

        {/* Report Comment Dialog */}
        <ReportDialog
          open={!!reportingCommentId}
          onOpenChange={(open) => !open && setReportingCommentId(null)}
          onSubmit={(reason, details) => {
            if (reportingCommentId) {
              reportCommentMutation.mutate(
                { commentId: reportingCommentId, reason, details },
                { onSuccess: () => setReportingCommentId(null) }
              )
            }
          }}
          isPending={reportCommentMutation.isPending}
          contentType='comment'
        />

        {discardDialog}
        {replySwitchDialog}
      </Main>
    </>
  )
}
