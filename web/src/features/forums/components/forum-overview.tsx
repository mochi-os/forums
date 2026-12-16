// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useMemo } from 'react'
import { Trans, useLingui } from '@lingui/react/macro'
import {
  LoadMoreTrigger,
  EmptyState,
  Button,
  CardSkeleton,
  EntityOnboardingEmptyState,
  useListAutoAnimate,
  type Upload,
} from '@mochi/web'
import { MessageSquare, FileEdit, Plus } from 'lucide-react'
import { type Forum, type Post } from '@/api/types/forums'
import { authorAssets } from '../author-assets'
import { CreatePostDialog } from './create-post-dialog'
import { InlineForumSearch } from './inline-forum-search'
import { PostCard } from './post-card'
import { RecommendedForums } from './recommended-forums'

interface ForumOverviewProps {
  forum: Forum | null
  posts: Post[]
  server?: string
  subscribedIds?: Set<string>
  onSelectPost: (forumId: string, postId: string) => void
  onTagFilter?: (label: string) => void
  onInterestUp?: (qid: string) => void
  onInterestDown?: (qid: string) => void
  onInterestRemove?: (qid: string) => void
  isLoggedIn?: boolean
  onCreatePost: (data: {
    forum: string
    title: string
    body: string
    attachments?: File[]
    captions?: string[]
  }) => void
  isCreatingPost?: boolean
  isPostCreated?: boolean
  isPostFailed?: boolean
  /** The create-post dialog closed, throwing its draft away */
  onCreatePostClose?: () => void
  /** Byte progress of the create-post upload, when the caller tracks it */
  createPostProgress?: Upload | null
  hasNextPage?: boolean
  isFetchingNextPage?: boolean
  onLoadMore?: () => void
  /** The page's scroll container, handed to the load-more trigger as its root */
  scrollRoot?: React.RefObject<HTMLElement | null>
  isLoading?: boolean
  onCreateForum?: () => void
}

export function ForumOverview({
  forum,
  posts,
  server,
  onSelectPost,
  onCreatePost,
  isCreatingPost = false,
  isPostCreated = false,
  isPostFailed = false,
  onCreatePostClose,
  createPostProgress,
  hasNextPage = false,
  isFetchingNextPage = false,
  onLoadMore,
  scrollRoot,
  isLoading = false,
  onCreateForum,
  subscribedIds = new Set(),
  onTagFilter,
  onInterestUp,
  onInterestDown,
  onInterestRemove,
  isLoggedIn = true,
}: ForumOverviewProps) {
  const { t } = useLingui()
  const avatars = useMemo(() => authorAssets(posts), [posts])
  const [listRef] = useListAutoAnimate<HTMLDivElement>({
    disabled: isFetchingNextPage,
    count: posts.length,
  })

  if (!forum) {
    // All forums view - show each post in its own card with forum badge
    return (
      <div className='space-y-4'>
        {isLoading ? (
          <CardSkeleton
            count={3}
            className='grid-cols-1 sm:grid-cols-1 lg:grid-cols-1'
          />
        ) : posts.length > 0 ? (
          <div className='space-y-3' ref={listRef}>
            {posts.map((post) => (
              <PostCard
                key={post.id}
                post={post}
                forumName={post.forumName || t`Unknown`}
                forumServer={post.forumServer}
                showForumBadge={true}
                server={server}
                onSelect={onSelectPost}
                onTagFilter={onTagFilter}
                onInterestUp={onInterestUp}
                onInterestDown={onInterestDown}
                onInterestRemove={onInterestRemove}
                isLoggedIn={isLoggedIn}
                avatars={avatars}
              />
            ))}
          </div>
        ) : (
          <EntityOnboardingEmptyState
            icon={MessageSquare}
            title={t`Forums`}
            description={t`You have no forums yet.`}
            searchSlot={<InlineForumSearch subscribedIds={subscribedIds} />}
            primaryActionSlot={
              <Button variant='outline' onClick={onCreateForum}>
                <Plus className='me-2 h-4 w-4' />
                <Trans>Create a new forum</Trans>
              </Button>
            }
            secondarySlot={<RecommendedForums subscribedIds={subscribedIds} />}
          />
        )}
      </div>
    )
  }

  // Selected forum view
  return (
    <div className='space-y-6'>
      {isLoading ? (
        <CardSkeleton
          count={3}
          className='grid-cols-1 sm:grid-cols-1 lg:grid-cols-1'
        />
      ) : posts.length > 0 ? (
        <>
          <div className='space-y-3' ref={listRef}>
            {posts.map((post) => (
              <PostCard
                key={post.id}
                post={post}
                forumName={forum.name}
                showForumBadge={false}
                server={server}
                onSelect={onSelectPost}
                onTagFilter={onTagFilter}
                onInterestUp={onInterestUp}
                onInterestDown={onInterestDown}
                onInterestRemove={onInterestRemove}
                isLoggedIn={isLoggedIn}
                avatars={avatars}
              />
            ))}
          </div>
          {onLoadMore && (
            <LoadMoreTrigger
              hasMore={hasNextPage}
              isLoading={isFetchingNextPage}
              onLoadMore={onLoadMore}
              root={scrollRoot}
            />
          )}
        </>
      ) : (
        <EmptyState
          icon={FileEdit}
          title={t`No posts in this forum yet`}
          description={
            !forum.can_post ? t`Check back later for new content` : undefined
          }
        >
          {forum.can_post && (
            <CreatePostDialog
              forumId={forum.id}
              destination={forum.destination}
              onCreate={onCreatePost}
              isPending={isCreatingPost}
              isSuccess={isPostCreated}
              isError={isPostFailed}
              progress={createPostProgress}
              onClose={onCreatePostClose}
            />
          )}
        </EmptyState>
      )}
    </div>
  )
}
