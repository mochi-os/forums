// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useCallback, useEffect, useMemo } from 'react'
import { useLingui } from '@lingui/react/macro'
import {
  AuthenticatedLayout,
  type SidebarData,
  type NavItem,
  naturalCompare,
  isDomainEntityRouting,
  useAuthStore,
  getErrorMessage,
  toast,
} from '@mochi/web'
import { Bookmark, Hash, Plus, RefreshCw, Search } from 'lucide-react'
import type { Forum } from '@/api/types/forums'
import { loadSaved } from '@/lib/saved'
import { SidebarProvider, useSidebarContext } from '@/context/sidebar-context'
import { useForumsInfo, useCreatePost } from '@/hooks/use-forums-queries'
import { CreateForumDialog } from '@/features/forums/components/create-forum-dialog'
import {
  CreatePostDialog,
  usePreloadPostForm,
} from '@/features/forums/components/create-post-dialog'

function ForumsLayoutInner() {
  const { t } = useLingui()
  const {
    postDialogOpen,
    postDialogForum,
    closePostDialog,
    forumDialogOpen,
    openForumDialog,
    closeForumDialog,
  } = useSidebarContext()

  // Use lightweight info endpoint for forum list (no P2P calls)
  const {
    data,
    isLoading,
    error: forumsInfoError,
    refetch: refetchForumsInfo,
  } = useForumsInfo()
  const forums = useMemo(() => data?.data?.forums ?? [], [data?.data?.forums])

  // Hydrate the saved-posts mirror so bookmarks reflect server state: for a
  // signed-in reader on the app's own path, the only place -/saved/list
  // answers (a class action: not an anonymous visitor's, and a forum's domain
  // routes -/x to the forum's own actions, which have no saved list).
  const signedIn = useAuthStore((state) => state.isAuthenticated)
  useEffect(() => {
    if (signedIn && !isDomainEntityRouting()) void loadSaved()
  }, [signedIn])

  // The forum the dialog writes in, as the page opening it gave it: a forum
  // previewed here is not in the held list.
  const dialogForum = postDialogForum
  // The dialog mounts only as it opens, so its form is asked for here.
  usePreloadPostForm()

  // Create post mutation
  const createPostMutation = useCreatePost(postDialogForum?.id ?? null)

  const handleCreatePost = useCallback(
    (data: {
      forum: string
      title: string
      body: string
      url?: string
      attachments?: File[]
    }) => {
      createPostMutation.mutate(data)
    },
    [createPostMutation]
  )

  // Build sidebar data
  const sidebarData: SidebarData = useMemo(() => {
    // Sort forums alphabetically
    const sortedForums = [...forums].sort((a, b) =>
      naturalCompare(a.name, b.name)
    )

    // Build forum items - use fingerprint for shorter URLs.
    // Per-forum management actions (Settings, Moderation) live in the page-level
    // ⋯ OptionsMenu, not the sidebar.
    const forumItems = sortedForums.map((f: Forum) => {
      const forumUrl = f.fingerprint ?? f.id

      return {
        id: f.id,
        title: f.name,
        url: `/${forumUrl}`,
        icon: Hash,
      }
    })

    const allForumsItem: NavItem = {
      id: 'all-forums',
      title: t`All forums`,
      url: '/',
      icon: Hash,
      aggregate: true,
    }

    // Build action items (moved to bottom)
    const actionItems: NavItem[] = [
      { title: t`Saved`, icon: Bookmark, url: '/saved' },
      { title: t`Find forums`, icon: Search, url: '/find' },
      {
        title: t`Create forum`,
        icon: Plus,
        onClick: openForumDialog,
      },
    ]

    const groups: SidebarData['navGroups'] = [
      {
        title: t`Forums`,
        animateList: true,
        items: forumsInfoError
          ? [
              allForumsItem,
              {
                id: 'retry-forums-load',
                title: t`Retry forums load`,
                // The server's reason, beside the item and whole in its
                // tooltip, which the row's width would cut short; a retry
                // pressed that fails again says it as it fails.
                meta: getErrorMessage(
                  forumsInfoError,
                  t`Failed to load forums`
                ),
                tooltipAlways: true,
                icon: RefreshCw,
                onClick: () => {
                  void refetchForumsInfo().then((result) => {
                    if (result.error)
                      toast.error(
                        getErrorMessage(result.error, t`Failed to load forums`)
                      )
                  })
                },
                className: 'text-destructive',
              },
            ]
          : [allForumsItem, ...forumItems],
      },
      {
        title: '',
        items: actionItems,
        separator: true,
      },
    ]

    return { navGroups: groups }
  }, [
    forums,
    openForumDialog,
    forumsInfoError,
    refetchForumsInfo,
    // `t` changes identity on a language change; without it the memoised
    // sidebar labels ("All forums", "Saved", ...) stay in the old language.
    t,
  ])

  return (
    <>
      <AuthenticatedLayout
        sidebarData={sidebarData}
        isLoadingSidebar={isLoading && forums.length === 0}
      />

      {/* Create Post Dialog - controlled from sidebar */}
      {dialogForum && (
        <CreatePostDialog
          forumId={dialogForum.id}
          destination={dialogForum.destination}
          onCreate={handleCreatePost}
          isPending={createPostMutation.isPending}
          isSuccess={createPostMutation.isSuccess}
          isError={createPostMutation.isError}
          progress={createPostMutation.progress}
          onClose={createPostMutation.forget}
          open={postDialogOpen}
          onOpenChange={(open) => {
            if (!open) {
              closePostDialog()
              createPostMutation.reset()
            }
          }}
          hideTrigger
        />
      )}

      {/* Create Forum Dialog - controlled from sidebar */}
      <CreateForumDialog
        open={forumDialogOpen}
        onOpenChange={(open) => {
          if (!open) closeForumDialog()
        }}
        hideTrigger
      />
    </>
  )
}

export function ForumsLayout() {
  return (
    <SidebarProvider>
      <ForumsLayoutInner />
    </SidebarProvider>
  )
}
