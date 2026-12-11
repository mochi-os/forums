// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { ReportDialog } from './report-dialog'

beforeEach(() => {
  i18n.loadAndActivate({ locale: 'en', messages: {} })
})

// The thread opens and closes the dialog through its own state, so an opening
// after a report was sent starts empty rather than one click from sending the
// last report's reason against the next comment.
describe('ReportDialog', () => {
  it('opens empty after the parent closed it with a report filled in', async () => {
    const user = userEvent.setup()
    const tree = (open: boolean) => (
      <I18nProvider i18n={i18n}>
        <ReportDialog
          open={open}
          onOpenChange={vi.fn()}
          onSubmit={vi.fn()}
          contentType='comment'
        />
      </I18nProvider>
    )
    const { rerender } = render(tree(true))
    await user.click(screen.getByRole('radio', { name: 'Spam' }))
    await user.type(screen.getByRole('textbox'), 'first report')
    expect(screen.getByRole('radio', { name: 'Spam' })).toBeChecked()

    rerender(tree(false))
    rerender(tree(true))

    expect(screen.getByRole('radio', { name: 'Spam' })).not.toBeChecked()
    expect(screen.getByRole('textbox')).toHaveValue('')
  })
})
