// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { LemmyAccounts } from './lemmy-accounts'

const api = vi.hoisted(() => ({
  listAccounts: vi.fn(),
  addCommunities: vi.fn(),
  importCommunities: vi.fn(),
}))
const toasts = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }))

vi.mock('@/api/forums', () => ({ default: api }))
vi.mock('@mochi/web', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@mochi/web')>()),
  toast: toasts,
}))

function renderAccounts() {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  render(
    <QueryClientProvider client={client}>
      <I18nProvider i18n={i18n}>
        <LemmyAccounts />
      </I18nProvider>
    </QueryClientProvider>
  )
}

// Only the button clicked spins; the account's other one waits, as both write
// its communities.
describe('LemmyAccounts', () => {
  beforeEach(() => {
    i18n.load('en', {})
    i18n.activate('en')
    toasts.success.mockClear()
    api.listAccounts.mockResolvedValue([
      { id: 'l1', type: 'lemmy', identifier: 'me@lemmy.example' },
    ])
  })

  // Each count agrees with its own noun, in the user's number format, and the
  // three are joined as the language joins a list.
  it.each([
    [false, 'Imported 1 community, 2 blocks, and 1,234 saved posts'],
    [
      true,
      'Imported 1 community, 2 blocks, and 1,234 saved posts so far; the rest follow',
    ],
  ])('tells of an import, more to come: %s', async (more, told) => {
    api.importCommunities.mockResolvedValue({
      communities: 1,
      blocks: 2,
      saved: 1234,
      more,
    })
    const user = userEvent.setup()
    renderAccounts()

    await user.click(
      await screen.findByRole('button', { name: 'Import settings' })
    )
    await vi.waitFor(() => expect(toasts.success).toHaveBeenCalledWith(told))
  })

  it.each([
    ['Add communities', 'Import settings'],
    ['Import settings', 'Add communities'],
  ])(
    'spins %s alone while it runs, with %s waiting',
    async (clicked, other) => {
      let finish: (value: unknown) => void = () => {}
      const running = new Promise((resolve) => (finish = resolve))
      api.addCommunities.mockReturnValue(running)
      api.importCommunities.mockReturnValue(running)
      const user = userEvent.setup()
      renderAccounts()

      await user.click(await screen.findByRole('button', { name: clicked }))
      const pressed = screen.getByRole('button', { name: clicked })
      const waiting = screen.getByRole('button', { name: other })
      expect(pressed).toHaveAttribute('aria-busy', 'true')
      expect(waiting).not.toHaveAttribute('aria-busy')
      expect(waiting).toBeDisabled()

      await act(async () => {
        finish({ added: 0, communities: 0, blocks: 0, saved: 0, more: false })
        await running
      })
      expect(screen.getByRole('button', { name: other })).toBeEnabled()
    }
  )
})
