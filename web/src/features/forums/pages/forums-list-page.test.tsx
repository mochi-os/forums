// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { useAuthStore } from '@mochi/web'
import { render, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import forumsApi from '@/api/forums'
import { ForumsListPage } from './forums-list-page'

vi.mock('@/api/forums', () => ({
  default: {
    getForumsInfo: vi.fn(async () => ({
      data: { entity: false, forums: [], settings: { sort: 'top' } },
    })),
    listForums: vi.fn(async () => ({ data: { forums: [], posts: [] } })),
  },
}))

vi.mock('@tanstack/react-router', () => ({ useNavigate: () => vi.fn() }))
vi.mock('@/context/sidebar-context', () => ({
  useSidebarContext: () => ({ openForumDialog: vi.fn() }),
}))
vi.mock('@/components/options-menu', () => ({ OptionsMenu: () => null }))
vi.mock('../components/forum-overview', () => ({ ForumOverview: () => null }))

beforeEach(() => {
  useAuthStore.setState({ isAuthenticated: true })
  i18n.loadAndActivate({ locale: 'en', messages: {} })
})

// The saved default sort is the layout's information, held before the list
// is asked for: the list is asked for once, in that order, rather than in the
// server's default and then again.
describe('all forums list', () => {
  it('asks for the posts once, in the saved sort', async () => {
    const queries = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    render(
      <QueryClientProvider client={queries}>
        <I18nProvider i18n={i18n}>
          <ForumsListPage />
        </I18nProvider>
      </QueryClientProvider>
    )
    await waitFor(() => expect(forumsApi.listForums).toHaveBeenCalled())
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(forumsApi.listForums).toHaveBeenCalledTimes(1)
    expect(forumsApi.listForums).toHaveBeenCalledWith('top')
  })
})
