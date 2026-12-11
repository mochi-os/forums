// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { describe, it, expect, vi, beforeEach } from 'vitest'

const { post, get } = vi.hoisted(() => ({ post: vi.fn(), get: vi.fn() }))

vi.mock('@mochi/web', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@mochi/web')>()),
  createAppClient: () => ({ get, post, delete: vi.fn() }),
}))

import { STALL } from '@mochi/web'
import forumsApi from './forums'

// The client hands back the body the server answered, {data: {groups}}: the
// list reaches the Access dialog as a list, not as one object wrapped again.
describe('forumsApi.listGroups', () => {
  it("answers the server's groups unchanged", async () => {
    const groups = [{ id: 'g1', name: 'Friends' }]
    get.mockResolvedValue({ data: { groups } })
    const answer = await forumsApi.listGroups()
    expect(answer.data.groups).toEqual(groups)
  })
})

// Adding, importing and joining communities wait on the account's server,
// which the server bounds and always answers: the client sets no limit of its
// own, so a slow step is not reported as failed while it finishes.
describe('forumsApi communities', () => {
  beforeEach(() => {
    post.mockReset()
    post.mockResolvedValue({ data: {} })
  })

  it("addCommunities waits for the server's answer", async () => {
    await forumsApi.addCommunities('a1')
    expect(post.mock.calls[0][2]).toEqual({ timeout: 0 })
  })

  it("importCommunities waits for the server's answer", async () => {
    await forumsApi.importCommunities('a1')
    expect(post.mock.calls[0][2]).toEqual({ timeout: 0 })
  })

  it("joinCommunity waits for the server's answer", async () => {
    await forumsApi.joinCommunity('!tech@lemmy.example', 'a1')
    expect(post.mock.calls[0][2]).toEqual({ timeout: 0 })
  })
})

// A call built from an id the endpoint table refuses rejects, as a failed
// request does, so a caller's catch sees it; a throw would escape a
// `void call().catch(...)` in an effect and take the page down.
describe('forumsApi refused ids', () => {
  beforeEach(() => {
    post.mockReset()
    post.mockResolvedValue({ data: {} })
  })

  it('rejects rather than throws, and sends nothing', async () => {
    let call: Promise<unknown> | undefined
    expect(() => {
      call = forumsApi.clearNotifications('..')
    }).not.toThrow()
    await expect(call).rejects.toThrow(/path: refused/)
    await expect(
      forumsApi.removeComment({
        forum: 'f1',
        post: 'p1',
        comment: '',
        reason: '',
      })
    ).rejects.toThrow(/path: refused/)
    expect(post).not.toHaveBeenCalled()
  })
})

// A post or comment holds its dialog or composer until it settles, so a
// connection lost without word must not keep it waiting: each gives up once
// nothing has been heard of it for STALL.
describe('forumsApi uploads give up on a connection gone silent', () => {
  beforeEach(() => {
    post.mockReset()
    post.mockResolvedValue({ data: {} })
  })

  it('createPost', async () => {
    await forumsApi.createPost({ forum: 'f', title: 't', body: 'b' })
    expect(post.mock.calls[0][2]).toMatchObject({ idle: STALL })
  })

  it('editPost', async () => {
    await forumsApi.editPost({ forum: 'f', post: 'p', title: 't', body: 'b' })
    expect(post.mock.calls[0][2]).toMatchObject({ idle: STALL })
  })

  it('createComment', async () => {
    await forumsApi.createComment({ forum: 'f', post: 'p', body: 'b' })
    expect(post.mock.calls[0][2]).toMatchObject({ idle: STALL })
  })
})

// A create sent under an id is safe to send again, the server answering a
// repeat with what the first made: it sends the id, and waits for its answer
// no longer than STALL. So is an edit that adds no files.
describe('forumsApi creates send their id', () => {
  const id = '0123456789abcdef0123456789abcdef'

  beforeEach(() => {
    post.mockReset()
    post.mockResolvedValue({ data: {} })
  })

  it('createPost', async () => {
    await forumsApi.createPost({ forum: 'f', title: 't', body: 'b', id })
    const [, form, config] = post.mock.calls[0]
    expect((form as FormData).get('id')).toBe(id)
    expect(config).toMatchObject({ idle: STALL, answer: STALL })
  })

  it('createComment', async () => {
    await forumsApi.createComment({ forum: 'f', post: 'p', body: 'b', id })
    const [, form, config] = post.mock.calls[0]
    expect((form as FormData).get('id')).toBe(id)
    expect(config).toMatchObject({ idle: STALL, answer: STALL })
  })

  it('editPost with no new files bounds its answer', async () => {
    await forumsApi.editPost({ forum: 'f', post: 'p', title: 't', body: 'b' })
    expect(post.mock.calls[0][2]).toMatchObject({ idle: STALL, answer: STALL })
  })

  // Sent again, an edit that adds files would add them twice.
  it('editPost with new files waits for its answer', async () => {
    await forumsApi.editPost({
      forum: 'f',
      post: 'p',
      title: 't',
      body: 'b',
      attachments: [new File(['bytes'], 'a.png')],
    })
    expect(post.mock.calls[0][2].answer).toBeUndefined()
  })
})
