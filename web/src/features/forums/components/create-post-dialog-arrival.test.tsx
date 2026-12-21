// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { render, screen, waitFor, within } from '@testing-library/react'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import { CreatePostDialog } from './create-post-dialog'

// Its own file: the form's packages load once per module, and here they are
// held until the dialog is open.
const state = vi.hoisted(() => {
  let release = () => {}
  const arrived = new Promise<void>((resolve) => {
    release = resolve
  })
  return { arrived, release: () => release() }
})

vi.mock('./create-post-form-packages', async (importOriginal) => {
  await state.arrived
  return importOriginal()
})

beforeAll(() => {
  Element.prototype.hasPointerCapture ??= () => false
  Element.prototype.releasePointerCapture ??= () => {}
  Element.prototype.scrollIntoView ??= () => {}
})

describe('CreatePostDialog while its form loads', () => {
  it('gives the form the focus as it arrives in the open dialog', async () => {
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    render(
      <QueryClientProvider client={client}>
        <I18nProvider i18n={i18n}>
          <CreatePostDialog
            forumId='f1'
            onCreate={vi.fn()}
            open
            onOpenChange={vi.fn()}
            hideTrigger
          />
        </I18nProvider>
      </QueryClientProvider>
    )
    const dialog = await screen.findByRole('dialog', { name: 'New post' })
    // CONTROL: waiting, the dialog gave the focus to its close button.
    await waitFor(() =>
      expect(document.activeElement).toBe(
        within(dialog).getByRole('button', { name: 'Close' })
      )
    )

    state.release()

    // THE POINT: the form's first field has it once the form is here.
    const title = await within(dialog).findByLabelText('Title')
    await waitFor(() => expect(document.activeElement).toBe(title))
  })
})
