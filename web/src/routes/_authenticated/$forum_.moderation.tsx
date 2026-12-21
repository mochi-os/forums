// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useCallback, useEffect, useState } from 'react'
import { useInfiniteQuery } from '@tanstack/react-query'
import { createFileRoute, Link, useNavigate } from '@tanstack/react-router'
import { parseForumParams } from '@/config/routes'
import { plural } from '@lingui/core/macro'
import { Trans, useLingui } from '@lingui/react/macro'
import {
  Button,
  Card,
  CardContent,
  Checkbox,
  ConfirmDialog,
  EntityAvatar,
  PageHeader,
  Main,
  cn,
  Tabs,
  TabsList,
  TabsTrigger,
  TabsContent,
  getErrorMessage,
  toast,
  usePageTitle,
  EmptyState,
  Skeleton,
  GeneralError,
  useFormat,
  LoadMoreTrigger,
} from '@mochi/web'
import {
  CheckCircle,
  XCircle,
  Clock,
  FileText,
  MessageSquare,
  Flag,
  History,
  Users,
  Ban,
} from 'lucide-react'
import forumsApi from '@/api/forums'
import type { Comment } from '@/api/types/comments'
import type {
  Report,
  ModerationLogEntry,
  Restriction,
} from '@/api/types/moderation'
import type { Post } from '@/api/types/posts'
import { forumsKeys } from '@/hooks/use-forums-queries'
import { moderationAssets } from '@/features/forums/author-assets'
import { CommentAttachments } from '@/features/forums/components/comment-attachments'
import { PostAttachments } from '@/features/forums/components/thread/post-attachments'
import {
  moderationActionLabel,
  moderationLogReason,
  moderationTargetName,
  runBulk,
} from '@/features/forums/moderation'

type TabId = 'queue' | 'reports' | 'log' | 'restrictions'

type ModerationSearch = {
  tab?: TabId
}

export const Route = createFileRoute('/_authenticated/$forum_/moderation')({
  params: { parse: parseForumParams },
  validateSearch: (search: Record<string, unknown>): ModerationSearch => ({
    tab:
      search.tab === 'queue' ||
      search.tab === 'reports' ||
      search.tab === 'log' ||
      search.tab === 'restrictions'
        ? search.tab
        : undefined,
  }),
  component: ModerationPage,
})

interface Tab {
  id: TabId
  label: string
  icon: React.ReactNode
}

function useTabs(): Tab[] {
  const { t } = useLingui()
  return [
    { id: 'queue', label: t`Queue`, icon: <Clock className='h-4 w-4' /> },
    { id: 'reports', label: t`Reports`, icon: <Flag className='h-4 w-4' /> },
    {
      id: 'restrictions',
      label: t`Restrictions`,
      icon: <Users className='h-4 w-4' />,
    },
    { id: 'log', label: t`Log`, icon: <History className='h-4 w-4' /> },
  ]
}

function ModerationPage() {
  const { t } = useLingui()
  const tabs = useTabs()
  const params = Route.useParams()
  const forumId = 'forum' in params ? params.forum : ''
  const navigate = useNavigate()
  const navigateModeration = Route.useNavigate()
  const { tab } = Route.useSearch()
  const activeTab = tab ?? 'queue'
  const goBackToForum = () =>
    navigate({ to: '/$forum', params: { forum: forumId } })

  const setActiveTab = (newTab: TabId) => {
    void navigateModeration({ search: { tab: newTab }, replace: true })
  }

  usePageTitle(t`Moderation`)

  // Register with sidebar context
  return (
    <>
      <PageHeader
        title={t`Moderation`}
        back={{ label: t`Back to forum`, onFallback: goBackToForum }}
      />
      <Main className='space-y-6'>
        {/* Tabs */}
        <Tabs
          variant='underline'
          value={activeTab}
          onValueChange={(value) => setActiveTab(value as TabId)}
          className='gap-6'
        >
          <TabsList sticky aria-label={t`Moderation sections`}>
            {tabs.map((tab) => (
              <TabsTrigger key={tab.id} value={tab.id} className='gap-2'>
                {tab.icon}
                {tab.label}
              </TabsTrigger>
            ))}
          </TabsList>

          <TabsContent value='queue' className='pt-2'>
            <QueueTab forumId={forumId} />
          </TabsContent>
          <TabsContent value='reports' className='pt-2'>
            <ReportsTab forumId={forumId} />
          </TabsContent>
          <TabsContent value='log' className='pt-2'>
            <LogTab forumId={forumId} />
          </TabsContent>
          <TabsContent value='restrictions' className='pt-2'>
            <RestrictionsTab forumId={forumId} />
          </TabsContent>
        </Tabs>
      </Main>
    </>
  )
}

interface QueueTabProps {
  forumId: string
}

export function QueueTab({ forumId }: QueueTabProps) {
  const { t } = useLingui()
  const { formatTimestamp } = useFormat()
  const [isLoading, setIsLoading] = useState(true)
  const [loadError, setLoadError] = useState<unknown>(null)
  const [pendingPosts, setPendingPosts] = useState<Post[]>([])
  const [pendingComments, setPendingComments] = useState<Comment[]>([])
  const [actionInProgress, setActionInProgress] = useState<string | null>(null)
  const [selectedPosts, setSelectedPosts] = useState<Set<string>>(new Set())
  const [selectedComments, setSelectedComments] = useState<Set<string>>(
    new Set()
  )

  const loadQueue = useCallback(async () => {
    setIsLoading(true)
    setLoadError(null)
    try {
      const response = await forumsApi.getModerationQueue({ forum: forumId })
      setPendingPosts(response.data?.posts ?? [])
      setPendingComments(response.data?.comments ?? [])
      setSelectedPosts(new Set())
      setSelectedComments(new Set())
    } catch (error) {
      setLoadError(error)
    } finally {
      setIsLoading(false)
    }
  }, [forumId])

  useEffect(() => {
    void loadQueue()
  }, [loadQueue])

  // Selection helpers
  const togglePostSelection = (postId: string) => {
    setSelectedPosts((prev) => {
      const next = new Set(prev)
      if (next.has(postId)) {
        next.delete(postId)
      } else {
        next.add(postId)
      }
      return next
    })
  }

  const toggleCommentSelection = (commentId: string) => {
    setSelectedComments((prev) => {
      const next = new Set(prev)
      if (next.has(commentId)) {
        next.delete(commentId)
      } else {
        next.add(commentId)
      }
      return next
    })
  }

  const allPostsSelected =
    pendingPosts.length === 0 || selectedPosts.size === pendingPosts.length
  const allCommentsSelected =
    pendingComments.length === 0 ||
    selectedComments.size === pendingComments.length
  const allSelected =
    allPostsSelected &&
    allCommentsSelected &&
    (pendingPosts.length > 0 || pendingComments.length > 0)
  const hasSelection = selectedPosts.size > 0 || selectedComments.size > 0

  const toggleSelectAll = () => {
    if (allSelected) {
      setSelectedPosts(new Set())
      setSelectedComments(new Set())
    } else {
      setSelectedPosts(new Set(pendingPosts.map((p) => p.id)))
      setSelectedComments(new Set(pendingComments.map((c) => c.id)))
    }
  }

  // Report a bulk run's outcome: the success count and, separately, how many
  // items the run could not process (it continues past each failure).
  const reportBulk = (
    succeeded: number,
    failed: number,
    success: (n: number) => string,
    fail: (n: number) => string
  ) => {
    if (succeeded > 0) toast.success(success(succeeded))
    if (failed > 0) toast.error(fail(failed))
  }

  const selectedCommentRows = () =>
    pendingComments.filter((c) => selectedComments.has(c.id))

  // Bulk actions
  const handleBulkApprove = async () => {
    if (!hasSelection) return
    setActionInProgress('bulk')
    try {
      const posts = await runBulk(selectedPosts, (postId) =>
        forumsApi.approvePost({ forum: forumId, post: postId })
      )
      const comments = await runBulk(selectedCommentRows(), (comment) =>
        forumsApi.approveComment({
          forum: forumId,
          post: comment.post,
          comment: comment.id,
        })
      )
      reportBulk(
        posts.succeeded + comments.succeeded,
        posts.failed + comments.failed,
        (n) => plural(n, { one: 'Approved # item', other: 'Approved # items' }),
        (n) =>
          plural(n, {
            one: 'Failed to approve # item',
            other: 'Failed to approve # items',
          })
      )
    } finally {
      setActionInProgress(null)
      void loadQueue()
    }
  }

  const handleBulkReject = async () => {
    if (!hasSelection) return
    setActionInProgress('bulk')
    try {
      const posts = await runBulk(selectedPosts, (postId) =>
        forumsApi.removePost({
          forum: forumId,
          post: postId,
          reason: t`Rejected`,
        })
      )
      const comments = await runBulk(selectedCommentRows(), (comment) =>
        forumsApi.removeComment({
          forum: forumId,
          post: comment.post,
          comment: comment.id,
          reason: t`Rejected`,
        })
      )
      reportBulk(
        posts.succeeded + comments.succeeded,
        posts.failed + comments.failed,
        (n) => plural(n, { one: 'Rejected # item', other: 'Rejected # items' }),
        (n) =>
          plural(n, {
            one: 'Failed to reject # item',
            other: 'Failed to reject # items',
          })
      )
    } finally {
      setActionInProgress(null)
      void loadQueue()
    }
  }

  // Get unique authors from selected items
  const getSelectedAuthors = () => {
    const authors = new Set<string>()
    for (const post of pendingPosts.filter((p) => selectedPosts.has(p.id))) {
      if (post.member) authors.add(post.member)
    }
    for (const comment of pendingComments.filter((c) =>
      selectedComments.has(c.id)
    )) {
      if (comment.member) authors.add(comment.member)
    }
    return authors
  }

  const [bulkBanOpen, setBulkBanOpen] = useState(false)
  const selectedAuthorCount = getSelectedAuthors().size

  const handleBulkMute = async () => {
    const authors = getSelectedAuthors()
    if (authors.size === 0) return
    setActionInProgress('mute')
    try {
      const { succeeded, failed } = await runBulk(authors, (userId) =>
        forumsApi.restrictUser({ forum: forumId, user: userId, type: 'muted' })
      )
      reportBulk(
        succeeded,
        failed,
        (n) => plural(n, { one: 'Muted # user', other: 'Muted # users' }),
        (n) =>
          plural(n, {
            one: 'Failed to mute # user',
            other: 'Failed to mute # users',
          })
      )
    } finally {
      setActionInProgress(null)
      void loadQueue()
    }
  }

  const handleBulkBan = async () => {
    const authors = getSelectedAuthors()
    if (authors.size === 0) return
    setActionInProgress('ban')
    try {
      const { succeeded, failed } = await runBulk(authors, (userId) =>
        forumsApi.restrictUser({ forum: forumId, user: userId, type: 'banned' })
      )
      reportBulk(
        succeeded,
        failed,
        (n) => plural(n, { one: 'Banned # user', other: 'Banned # users' }),
        (n) =>
          plural(n, {
            one: 'Failed to ban # user',
            other: 'Failed to ban # users',
          })
      )
    } finally {
      setActionInProgress(null)
      void loadQueue()
    }
  }

  if (isLoading) {
    return (
      <div className='space-y-6'>
        <section>
          <Skeleton className='mb-3 h-5 w-32' />
          <div className='divide-y rounded-lg border'>
            {Array.from({ length: 3 }).map((_, i) => (
              <div key={i} className='flex gap-4 p-4'>
                <Skeleton className='mt-0.5 h-4 w-4 rounded-sm' />
                <div className='flex-1 space-y-2'>
                  <div className='flex justify-between'>
                    <Skeleton className='h-5 w-48' />
                    <Skeleton className='h-4 w-24' />
                  </div>
                  <Skeleton className='h-4 w-full' />
                  <Skeleton className='h-4 w-3/4' />
                </div>
              </div>
            ))}
          </div>
        </section>
      </div>
    )
  }

  if (loadError) {
    return (
      <GeneralError
        error={loadError}
        minimal
        mode='inline'
        reset={() => {
          void loadQueue()
        }}
      />
    )
  }

  const hasItems = pendingPosts.length > 0 || pendingComments.length > 0

  if (!hasItems) {
    return (
      <div className='py-12'>
        <EmptyState
          icon={CheckCircle}
          title={t`Moderation queue is empty`}
          description={t`All posts and comments have been reviewed`}
        />
      </div>
    )
  }

  return (
    <div className='space-y-6'>
      {/* Pending posts */}
      {pendingPosts.length > 0 && (
        <section>
          <h2 className='text-muted-foreground mb-3 flex items-center gap-2 text-sm font-medium'>
            <FileText className='size-4' />
            <Trans>Pending posts ({pendingPosts.length})</Trans>
          </h2>
          <div className='divide-y rounded-lg border'>
            {pendingPosts.map((post) => (
              <div
                key={post.id}
                className={cn(
                  'flex gap-4 p-4',
                  selectedPosts.has(post.id) && 'bg-muted/50'
                )}
              >
                <div className='flex items-start pt-0.5'>
                  <Checkbox
                    checked={selectedPosts.has(post.id)}
                    onCheckedChange={() => togglePostSelection(post.id)}
                  />
                </div>
                <div className='min-w-0 flex-1 space-y-1'>
                  <div className='flex items-start justify-between gap-4'>
                    <h3 className='font-medium'>{post.title}</h3>
                    <span className='text-muted-foreground text-xs whitespace-nowrap'>
                      {post.name} · {formatTimestamp(post.created)}
                    </span>
                  </div>
                  <p className='text-muted-foreground line-clamp-2 text-sm'>
                    {post.body}
                  </p>
                  {post.attachments && post.attachments.length > 0 && (
                    <PostAttachments
                      attachments={post.attachments}
                      forumId={post.forum}
                    />
                  )}
                </div>
              </div>
            ))}
          </div>
        </section>
      )}

      {/* Pending comments */}
      {pendingComments.length > 0 && (
        <section>
          <h2 className='text-muted-foreground mb-3 flex items-center gap-2 text-sm font-medium'>
            <MessageSquare className='size-4' />
            <Trans>Pending comments ({pendingComments.length})</Trans>
          </h2>
          <div className='divide-y rounded-lg border'>
            {pendingComments.map((comment) => (
              <div
                key={comment.id}
                className={cn(
                  'flex gap-4 p-4',
                  selectedComments.has(comment.id) && 'bg-muted/50'
                )}
              >
                <div className='flex items-start pt-0.5'>
                  <Checkbox
                    checked={selectedComments.has(comment.id)}
                    onCheckedChange={() => toggleCommentSelection(comment.id)}
                  />
                </div>
                <div className='min-w-0 flex-1'>
                  <div className='flex items-start justify-between gap-4'>
                    {/* The comment opens its thread, where it is read in
                        context. */}
                    <Link
                      to='/$forum/$post'
                      params={{ forum: forumId, post: comment.post }}
                      className='line-clamp-3 text-sm hover:underline'
                    >
                      {comment.body}
                    </Link>
                    <span className='text-muted-foreground text-xs whitespace-nowrap'>
                      {comment.name} · {formatTimestamp(comment.created)}
                    </span>
                  </div>
                  {/* An anchored comment says which image it is about, so the
                      moderator judges it with its context. */}
                  {comment.attachment_name && (
                    <p className='text-muted-foreground mt-1 truncate text-xs'>
                      <Trans>On image: {comment.attachment_name}</Trans>
                    </p>
                  )}
                  {/* The files it carries, which pre-moderation exists to
                      see before anyone else does. */}
                  <CommentAttachments
                    attachments={comment.attachments}
                    forumId={forumId}
                  />
                </div>
              </div>
            ))}
          </div>
        </section>
      )}

      {/* Bulk action toolbar */}
      <div className='bg-background sticky bottom-0 flex items-center gap-4 border-t py-4'>
        <Button variant='outline' size='sm' onClick={toggleSelectAll}>
          {allSelected ? <Trans>Select none</Trans> : <Trans>Select all</Trans>}
        </Button>
        <div className='flex gap-2'>
          <Button
            variant='outline'
            size='sm'
            onClick={() => void handleBulkReject()}
            disabled={!hasSelection || !!actionInProgress}
            loading={actionInProgress === 'bulk'}
            icon={<XCircle className='me-1 size-4' />}
          >
            <Trans>Reject</Trans>
          </Button>
          <Button
            size='sm'
            onClick={() => void handleBulkApprove()}
            disabled={!hasSelection || !!actionInProgress}
            loading={actionInProgress === 'bulk'}
            icon={<CheckCircle className='me-1 size-4' />}
          >
            <Trans>Approve</Trans>
          </Button>
        </div>
        <div className='bg-border h-6 w-px' />
        <div className='flex gap-2'>
          <Button
            variant='outline'
            size='sm'
            onClick={() => void handleBulkMute()}
            disabled={!hasSelection || !!actionInProgress}
            loading={actionInProgress === 'mute'}
          >
            <Trans>Mute</Trans>
          </Button>
          <Button
            variant='outline'
            size='sm'
            onClick={() => setBulkBanOpen(true)}
            disabled={!hasSelection || !!actionInProgress}
            loading={actionInProgress === 'ban'}
          >
            <Trans>Ban</Trans>
          </Button>
        </div>
        <span
          className='text-muted-foreground text-sm'
          aria-live='polite'
          aria-atomic='true'
        >
          {hasSelection
            ? plural(selectedPosts.size + selectedComments.size, {
                one: '# selected',
                other: '# selected',
              })
            : ''}
        </span>
      </div>

      {/* The selection is made of posts and comments, so the moderator cannot
          see from it how many people the ban lands on - several rows are
          often the same author. The count is named here rather than left to
          be inferred. */}
      <ConfirmDialog
        open={bulkBanOpen}
        onOpenChange={setBulkBanOpen}
        title={t`Ban authors`}
        desc={plural(selectedAuthorCount, {
          one: '# author will lose access to this forum. You can lift it later from the Restrictions tab.',
          other:
            '# authors will lose access to this forum. You can lift it later from the Restrictions tab.',
        })}
        confirmText={t`Ban`}
        icon={<Ban className='size-4' />}
        destructive={true}
        handleConfirm={() => {
          setBulkBanOpen(false)
          void handleBulkBan()
        }}
      />
    </div>
  )
}

interface ReportsTabProps {
  forumId: string
}

function ReportsTab({ forumId }: ReportsTabProps) {
  const { t } = useLingui()
  const reasonLabels = useReasonLabels()
  const statusLabels = useStatusLabels()
  const targetLabels = useTargetLabels()
  const [isLoading, setIsLoading] = useState(true)
  const [loadError, setLoadError] = useState<unknown>(null)
  const [reports, setReports] = useState<Report[]>([])
  const [statusFilter, setStatusFilter] = useState<
    'pending' | 'resolved' | 'all'
  >('pending')
  const [actionInProgress, setActionInProgress] = useState<string | null>(null)

  const loadReports = useCallback(async () => {
    setIsLoading(true)
    setLoadError(null)
    try {
      const response = await forumsApi.getReports({
        forum: forumId,
        status: statusFilter,
      })
      setReports(response.data?.reports ?? [])
    } catch (error) {
      setLoadError(error)
    } finally {
      setIsLoading(false)
    }
  }, [forumId, statusFilter])

  useEffect(() => {
    void loadReports()
  }, [loadReports])

  const handleResolve = async (reportId: string, action: string) => {
    setActionInProgress(reportId)
    try {
      await forumsApi.resolveReport({
        forum: forumId,
        report: reportId,
        action,
      })
      toast.success(t`Report resolved`)
      void loadReports()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to resolve report`))
    } finally {
      setActionInProgress(null)
    }
  }

  if (isLoading) {
    return (
      <div className='space-y-4'>
        {/* Filter skeleton */}
        <div className='flex gap-2'>
          <Skeleton className='h-8 w-16' />
          <Skeleton className='h-8 w-20' />
          <Skeleton className='h-8 w-12' />
        </div>

        <Card>
          <CardContent className='divide-y pt-4'>
            {Array.from({ length: 3 }).map((_, i) => (
              <div key={i} className='py-4'>
                <div className='flex justify-between gap-4'>
                  <div className='flex-1 space-y-3'>
                    <div className='flex items-center gap-2'>
                      <Skeleton className='h-5 w-16 rounded-full' />
                      <Skeleton className='h-4 w-24' />
                      <Skeleton className='h-4 w-32' />
                    </div>
                    <div className='bg-muted/50 space-y-2 rounded-md p-3'>
                      <Skeleton className='h-5 w-48' />
                      <Skeleton className='h-4 w-full' />
                    </div>
                    <Skeleton className='h-4 w-32' />
                  </div>
                  <div className='flex gap-2'>
                    <Skeleton className='h-8 w-16' />
                    <Skeleton className='h-8 w-16' />
                  </div>
                </div>
              </div>
            ))}
          </CardContent>
        </Card>
      </div>
    )
  }

  if (loadError) {
    return (
      <GeneralError
        error={loadError}
        minimal
        mode='inline'
        reset={() => {
          void loadReports()
        }}
      />
    )
  }

  return (
    <div className='space-y-4'>
      {/* Filter */}
      <div className='flex gap-2'>
        {(['pending', 'resolved', 'all'] as const).map((status) => (
          <Button
            key={status}
            size='sm'
            variant={statusFilter === status ? 'default' : 'outline'}
            onClick={() => setStatusFilter(status)}
          >
            {/* button-icon-ok: a filter toggle; solid marks the one chosen */}
            {status === 'pending' ? (
              <Trans>Pending</Trans>
            ) : status === 'resolved' ? (
              <Trans>Resolved</Trans>
            ) : (
              <Trans>All</Trans>
            )}
          </Button>
        ))}
      </div>

      {reports.length === 0 ? (
        <div className='py-12'>
          <EmptyState
            icon={Flag}
            title={t`No reports`}
            description={
              // Distinct sentences per filter rather than interpolating the raw
              // status enum, which would leave "pending"/"resolved" untranslated
              // inside a translated frame.
              statusFilter === 'pending'
                ? t`No pending reports found`
                : statusFilter === 'resolved'
                  ? t`No resolved reports found`
                  : t`No reports found`
            }
          />
        </div>
      ) : (
        <Card>
          <CardContent className='divide-y pt-4'>
            {reports.map((report) => (
              <div key={report.id} className='py-4 first:pt-0 last:pb-0'>
                <div className='flex items-start justify-between gap-4'>
                  <div className='min-w-0 flex-1'>
                    <div className='flex items-center gap-2'>
                      <span
                        className={cn(
                          'rounded-full px-2 py-0.5 text-xs font-medium',
                          report.status === 'pending'
                            ? 'bg-warning/25 text-warning-foreground dark:bg-warning/15 dark:text-warning'
                            : 'bg-success/15 text-success dark:bg-success/20'
                        )}
                      >
                        {statusLabels[report.status] ?? report.status}
                      </span>
                      <span className='text-muted-foreground text-xs'>
                        {targetLabels[report.type] ?? report.type}
                      </span>
                      <span className='text-muted-foreground text-xs'>
                        <Trans>
                          by{' '}
                          {report.author_name ||
                            t({ message: 'Unknown', context: 'person' })}
                        </Trans>
                      </span>
                    </div>
                    {/* Reported content */}
                    <div className='bg-muted/50 mt-2 rounded-md p-3'>
                      {report.content_title && (
                        <p className='font-medium'>{report.content_title}</p>
                      )}
                      {report.content_preview && (
                        <p className='text-muted-foreground mt-1 text-sm'>
                          {report.content_preview}
                        </p>
                      )}
                      {report.attachments && report.attachments.length > 0 && (
                        <div className='mt-2'>
                          <PostAttachments
                            attachments={report.attachments}
                            forumId={report.forum}
                          />
                        </div>
                      )}
                    </div>
                    {/* Report reason */}
                    <p className='mt-2 text-sm'>
                      <span className='font-medium'>
                        <Trans>Reason:</Trans>
                      </span>{' '}
                      {reasonLabels[report.reason] ?? report.reason}
                    </p>
                    {report.details && (
                      <p className='text-muted-foreground mt-1 text-sm'>
                        {report.details}
                      </p>
                    )}
                    <p className='text-muted-foreground mt-2 text-xs'>
                      <Trans>
                        Reported by{' '}
                        {report.reporter_name ||
                          t({ message: 'Unknown', context: 'person' })}
                      </Trans>
                    </p>
                  </div>
                  {report.status === 'pending' && (
                    <div className='flex gap-2'>
                      <Button
                        size='sm'
                        variant='outline'
                        onClick={() => void handleResolve(report.id, 'ignored')}
                        disabled={actionInProgress === report.id}
                      >
                        <Trans context='moderation decision'>Dismiss</Trans>
                      </Button>
                      <Button
                        size='sm'
                        variant='outline'
                        onClick={() => void handleResolve(report.id, 'removed')}
                        loading={actionInProgress === report.id}
                      >
                        <Trans>Remove</Trans>
                      </Button>
                    </div>
                  )}
                </div>
              </div>
            ))}
          </CardContent>
        </Card>
      )}
    </div>
  )
}

interface LogTabProps {
  forumId: string
}

// Past-tense labels for the recorded moderation actions, read as
// "Removed <name> · <moderator>". An unrecognised action falls back to a
// humanised form of the raw enum (moderationActionLabel).
function useActionLabels(): Record<string, string> {
  const { t } = useLingui()
  return {
    remove: t`Removed`,
    restore: t`Restored`,
    approve: t`Approved`,
    lock: t`Locked`,
    unlock: t`Unlocked`,
    pin: t`Pinned`,
    unpin: t`Unpinned`,
    restrict: t`Restricted`,
    unrestrict: t`Unrestricted`,
    resolve_report: t`Resolved report`,
  }
}

// The moderation UI renders three more server enums beside the reason. Same
// shape as useReasonLabels: an unrecognised value falls back to itself rather
// than rendering blank.
function useStatusLabels(): Record<string, string> {
  const { t } = useLingui()
  return {
    pending: t`Pending`,
    resolved: t`Resolved`,
  }
}

function useTargetLabels(): Record<string, string> {
  const { t } = useLingui()
  return {
    post: t({ message: 'Post', context: 'noun' }),
    comment: t({ message: 'Comment', context: 'noun' }),
  }
}

function useRestrictionLabels(): Record<string, string> {
  const { t } = useLingui()
  return {
    banned: t`Banned`,
    muted: t`Muted`,
    shadowban: t`Shadowbanned`,
  }
}

function useReasonLabels(): Record<string, string> {
  const { t } = useLingui()
  return {
    spam: t`Spam`,
    harassment: t`Harassment`,
    hate: t`Hate speech`,
    violence: t`Violence`,
    misinformation: t`Misinformation`,
    offtopic: t`Off-topic`,
    other: t`Other`,
  }
}

// The decision a resolved report records as its reason, named as the
// queue's buttons name it (Remove, Dismiss).
function useDecisionLabels(): Record<string, string> {
  const { t } = useLingui()
  return {
    removed: t`Removed`,
    ignored: t({ message: 'Dismissed', context: 'report outcome' }),
  }
}

// One page of the log. Each page carries on from the last entry of the page
// before (the server's `next`), so the whole log is readable however long.
const LOG_PAGE_SIZE = 50

export function LogTab({ forumId }: LogTabProps) {
  const { t } = useLingui()
  const { formatTimestamp } = useFormat()
  const actionLabels = useActionLabels()
  const reasonLabels = useReasonLabels()
  const decisionLabels = useDecisionLabels()
  const unknown = t({ message: 'Unknown', context: 'person' })
  const {
    data,
    isLoading,
    error: loadError,
    refetch,
    fetchNextPage,
    hasNextPage,
    isFetchingNextPage: isLoadingMore,
  } = useInfiniteQuery({
    queryKey: [...forumsKeys.all, 'moderation-log', forumId],
    queryFn: ({ pageParam }) =>
      forumsApi.getModerationLog({
        forum: forumId,
        limit: LOG_PAGE_SIZE,
        before: pageParam,
      }),
    initialPageParam: undefined as string | undefined,
    getNextPageParam: (last) => (last.data?.more ? last.data.next : undefined),
  })
  const entries: ModerationLogEntry[] =
    data?.pages.flatMap((page) => page.data?.entries ?? []) ?? []
  const hasMore = !!hasNextPage

  const handleLoadMore = () => {
    void fetchNextPage()
  }

  if (isLoading) {
    return (
      <Card>
        <CardContent className='divide-y pt-4'>
          {Array.from({ length: 5 }).map((_, i) => (
            <div key={i} className='space-y-1 py-3'>
              <div className='flex items-center gap-2'>
                <Skeleton className='h-4 w-32' />
                <Skeleton className='h-4 w-24' />
                <Skeleton className='h-4 w-32' />
              </div>
              <Skeleton className='h-3 w-48' />
            </div>
          ))}
        </CardContent>
      </Card>
    )
  }

  if (loadError) {
    return (
      <GeneralError
        error={loadError}
        minimal
        mode='inline'
        reset={() => {
          void refetch()
        }}
      />
    )
  }

  if (entries.length === 0) {
    return (
      <div className='py-12'>
        <EmptyState
          icon={History}
          title={t`No moderation activity`}
          description={t`There are no moderation actions recorded yet`}
        />
      </div>
    )
  }

  return (
    <Card>
      <CardContent className='divide-y pt-4'>
        {entries.map((entry) => {
          const targetName = moderationTargetName(entry, unknown)
          const reason = moderationLogReason(
            entry,
            reasonLabels,
            decisionLabels
          )
          return (
            <div key={entry.id} className='py-3 first:pt-0 last:pb-0'>
              <div className='flex items-start gap-2 text-sm'>
                {entry.author && (
                  <EntityAvatar
                    src={moderationAssets(forumId, entry.author)?.avatar}
                    styleUrl={moderationAssets(forumId, entry.author)?.style}
                    name={entry.author_name}
                    size='sm'
                    className='mt-0.5 shrink-0'
                  />
                )}
                <div className='min-w-0 flex-1'>
                  <p>
                    <span className='text-muted-foreground'>
                      {formatTimestamp(entry.created)}
                    </span>{' '}
                    {moderationActionLabel(entry.action, actionLabels)}{' '}
                    <span className='font-medium'>{targetName}</span>{' '}
                    <span className='text-muted-foreground'>
                      · {entry.moderator_name || unknown}
                    </span>
                  </p>
                  {reason && (
                    <p className='text-muted-foreground mt-0.5 text-xs'>
                      <Trans>Reason: {reason}</Trans>
                    </p>
                  )}
                </div>
              </div>
            </div>
          )
        })}
        <LoadMoreTrigger
          hasMore={hasMore}
          isLoading={isLoadingMore}
          onLoadMore={handleLoadMore}
        />
      </CardContent>
    </Card>
  )
}

interface RestrictionsTabProps {
  forumId: string
}

function RestrictionsTab({ forumId }: RestrictionsTabProps) {
  const { t } = useLingui()
  const { formatDate } = useFormat()
  const restrictionLabels = useRestrictionLabels()
  const [isLoading, setIsLoading] = useState(true)
  const [loadError, setLoadError] = useState<unknown>(null)
  const [restrictions, setRestrictions] = useState<Restriction[]>([])
  const [actionInProgress, setActionInProgress] = useState<string | null>(null)

  const loadRestrictions = useCallback(async () => {
    setIsLoading(true)
    setLoadError(null)
    try {
      const response = await forumsApi.getRestrictions({ forum: forumId })
      setRestrictions(response.data?.restrictions ?? [])
    } catch (error) {
      setLoadError(error)
    } finally {
      setIsLoading(false)
    }
  }, [forumId])

  useEffect(() => {
    void loadRestrictions()
  }, [loadRestrictions])

  const handleUnrestrict = async (userId: string) => {
    setActionInProgress(userId)
    try {
      await forumsApi.unrestrictUser({ forum: forumId, user: userId })
      toast.success(t`Restriction removed`)
      void loadRestrictions()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to remove restriction`))
    } finally {
      setActionInProgress(null)
    }
  }

  if (isLoading) {
    return (
      <Card>
        <CardContent className='divide-y pt-4'>
          {Array.from({ length: 3 }).map((_, i) => (
            <div key={i} className='flex items-center justify-between py-3'>
              <div className='flex items-center gap-2'>
                <Skeleton className='h-8 w-8 rounded-full' />
                <div className='space-y-1'>
                  <Skeleton className='h-4 w-32' />
                  <Skeleton className='h-3 w-24' />
                </div>
              </div>
              <Skeleton className='h-8 w-24' />
            </div>
          ))}
        </CardContent>
      </Card>
    )
  }

  if (loadError) {
    return (
      <GeneralError
        error={loadError}
        minimal
        mode='inline'
        reset={() => {
          void loadRestrictions()
        }}
      />
    )
  }

  if (restrictions.length === 0) {
    return (
      <div className='py-12'>
        <EmptyState
          icon={Users}
          title={t`No restrictions`}
          description={t`No users have been muted or banned`}
        />
      </div>
    )
  }

  return (
    <Card>
      <CardContent className='divide-y pt-4'>
        {restrictions.map((restriction) => (
          <div
            key={restriction.user}
            className='flex items-center justify-between gap-4 py-3 first:pt-0 last:pb-0'
          >
            <div className='flex min-w-0 flex-1 items-center gap-3'>
              <EntityAvatar
                src={moderationAssets(forumId, restriction.user)?.avatar}
                styleUrl={moderationAssets(forumId, restriction.user)?.style}
                name={restriction.name}
                size='md'
                className='shrink-0'
              />
              <div className='min-w-0 flex-1'>
                <div className='flex items-center gap-2'>
                  <span className='font-medium'>
                    {restriction.name ||
                      t({ message: 'Unknown', context: 'person' })}
                  </span>
                  <span
                    className={cn(
                      'rounded-full px-2 py-0.5 text-xs font-medium',
                      restriction.type === 'banned'
                        ? 'bg-destructive/10 text-destructive'
                        : restriction.type === 'muted'
                          ? 'bg-warning/25 text-warning-foreground dark:bg-warning/15 dark:text-warning'
                          : 'bg-muted text-muted-foreground'
                    )}
                  >
                    {restrictionLabels[restriction.type] ?? restriction.type}
                  </span>
                </div>
                {restriction.reason && (
                  <p className='text-muted-foreground mt-0.5 text-sm'>
                    {restriction.reason}
                  </p>
                )}
                <p className='text-muted-foreground mt-1 text-xs'>
                  <Trans>
                    By{' '}
                    {restriction.moderator_name ||
                      t({ message: 'Unknown', context: 'person' })}
                  </Trans>
                  {restriction.expires
                    ? t` · Expires ${formatDate(new Date(restriction.expires * 1000))}`
                    : t` · Permanent`}
                </p>
              </div>
            </div>
            <Button
              size='sm'
              variant='outline'
              onClick={() => void handleUnrestrict(restriction.user)}
              loading={actionInProgress === restriction.user}
            >
              <Trans>Remove</Trans>
            </Button>
          </div>
        ))}
      </CardContent>
    </Card>
  )
}
