// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import forumsApi from '@/api/forums'
import { LogTab, QueueTab } from './$forum_.moderation'

vi.mock('@/api/forums', () => ({
  default: {
    getModerationQueue: vi.fn(),
    getModerationLog: vi.fn(),
  },
}))

vi.mock('@tanstack/react-router', async (original) => ({
  ...(await original<typeof import('@tanstack/react-router')>()),
  Link: ({
    children,
    params,
  }: {
    children?: ReactNode
    params: { forum: string; post: string }
  }) => <a href={`/${params.forum}/${params.post}`}>{children}</a>,
}))

vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  LoadMoreTrigger: ({
    hasMore,
    onLoadMore,
  }: {
    hasMore: boolean
    onLoadMore: () => void
  }) =>
    hasMore ? (
      <button type='button' onClick={onLoadMore}>
        more
      </button>
    ) : null,
}))

beforeEach(() => {
  i18n.loadAndActivate({ locale: 'en', messages: {} })
  vi.mocked(forumsApi.getModerationQueue).mockReset()
  vi.mocked(forumsApi.getModerationLog).mockReset()
})

function mount(children: ReactNode) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  })
  render(
    <QueryClientProvider client={client}>
      <I18nProvider i18n={i18n}>{children}</I18nProvider>
    </QueryClientProvider>
  )
}

// A pending comment is shown with the files it carries, which
// pre-moderation exists to see, and opens its thread.
describe('moderation queue', () => {
  it("shows a pending comment's attachments and links it to its thread", async () => {
    vi.mocked(forumsApi.getModerationQueue).mockResolvedValue({
      data: {
        posts: [],
        comments: [
          {
            id: 'c1',
            post: 'p1',
            body: 'look at this',
            name: 'Ann',
            created: 1,
            attachments: [
              {
                id: 'a1',
                name: 'picture.png',
                type: 'image/png',
                size: 1,
              },
            ],
          },
        ],
      },
    } as never)
    mount(<QueueTab forumId='f1' />)
    const link = await screen.findByRole('link', { name: 'look at this' })
    expect(link.getAttribute('href')).toBe('/f1/p1')
    expect(await screen.findByAltText('picture.png')).toBeTruthy()
  })
})

// The log is read a page at a time, each page carrying on from the last
// entry of the one before, however long the log.
describe('moderation log', () => {
  const entry = (id: string, reason = '') => ({
    id,
    forum: 'f1',
    moderator: 'm',
    moderator_name: 'Mod',
    action: 'remove',
    type: 'post',
    target: 't',
    author: '',
    author_name: '',
    reason,
    created: 1,
  })

  it('asks for the next page from the cursor the last one gave', async () => {
    vi.mocked(forumsApi.getModerationLog)
      .mockResolvedValueOnce({
        data: { entries: [entry('e1', 'offtopic')], more: true, next: '1:e1' },
      } as never)
      .mockResolvedValueOnce({
        data: { entries: [entry('e2')], more: false },
      } as never)
    mount(<LogTab forumId='f1' />)
    // A reason code shows as its label, a person with no name as unknown.
    expect(await screen.findByText('Reason: Off-topic')).toBeTruthy()
    expect(screen.getAllByText('Unknown').length).toBeGreaterThan(0)
    await userEvent.click(screen.getByRole('button', { name: 'more' }))
    await waitFor(() =>
      expect(forumsApi.getModerationLog).toHaveBeenLastCalledWith({
        forum: 'f1',
        limit: 50,
        before: '1:e1',
      })
    )
    expect(screen.queryByRole('button', { name: 'more' })).toBeNull()
  })
})
