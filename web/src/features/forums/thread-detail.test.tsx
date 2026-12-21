// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import forumsApi from '@/api/forums'
import { ThreadDetail } from './thread-detail'

const state = vi.hoisted(() => ({
  locked: 0,
  createComment: vi.fn(),
  invalidate: vi.fn(),
}))

vi.mock('@/api/forums', () => ({
  default: {
    addPostTag: vi.fn(async () => ({ id: 't2', label: 'second' })),
    searchMembers: vi.fn(async () => []),
  },
}))

vi.mock('@tanstack/react-router', () => ({
  useNavigate: () => vi.fn(),
  useParams: () => ({ forum: 'abcdefghi', post: 'p1' }),
  useRouter: () => ({}),
}))

vi.mock('@tanstack/react-query', async (original) => ({
  ...(await original<typeof import('@tanstack/react-query')>()),
  useQueryClient: () => ({ invalidateQueries: state.invalidate }),
}))

vi.mock('@/hooks/use-forum-websocket', () => ({ useForumWebsocket: vi.fn() }))

vi.mock('@/hooks/use-forums-queries', () => {
  const mutation = () => ({
    mutate: vi.fn(),
    mutateAsync: vi.fn(),
    isPending: false,
    isError: false,
  })
  return {
    forumsKeys: {
      post: (forum: string, post: string) => ['post', forum, post],
    },
    usePostDetail: () => ({
      isLoading: false,
      error: null,
      refetch: vi.fn(),
      data: {
        data: {
          forum: {
            id: 'forum-entity-id',
            name: 'Forum',
            banner_html: '<p>Welcome</p>',
          },
          post: {
            id: 'p1',
            forum: 'forum-entity-id',
            member: 'author',
            title: 'Title',
            body: 'Body',
            locked: state.locked,
            tags: [{ id: 't1', label: 'first' }],
          },
          comments: [
            { id: 'c1', member: 'other', body: 'A comment', children: [] },
          ],
          member: { id: 'me' },
          can_vote: true,
          can_comment: true,
          can_moderate: false,
        },
      },
    }),
    useVotePost: mutation,
    useVoteComment: mutation,
    useCreateComment: () => ({
      ...mutation(),
      mutateAsync: state.createComment,
      forget: () => {},
    }),
    useEditPost: mutation,
    useDeletePost: mutation,
    useEditComment: mutation,
    useDeleteComment: mutation,
    useRemovePost: mutation,
    useRestorePost: mutation,
    useLockPost: mutation,
    useUnlockPost: mutation,
    useFollowPost: mutation,
    usePinPost: mutation,
    useUnpinPost: mutation,
    useRemoveComment: mutation,
    useRestoreComment: mutation,
    useApproveComment: mutation,
    useReportPost: mutation,
    useReportComment: mutation,
  }
})

// The pieces below the page report what the page hands them.
vi.mock('./components/forum-banner', () => ({
  ForumBanner: ({ forumId }: { forumId: string }) => (
    <span data-testid='banner'>{forumId}</span>
  ),
}))
vi.mock('./components/thread/thread-comment', () => ({
  ThreadComment: ({ canReply }: { canReply?: boolean }) => (
    <span data-testid='comment-reply'>{String(!!canReply)}</span>
  ),
}))
vi.mock('./components/thread/thread-content', () => ({
  ThreadContent: ({
    post,
    onReply,
    onTagAdded,
  }: {
    post: { tags?: { label: string }[] }
    onReply: () => void
    onTagAdded: (label: string) => Promise<void>
  }) => (
    <div>
      <span data-testid='tags'>
        {(post.tags ?? []).map((tag) => tag.label).join(',')}
      </span>
      <button type='button' onClick={onReply}>
        reply to post
      </button>
      <button type='button' onClick={() => void onTagAdded('second')}>
        add tag
      </button>
    </div>
  ),
}))
vi.mock('./components/edit-post-dialog', () => ({ EditPostDialog: () => null }))

beforeEach(() => {
  i18n.loadAndActivate({ locale: 'en', messages: {} })
  state.locked = 0
  state.createComment.mockReset().mockResolvedValue({})
  state.invalidate.mockReset()
})

function mount() {
  const client = new QueryClient()
  render(
    <QueryClientProvider client={client}>
      <I18nProvider i18n={i18n}>
        <ThreadDetail />
      </I18nProvider>
    </QueryClientProvider>
  )
}

describe('thread page', () => {
  // The banner's dismissal is kept under the forum's id, as on the forum's
  // own page, not under the fingerprint in the address.
  it('keys the banner by the forum id', () => {
    mount()
    expect(screen.getByTestId('banner').textContent).toBe('forum-entity-id')
  })

  // A locked thread takes no replies: its comments offer none.
  it("offers no comment's Reply on a locked post", () => {
    state.locked = 1
    mount()
    expect(screen.getByTestId('comment-reply').textContent).toBe('false')
  })

  it("offers a comment's Reply on an open post", () => {
    mount()
    expect(screen.getByTestId('comment-reply').textContent).toBe('true')
  })

  // A tag added is read back through the post query, the one place the
  // thread's tags come from, rather than frozen over it.
  it('reads the post again after adding a tag, showing its tags as answered', async () => {
    mount()
    await userEvent.click(screen.getByRole('button', { name: 'add tag' }))
    await waitFor(() => expect(forumsApi.addPostTag).toHaveBeenCalled())
    expect(state.invalidate).toHaveBeenCalledWith({
      queryKey: ['post', 'abcdefghi', 'p1'],
    })
    expect(screen.getByTestId('tags').textContent).toBe('first')
  })

  // A comment goes with the ids of the people picked in it.
  it('sends a comment its mentions', async () => {
    mount()
    await userEvent.click(screen.getByRole('button', { name: 'reply to post' }))
    const box = await screen.findByRole('textbox')
    await userEvent.type(box, 'hello')
    await userEvent.click(screen.getByRole('button', { name: 'Submit reply' }))
    await waitFor(() =>
      expect(state.createComment).toHaveBeenCalledWith({
        body: 'hello',
        files: undefined,
        mentions: [],
      })
    )
  })
})
