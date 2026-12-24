// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { useAuthStore } from '@mochi/web'
import { act, render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { Forum } from '@/api/types/forums'
import type { Post } from '@/api/types/posts'
import { useForumWebsocket } from '@/hooks/use-forum-websocket'
import { seedPosts } from '@/hooks/use-infinite-posts'
import { EntityForumPage } from './entity-forum-page'

const state = vi.hoisted(() => ({
  viewForum: vi.fn(),
  navigate: vi.fn(),
  openPostDialog: vi.fn(),
  subscribe: vi.fn(),
  setSort: vi.fn(),
  subscribed: true,
}))

vi.mock('@/api/forums', () => ({
  default: {
    viewForum: state.viewForum,
    clearNotifications: vi.fn().mockResolvedValue({}),
  },
}))

vi.mock('@tanstack/react-router', () => ({
  useNavigate: () => state.navigate,
  useRouter: () => ({ invalidate: vi.fn() }),
}))

// The reader's default sort is Hot.
vi.mock('@/hooks/use-forums-queries', () => {
  const mutation = (mutate?: (...args: unknown[]) => void) => () => ({
    mutate: mutate ?? vi.fn(),
    isPending: false,
    isSuccess: false,
    isError: false,
  })
  return {
    forumsKeys: { all: ['forums'] },
    useForumMembership: () => ({
      isSubscribed: state.subscribed,
      defaultSort: 'hot',
      isLoading: false,
    }),
    useCreatePost: mutation(),
    useSubscribeForum: mutation(state.subscribe),
    useUnsubscribeForum: mutation(),
    useSetForumSort: mutation(state.setSort),
  }
})

vi.mock('@/hooks/use-forum-websocket', () => ({ useForumWebsocket: vi.fn() }))
vi.mock('@/context/sidebar-context', () => ({
  useSidebarContext: () => ({ openPostDialog: state.openPostDialog }),
}))
vi.mock('@/components/options-menu', () => ({ OptionsMenu: () => null }))
vi.mock('../components/forum-overview', () => ({
  ForumOverview: ({
    posts,
    server,
    onSelectPost,
    onTagFilter,
  }: {
    posts: Post[]
    server?: string
    onSelectPost: (forum: string, post: string) => void
    onTagFilter: (label: string) => void
  }) => (
    <ul data-server={server ?? ''} data-testid='overview'>
      <li>
        <button type='button' onClick={() => onTagFilter('harbour')}>
          filter by harbour
        </button>
      </li>
      {posts.map((post) => (
        <li key={post.id}>
          <button type='button' onClick={() => onSelectPost('f1', post.id)}>
            {post.id}
          </button>
        </li>
      ))}
    </ul>
  ),
}))

vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  PageHeader: ({
    title,
    description,
    actions,
  }: {
    title: ReactNode
    description?: string
    actions?: ReactNode
  }) => (
    <header>
      <h1>{title}</h1>
      {description && <p data-testid='header-description'>{description}</p>}
      {actions}
    </header>
  ),
  SortSelector: ({
    onValueChange,
  }: {
    onValueChange: (value: string) => void
  }) => (
    <button type='button' onClick={() => onValueChange('top')}>
      sort by top
    </button>
  ),
  Main: ({ children }: { children: ReactNode }) => <main>{children}</main>,
}))

const forum = {
  id: 'f1',
  fingerprint: 'abcdefghi',
  name: 'Forum',
  members: 0,
  updated: 0,
} as Forum

beforeEach(() => {
  state.viewForum.mockReset()
  state.viewForum.mockResolvedValue({
    data: { posts: [{ id: 'fetched' }], hasMore: false },
  })
  state.navigate.mockReset()
  state.openPostDialog.mockReset()
  state.subscribe.mockReset()
  state.setSort.mockReset()
  state.subscribed = true
  useAuthStore.setState({ isAuthenticated: true })
  i18n.loadAndActivate({ locale: 'en', messages: {} })
})

function mount(props: Partial<Parameters<typeof EntityForumPage>[0]> = {}) {
  const queries = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  render(
    <QueryClientProvider client={queries}>
      <I18nProvider i18n={i18n}>
        <EntityForumPage forum={forum} {...props} />
      </I18nProvider>
    </QueryClientProvider>
  )
}

// A forum viewed on another server (?server=, as the access notification
// links one not held here) is subscribed to, and its posts opened, there.
describe('forum page on another server', () => {
  it('subscribes and opens posts through the server it was viewed on', async () => {
    state.subscribed = false
    mount({ server: 'https://other.example' })
    expect((await screen.findByTestId('overview')).dataset.server).toBe(
      'https://other.example'
    )
    await userEvent.click(screen.getByRole('button', { name: 'Subscribe' }))
    expect(state.subscribe).toHaveBeenCalledWith({
      forumId: 'f1',
      server: 'https://other.example',
    })
    await userEvent.click(
      await screen.findByRole('button', { name: 'fetched' })
    )
    expect(state.navigate).toHaveBeenCalledWith(
      expect.objectContaining({ search: { server: 'https://other.example' } })
    )
  })
})

// Controls a visitor or a previewer cannot use are not offered or not sent.
describe('forum page controls', () => {
  it('does not offer Subscribe to a visitor who is not signed in', async () => {
    useAuthStore.setState({ isAuthenticated: false })
    state.subscribed = false
    mount()
    await screen.findByText('Forum')
    expect(screen.queryByRole('button', { name: 'Subscribe' })).toBeNull()
  })

  it('keeps a sort chosen on a previewed forum in the page', async () => {
    state.subscribed = false
    mount()
    await userEvent.click(
      await screen.findByRole('button', { name: 'sort by top' })
    )
    expect(state.setSort).not.toHaveBeenCalled()
  })

  it('saves a sort chosen on a held forum', async () => {
    mount()
    await userEvent.click(
      await screen.findByRole('button', { name: 'sort by top' })
    )
    expect(state.setSort).toHaveBeenCalledWith('top', expect.anything())
  })

  it('opens the new post dialog for the forum itself, held or not', async () => {
    state.subscribed = false
    mount({ permissions: { view: true, post: true, manage: false } as never })
    await userEvent.click(
      await screen.findByRole('button', { name: 'New post' })
    )
    expect(state.openPostDialog).toHaveBeenCalledWith(
      expect.objectContaining({ id: 'f1', name: 'Forum' })
    )
  })
})

// A list read afresh holds the posts that waited behind the count, so they are
// no longer counted. One filtered by tag may lack them.
describe('the count of new posts', () => {
  const count = () => screen.queryByRole('button', { name: '1 new post' })

  /** The page read part-way down, with a post arrived since. */
  async function waiting() {
    mount()
    await screen.findByRole('button', { name: 'fetched' })
    // At the top, arrivals join the list rather than wait.
    const scroller = document.querySelector('.overflow-y-auto') as HTMLElement
    scroller.scrollTop = 500
    // Arrived after the list was asked for, by the clock.
    await new Promise((resolve) => setTimeout(resolve, 5))
    act(() => vi.mocked(useForumWebsocket).mock.lastCall?.[2]?.('waiting'))
    expect(count()).toBeTruthy()
    await new Promise((resolve) => setTimeout(resolve, 5))
  }
  const press = (name: string) =>
    userEvent.click(screen.getByRole('button', { name }))
  const reads = () => state.viewForum.mock.calls.length

  it('ends once a new sort lists them', async () => {
    await waiting()
    await press('sort by top')
    await waitFor(() => expect(count()).toBeNull())
  })

  it('stands when the new sort cannot be read', async () => {
    await waiting()
    state.viewForum.mockRejectedValue(new Error('refused'))
    const before = reads()
    await press('sort by top')
    await waitFor(() => expect(reads()).toBeGreaterThan(before))
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(count()).toBeTruthy()
  })

  it('stands under a tag filter, and ends once it is lifted', async () => {
    await waiting()
    const before = reads()
    await press('filter by harbour')
    await waitFor(() => expect(reads()).toBeGreaterThan(before))
    await screen.findByRole('button', { name: 'fetched' })
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(count()).toBeTruthy()
    await press('harbour')
    await waitFor(() => expect(count()).toBeNull())
  })
})

describe('forum page', () => {
  it("opens in the reader's default sort with the first page its loader fetched", async () => {
    const queries = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    // The loader asked in the default sort, as the page will.
    const seed = seedPosts(
      queries,
      { forum: 'f1', sort: 'hot' },
      { posts: [{ id: 'seeded' } as Post], hasMore: false },
      Date.now()
    )

    render(
      <QueryClientProvider client={queries}>
        <I18nProvider i18n={i18n}>
          <EntityForumPage forum={forum} seed={seed} />
        </I18nProvider>
      </QueryClientProvider>
    )

    expect(await screen.findByText('seeded')).toBeTruthy()
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(state.viewForum).not.toHaveBeenCalled()
  })

  // Two communities can share a title, so a community's page header gives its
  // handle in full; a forum of ours has none.
  it('names a community by its handle under its title, and a forum of ours by its title alone', async () => {
    const queries = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    const community = {
      ...forum,
      id: 'https://lemmy.ml/c/test',
      fingerprint: 'mZxJ7b43h',
      name: 'test',
      account: 'l1',
      handle: 'test@lemmy.ml',
    } as Forum
    const { unmount } = render(
      <QueryClientProvider client={queries}>
        <I18nProvider i18n={i18n}>
          <EntityForumPage forum={community} />
        </I18nProvider>
      </QueryClientProvider>
    )
    expect((await screen.findByTestId('header-description')).textContent).toBe(
      '!test@lemmy.ml'
    )
    unmount()

    render(
      <QueryClientProvider client={queries}>
        <I18nProvider i18n={i18n}>
          <EntityForumPage forum={forum} />
        </I18nProvider>
      </QueryClientProvider>
    )
    expect(await screen.findByText('Forum')).toBeTruthy()
    expect(screen.queryByTestId('header-description')).toBeNull()
  })
})
