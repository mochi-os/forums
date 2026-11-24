// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, render, screen } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { ForumsLayout } from './forums-layout'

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
}))

beforeEach(() => {
  i18n.loadAndActivate({ locale: 'en', messages: {} })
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
