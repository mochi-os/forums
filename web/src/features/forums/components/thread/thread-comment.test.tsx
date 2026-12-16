// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { ThreadComment, type ThreadCommentType } from './thread-comment'

// Radix's menu reads pointer capture and scrolls items into view, which
// jsdom has not got.
beforeAll(() => {
  Element.prototype.hasPointerCapture ??= () => false
  Element.prototype.releasePointerCapture ??= () => {}
  Element.prototype.scrollIntoView ??= () => {}
})

beforeEach(() => {
  i18n.loadAndActivate({ locale: 'en', messages: {} })
})

const comment = {
  id: 'c1',
  forum: 'f1',
  post: 'p1',
  parent: '',
  member: 'me',
  name: 'Me',
  body: 'first words',
  up: 0,
  down: 0,
  created: 1,
  children: [],
  can_vote: true,
  can_comment: true,
  mentions: '["kept"]',
} as ThreadCommentType

const ann = { id: 'ann', name: 'Ann' }

function mount(props: Partial<Parameters<typeof ThreadComment>[0]>) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  render(
    <QueryClientProvider client={client}>
      <I18nProvider i18n={i18n}>
        <ThreadComment
          comment={comment}
          onVote={() => {}}
          canEdit={() => true}
          currentUserId='me'
          onSearchPeople={async () => [ann]}
          {...props}
        />
      </I18nProvider>
    </QueryClientProvider>
  )
}

async function startEdit() {
  const user = userEvent.setup()
  await user.click(screen.getByRole('button', { name: 'More options' }))
  await user.click(await screen.findByRole('menuitem', { name: 'Edit' }))
  return screen.getByDisplayValue('first words') as HTMLTextAreaElement
}

// The editor closes only once the edit is saved: a failed save leaves the
// edited text in it to try again.
describe('ThreadComment edit', () => {
  it('keeps the edit open when the save fails, and closes it once saved', async () => {
    const onEdit = vi
      .fn()
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce({})
    mount({ onEdit })
    const editor = await startEdit()
    fireEvent.change(editor, { target: { value: 'second words' } })

    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() => expect(onEdit).toHaveBeenCalledTimes(1))
    expect(screen.getByDisplayValue('second words')).toBeTruthy()

    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() => expect(onEdit).toHaveBeenCalledTimes(2))
    await waitFor(() =>
      expect(screen.queryByDisplayValue('second words')).toBeNull()
    )
  })

  // An edit that picks someone sends their id with those the comment kept;
  // one that picks no one sends none, and the kept ids stand.
  it('sends the people an edit picks beside those the comment kept', async () => {
    const onEdit = vi.fn().mockResolvedValue({})
    mount({ onEdit })
    const editor = await startEdit()
    fireEvent.change(editor, { target: { value: 'first words @An' } })
    await screen.findByText('Ann')
    fireEvent.keyDown(editor, { key: 'Enter' })
    expect(editor.value).toBe('first words @[Ann] ')

    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() =>
      expect(onEdit).toHaveBeenCalledWith('c1', 'first words @[Ann]', [
        'ann',
        'kept',
      ])
    )
  })

  // A comment already holding as many as the server keeps: the person the
  // edit picks goes first, so the cut takes one of the kept, never them.
  it('keeps the person an edit picks when the comment holds fifty', async () => {
    const onEdit = vi.fn().mockResolvedValue({})
    const kept = Array.from({ length: 50 }, (_, i) => `kept${i}`)
    mount({ onEdit, comment: { ...comment, mentions: JSON.stringify(kept) } })
    const editor = await startEdit()
    fireEvent.change(editor, { target: { value: 'first words @An' } })
    await screen.findByText('Ann')
    fireEvent.keyDown(editor, { key: 'Enter' })

    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() => expect(onEdit).toHaveBeenCalledTimes(1))
    const sent = onEdit.mock.calls[0][2] as string[]
    expect(sent).toHaveLength(50)
    expect(sent[0]).toBe('ann')
  })

  it('sends no ids for an edit that picks no one', async () => {
    const onEdit = vi.fn().mockResolvedValue({})
    mount({ onEdit })
    const editor = await startEdit()
    fireEvent.change(editor, { target: { value: 'other words' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() =>
      expect(onEdit).toHaveBeenCalledWith('c1', 'other words', undefined)
    )
  })
})
