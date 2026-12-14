// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { act, render, renderHook, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, it, expect, vi, beforeAll, beforeEach } from 'vitest'
import { useAccounts } from '@mochi/web'
import forumsApi from '@/api/forums'
import {
  AiSettingsSection,
  CommunitySection,
  MembersSection,
  SensitiveSection,
  settingsForum,
  useForumRemoval,
} from './$forum_.settings'

// The page's forum is the information answer's whole forum: its sensitive
// mark and address reach the Content and Identity sections.
describe('settingsForum', () => {
  it('carries the forum as answered, with the fingerprint and manage beside it', () => {
    const forum = settingsForum({
      entity: true,
      forum: {
        id: 'f1',
        fingerprint: '',
        name: 'Books',
        members: 0,
        updated: 0,
        sensitive: 1,
        address: 'https://example.com/~books',
      },
      permissions: { view: true, post: true, manage: true },
      fingerprint: 'abcdefghi',
    } as never)
    expect(forum.sensitive).toBe(1)
    expect(forum.address).toBe('https://example.com/~books')
    expect(forum.fingerprint).toBe('abcdefghi')
    expect(forum.can_manage).toBe(true)
  })
})

vi.mock('@/api/forums', () => ({
  default: {
    listMembers: vi.fn(),
    removeMember: vi.fn(),
    setAccess: vi.fn(),
    getPublish: vi.fn(),
    setPublish: vi.fn(),
    clearPublish: vi.fn(),
    deleteForum: vi.fn(),
    setSensitive: vi.fn(),
    getAiPrompts: vi.fn(),
    setAiPrompt: vi.fn(),
    setAiSettings: vi.fn(),
  },
}))

vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  toast: { success: vi.fn(), error: vi.fn() },
  useAccounts: vi.fn(),
}))

// The step-up dialog stands in as its request: a test settles it with a proof
// or dismisses it.
const stepUp = vi.hoisted(() => ({ request: vi.fn() }))
vi.mock('@/lib/use-step-up', () => ({
  useStepUp: () => ({ request: stepUp.request, dialog: null }),
}))

// Radix's select reads pointer capture and scrolls its item into view, which
// jsdom has not got.
beforeAll(() => {
  Element.prototype.hasPointerCapture ??= () => false
  Element.prototype.releasePointerCapture ??= () => {}
  Element.prototype.scrollIntoView ??= () => {}
})

function renderCommunity(onChanged = vi.fn()) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  })
  render(
    <I18nProvider i18n={i18n}>
      <QueryClientProvider client={client}>
        <CommunitySection forumId='f1' onChanged={onChanged} />
      </QueryClientProvider>
    </I18nProvider>
  )
  return onChanged
}

const unpublished = {
  data: {
    published: false,
    offered: true,
    address: '',
    identifier: '',
    domains: ['example.com'],
    handles: [],
  },
}
const published = {
  data: {
    published: true,
    address: 'https://example.com/~g1',
    identifier: '@books@example.com',
    domains: ['example.com'],
    handles: [],
  },
}

describe('CommunitySection', () => {
  it('publishes the forum on the name given and then shows the community', async () => {
    vi.mocked(forumsApi.getPublish)
      .mockResolvedValueOnce(unpublished as never)
      .mockResolvedValue(published as never)
    vi.mocked(forumsApi.setPublish).mockResolvedValue(published as never)
    const user = userEvent.setup()
    const onChanged = renderCommunity()
    // One domain: no chooser, the name alone.
    const name = await screen.findByLabelText('Community name')
    expect(screen.queryByLabelText('Domain')).not.toBeInTheDocument()
    await user.type(name, 'Books')
    await user.click(screen.getByRole('button', { name: 'Publish' }))
    await waitFor(() =>
      expect(forumsApi.setPublish).toHaveBeenCalledWith('f1', 'books', 'example.com')
    )
    expect(await screen.findByText('@books@example.com')).toBeInTheDocument()
    expect(onChanged).toHaveBeenCalled()
  })

  it('withdraws a published community once the user confirms it is them', async () => {
    vi.mocked(forumsApi.getPublish).mockResolvedValue(published as never)
    vi.mocked(forumsApi.clearPublish).mockResolvedValue(unpublished as never)
    stepUp.request.mockReset()
    stepUp.request.mockImplementation((run: (token: string) => void) => run('proof'))
    const user = userEvent.setup()
    renderCommunity()
    await screen.findByText('@books@example.com')
    expect(screen.queryByRole('button', { name: 'Publish' })).not.toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Withdraw' }))
    expect(stepUp.request).toHaveBeenCalled()
    await waitFor(() =>
      expect(forumsApi.clearPublish).toHaveBeenCalledWith('f1', 'proof')
    )
  })

  it('withdraws nothing when the step-up is dismissed', async () => {
    vi.mocked(forumsApi.getPublish).mockResolvedValue(published as never)
    vi.mocked(forumsApi.clearPublish).mockReset()
    stepUp.request.mockReset()
    stepUp.request.mockImplementation(
      (_run: (token: string) => void, cancel?: () => void) => cancel?.()
    )
    const user = userEvent.setup()
    renderCommunity()
    await screen.findByText('@books@example.com')
    await user.click(screen.getByRole('button', { name: 'Withdraw' }))
    expect(stepUp.request).toHaveBeenCalled()
    expect(forumsApi.clearPublish).not.toHaveBeenCalled()
    // The button is offered again, not left spinning.
    expect(screen.getByRole('button', { name: 'Withdraw' })).toBeEnabled()
  })

  it('shows nothing where the server hosts no fediverse accounts', async () => {
    vi.mocked(forumsApi.getPublish).mockResolvedValue({
      data: { ...unpublished.data, offered: false },
    } as never)
    renderCommunity()
    await waitFor(() => expect(forumsApi.getPublish).toHaveBeenCalled())
    // Settled: the answer has been read and still nothing shows.
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(screen.queryByText('Community')).not.toBeInTheDocument()
    expect(screen.queryByLabelText('Community name')).not.toBeInTheDocument()
  })

  it('still shows a published community to withdraw where the server has stopped hosting them', async () => {
    vi.mocked(forumsApi.getPublish).mockResolvedValue({
      data: { ...published.data, offered: false },
    } as never)
    renderCommunity()
    expect(await screen.findByText('@books@example.com')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Withdraw' })).toBeInTheDocument()
  })

  it('offers the domain where the owner may take names on several', async () => {
    vi.mocked(forumsApi.getPublish).mockResolvedValue({
      data: { ...unpublished.data, domains: ['example.com', 'alice.example'] },
    } as never)
    renderCommunity()
    expect(await screen.findByLabelText('Domain')).toBeInTheDocument()
  })
})

// Deleting a forum published as a community takes the community with it, so
// the user confirms it is them first; a forum that is no community goes as it
// did.
describe('useForumRemoval', () => {
  function removal() {
    const client = new QueryClient({
      defaultOptions: { mutations: { retry: false } },
    })
    return renderHook(() => useForumRemoval(vi.fn()), {
      wrapper: ({ children }: { children: ReactNode }) => (
        <I18nProvider i18n={i18n}>
          <QueryClientProvider client={client}>{children}</QueryClientProvider>
        </I18nProvider>
      ),
    }).result
  }

  beforeEach(() => {
    vi.mocked(forumsApi.deleteForum).mockReset()
    vi.mocked(forumsApi.deleteForum).mockResolvedValue({ data: {} } as never)
    stepUp.request.mockReset()
  })

  it('asks for the step-up before deleting a forum published as a community', async () => {
    stepUp.request.mockImplementation((run: (token: string) => void) => run('proof'))
    const result = removal()
    act(() =>
      result.current.remove({ id: 'f1', hosted: 'g1', can_manage: true } as never)
    )
    expect(stepUp.request).toHaveBeenCalled()
    await waitFor(() =>
      expect(forumsApi.deleteForum).toHaveBeenCalledWith('f1', 'proof')
    )
  })

  it('deletes nothing when the step-up is dismissed', () => {
    stepUp.request.mockImplementation(() => {})
    const result = removal()
    act(() =>
      result.current.remove({ id: 'f1', hosted: 'g1', can_manage: true } as never)
    )
    expect(forumsApi.deleteForum).not.toHaveBeenCalled()
  })

  it('deletes a forum that is no community with no step-up', async () => {
    const result = removal()
    act(() =>
      result.current.remove({ id: 'f2', hosted: '', can_manage: true } as never)
    )
    expect(stepUp.request).not.toHaveBeenCalled()
    await waitFor(() =>
      expect(forumsApi.deleteForum).toHaveBeenCalledWith('f2', undefined)
    )
  })
})

const members = [
  { id: 'owner-1', name: 'Owner Person', subscribed: 0 },
  { id: 'member-1', name: 'Member One', subscribed: 0 },
]

function renderSection(canRemove: boolean) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  })
  return render(
    <I18nProvider i18n={i18n}>
      <QueryClientProvider client={client}>
        <MembersSection forumId='f1' ownerId='owner-1' canRemove={canRemove} />
      </QueryClientProvider>
    </I18nProvider>
  )
}

beforeEach(() => {
  vi.clearAllMocks()
  vi.mocked(forumsApi.listMembers).mockResolvedValue({
    data: { forum: {}, members },
  } as never)
})

describe('MembersSection', () => {
  it('renders the roster and never offers to remove the owner', async () => {
    renderSection(true)

    await screen.findByText('Member One')
    expect(screen.getByText('Owner Person')).toBeInTheDocument()
    expect(screen.getByText('Owner')).toBeInTheDocument()
    // Avatars come through the forum's own roster route, never cross-app.
    expect(
      document.querySelector('img[src*="/f1/-/members/member-1/asset/avatar"]')
    ).not.toBeNull()
    expect(
      screen.queryByRole('button', { name: /Remove Owner Person/ })
    ).not.toBeInTheDocument()
    expect(
      screen.queryByRole('button', { name: /Block Owner Person/ })
    ).not.toBeInTheDocument()
  })

  it('hides the remove and block controls on every row when canRemove is false', async () => {
    renderSection(false)

    await screen.findByText('Member One')
    expect(
      screen.queryByRole('button', { name: /Remove/ })
    ).not.toBeInTheDocument()
    expect(
      screen.queryByRole('button', { name: /Block/ })
    ).not.toBeInTheDocument()
  })

  it('blocks a member through the No access level after the confirm dialog is accepted', async () => {
    vi.mocked(forumsApi.setAccess).mockResolvedValue({
      data: { forum: 'f1', target: 'member-1', level: 'none' },
    } as never)
    const user = userEvent.setup()
    renderSection(true)

    await user.click(
      await screen.findByRole('button', { name: /Block Member One/ })
    )
    await user.click(await screen.findByRole('button', { name: 'Block' }))

    await waitFor(() =>
      expect(forumsApi.setAccess).toHaveBeenCalledWith({
        forum: 'f1',
        user: 'member-1',
        level: 'none',
      })
    )
    expect(forumsApi.removeMember).not.toHaveBeenCalled()
    await waitFor(() =>
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    )
  })

  it('removes a member after the confirm dialog is accepted', async () => {
    vi.mocked(forumsApi.removeMember).mockResolvedValue({
      data: { forum: {} },
    } as never)
    const user = userEvent.setup()
    renderSection(true)

    await user.click(
      await screen.findByRole('button', { name: /Remove Member One/ })
    )
    await user.click(await screen.findByRole('button', { name: 'Remove' }))

    await waitFor(() =>
      expect(forumsApi.removeMember).toHaveBeenCalledWith('f1', 'member-1')
    )
    await waitFor(() =>
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    )
  })

  it('keeps the member listed when removal fails', async () => {
    vi.mocked(forumsApi.removeMember).mockRejectedValue(new Error('nope'))
    const user = userEvent.setup()
    renderSection(true)

    await user.click(
      await screen.findByRole('button', { name: /Remove Member One/ })
    )
    await user.click(await screen.findByRole('button', { name: 'Remove' }))

    await waitFor(() => expect(forumsApi.removeMember).toHaveBeenCalled())
    expect(screen.getByText('Member One')).toBeInTheDocument()
  })

  it('shows the inline error view when the roster fails to load', async () => {
    vi.mocked(forumsApi.listMembers).mockRejectedValue(new Error('offline'))
    renderSection(true)

    await screen.findByRole('status')
    expect(screen.queryByText('Member One')).not.toBeInTheDocument()
  })
})

describe('SensitiveSection', () => {
  beforeEach(() => vi.clearAllMocks())

  it('marks the forum sensitive and tells the page', async () => {
    const user = userEvent.setup()
    vi.mocked(forumsApi.setSensitive).mockResolvedValue({
      data: { sensitive: 1 },
    })
    const onChanged = vi.fn()
    render(
      <I18nProvider i18n={i18n}>
        <SensitiveSection forumId='f1' sensitive={false} onChanged={onChanged} />
      </I18nProvider>
    )
    const toggle = screen.getByRole('switch', { name: 'Sensitive' })
    expect(toggle).not.toBeChecked()
    await user.click(toggle)
    expect(forumsApi.setSensitive).toHaveBeenCalledWith('f1', true)
    await waitFor(() => expect(onChanged).toHaveBeenCalledTimes(1))
    expect(toggle).toBeChecked()
  })

  it('puts the switch back when the save fails', async () => {
    const user = userEvent.setup()
    vi.mocked(forumsApi.setSensitive).mockRejectedValue(new Error('no'))
    render(
      <I18nProvider i18n={i18n}>
        <SensitiveSection forumId='f1' sensitive={false} onChanged={vi.fn()} />
      </I18nProvider>
    )
    const toggle = screen.getByRole('switch', { name: 'Sensitive' })
    await user.click(toggle)
    await waitFor(() => expect(toggle).not.toBeChecked())
  })
})

describe('AiSettingsSection', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    vi.mocked(useAccounts).mockReturnValue({
      accounts: [
        { id: 'a1', label: 'First', identifier: '' },
        { id: 'a2', label: 'Second', identifier: '' },
      ],
      isLoading: false,
    } as never)
    vi.mocked(forumsApi.setAiSettings).mockResolvedValue({} as never)
  })

  function renderAi() {
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    render(
      <I18nProvider i18n={i18n}>
        <QueryClientProvider client={client}>
          {/* The forum row as the owner is shown it: no account. */}
          <AiSettingsSection
            forumId='f1'
            aiMode='tag'
            aiAccount=''
            onSave={vi.fn()}
          />
        </QueryClientProvider>
      </I18nProvider>
    )
  }

  it('shows the account the forum holds, and a mode change keeps it', async () => {
    vi.mocked(forumsApi.getAiPrompts).mockResolvedValue({
      prompts: {},
      defaults: { tag: 'T', score: 'S' },
      mode: 'tag',
      account: 'a2',
    })
    const user = userEvent.setup()
    renderAi()
    // The owner's own answer names the account the row leaves out.
    expect(await screen.findByText('Second')).toBeInTheDocument()
    await user.click(screen.getAllByRole('combobox')[0])
    await user.click(await screen.findByRole('option', { name: 'Disabled' }))
    await waitFor(() =>
      expect(forumsApi.setAiSettings).toHaveBeenCalledWith('f1', '', 'a2')
    )
  })

  it('takes the forum row from a server that does not answer its own', async () => {
    vi.mocked(forumsApi.getAiPrompts).mockResolvedValue({
      prompts: {},
      defaults: { tag: 'T', score: 'S' },
    })
    renderAi()
    expect(await screen.findByText('Default account')).toBeInTheDocument()
    expect(screen.getAllByRole('combobox')[0]).toHaveTextContent('Tag')
  })
})
