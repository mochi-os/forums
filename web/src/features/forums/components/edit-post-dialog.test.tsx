// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, expect, it, vi } from 'vitest'
import type { Post } from '@/api/types/posts'
import { EditPostDialog } from './edit-post-dialog'

function makePost(overrides: Partial<Post> = {}): Post {
  return {
    id: 'p1',
    forum: 'f1',
    member: 'author-1',
    name: 'Author One',
    title: 'Original title',
    body: 'Original body',
    comments: 0,
    up: 0,
    down: 0,
    created: 1_700_000_000,
    updated: 1_700_000_000,
    ...overrides,
  }
}

// Create the client once per test (outside any component render) so it stays
// stable across rerenders, and drive rerender through the same tree.
function renderHarness(post: Post) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  const tree = (p: Post) => (
    <QueryClientProvider client={client}>
      <I18nProvider i18n={i18n}>
        <EditPostDialog post={p} open onOpenChange={vi.fn()} onSave={vi.fn()} />
      </I18nProvider>
    </QueryClientProvider>
  )
  const utils = render(tree(post))
  return { ...utils, rerenderPost: (p: Post) => utils.rerender(tree(p)) }
}

describe('EditPostDialog draft persistence', () => {
  it('keeps the in-progress edit when the thread refetches the same post', async () => {
    const user = userEvent.setup()
    const { rerenderPost } = renderHarness(makePost())

    const title = screen.getByDisplayValue('Original title') as HTMLInputElement
    await user.clear(title)
    await user.type(title, 'My unsaved edit')
    expect(title.value).toBe('My unsaved edit')

    // A refetch hands back a fresh Post object with the SAME id (and even the
    // same server-side title). Negative control: keyed on object identity, the
    // reset effect fires and the field snaps back to "Original title".
    rerenderPost(makePost())

    expect(
      (screen.getByDisplayValue('My unsaved edit') as HTMLInputElement).value
    ).toBe('My unsaved edit')
    expect(screen.queryByDisplayValue('Original title')).toBeNull()
  })

  it('re-initialises when switched to a different post', async () => {
    const { rerenderPost } = renderHarness(makePost())
    expect(screen.getByDisplayValue('Original title')).toBeInTheDocument()

    rerenderPost(makePost({ id: 'p2', title: 'Second post' }))
    expect(screen.getByDisplayValue('Second post')).toBeInTheDocument()
  })
})

// The preview of an image already on the post is the forum's own attachment
// route, through attachmentUrl: the id encoded as one segment, and an id that
// cannot be one shown as a file rather than fetched from another path.
describe('EditPostDialog previews', () => {
  const image = (id: string, name: string) =>
    ({ id, name, type: 'image/png', size: 1 }) as unknown as NonNullable<
      Post['attachments']
    >[number]

  it('previews an image from its encoded id, and nothing for an id that is no segment', () => {
    renderHarness(
      makePost({
        attachments: [
          image('a?b', 'cat.png'),
          image('../x', 'climb.png'),
          image('..', 'evil.png'),
        ],
      })
    )
    expect(screen.getByAltText('cat.png').getAttribute('src')).toBe(
      '/f1/-/attachments/a%3Fb/thumbnail'
    )
    expect(screen.getByAltText('climb.png').getAttribute('src')).toBe(
      '/f1/-/attachments/..%2Fx/thumbnail'
    )
    expect(screen.queryByAltText('evil.png')).toBeNull()
    expect(screen.getByText('evil.png')).toBeInTheDocument()
  })
})

describe('EditPostDialog marks', () => {
  it('carries the language and a changed sensitive mark', async () => {
    const user = userEvent.setup()
    const onSave = vi.fn()
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    render(
      <QueryClientProvider client={client}>
        <I18nProvider i18n={i18n}>
          <EditPostDialog
            post={makePost({ sensitive: 1, language: 'fr' })}
            open
            onOpenChange={vi.fn()}
            onSave={onSave}
          />
        </I18nProvider>
      </QueryClientProvider>
    )

    const sensitive = screen.getByRole('switch', { name: 'Sensitive' })
    expect(sensitive).toBeChecked()
    await user.click(sensitive)
    // Only the mark changed: the save is not skipped as unchanged.
    await user.click(screen.getByRole('button', { name: 'Save changes' }))
    expect(onSave).toHaveBeenCalledTimes(1)
    expect(onSave.mock.calls[0][0]).toMatchObject({
      sensitive: false,
      language: 'fr',
    })
  })
})

// The link is part of what the dialog compares: one added on its own is a
// change, and an untouched post with a link is none.
describe('EditPostDialog link', () => {
  it('enables Save when only a link is added', async () => {
    const user = userEvent.setup()
    renderHarness(makePost())
    const save = screen.getByRole('button', { name: 'Save changes' })
    expect(save).toBeDisabled()
    await user.type(screen.getByLabelText('Link'), 'https://example.com/a')
    expect(save).toBeEnabled()
  })

  it('reports no change for a post that has a link, edited back as it was', async () => {
    const user = userEvent.setup()
    renderHarness(makePost({ url: 'https://example.com/a' }))
    // Typed and taken back, so the form has validated and only the compare
    // decides whether Save is offered.
    const title = screen.getByDisplayValue('Original title')
    await user.type(title, 'x')
    await user.type(title, '{Backspace}')
    expect(screen.getByRole('button', { name: 'Save changes' })).toBeDisabled()
  })
})

// A body is required only of a post with no link and no attachment, as the
// server requires it: a link post made with no words (as a Lemmy app makes
// one) can be edited.
describe('EditPostDialog body', () => {
  it('saves a link post that has no body', async () => {
    const user = userEvent.setup()
    renderHarness(makePost({ body: '', url: 'https://example.com/a' }))
    const title = screen.getByDisplayValue('Original title')
    await user.type(title, ' again')
    expect(
      await screen.findByRole('button', { name: 'Save changes' })
    ).toBeEnabled()
  })

  it('still requires a body of a post with no link and no attachment', async () => {
    const user = userEvent.setup()
    renderHarness(makePost())
    const body = screen.getByDisplayValue('Original body')
    await user.clear(body)
    expect(screen.getByRole('button', { name: 'Save changes' })).toBeDisabled()
  })
})
