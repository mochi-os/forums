// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import {
  QueryClient,
  QueryClientProvider,
  useQuery,
} from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, expect, it, vi } from 'vitest'
import forumsApi from '@/api/forums'
import type { Post, ViewPostResponse } from '@/api/types/posts'
import { useVotePost } from '@/hooks/use-forums-queries'
import { ThreadComment, type ThreadCommentType } from './thread-comment'
import { ThreadContent } from './thread-content'

// The cross-post links are router links; outside a router they render as
// plain anchors naming where they go.
vi.mock('@tanstack/react-router', async (original) => ({
  ...(await original<typeof import('@tanstack/react-router')>()),
  Link: ({
    children,
    params,
    className,
  }: {
    children: React.ReactNode
    params: { forum: string; post: string }
    className?: string
  }) => (
    <a href={`/${params.forum}/${params.post}`} className={className}>
      {children}
    </a>
  ),
}))

vi.mock('@/api/forums', () => ({ default: { votePost: vi.fn() } }))
vi.mock('@mochi/web', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@mochi/web')>()),
  handleServerError: vi.fn(),
}))

function makePost(): Post {
  return {
    id: 'p1',
    forum: 'f1',
    member: 'author-1',
    name: 'Author One',
    title: 'A title',
    body: 'Some body text',
    comments: 0,
    up: 0,
    down: 0,
    created: 1_700_000_000,
    updated: 1_700_000_000,
  }
}

function makeComment(member: string): ThreadCommentType {
  return {
    id: 'c1',
    forum: 'f1',
    post: 'p1',
    parent: '',
    member,
    name: 'Someone',
    body: 'A comment',
    up: 0,
    down: 0,
    created: 1_700_000_000,
    children: [],
    can_vote: true,
    can_comment: true,
  }
}

function renderContent(props: Partial<Parameters<typeof ThreadContent>[0]>) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  return render(
    <QueryClientProvider client={client}>
      <I18nProvider i18n={i18n}>
        <ThreadContent
          post={makePost()}
          onVote={vi.fn()}
          isLoggedIn={false}
          canModerate
          {...props}
        />
      </I18nProvider>
    </QueryClientProvider>
  )
}

describe('ThreadContent moderation confirmations', () => {
  it('confirms before muting the author instead of firing immediately', async () => {
    const user = userEvent.setup()
    const onMuteAuthor = vi.fn()
    renderContent({ onMuteAuthor })

    await user.click(screen.getByLabelText('More options'))
    await user.click(await screen.findByText('Mute author'))

    // Negative control: the pre-fix menu item called onMuteAuthor directly, so
    // it would already be invoked here with no confirmation.
    expect(onMuteAuthor).not.toHaveBeenCalled()

    await user.click(await screen.findByRole('button', { name: 'Mute' }))
    expect(onMuteAuthor).toHaveBeenCalledTimes(1)
  })

  it('confirms before banning the author instead of firing immediately', async () => {
    const user = userEvent.setup()
    const onBanAuthor = vi.fn()
    renderContent({ onBanAuthor })

    await user.click(screen.getByLabelText('More options'))
    await user.click(await screen.findByText('Ban author'))
    expect(onBanAuthor).not.toHaveBeenCalled()

    await user.click(await screen.findByRole('button', { name: 'Ban' }))
    expect(onBanAuthor).toHaveBeenCalledTimes(1)
  })
})

describe('ThreadContent marks and cross-posts', () => {
  it('holds a sensitive post behind a cover until the reader shows it', async () => {
    const user = userEvent.setup()
    renderContent({ post: { ...makePost(), sensitive: 1 }, canModerate: false })

    expect(screen.getByText('Sensitive')).toBeInTheDocument()
    expect(screen.queryByText('Some body text')).not.toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Show' }))
    expect(screen.getByText('Some body text')).toBeInTheDocument()
  })

  it('shows a post that is not sensitive at once', () => {
    renderContent({ post: makePost(), canModerate: false })
    expect(screen.getByText('Some body text')).toBeInTheDocument()
    expect(
      screen.queryByRole('button', { name: 'Show' })
    ).not.toBeInTheDocument()
  })

  it('lists the other forums carrying the same link', () => {
    renderContent({
      post: {
        ...makePost(),
        url: 'https://example.org/shared',
        crossposts: [
          {
            post: 'p2',
            title: 'The same link',
            forum: 'f2',
            forum_name: 'Second forum',
            fingerprint: 'abcdefghi',
          },
        ],
      },
      canModerate: false,
    })
    expect(screen.getByText('Also posted in')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Second forum' })).toHaveAttribute(
      'href',
      '/abcdefghi/p2'
    )
  })

  // Two communities can share a title, so a cross-post names its server.
  it("names a community cross-post's server beside its title", () => {
    renderContent({
      post: {
        ...makePost(),
        url: 'https://example.org/shared',
        crossposts: [
          {
            post: 'p2',
            title: 'The same link',
            forum: 'https://lemmy.ml/c/test',
            forum_name: 'test',
            handle: 'test@lemmy.ml',
            fingerprint: 'mZxJ7b43h',
          },
          {
            post: 'p3',
            title: 'The same link',
            forum: 'f3',
            forum_name: 'Ours',
            fingerprint: 'abcdefghj',
          },
        ],
      },
      canModerate: false,
    })
    expect(screen.getByText('lemmy.ml')).toBeInTheDocument()
    expect(screen.getAllByText(/lemmy|itjust/)).toHaveLength(1)
  })

  it('offers blocking the author and their server when given', async () => {
    const user = userEvent.setup()
    const onBlockAuthor = vi.fn()
    const onBlockServer = vi.fn()
    renderContent({ onBlockAuthor, onBlockServer, canModerate: false })

    await user.click(screen.getByLabelText('More options'))
    await user.click(await screen.findByText('Block author'))
    expect(onBlockAuthor).toHaveBeenCalledTimes(1)
    await user.click(screen.getByLabelText('More options'))
    await user.click(await screen.findByText('Block server'))
    expect(onBlockServer).toHaveBeenCalledTimes(1)
  })
})

describe('ThreadComment blocking', () => {
  function renderComment(member: string, onBlockAuthor = vi.fn()) {
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    render(
      <QueryClientProvider client={client}>
        <I18nProvider i18n={i18n}>
          <ThreadComment
            comment={makeComment(member)}
            onVote={vi.fn()}
            onBlockAuthor={onBlockAuthor}
            onBlockServer={vi.fn()}
          />
        </I18nProvider>
      </QueryClientProvider>
    )
    return onBlockAuthor
  }

  it('offers blocking an author on another network by their address', async () => {
    const user = userEvent.setup()
    const onBlockAuthor = renderComment('https://lemmy.example/u/someone')
    await user.click(screen.getByLabelText('More options'))
    await user.click(await screen.findByText('Block author'))
    expect(onBlockAuthor).toHaveBeenCalledWith(
      'https://lemmy.example/u/someone'
    )
  })

  it('does not offer it for a Mochi member', () => {
    renderComment('1Vg5EKW2KiMjy9xkUVmPAf2GCJcmX1cYKsfMG9nFbX3Bs8sEkV')
    expect(screen.queryByText('Block author')).not.toBeInTheDocument()
    expect(screen.queryByLabelText('More options')).toBeNull()
  })
})

describe('ThreadContent votes', () => {
  // As the thread page wires it: the post comes from the post query, and a
  // vote goes through useVotePost. A refused vote must reach the buttons.
  it('puts the count back on the button when the server refuses', async () => {
    let refuse: (error: unknown) => void = () => {}
    vi.mocked(forumsApi.votePost).mockImplementation(
      () =>
        new Promise<never>((_resolve, reject) => {
          refuse = reject
        })
    )
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    const key = ['forums', 'post', 'f1', 'p1', undefined]
    client.setQueryData(key, { data: { post: { ...makePost(), up: 2 } } })
    function Page() {
      const { data } = useQuery<ViewPostResponse>({
        queryKey: key,
        queryFn: () => new Promise(() => {}),
        staleTime: Infinity,
      })
      const vote = useVotePost('f1', 'p1')
      return data ? (
        <ThreadContent
          post={data.data.post}
          onVote={(v) => vote.mutate(v)}
          isLoggedIn
        />
      ) : null
    }
    render(
      <QueryClientProvider client={client}>
        <I18nProvider i18n={i18n}>
          <Page />
        </I18nProvider>
      </QueryClientProvider>
    )

    await userEvent.click(screen.getByText('2'))
    await waitFor(() => expect(screen.getByText('3')).toBeTruthy())

    act(() => refuse(new Error('refused')))
    await waitFor(() => expect(screen.getByText('2')).toBeTruthy())
  })
})

// A reply in a community on another network goes to its server as the linked
// account; the reply box says so, and in a forum of ours says nothing.
describe('ThreadComment destination', () => {
  function renderReplying(destination?: {
    community: string
    account: string
  }) {
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    const comment = makeComment('https://lemmy.example/u/someone')
    render(
      <QueryClientProvider client={client}>
        <I18nProvider i18n={i18n}>
          <ThreadComment
            comment={comment}
            onVote={vi.fn()}
            canReply
            replyingToId={comment.id}
            destination={destination}
          />
        </I18nProvider>
      </QueryClientProvider>
    )
  }

  it('names the community and the account above the reply box', () => {
    renderReplying({
      community: '!test@lemmy.example',
      account: '@amy@lemmy.example',
    })
    expect(
      screen.getByText('Posts to !test@lemmy.example as @amy@lemmy.example')
    ).toBeInTheDocument()
  })

  it('says nothing in a forum of ours', () => {
    renderReplying()
    expect(screen.queryByText(/^Posts to /)).not.toBeInTheDocument()
  })
})

describe('ThreadContent share', () => {
  it('has a Share button for the post when given its link', () => {
    renderContent({ shareUrl: () => 'https://example.org/f1/p1' })
    expect(screen.getByLabelText('Share')).toBeInTheDocument()
  })

  it('has no Share button without a link', () => {
    renderContent({})
    expect(screen.queryByLabelText('Share')).not.toBeInTheDocument()
  })
})
