// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, render } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { SidebarData } from '@mochi/web'
import { loadSaved } from '@/lib/saved'
import { ForumsLayout } from './forums-layout'

const state = vi.hoisted(() => ({
  signedIn: true,
  domain: false,
  error: null as Error | null,
  refetch: vi.fn(),
  toast: vi.fn(),
  sidebar: null as SidebarData | null,
}))

vi.mock('@/hooks/use-forums-queries', () => ({
  useForumsInfo: () => ({
    data: { data: { forums: [] } },
    isLoading: false,
    error: state.error,
    refetch: state.refetch,
  }),
  useCreatePost: () => ({ mutate: vi.fn(), reset: vi.fn(), forget: vi.fn() }),
}))
vi.mock('@/lib/saved', () => ({ loadSaved: vi.fn() }))
vi.mock('@/features/forums/components/create-forum-dialog', () => ({
  CreateForumDialog: () => null,
}))
vi.mock('@/features/forums/components/create-post-dialog', () => ({
  CreatePostDialog: () => null,
  usePreloadPostForm: () => {},
}))
vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  AuthenticatedLayout: ({ sidebarData }: { sidebarData: SidebarData }) => {
    state.sidebar = sidebarData
    return null
  },
  useAuthStore: (select: (s: { isAuthenticated: boolean }) => unknown) =>
    select({ isAuthenticated: state.signedIn }),
  isDomainEntityRouting: () => state.domain,
  toast: { error: state.toast },
}))

beforeEach(() => {
  i18n.loadAndActivate({ locale: 'en', messages: {} })
  vi.mocked(loadSaved).mockClear()
  state.signedIn = true
  state.domain = false
  state.error = null
  state.refetch.mockReset()
  state.toast.mockReset()
  state.sidebar = null
})

function mount() {
  render(
    <I18nProvider i18n={i18n}>
      <ForumsLayout />
    </I18nProvider>
  )
}

// The saved list is a class action of the app's own path: asked for a
// signed-in reader there, never for an anonymous visitor (always refused)
// or on a forum's domain (which answers -/x from the forum's own actions).
describe('forums layout saved list', () => {
  it('loads it for a signed-in reader on the app path', async () => {
    mount()
    await act(async () => {})
    expect(loadSaved).toHaveBeenCalledTimes(1)
  })

  it('does not ask for it for an anonymous visitor', async () => {
    state.signedIn = false
    mount()
    await act(async () => {})
    expect(loadSaved).not.toHaveBeenCalled()
  })

  it('does not ask for it on a forum domain', async () => {
    state.domain = true
    mount()
    await act(async () => {})
    expect(loadSaved).not.toHaveBeenCalled()
  })
})

// A forum list that failed to load says why beside its retry, and a retry
// that fails again says why as it fails.
describe('forums layout failed list', () => {
  it('shows the reason on the retry item, and toasts it when a retry fails', async () => {
    state.error = new Error('The server is busy')
    state.refetch.mockResolvedValue({ error: new Error('Still busy') })
    mount()
    await act(async () => {})
    const retry = state.sidebar?.navGroups[0]?.items.find(
      (item) => item.id === 'retry-forums-load'
    )
    expect(retry?.meta).toBe('The server is busy')
    await act(async () => {
      ;(retry as { onClick: () => void }).onClick()
    })
    expect(state.refetch).toHaveBeenCalledTimes(1)
    expect(state.toast).toHaveBeenCalledWith('Still busy')
  })
})
