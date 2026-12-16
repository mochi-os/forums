// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, renderHook } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import forumsApi from '@/api/forums'
import { useCreateComment, useCreatePost } from './use-forums-queries'

vi.mock('@/api/forums', () => ({
  default: { createPost: vi.fn(), createComment: vi.fn() },
}))
vi.mock('@mochi/web', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@mochi/web')>()),
  handleServerError: vi.fn(),
}))

const lost = () => Promise.reject(new Error('No answer came'))
const made = () =>
  Promise.resolve({ data: { id: 'x', forum: 'f1', post: 'p1' } })

beforeEach(() => {
  vi.mocked(forumsApi.createPost).mockReset()
  vi.mocked(forumsApi.createComment).mockReset()
})

function mount<T>(hook: () => T, client = new QueryClient()) {
  return renderHook(hook, {
    wrapper: ({ children }: { children: ReactNode }) => (
      <I18nProvider i18n={i18n}>
        <QueryClientProvider client={client}>{children}</QueryClientProvider>
      </I18nProvider>
    ),
  })
}

// The id each call of a mocked create was sent under.
function ids(create: { mock: { calls: Array<Array<unknown>> } }) {
  return create.mock.calls.map((call) => (call[0] as { id?: string }).id)
}

// A create whose answer was lost has most likely been made: the same content
// sent again goes under the same id, so the server answers with the first.
// Once one is made, or its draft thrown away, the same content again is a new
// item.
describe('useCreatePost resends', () => {
  const post = { forum: 'f1', title: 'A title', body: 'A body' }

  it('sends a retry under the failed send’s id, and a new post under a new one', async () => {
    const create = vi.mocked(forumsApi.createPost)
    create.mockImplementationOnce(lost).mockImplementation(made)
    const view = mount(() => useCreatePost('f1'))

    await act(() => view.result.current.mutateAsync(post).catch(() => {}))
    await act(() => view.result.current.mutateAsync(post))
    await act(() => view.result.current.mutateAsync(post))
    await act(() =>
      view.result.current.mutateAsync({ ...post, body: 'Another body' })
    )

    const [failed, retry, again, other] = ids(create)
    expect(failed).toMatch(/^[0-9a-f]{32}$/)
    expect(retry).toBe(failed)
    expect(again).toMatch(/^[0-9a-f]{32}$/)
    expect(again).not.toBe(failed)
    expect(other).not.toBe(again)
  })

  it('sends the draft edited after a failure under a new id', async () => {
    const create = vi.mocked(forumsApi.createPost)
    create.mockImplementation(lost)
    const view = mount(() => useCreatePost('f1'))

    await act(() => view.result.current.mutateAsync(post).catch(() => {}))
    await act(() =>
      view.result.current
        .mutateAsync({ ...post, title: 'Edited' })
        .catch(() => {})
    )

    const [first, edited] = ids(create)
    expect(edited).not.toBe(first)
  })

  // Files compare by name, size and date: another file is another post.
  it('sends the post with another file under a new id', async () => {
    const create = vi.mocked(forumsApi.createPost)
    create.mockImplementation(lost)
    const view = mount(() => useCreatePost('f1'))
    const file = (name: string) => new File(['bytes'], name)

    await act(() =>
      view.result.current
        .mutateAsync({ ...post, attachments: [file('a.png')] })
        .catch(() => {})
    )
    await act(() =>
      view.result.current
        .mutateAsync({ ...post, attachments: [file('b.png')] })
        .catch(() => {})
    )

    const [first, other] = ids(create)
    expect(other).not.toBe(first)
  })
})

describe('useCreateComment resends', () => {
  it('sends a retry under the failed send’s id, and a new comment under a new one', async () => {
    const create = vi.mocked(forumsApi.createComment)
    create.mockImplementationOnce(lost).mockImplementation(made)
    const view = mount(() => useCreateComment('f1', 'p1'))

    await act(() =>
      view.result.current.mutateAsync({ body: 'Hello' }).catch(() => {})
    )
    await act(() => view.result.current.mutateAsync({ body: 'Hello' }))
    await act(() => view.result.current.mutateAsync({ body: 'Hello' }))

    const [failed, retry, again] = ids(create)
    expect(failed).toMatch(/^[0-9a-f]{32}$/)
    expect(retry).toBe(failed)
    expect(again).not.toBe(failed)
  })

  // A comment made and its answer lost, then another written: the second is
  // its own comment, not an answer of the first.
  it('sends another comment, and a reply, each under an id of its own', async () => {
    const create = vi.mocked(forumsApi.createComment)
    create.mockImplementation(lost)
    const view = mount(() => useCreateComment('f1', 'p1'))

    await act(() =>
      view.result.current.mutateAsync({ body: 'Hello' }).catch(() => {})
    )
    await act(() =>
      view.result.current.mutateAsync({ body: 'Goodbye' }).catch(() => {})
    )
    await act(() =>
      view.result.current
        .mutateAsync({ body: 'Hello', parent: 'c1' })
        .catch(() => {})
    )
    await act(() =>
      view.result.current
        .mutateAsync({ body: 'Hello', parent: 'c1' })
        .catch(() => {})
    )

    const [comment, another, reply, retry] = ids(create)
    expect(new Set([comment, another, reply]).size).toBe(3)
    expect(retry).toBe(reply)
  })

  // The thread comes to show the comment the lost answer was for, here as a
  // reply under another: the box still holds the draft, so its retry goes
  // under the same id and the server answers it with the first, never a
  // second comment (#237).
  it('sends a retry under the same id once the thread shows the first', async () => {
    const create = vi.mocked(forumsApi.createComment)
    create.mockImplementation(lost)
    const client = new QueryClient()
    const view = mount(() => useCreateComment('f1', 'p1'), client)

    await act(() =>
      view.result.current.mutateAsync({ body: 'Hello' }).catch(() => {})
    )
    const [first] = ids(create)
    client.setQueryData(['forums', 'post', 'f1', 'p1', undefined], {
      data: {
        post: { id: 'p1' },
        comments: [{ id: 'c0', children: [{ id: first, children: [] }] }],
      },
    })
    await act(() =>
      view.result.current.mutateAsync({ body: 'Hello' }).catch(() => {})
    )

    expect(ids(create)[1]).toBe(first)
  })

  // A draft thrown away takes its id with it: the same words written again in
  // a new draft are a new comment. Another box's draft keeps its own.
  it('sends the same words under a new id once their draft is thrown away', async () => {
    const create = vi.mocked(forumsApi.createComment)
    create.mockImplementation(lost)
    const view = mount(() => useCreateComment('f1', 'p1'))

    await act(() =>
      view.result.current.mutateAsync({ body: 'Hello' }).catch(() => {})
    )
    await act(() =>
      view.result.current
        .mutateAsync({ body: 'Hello', parent: 'c1' })
        .catch(() => {})
    )
    act(() => view.result.current.forget({}))
    await act(() =>
      view.result.current.mutateAsync({ body: 'Hello' }).catch(() => {})
    )
    await act(() =>
      view.result.current
        .mutateAsync({ body: 'Hello', parent: 'c1' })
        .catch(() => {})
    )

    const [first, reply, again, retry] = ids(create)
    expect(again).not.toBe(first)
    expect(retry).toBe(reply)
  })
})

// The same for a post, wherever the page shows it: a forum's list, the list
// of every forum, or its own thread. The dialog still holds the draft, so its
// retry goes under the first send's id (#237).
describe('useCreatePost once the page shows the post', () => {
  const post = { forum: 'f1', title: 'A title', body: 'A body' }
  const places: Array<[string, unknown[], (id: string) => unknown]> = [
    [
      'a forum’s list',
      ['forum-posts', 'f1', {}],
      (id) => ({ pages: [{ posts: [{ id }] }], pageParams: [undefined] }),
    ],
    [
      'the list of every forum',
      ['forums', 'list', 'new'],
      (id) => ({ data: { forums: [], posts: [{ id }] } }),
    ],
    [
      'its thread',
      ['forums', 'post', 'f1', 'p9', undefined],
      (id) => ({ data: { post: { id }, comments: [] } }),
    ],
  ]

  it.each(places)(
    'sends a retry under the same id once %s shows the first',
    async (_place, key, data) => {
      const create = vi.mocked(forumsApi.createPost)
      create.mockImplementation(lost)
      const client = new QueryClient()
      const view = mount(() => useCreatePost('f1'), client)

      await act(() => view.result.current.mutateAsync(post).catch(() => {}))
      const [first] = ids(create)
      client.setQueryData(key, data(first ?? ''))
      await act(() => view.result.current.mutateAsync(post).catch(() => {}))

      expect(ids(create)[1]).toBe(first)
    }
  )

  it('sends the same post under a new id once its dialog closes', async () => {
    const create = vi.mocked(forumsApi.createPost)
    create.mockImplementation(lost)
    const view = mount(() => useCreatePost('f1'))

    await act(() => view.result.current.mutateAsync(post).catch(() => {}))
    act(() => view.result.current.forget())
    await act(() => view.result.current.mutateAsync(post).catch(() => {}))

    const [first, again] = ids(create)
    expect(again).not.toBe(first)
  })
})
