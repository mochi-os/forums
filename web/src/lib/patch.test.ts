// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, type InfiniteData } from '@tanstack/react-query'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Post } from '@/api/types/posts'
import { applyFrame } from './patch'

const { viewPost } = vi.hoisted(() => ({ viewPost: vi.fn() }))

vi.mock('@/api/forums', () => ({ default: { viewPost } }))

type Lists = InfiniteData<{ posts: Post[] }>

const KEY = ['forum-posts', 'f1', { sort: 'new' }]

function post(id: string, extra: Partial<Post> = {}): Post {
  return { id, forum: 'f1', title: id, comments: 0, ...extra } as Post
}

/** A client holding one list of `posts`. */
function holding(...posts: Post[]): QueryClient {
  const client = new QueryClient()
  client.setQueryData<Lists>(KEY, {
    pages: [{ posts }],
    pageParams: [undefined],
  })
  return client
}

function listed(client: QueryClient): Post[] {
  return client.getQueryData<Lists>(KEY)!.pages.flatMap((page) => page.posts)
}

function titles(client: QueryClient): string[] {
  return listed(client).map((item) => item.title)
}

function answer(fresh: Post) {
  return { data: { post: fresh } }
}

beforeEach(() => {
  viewPost.mockReset()
  vi.useFakeTimers()
})
afterEach(() => {
  vi.useRealTimers()
})

describe('a frame about one post', () => {
  it('changes that post alone, where it stands, with one fetch for a burst', async () => {
    const client = holding(post('a'), post('b'), post('c'))
    viewPost.mockResolvedValue(answer(post('b', { title: 'edited' })))

    expect(applyFrame(client, 'fp1', { type: 'tag/add', post: 'b' })).toBe(true)
    applyFrame(client, 'fp1', { type: 'tag/add', post: 'b' })
    await vi.advanceTimersByTimeAsync(250)

    expect(viewPost.mock.calls).toEqual([
      [{ forum: 'fp1', post: 'b', listed: true }],
    ])
    expect(titles(client)).toEqual(['a', 'edited', 'c'])
  })

  it('keeps what only the list knows of the post', async () => {
    const matches = [{ qid: 'Q1', label: 'Boats', score: 3 }]
    const client = holding(
      post('a', { fingerprint: 'fp1', forumName: 'Forum', matches })
    )
    viewPost.mockResolvedValue(answer(post('a', { pinned: true })))

    applyFrame(client, 'fp1', { type: 'post/pin', post: 'a' })
    await vi.advanceTimersByTimeAsync(250)

    expect(listed(client)).toEqual([
      post('a', {
        fingerprint: 'fp1',
        forumName: 'Forum',
        matches,
        pinned: true,
      }),
    ])
  })

  it('takes a deleted or rejected post out without a fetch', async () => {
    const client = holding(post('a'), post('b'), post('c'))

    applyFrame(client, 'fp1', { type: 'post/delete', post: 'a' })
    applyFrame(client, 'fp1', { type: 'post/reject', post: 'c' })
    await vi.advanceTimersByTimeAsync(250)

    expect(titles(client)).toEqual(['b'])
    expect(viewPost).not.toHaveBeenCalled()
  })

  it('takes a removed post out only where the reader may no longer see it', async () => {
    const client = holding(post('a'), post('b'), post('c'))
    viewPost.mockImplementation(({ post: id }: { post: string }) => {
      if (id === 'a') return Promise.reject({ status: 404 })
      if (id === 'b') return Promise.reject({ status: 502 })
      return Promise.resolve(answer(post('c', { title: 'removed' })))
    })

    for (const id of ['a', 'b', 'c'])
      applyFrame(client, 'fp1', { type: 'post/remove', post: id })
    await vi.advanceTimersByTimeAsync(250)

    expect(titles(client)).toEqual(['b', 'removed'])
  })

  it('does not put a post the list does not hold into it, or fetch it', async () => {
    const client = holding(post('a'))

    applyFrame(client, 'fp1', { type: 'tag/add', post: 'waiting' })
    await vi.advanceTimersByTimeAsync(250)

    expect(viewPost).not.toHaveBeenCalled()
    expect(titles(client)).toEqual(['a'])
  })

  it('ignores an answer that a later frame has overtaken', async () => {
    const client = holding(post('a'))
    let late = (_: unknown) => {}
    viewPost
      .mockReturnValueOnce(new Promise((resolve) => (late = resolve)))
      .mockResolvedValueOnce(answer(post('a', { title: 'second' })))

    applyFrame(client, 'fp1', { type: 'post/edit', post: 'a' })
    await vi.advanceTimersByTimeAsync(250)
    applyFrame(client, 'fp1', { type: 'post/edit', post: 'a' })
    await vi.advanceTimersByTimeAsync(250)
    late(answer(post('a', { title: 'first' })))
    await vi.advanceTimersByTimeAsync(0)

    expect(titles(client)).toEqual(['second'])
  })

  // A page asked for before the change lands with the lists as they were.
  it('holds against a fetch of the list already under way', async () => {
    const client = holding(post('a'), post('b'))
    let land = (_: unknown) => {}
    const fetching = client.fetchQuery({
      queryKey: KEY,
      queryFn: () => new Promise((resolve) => (land = resolve)),
    })
    viewPost.mockResolvedValue(answer(post('b', { title: 'edited' })))

    applyFrame(client, 'fp1', { type: 'post/delete', post: 'a' })
    applyFrame(client, 'fp1', { type: 'post/edit', post: 'b' })
    await vi.advanceTimersByTimeAsync(250)
    expect(titles(client)).toEqual(['edited'])

    land({
      pages: [{ posts: [post('a'), post('b')] }, { posts: [post('c')] }],
      pageParams: [undefined, 'next'],
    })
    await fetching
    await vi.advanceTimersByTimeAsync(0)
    expect(titles(client)).toEqual(['edited', 'c'])
  })

  it('leaves a frame naming no post, and a new post, to a reload', () => {
    const client = holding(post('a'))
    expect(applyFrame(client, 'fp1', { type: 'post/edit' })).toBe(false)
    expect(applyFrame(client, 'fp1', { type: 'post/create', post: 'b' })).toBe(
      false
    )
  })
})
