// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useMemo, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { useLingui } from '@lingui/react/macro'
import {
  GeneralError,
  Main,
  usePageTitle,
  PageHeader,
  SortSelector,
  type SortType,
  useAuthStore,
} from '@mochi/web'
import { Rss } from 'lucide-react'
import { forumServer } from '@/lib/community'
import { forumPath } from '@/lib/forum-path'
import { useSidebarContext } from '@/context/sidebar-context'
import {
  useForumsList,
  selectForums,
  selectPosts,
  useForumsInfo,
  useSetDefaultSort,
} from '@/hooks/use-forums-queries'
import { OptionsMenu } from '@/components/options-menu'
import { initialSort, useForumSorts } from '@/features/forums/sorts'
import { ForumOverview } from '../components/forum-overview'

interface ForumsListPageProps {
  loaderError?: string | null
  onRetryLoader?: () => void
}

export function ForumsListPage({
  loaderError,
  onRetryLoader,
}: ForumsListPageProps) {
  const { t } = useLingui()
  usePageTitle(t`Forums`)
  const isLoggedIn = useAuthStore((state) => state.isAuthenticated)

  const { openForumDialog } = useSidebarContext()

  const navigate = useNavigate()

  // The user's choice this session, else the saved default the layout's
  // information query holds: derived before the list is asked for, so it is
  // asked for once, in that order, as the forum page asks for its posts.
  const [userSort, setUserSort] = useState<SortType | null>(null)
  const { data: forumsInfo, isLoading: isLoadingInfo } = useForumsInfo()
  const sort = initialSort(
    userSort,
    forumsInfo?.data?.settings?.sort,
    isLoggedIn
  )

  // Queries
  const {
    data: forumsData,
    isLoading: isLoadingList,
    error: forumsError,
    refetch: refetchForums,
  } = useForumsList(sort, !isLoadingInfo)
  const isLoading = isLoadingInfo || isLoadingList
  const forums = useMemo(() => selectForums(forumsData), [forumsData])
  const allPosts = useMemo(() => selectPosts(forumsData), [forumsData])
  const hasAi = !!forumsData?.data?.hasAi
  const setDefaultSortMutation = useSetDefaultSort()

  const setSort = (value: SortType) => {
    setUserSort(value)
    setDefaultSortMutation.mutate(value)
  }
  const forumSorts = useForumSorts()
  const sortOptions: SortType[] = useMemo(() => {
    const opts: SortType[] = []
    if (hasAi) opts.push('ai')
    opts.push('interests', 'new', 'hot', 'top')
    return opts
  }, [hasAi])
  const loaderOwnedError = useMemo(
    () => (loaderError ? new Error(loaderError) : null),
    [loaderError]
  )

  const handlePostSelect = (forum: string, post: string) => {
    navigate({
      to: '/$forum/$post',
      params: { forum: forumPath(forum), post },
      search: { from: 'all' },
    })
  }

  // Show all posts from the list endpoint, with forum names added
  const postsToDisplay = useMemo(() => {
    return allPosts.map((post) => {
      const forum = forums.find((f) => f.id === post.forum)
      return {
        ...post,
        forumName: forum?.name ?? t`Unknown`,
        forumServer: forum ? forumServer(forum) : undefined,
      }
    })
  }, [allPosts, forums, t])

  const subscribedIds = useMemo(
    () =>
      new Set(
        forums.flatMap((f) =>
          [f.id, f.fingerprint].filter((x): x is string => !!x)
        )
      ),
    [forums]
  )
  const hasUsableData = forums.length > 0 || postsToDisplay.length > 0
  const showLoaderError =
    !!loaderOwnedError && !forumsError && (!isLoading || hasUsableData)

  return (
    <>
      <PageHeader
        title={t`Forums`}
        icon={<Rss className='size-4 md:size-5' />}
        actions={
          <>
            {isLoggedIn && (
              <SortSelector
                value={sort}
                onValueChange={setSort}
                options={sortOptions}
                extra={forumSorts}
              />
            )}
          </>
        }
        menuAction={<OptionsMenu showRss />}
      />
      <Main fixed>
        {showLoaderError && (
          <GeneralError
            error={loaderOwnedError}
            minimal
            mode='inline'
            reset={onRetryLoader}
          />
        )}
        {forumsError ? (
          <GeneralError
            error={forumsError}
            minimal
            mode='inline'
            reset={() => {
              void refetchForums()
            }}
          />
        ) : (
          <div className='flex-1 overflow-y-auto'>
            <ForumOverview
              forum={null}
              posts={postsToDisplay}
              onSelectPost={handlePostSelect}
              onCreatePost={() => {}}
              onCreateForum={openForumDialog}
              isCreatingPost={false}
              isPostCreated={false}
              hasNextPage={false}
              isFetchingNextPage={false}
              onLoadMore={undefined}
              isLoading={isLoading}
              subscribedIds={subscribedIds}
              isLoggedIn={isLoggedIn}
            />
          </div>
        )}
      </Main>
    </>
  )
}
