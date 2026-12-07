// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, render, screen } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { loadSaved } from '@/lib/saved'
import { ForumsLayout } from './forums-layout'

const state = vi.hoisted(() => ({ signedIn: true, domain: false }))

vi.mock('@/hooks/use-forums-queries', () => ({
  useForumsInfo: () => ({
    data: { data: { forums: [] } },
    isLoading: false,
    error: null,
    refetch: vi.fn(),
  }),
  useCreatePost: () => ({ mutate: vi.fn(), reset: vi.fn() }),
}))
vi.mock('@/lib/saved', () => ({ loadSaved: vi.fn() }))
vi.mock('@/features/forums/components/create-forum-dialog', () => ({
  CreateForumDialog: () => null,
}))
vi.mock('@/features/forums/components/create-post-dialog', () => ({
  CreatePostDialog: () => null,
}))
vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  AuthenticatedLayout: () => null,
  CommandMenu: () => <div data-testid='command-menu' />,
  useAuthStore: (select: (s: { isAuthenticated: boolean }) => unknown) =>
    select({ isAuthenticated: state.signedIn }),
  isDomainEntityRouting: () => state.domain,
}))

beforeEach(() => {
  i18n.loadAndActivate({ locale: 'en', messages: {} })
  vi.mocked(loadSaved).mockClear()
  state.signedIn = true
  state.domain = false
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

describe('forums layout', () => {
  it('mounts the command menu itself, under the router it navigates with', async () => {
    render(
      <I18nProvider i18n={i18n}>
        <ForumsLayout />
      </I18nProvider>
    )
    await act(async () => {})

    expect(screen.getByTestId('command-menu')).toBeInTheDocument()
  })
})
