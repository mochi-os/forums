// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { renderHook } from '@testing-library/react'
import { describe, expect, it, vi, beforeEach } from 'vitest'
import { useForumWebsocket } from './use-forum-websocket'
import { forumsKeys } from './use-forums-queries'

const { subscribe, auth } = vi.hoisted(() => ({
  subscribe: vi.fn(),
  auth: { isInitialized: true, isAuthenticated: true, token: 'token' },
}))

vi.mock('@mochi/web', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@mochi/web')>()),
  useAuthStore: (selector: (state: unknown) => unknown) => selector(auth),
  entityWebsocketManager: { subscribe },
}))

type Handler = (event: Record<string, unknown>) => void

beforeEach(() => {
  vi.clearAllMocks()
  subscribe.mockReturnValue(() => {})
})

// The server sends forum/resynced once it has pulled the whole forum from its
// owner again, so the list and any open thread may be out of date.
describe('useForumWebsocket after a resync', () => {
  it('reloads the list, the forum threads and the page', () => {
    const client = new QueryClient()
    const stale = (key: readonly unknown[]) => {
      client.setQueryData(key, {})
      return () => client.getQueryState(key)?.isInvalidated
    }
    const list = stale(['forum-posts', 'fp1', 'new'])
    const thread = stale(forumsKeys.post('forum-1', 'p1'))
    const byFingerprint = stale(forumsKeys.post('fp1', 'p2'))
    const otherList = stale(['forum-posts', 'fp2', 'new'])
    const otherThread = stale(forumsKeys.post('forum-2', 'p3'))
    const onSync = vi.fn()
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={client}>{children}</QueryClientProvider>
    )
    renderHook(() => useForumWebsocket('fp1', 'me', vi.fn(), onSync), {
      wrapper,
    })
    const handle = subscribe.mock.calls[0][1] as Handler

    handle({ type: 'forum/resynced', forum: 'forum-1' })

    expect(onSync).toHaveBeenCalledTimes(1)
    expect([list(), thread(), byFingerprint()]).toEqual([true, true, true])
    expect([otherList(), otherThread()]).toEqual([false, false])
  })

  // The page stops counting new posts on a resync. A forum/update, sent when
  // the member count changes too, leaves the list as it was, so posts still
  // waiting must stay counted.
  it('tells the page of a resync, and not of a forum/update', () => {
    const client = new QueryClient()
    const onSync = vi.fn()
    const onResync = vi.fn()
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={client}>{children}</QueryClientProvider>
    )
    renderHook(
      () =>
        useForumWebsocket('fp1', 'me', vi.fn(), onSync, undefined, onResync),
      { wrapper }
    )
    const handle = subscribe.mock.calls[0][1] as Handler

    handle({ type: 'forum/update', forum: 'forum-1' })
    expect(onSync).toHaveBeenCalledTimes(1)
    expect(onResync).not.toHaveBeenCalled()

    handle({ type: 'forum/resynced', forum: 'forum-1' })
    expect(onResync).toHaveBeenCalledTimes(1)
  })
})
