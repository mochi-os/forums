// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useEffect, useRef } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { t } from '@lingui/core/macro'
import {
  toast,
  useAuthStore,
  entityWebsocketManager,
  type EntityWebsocketEvent,
} from '@mochi/web'
import { applyFrame, isListed } from '@/lib/patch'
import { forumsKeys, forumsInfoQueryOptions } from './use-forums-queries'

interface ForumWebsocketEvent {
  type:
    | 'post/create'
    | 'post/edit'
    | 'post/update'
    | 'post/delete'
    | 'post/lock'
    | 'post/pin'
    | 'post/reject'
    | 'comment/reject'
    | 'post/remove'
    | 'post/restore'
    | 'post/status'
    | 'comment/create'
    | 'comment/edit'
    | 'comment/update'
    | 'comment/delete'
    | 'comment/remove'
    | 'comment/restore'
    | 'comment/status'
    | 'tag/add'
    | 'tag/remove'
    | 'forum/update'
    | 'forum/resynced'
    | 'forum/removed'
    | 'forum/deleted'
  forum: string
  post?: string
  comment?: string
  sender?: string
  /** post/reject and comment/reject: machine-readable reason code from the forum owner */
  reason?: string
  /** post/status and comment/status: the status the forum settled our own submission on */
  status?: 'approved' | 'pending' | 'removed'
  /** Present on tag/add (object with id, label, source) and tag/remove (tag ID string) */
  tag?: { id: string; label: string; source: string } | string
}

// A rejection can arrive for either a post or a comment; the message must
// match, so a rejected comment doesn't tell the user their "post" was refused.
export function rejectMessage(
  reason: string | undefined,
  kind: 'post' | 'comment'
): string {
  const isComment = kind === 'comment'
  switch (reason) {
    case 'access_denied':
      return isComment
        ? t`You don't have permission to comment in this forum`
        : t`You don't have permission to post in this forum`
    case 'restricted':
      return isComment
        ? t`You are restricted from commenting in this forum`
        : t`You are restricted from posting in this forum`
    case 'rate_limited':
      return isComment
        ? t`You are commenting too quickly — please wait and try again`
        : t`You are posting too quickly — please wait and try again`
    case 'invalid':
      return isComment
        ? t`Comment couldn't be saved — it is invalid`
        : t`Post couldn't be saved — title or body is invalid`
    case 'duplicate':
      return isComment
        ? t`This comment was already submitted`
        : t`This post was already submitted`
    case 'forum_not_found':
      return t`Forum is no longer available`
    case 'server_error':
    default:
      return isComment
        ? t`Comment couldn't be saved on the forum server`
        : t`Post couldn't be saved on the forum server`
  }
}

// Why a forum the page was showing is gone: its owner removed this user from
// it, or deleted it.
export type ForumGoneReason = 'removed' | 'deleted'

/**
 * Subscribe to a forum's websocket events. With `onNewPost`, `post/create`
 * events go to the callback instead of invalidating the posts list, as does a
 * restored post the list does not hold; `onPostGone` fires when a post is
 * deleted or removed, so one still waiting is no longer counted. `onGone`
 * fires when the owner removes this user from the forum or deletes it.
 * `onResync` fires when a resync, or the socket opening again after a drop,
 * reloads the list, so posts the page counts as
 * new are in it; `onSync` alone does not say so, as forum/update reloads only
 * the route.
 */
export function useForumWebsocket(
  forumKey?: string,
  userId?: string,
  onNewPost?: (postId?: string) => void,
  onSync?: () => void,
  onGone?: (reason: ForumGoneReason) => void,
  onResync?: () => void,
  onPostGone?: (postId: string) => void
) {
  const queryClient = useQueryClient()
  const authReady = useAuthStore((state) => state.isInitialized)
  const signedIn = useAuthStore((state) => state.isAuthenticated)
  // The account, not the token: the shell sends a fresh token every ten
  // minutes, and the manager reads it from the store whenever it connects.
  // Closing the socket on each refresh lost the events sent in the gap.
  const identity = useAuthStore((state) => state.identity)

  // Use ref for userId so it doesn't cause reconnections
  const userIdRef = useRef(userId)
  userIdRef.current = userId

  // Refs so a changing callback doesn't tear down the WebSocket subscription
  const onNewPostRef = useRef(onNewPost)
  onNewPostRef.current = onNewPost
  const onSyncRef = useRef(onSync)
  onSyncRef.current = onSync
  const onGoneRef = useRef(onGone)
  onGoneRef.current = onGone
  const onResyncRef = useRef(onResync)
  onResyncRef.current = onResync
  const onPostGoneRef = useRef(onPostGone)
  onPostGoneRef.current = onPostGone

  useEffect(() => {
    if (!authReady) return
    // Core refuses a socket with no signed-in user, and the manager retries a
    // refused one for as long as the page is open, so an anonymous reader of
    // a public forum gets none. Signing in on the page opens it.
    if (!signedIn) return
    if (!forumKey) return

    const handleMessage = (event: EntityWebsocketEvent) => {
      const data = event as unknown as ForumWebsocketEvent

      // Skip events from the current user (optimistic UI already applied)
      if (userIdRef.current && data.sender === userIdRef.current) return

      // The owner removed this user from the forum, or deleted it. The local
      // replica is already purged, so refresh the sidebar list and let the
      // page say why instead of failing on its next fetch.
      if (data.type === 'forum/removed' || data.type === 'forum/deleted') {
        void queryClient.invalidateQueries({
          queryKey: forumsInfoQueryOptions().queryKey,
        })
        onGoneRef.current?.(
          data.type === 'forum/removed' ? 'removed' : 'deleted'
        )
        return
      }

      // The socket opened again after a drop, and what was sent meanwhile is
      // lost. The event names no forum, and a list may be keyed by the forum's
      // entity id, which this hook is not given, so every list and thread is
      // marked stale: only the ones on the page are fetched again.
      if (event.type === 'socket/reopen') {
        onSyncRef.current?.()
        onResyncRef.current?.()
        void queryClient.invalidateQueries({ queryKey: ['forum-posts'] })
        void queryClient.invalidateQueries({
          queryKey: [...forumsKeys.all, 'post'],
        })
        return
      }

      const forumId = data.forum

      // Reload this forum's lists of posts, keyed by fingerprint or entity id.
      const reloadList = () =>
        void queryClient.invalidateQueries({
          queryKey: ['forum-posts'],
          predicate: (query) => {
            const key = query.queryKey
            if (key[0] !== 'forum-posts') return false
            const queryForumId = key[1] as string | undefined
            if (!queryForumId) return false
            return queryForumId === forumKey || queryForumId === forumId
          },
        })

      // A brand-new top-level post: queue it behind the "new posts available"
      // pill instead of injecting it into the list under the reader. Other post
      // events (edit/delete/lock/pin/...) change the post they name where it
      // stands, so the queued ones stay out of the list until asked for.
      if (data.type === 'post/create' && onNewPostRef.current) {
        onNewPostRef.current(data.post)
        return
      }
      if (data.post) {
        if (data.type === 'post/delete' || data.type === 'post/remove') {
          onPostGoneRef.current?.(data.post)
        } else if (
          data.type === 'post/restore' &&
          !isListed(queryClient, data.post)
        ) {
          onNewPostRef.current?.(data.post)
        }
      }

      switch (data.type) {
        case 'post/create':
        case 'post/edit':
        case 'post/update':
        case 'post/delete':
        case 'post/lock':
        case 'post/pin':
        case 'post/remove':
        case 'post/restore':
        case 'post/status': // our own submission's outcome: clears the "Pending approval" badge
        case 'tag/add':
        case 'tag/remove':
          if (!applyFrame(queryClient, forumKey, data)) reloadList()
          if (data.post) {
            void queryClient.invalidateQueries({
              queryKey: forumsKeys.post(forumId, data.post),
            })
            if (forumKey && forumKey !== forumId) {
              void queryClient.invalidateQueries({
                queryKey: forumsKeys.post(forumKey, data.post),
              })
            }
          }
          break
        case 'comment/create':
        case 'comment/edit':
        case 'comment/update':
        case 'comment/delete':
        case 'comment/remove':
        case 'comment/restore':
        case 'comment/status':
          if (data.post) {
            void queryClient.invalidateQueries({
              queryKey: forumsKeys.post(forumId, data.post),
            })
            if (forumKey && forumKey !== forumId) {
              void queryClient.invalidateQueries({
                queryKey: forumsKeys.post(forumKey, data.post),
              })
            }
          }
          break
        case 'post/reject':
          // The forum owner refused the post; the Starlark handler has already
          // deleted the optimistic pending row. Surface the reason and take
          // the row out of the list.
          toast.error(rejectMessage(data.reason, 'post'))
          if (!applyFrame(queryClient, forumKey, data)) reloadList()
          break
        case 'comment/reject':
          // Same shape as post/reject: the owner refused the comment and the
          // Starlark handler has already deleted the optimistic pending row,
          // so the thread has to be refetched or it keeps showing it.
          toast.error(rejectMessage(data.reason, 'comment'))
          if (data.post) {
            void queryClient.invalidateQueries({
              queryKey: forumsKeys.post(forumId, data.post),
            })
            if (forumKey && forumKey !== forumId) {
              void queryClient.invalidateQueries({
                queryKey: forumsKeys.post(forumKey, data.post),
              })
            }
          }
          break
        case 'forum/update':
          // The owner finished pushing a fresh subscriber's initial content
          // (server flipped `populated`); re-run the route loader so the board
          // leaves its loading state and renders the now-complete forum.
          onSyncRef.current?.()
          break
        case 'forum/resynced':
          // This server pulled the whole forum from its owner again, so any
          // post or thread on the page may be out of date: the list, every
          // open thread of the forum and the route loader all load again.
          onResyncRef.current?.()
          reloadList()
          void queryClient.invalidateQueries({
            queryKey: [...forumsKeys.all, 'post', forumId],
          })
          if (forumKey && forumKey !== forumId) {
            void queryClient.invalidateQueries({
              queryKey: [...forumsKeys.all, 'post', forumKey],
            })
          }
          onSyncRef.current?.()
          break
      }
    }

    const unsubscribe = entityWebsocketManager.subscribe(
      forumKey,
      handleMessage
    )
    return unsubscribe
  }, [authReady, signedIn, identity, forumKey, queryClient]) // Note: userId NOT in deps - uses ref instead
}
