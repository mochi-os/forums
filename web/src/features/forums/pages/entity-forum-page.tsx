// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { useNavigate, useRouter } from '@tanstack/react-router'
import { APP_ROUTES } from '@/config/routes'
import { plural } from '@lingui/core/macro'
import { Trans, useLingui } from '@lingui/react/macro'
import {
  Main,
  usePageTitle,
  Button,
  PageHeader,
  SortSelector,
  type SortType,
  NewItemsAction,
  usePendingItems,
  usePoll,
  toast,
  getErrorMessage,
  GeneralError,
  useAuthStore,
  useMergeOnScrollTop,
  ConfirmDialog,
  LoadingContent,
} from '@mochi/web'
import { Rss, SquarePen, UserMinus, X } from 'lucide-react'
import forumsApi from '@/api/forums'
import type { Forum, ForumPermissions } from '@/api/types/forums'
import { communityHandle } from '@/lib/community'
import { forumPath } from '@/lib/forum-path'
import { useSidebarContext } from '@/context/sidebar-context'
import { preloadPostForm } from '@/features/forums/components/create-post-dialog'
import {
  useForumWebsocket,
  type ForumGoneReason,
} from '@/hooks/use-forum-websocket'
import {
  forumsKeys,
  useForumMembership,
  useCreatePost,
  useSubscribeForum,
  useUnsubscribeForum,
  useSetForumSort,
} from '@/hooks/use-forums-queries'
import { useInfinitePosts, type PostsSeed } from '@/hooks/use-infinite-posts'
import { OptionsMenu } from '@/components/options-menu'
import { initialSort, useForumSorts } from '@/features/forums/sorts'
import { ForumBanner } from '../components/forum-banner'
import { ForumGone } from '../components/forum-gone'
import { ForumOverview } from '../components/forum-overview'

interface EntityForumPageProps {
  forum: Forum
  permissions?: ForumPermissions
  entityContext?: boolean
  /** Remote server of a `?server=` view, carried into the posts query. */
  server?: string
  /** The first page of posts the route loader fetched for this navigation. */
  seed?: PostsSeed
}

export function EntityForumPage({
  forum,
  permissions,
  entityContext = false,
  server,
  seed,
}: EntityForumPageProps) {
  const { t } = useLingui()
  const navigate = useNavigate()
  const router = useRouter()
  const isLoggedIn = useAuthStore((state) => state.isAuthenticated)
  const [activeTag, setActiveTag] = useState<string | undefined>(undefined)
  const [showUnsubscribeConfirm, setShowUnsubscribeConfirm] = useState(false)

  // Per-forum override → falls back to the global default → falls back to 'new'.
  const [userSort, setUserSort] = useState<SortType | null>(
    forum.sort ? (forum.sort as SortType) : null
  )
  // Re-seed when navigating between forums or when the loader refreshes with
  // a new saved sort.
  useEffect(() => {
    setUserSort(forum.sort ? (forum.sort as SortType) : null)
  }, [forum.id, forum.sort])
  const setForumSortMutation = useSetForumSort(forum.id)

  // Set page title to forum name
  usePageTitle(forum.name || t`Forum`)

  const { openPostDialog } = useSidebarContext()

  // Clear notifications for this forum. Fire-and-forget: a failed clear is a
  // background nicety, not something to surface to the reader, but the
  // rejection must still be caught so it isn't an unhandled promise rejection.
  useEffect(() => {
    if (isLoggedIn) {
      void forumsApi
        .clearNotifications(forum.fingerprint ?? forum.id)
        .catch(() => {})
    }
  }, [forum.id, forum.fingerprint, isLoggedIn])

  // Subscription state and the default sort, from the information query the
  // layout already holds rather than a listing of every forum's posts.
  const {
    isSubscribed,
    defaultSort,
    isLoading: isLoadingForums,
  } = useForumMembership(forum.id)

  // The global default applies unless the user has overridden it (or this
  // forum has its own override from forum.sort). Derived rather than adopted
  // after a render, so the page asks for its posts in that order from the
  // start, as the route loader did.
  const sort = initialSort(userSort, defaultSort, isLoggedIn)
  // Saved only for a forum the reader holds: a previewed forum has no row to
  // keep it on, and the choice stays with the page.
  const setSort = (value: SortType) => {
    setUserSort(value)
    if (!isSubscribed) return
    setForumSortMutation.mutate(value, {
      onSuccess: () => {
        // Bust the route loader so a subsequent navigation back to this forum
        // sees the freshly-saved forum.sort instead of the cached row.
        void router.invalidate()
      },
    })
  }

  // Infinite posts query - use entityContext for domain routing
  const {
    posts: infinitePosts,
    forum: forumData,
    member: forumMember,
    isLoading: isLoadingForum,
    hasNextPage,
    isFetchingNextPage,
    fetchNextPage,
    can_manage: canManage,
    can_moderate: canModerate,
    hasAi,
    error: postsError,
    asked,
    refetch,
  } = useInfinitePosts({
    forum: forum.id,
    entityContext,
    tag: activeTag,
    sort,
    server,
    seed,
  })

  // Queue real-time new posts behind a "new posts available" pill instead of
  // injecting them while the user is reading. A list asked for since, in
  // another order say, has them in it; one filtered by tag may not.
  const newPosts = usePendingItems(activeTag ? undefined : asked)
  const scrollRef = useRef<HTMLDivElement>(null)
  const handleShowNewPosts = useCallback(() => {
    newPosts.clear()
    scrollRef.current?.scrollTo({ top: 0, behavior: 'smooth' })
    void refetch()
  }, [newPosts, refetch])

  // Set when the owner removes this user from the forum, or deletes it, while
  // the page is open.
  const [gone, setGone] = useState<ForumGoneReason | null>(null)

  // Real-time updates via WebSocket. onSync re-runs the route loader when the
  // owner finishes pushing a fresh subscriber's initial posts (server flips
  // `populated`), so the board leaves its loading state. A resync reloads the
  // list with the queued posts in it, so they are no longer counted.
  useForumWebsocket(
    forum.fingerprint,
    forumMember?.id,
    (postId) => newPosts.add(postId),
    () => void router.invalidate(),
    setGone,
    () => void newPosts.clear(),
    newPosts.remove
  )

  // Fallback for the websocket race: if forum/update is missed, poll the loader
  // while the forum is still filling so the board never stays stuck loading.
  // The polls slow down and stop after ten minutes, since a subscription held
  // here can stay filling for good when its owner is gone; forum/update still
  // reloads the page when a pull lands later.
  usePoll(forum.populated === 0, () => void router.invalidate(), forum.id)
  const sortOptions: SortType[] = useMemo(() => {
    const opts: SortType[] = []
    if (hasAi) opts.push('ai')
    opts.push('interests', 'new', 'hot', 'top')
    return opts
  }, [hasAi])

  // Mutations
  const createPostMutation = useCreatePost(forum.id)
  const subscribeMutation = useSubscribeForum()
  const unsubscribeMutation = useUnsubscribeForum(() => {
    navigate({ to: APP_ROUTES.HOME })
  })
  const forumSorts = useForumSorts()

  // Block a community joined on another network: the server drops it and its
  // account no longer follows it.
  const queryClient = useQueryClient()
  const handleBlockCommunity = async () => {
    try {
      await forumsApi.addBlock(forum.address ?? forum.id)
      toast.success(t`Blocked`)
      await queryClient.invalidateQueries({ queryKey: forumsKeys.all })
      void navigate({ to: APP_ROUTES.HOME })
    } catch (error) {
      toast.error(getErrorMessage(error, t`Could not block`))
    }
  }

  const handleCreatePost = (data: {
    title: string
    body: string
    attachments?: File[]
    captions?: string[]
  }) => {
    createPostMutation.mutate({
      forum: forum.id,
      ...data,
    })
  }

  const handleTagFilter = useCallback((label: string) => {
    setActiveTag((current) => (current === label ? undefined : label))
  }, [])

  useMergeOnScrollTop({
    scrollRef,
    active: newPosts.count > 0,
    onMerge: handleShowNewPosts,
  })

  const handleInterestUp = useCallback(
    async (qid: string) => {
      try {
        await forumsApi.adjustTagInterest(
          forum.fingerprint ?? forum.id,
          qid,
          'up'
        )
      } catch (error) {
        toast.error(getErrorMessage(error, t`Failed to adjust interest`))
      }
    },
    [forum.id, forum.fingerprint, t]
  )

  const handleInterestDown = useCallback(
    async (qid: string) => {
      try {
        await forumsApi.adjustTagInterest(
          forum.fingerprint ?? forum.id,
          qid,
          'down'
        )
      } catch (error) {
        toast.error(getErrorMessage(error, t`Failed to adjust interest`))
      }
    },
    [forum.id, forum.fingerprint, t]
  )

  const handleInterestRemove = useCallback(
    async (qid: string) => {
      try {
        await forumsApi.adjustTagInterest(
          forum.fingerprint ?? forum.id,
          qid,
          'remove'
        )
        toast.success(t`Interest removed`)
      } catch (error) {
        toast.error(getErrorMessage(error, t`Failed to remove interest`))
      }
    },
    [forum.id, forum.fingerprint, t]
  )

  // A post of a forum viewed on another server is asked for there too.
  const handlePostSelect = (forumId: string, post: string) => {
    navigate({
      to: '/$forum/$post',
      params: { forum: forumPath(forumId), post },
      search: server ? { server } : {},
    })
  }

  // Use values from hook
  const canPost = forumData?.can_post ?? permissions?.post ?? false
  const canUnsubscribe = isSubscribed && !canManage

  if (gone) return <ForumGone reason={gone} />

  return (
    <>
      <PageHeader
        title={forum.name || t`Forum`}
        description={communityHandle(forum.handle)}
        icon={<Rss className='size-4 md:size-5' />}
        actions={
          <>
            <NewItemsAction
              count={newPosts.count}
              onClick={handleShowNewPosts}
              label={plural(newPosts.count, {
                one: '# new post',
                other: '# new posts',
              })}
            />
            {canPost && (
              <Button
                onClick={() => openPostDialog(forum)}
                onPointerEnter={preloadPostForm}
                onFocus={preloadPostForm}
              >
                <SquarePen className='me-2 size-4' />
                <Trans>New post</Trans>
              </Button>
            )}
            {isLoggedIn && (
              <SortSelector
                value={sort}
                onValueChange={setSort}
                options={sortOptions}
                extra={forumSorts}
              />
            )}
            {isLoggedIn && !isLoadingForums && !isSubscribed && (
              <Button
                onClick={() =>
                  subscribeMutation.mutate({
                    forumId: forum.id,
                    server,
                  })
                }
                loading={subscribeMutation.isPending}
              >
                {/* button-icon-ok: Subscribe has no conventional glyph; every sibling app ships it text-only */}
                <Trans>Subscribe</Trans>
              </Button>
            )}
          </>
        }
        menuAction={
          <OptionsMenu
            entityId={forum.fingerprint}
            name={forum.name}
            onSettings={
              canManage
                ? () =>
                    void navigate({
                      to: `/${forum.fingerprint ?? forum.id}/settings`,
                    })
                : undefined
            }
            canShare={canManage}
            onModeration={
              canManage || canModerate
                ? () =>
                    void navigate({
                      to: `/${forum.fingerprint ?? forum.id}/moderation`,
                    })
                : undefined
            }
            onUnsubscribe={
              canUnsubscribe ? () => setShowUnsubscribeConfirm(true) : undefined
            }
            unsubscribePending={unsubscribeMutation.isPending}
            onBlock={
              isLoggedIn && forum.account && forum.address && !forum.hosted
                ? () => void handleBlockCommunity()
                : undefined
            }
            notificationsForum={
              isLoggedIn && isSubscribed ? forum.id : undefined
            }
          />
        }
      />
      <Main fixed>
        <div ref={scrollRef} className='flex-1 overflow-y-auto'>
          {forum.banner_html && (
            <ForumBanner bannerHtml={forum.banner_html} forumId={forum.id} />
          )}
          {activeTag && (
            <div className='mb-4 flex items-center gap-2'>
              <span className='text-muted-foreground text-sm'>
                <Trans>Filtered by tag:</Trans>
              </span>
              <button
                type='button'
                className='bg-primary/10 text-primary inline-flex items-center gap-1 rounded-full px-2.5 py-0.5 text-sm font-medium'
                onClick={() => setActiveTag(undefined)}
              >
                {activeTag}
                <X className='size-3.5' />
              </button>
            </div>
          )}
          {forum.populated === 0 && infinitePosts.length === 0 ? (
            // Freshly subscribed with nothing synced yet: show the loading
            // message, not skeletons. Gating on infinitePosts too means the
            // first arrived post renders even if the owner never sends the
            // update broadcast that flips `populated`.
            <LoadingContent />
          ) : postsError ? (
            <GeneralError
              error={postsError}
              minimal
              mode='inline'
              reset={refetch}
            />
          ) : (
            <ForumOverview
              forum={forumData || forum}
              server={server}
              posts={infinitePosts}
              onSelectPost={handlePostSelect}
              onTagFilter={handleTagFilter}
              onInterestUp={handleInterestUp}
              onInterestDown={handleInterestDown}
              onInterestRemove={handleInterestRemove}
              isLoggedIn={isLoggedIn}
              onCreatePost={handleCreatePost}
              isCreatingPost={createPostMutation.isPending}
              isPostCreated={createPostMutation.isSuccess}
              isPostFailed={createPostMutation.isError}
              onCreatePostClose={createPostMutation.forget}
              createPostProgress={createPostMutation.progress}
              hasNextPage={hasNextPage}
              isFetchingNextPage={isFetchingNextPage}
              onLoadMore={fetchNextPage}
              scrollRoot={scrollRef}
              isLoading={isLoadingForum}
            />
          )}
        </div>
      </Main>

      <ConfirmDialog
        open={showUnsubscribeConfirm}
        onOpenChange={setShowUnsubscribeConfirm}
        title={<Trans>Unsubscribe from forum?</Trans>}
        desc={
          <Trans>
            You will stop receiving updates from this forum. You can
            re-subscribe at any time.
          </Trans>
        }
        destructive
        confirmText={<Trans>Unsubscribe</Trans>}
        icon={<UserMinus className='size-4' />}
        handleConfirm={() => unsubscribeMutation.mutate(forum.id)}
        isLoading={unsubscribeMutation.isPending}
      />
    </>
  )
}
