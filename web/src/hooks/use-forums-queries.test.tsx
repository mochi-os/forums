// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { renderHook, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import forumsApi from '@/api/forums'
import { useForumMembership } from './use-forums-queries'

const state = vi.hoisted(() => ({ signedIn: true, domain: false }))

vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  useAuthStore: (select: (s: { isAuthenticated: boolean }) => unknown) =>
    select({ isAuthenticated: state.signedIn }),
  isDomainEntityRouting: () => state.domain,
}))

beforeEach(() => {
  state.signedIn = true
  state.domain = false
  vi.mocked(forumsApi.getForumsInfo).mockClear()
})

vi.mock('@/api/forums', () => ({
  default: {
    getForumsInfo: vi.fn(async () => ({
      data: {
        entity: false,
        forums: [{ id: 'f1', name: 'Held' }],
        settings: { sort: 'top' },
      },
    })),
    listForums: vi.fn(async () => ({ data: { forums: [], posts: [] } })),
  },
}))

function wrapper({ children }: { children: ReactNode }) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  return <QueryClientProvider client={client}>{children}</QueryClientProvider>
}

describe('useForumMembership', () => {
  it('answers from the information query, never the post listing', async () => {
    const held = renderHook(() => useForumMembership('f1'), { wrapper })
    await waitFor(() => expect(held.result.current.isLoading).toBe(false))
    expect(held.result.current.isSubscribed).toBe(true)
    expect(held.result.current.defaultSort).toBe('top')

    const foreign = renderHook(() => useForumMembership('f2'), { wrapper })
    await waitFor(() => expect(foreign.result.current.isLoading).toBe(false))
    expect(foreign.result.current.isSubscribed).toBe(false)

    expect(forumsApi.getForumsInfo).toHaveBeenCalled()
    expect(forumsApi.listForums).not.toHaveBeenCalled()
  })

  // The class information action is not public: an anonymous visitor on the
  // app's path is never asked it, where on a forum's domain it is the forum's
  // own public action.
  it('does not ask the information of an anonymous visitor on the app path', async () => {
    state.signedIn = false
    const anonymous = renderHook(() => useForumMembership('f1'), { wrapper })
    await waitFor(() => expect(anonymous.result.current.isLoading).toBe(false))
    expect(anonymous.result.current.isSubscribed).toBe(false)
    expect(forumsApi.getForumsInfo).not.toHaveBeenCalled()
  })

  it('asks it of an anonymous visitor on a forum domain', async () => {
    state.signedIn = false
    state.domain = true
    renderHook(() => useForumMembership('f1'), { wrapper })
    await waitFor(() => expect(forumsApi.getForumsInfo).toHaveBeenCalled())
  })

  // On a forum's domain the information is the forum's entity action, which
  // carries no list of forums: it says itself whether the caller holds it.
  it('answers from the entity information on a forum domain', async () => {
    state.domain = true
    vi.mocked(forumsApi.getForumsInfo).mockResolvedValueOnce({
      data: {
        entity: true,
        forum: { id: 'f1', name: 'Held' },
        permissions: { view: true, post: true, manage: false },
        fingerprint: 'abc-def-ghi',
        held: true,
        settings: { sort: 'new' },
      },
    } as never)
    const held = renderHook(() => useForumMembership('f1'), { wrapper })
    await waitFor(() => expect(held.result.current.isLoading).toBe(false))
    expect(held.result.current.isSubscribed).toBe(true)
    expect(held.result.current.defaultSort).toBe('new')
  })

  it('does not take the entity information of an anonymous reader as held', async () => {
    state.signedIn = false
    state.domain = true
    vi.mocked(forumsApi.getForumsInfo).mockResolvedValueOnce({
      data: {
        entity: true,
        forum: { id: 'f1', name: 'Held' },
        permissions: { view: true, post: false, manage: false },
        fingerprint: 'abc-def-ghi',
        held: false,
      },
    } as never)
    const anonymous = renderHook(() => useForumMembership('f1'), { wrapper })
    await waitFor(() => expect(anonymous.result.current.isLoading).toBe(false))
    expect(anonymous.result.current.isSubscribed).toBe(false)
    expect(anonymous.result.current.defaultSort).toBe('')
  })
})
