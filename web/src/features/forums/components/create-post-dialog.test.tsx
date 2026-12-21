// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, render, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest'
import { CreatePostDialog } from './create-post-dialog'

// Radix's select reads pointer capture and scrolls its item into view, which
// jsdom has not got.
beforeAll(() => {
  Element.prototype.hasPointerCapture ??= () => false
  Element.prototype.releasePointerCapture ??= () => {}
  Element.prototype.scrollIntoView ??= () => {}
})

// The form's packages load once, here, rather than in the first test to open
// the dialog, whose 5 seconds they would otherwise spend.
beforeAll(() => import('./create-post-form-packages'), 60_000)

// Pasted rather than typed: typing re-renders the form once a character, and
// what these tests send does not depend on how it was entered.
async function fill(
  user: ReturnType<typeof userEvent.setup>,
  field: HTMLElement,
  text: string
) {
  await user.click(field)
  await user.paste(text)
}

function renderDialog(
  onCreate = vi.fn(),
  destination?: { community: string; account: string },
  { isSuccess = false, onOpenChange = vi.fn() } = {}
) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  render(
    <QueryClientProvider client={client}>
      <I18nProvider i18n={i18n}>
        <CreatePostDialog
          forumId='f1'
          destination={destination}
          onCreate={onCreate}
          open
          onOpenChange={onOpenChange}
          isSuccess={isSuccess}
          hideTrigger
        />
      </I18nProvider>
    </QueryClientProvider>
  )
  return onCreate
}

describe('CreatePostDialog marks', () => {
  it('sends the sensitive mark and the language chosen', async () => {
    const user = userEvent.setup()
    const onCreate = renderDialog()
    // The form loads when the dialog first opens
    await fill(user, await screen.findByLabelText('Title'), 'A title')
    await fill(user, screen.getByLabelText('Content'), 'A body')
    await user.click(screen.getByRole('switch', { name: 'Sensitive' }))
    await user.click(screen.getByRole('combobox', { name: 'Language' }))
    // Within the list, by its text: a role query by name works out the name
    // of each of the hundred languages, which takes a second.
    const languages = await screen.findByRole('listbox')
    await user.click(within(languages).getByText('Français'))
    await user.click(screen.getByRole('button', { name: 'Publish post' }))

    expect(onCreate).toHaveBeenCalledTimes(1)
    expect(onCreate.mock.calls[0][0]).toMatchObject({
      forum: 'f1',
      title: 'A title',
      body: 'A body',
      sensitive: true,
      language: 'fr',
    })
  })

  it('sends neither mark by default', async () => {
    const user = userEvent.setup()
    const onCreate = renderDialog()
    // The form loads when the dialog first opens
    await fill(user, await screen.findByLabelText('Title'), 'A title')
    await fill(user, screen.getByLabelText('Content'), 'A body')
    await user.click(screen.getByRole('button', { name: 'Publish post' }))

    expect(onCreate.mock.calls[0][0].sensitive).toBeUndefined()
    expect(onCreate.mock.calls[0][0].language).toBeUndefined()
  })
})

// The form loads after the dialog opens and mounts with each open, while the
// dialog decides how it closes.
describe('CreatePostDialog form loading', () => {
  it('asks before discarding a draft', async () => {
    const user = userEvent.setup()
    const onOpenChange = vi.fn()
    renderDialog(vi.fn(), undefined, { onOpenChange })
    await user.type(await screen.findByLabelText('Title'), 'A title')
    await user.keyboard('{Escape}')

    expect(await screen.findByText('Discard draft?')).toBeInTheDocument()
    expect(onOpenChange).not.toHaveBeenCalledWith(false)
  })

  it('stays open when the last post already succeeded', async () => {
    const onOpenChange = vi.fn()
    renderDialog(vi.fn(), undefined, { isSuccess: true, onOpenChange })
    await screen.findByLabelText('Title')

    expect(onOpenChange).not.toHaveBeenCalledWith(false)
  })
})

// ResponsiveDialog is a dialog at 768px and over and a drawer below, and the
// swap remounts what it holds: turning a phone on its side must not lose what
// was typed.
describe('CreatePostDialog draft', () => {
  // The attachment grid animates with the Web Animations API, which jsdom
  // has not got; a throw from it lands outside the test and fails the run.
  const animate = Element.prototype.animate
  beforeAll(() => {
    Element.prototype.animate = vi.fn(() => ({
      cancel: vi.fn(),
      finish: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      finished: Promise.resolve(),
    })) as unknown as Element['animate']
  })
  afterAll(() => {
    Element.prototype.animate = animate
  })

  function resize(width: number) {
    act(() => {
      Object.defineProperty(window, 'innerWidth', {
        configurable: true,
        value: width,
      })
      window.dispatchEvent(new Event('resize'))
    })
  }

  it('keeps what was typed when the dialog turns into a drawer', async () => {
    const user = userEvent.setup()
    const width = window.innerWidth
    renderDialog()
    try {
      const title = await screen.findByLabelText('Title')
      await user.type(title, 'A title')
      await user.type(screen.getByLabelText('Content'), 'A body')
      const input =
        document.querySelector<HTMLInputElement>('input[type="file"]')!
      await user.upload(
        input,
        new File(['notes'], 'notes.txt', { type: 'text/plain' })
      )
      expect(await screen.findByText('notes.txt')).toBeInTheDocument()
      resize(500)
      expect(screen.getByLabelText('Title')).not.toBe(title)
      expect(screen.getByLabelText('Title')).toHaveValue('A title')
      expect(screen.getByLabelText('Content')).toHaveValue('A body')
      expect(screen.getByText('notes.txt')).toBeInTheDocument()
    } finally {
      resize(width)
    }
  })
})

// A post in a community on another network always goes to its server, as the
// linked account, so the composer says where and as whom.
describe('CreatePostDialog destination', () => {
  it('names the community and the account in a community forum', () => {
    renderDialog(vi.fn(), {
      community: '!test@lemmy.example',
      account: '@amy@lemmy.example',
    })
    expect(
      screen.getByText('Posts to !test@lemmy.example as @amy@lemmy.example')
    ).toBeInTheDocument()
  })

  it('says nothing in a forum of ours', () => {
    renderDialog()
    expect(screen.queryByText(/^Posts to /)).not.toBeInTheDocument()
  })
})
