// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { InfiniteData, QueryClient } from '@tanstack/react-query'
import forumsApi from '@/api/forums'
import type { Post } from '@/api/types/posts'
import { getErrorStatus } from './errors'

type Lists = InfiniteData<{ posts: Post[] }>

const LISTS = { queryKey: ['forum-posts'] }

// One fetch for a burst of frames about a post: tagging sends one per tag.
const PAUSE = 200

// The latest fetch asked for of each post, from the frame until its answer.
const pending = new Map<string, ReturnType<typeof setTimeout>>()

/** A frame from a forum's websocket, as far as the cached lists care. */
interface PostFrame {
  type: string
  post?: string
}

/**
 * Apply a frame about one post of `forum` to the cached post lists: the post
 * is fetched again and changed where it stands, or taken out when it is gone.
 * Reloading the list for it instead would put the posts waiting behind the
 * "new posts" count into the list under the reader. False when the frame is
 * not about a post the lists hold, and they have to be reloaded.
 */
export function applyFrame(
  client: QueryClient,
  forum: string,
  frame: PostFrame
): boolean {
  if (!frame.post) return false
  switch (frame.type) {
    case 'post/delete':
    case 'post/reject':
      change(client, frame.post, () => undefined)
      return true
    case 'post/edit':
    case 'post/update':
    case 'post/lock':
    case 'post/pin':
    case 'post/remove':
    case 'post/restore':
    case 'post/status':
    case 'tag/add':
    case 'tag/remove':
      patchPost(client, forum, frame.post)
      return true
  }
  return false
}

/** Whether a list on the page holds `post`. */
export function isListed(client: QueryClient, post: string): boolean {
  return client
    .getQueriesData<Lists>({ ...LISTS, type: 'active' })
    .some(([, lists]) => holds(lists, post))
}

function holds(lists: Lists | undefined, post: string): boolean {
  return !!lists?.pages?.some((page) =>
    page.posts.some((item) => item.id === post)
  )
}

/** Fetch `post` again, after a pause, and change it in the lists that hold it. */
function patchPost(client: QueryClient, forum: string, post: string) {
  clearTimeout(pending.get(post))
  const turn = setTimeout(() => void fold(client, forum, post, turn), PAUSE)
  pending.set(post, turn)
}

async function fold(
  client: QueryClient,
  forum: string,
  post: string,
  turn: ReturnType<typeof setTimeout>
) {
  const listed = client
    .getQueriesData<Lists>(LISTS)
    .some(([, lists]) => holds(lists, post))
  let edit: ((item: Post) => Post | undefined) | undefined
  // A list being fetched may be about to hold the post as it was.
  if (listed || client.isFetching(LISTS) > 0) {
    try {
      const response = await forumsApi.viewPost({ forum, post, listed: true })
      const fresh = response.data?.post
      if (fresh) edit = (item) => merge(item, fresh)
    } catch (error) {
      // Removed, and no longer this reader's to see. After any other failure
      // the post keeps what it showed.
      if (getErrorStatus(error) === 404) edit = () => undefined
    }
  }
  // A later frame about the post has its own fetch on the way.
  if (pending.get(post) !== turn) return
  pending.delete(post)
  if (edit) change(client, post, edit)
}

/**
 * Change `post` in every list that holds it to what `edit` makes of it, or
 * take it out where that is nothing. A list being fetched is changed again
 * once it lands: the answer may have been read before the change, and a next
 * page joins the pages as they were when it was asked for.
 */
function change(
  client: QueryClient,
  post: string,
  edit: (item: Post) => Post | undefined
) {
  const apply = () => {
    client.setQueriesData<Lists>(LISTS, (lists) => {
      if (!lists || !holds(lists, post)) return undefined
      return {
        ...lists,
        pages: lists.pages.map((page) => ({
          ...page,
          posts: page.posts.flatMap((item) =>
            item.id === post ? (edit(item) ?? []) : item
          ),
        })),
      }
    })
  }
  apply()
  for (const query of client
    .getQueryCache()
    .findAll({ ...LISTS, fetchStatus: 'fetching' })) {
    query.promise?.then(apply, () => {})
  }
}

/**
 * The post as `fresh` has it, over the list's own copy. The list keeps only
 * what a post fetched by itself does not carry: the forum it is shown under,
 * and why its order by relevance put it there.
 */
function merge(listed: Post, fresh: Post): Post {
  return {
    ...fresh,
    fingerprint: fresh.fingerprint ?? listed.fingerprint,
    forumName: fresh.forumName ?? listed.forumName,
    forumServer: fresh.forumServer ?? listed.forumServer,
    matches: listed.matches,
  }
}
