// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import {
  QueryClient,
  QueryClientProvider,
  useQuery,
} from '@tanstack/react-query'
import { usePendingItems } from '@mochi/web'
import { act, renderHook } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { useForumWebsocket } from './use-forum-websocket'
import { forumsKeys } from './use-forums-queries'

const { subscribe, auth, viewPost } = vi.hoisted(() => ({
  subscribe: vi.fn(),
  auth: { isInitialized: true, isAuthenticated: true, token: 'token' },
  viewPost: vi.fn(),
}))

vi.mock('@/api/forums', () => ({ default: { viewPost } }))
vi.mock('@mochi/web', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@mochi/web')>()),
  useAuthStore: (selector: (state: unknown) => unknown) => selector(auth),
  entityWebsocketManager: { subscribe },
}))

type Frame = Record<string, unknown>

const LIST = ['forum-posts', 'forum-1', { sort: 'new' }]
const THREAD = forumsKeys.post('forum-1', 'p1')

/** The forum page as it counts posts, over a list that holds only p1. */
function mount() {
  const client = new QueryClient()
  const lists = { pages: [{ posts: [{ id: 'p1' }] }], pageParams: [undefined] }
  const load = vi.fn().mockResolvedValue(lists)
  client.setQueryData(LIST, lists)
  client.setQueryData(THREAD, {})
  const wrapper = ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  )
  const { result } = renderHook(
    () => {
      useQuery({ queryKey: LIST, queryFn: load, staleTime: Infinity })
      const waiting = usePendingItems()
      useForumWebsocket(
        'fp1',
        'me',
        waiting.add,
        undefined,
        undefined,
        undefined,
        waiting.remove
      )
      return waiting.count
    },
    { wrapper }
  )
  const handle = subscribe.mock.calls[0][1] as (frame: Frame) => void
  return {
    client,
    load,
    count: () => result.current,
    send: (type: string, post?: string) =>
      act(() => handle({ type, forum: 'forum-1', post, sender: 'other' })),
  }
}

beforeEach(() => {
  vi.clearAllMocks()
  subscribe.mockReturnValue(() => {})
  viewPost.mockResolvedValue({ data: { post: { id: 'p1' } } })
})

describe('posts waiting behind the count', () => {
  it.each([
    'post/edit',
    'post/update',
    'post/lock',
    'post/pin',
    'post/remove',
    'post/restore',
    'post/status',
    'post/delete',
    'post/reject',
    'tag/add',
    'tag/remove',
  ])('stay out of the list and counted through %s', (type) => {
    const page = mount()
    page.send('post/create', 'p2')

    page.send(type, 'p1')

    expect(page.load).not.toHaveBeenCalled()
    expect(page.count()).toBe(1)
  })

  it('are not brought in by a frame about one of them', () => {
    const page = mount()
    page.send('post/create', 'p2')
    page.send('tag/add', 'p2')
    expect(page.load).not.toHaveBeenCalled()
    expect(page.count()).toBe(1)
  })

  it('are no longer counted once deleted or removed, and are again when restored', () => {
    const page = mount()
    page.send('post/create', 'p2')
    page.send('post/create', 'p3')
    page.send('post/delete', 'p2')
    expect(page.count()).toBe(1)
    page.send('post/remove', 'p3')
    expect(page.count()).toBe(0)
    page.send('post/restore', 'p3')
    expect(page.count()).toBe(1)
  })

  it('leave the open thread to load again', () => {
    const page = mount()
    page.send('post/edit', 'p1')
    expect(page.client.getQueryState(THREAD)?.isInvalidated).toBe(true)
  })

  it('come in with a reload for a frame that names no post', () => {
    const page = mount()
    page.send('post/edit')
    expect(page.load).toHaveBeenCalledTimes(1)
  })
})
