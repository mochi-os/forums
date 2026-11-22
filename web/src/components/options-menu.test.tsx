// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ReactNode } from 'react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { OptionsMenu } from './options-menu'

// What the app hands lib/web's menu, whose Share is tested there.
const shared = vi.hoisted(() => ({ props: {} as Record<string, unknown> }))

vi.mock('@/api/forums', () => ({ default: {} }))
vi.mock('@tanstack/react-router', () => ({ useRouter: () => ({}) }))
vi.mock('@mochi/web', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@mochi/web')>()),
  absoluteRouteUrl: (
    _router: unknown,
    location: { to: string; params: Record<string, string> }
  ) => `https://example.org${location.to}=${Object.values(location.params)}`,
  OptionsMenu: (props: { children: ReactNode }) => {
    shared.props = props
    return <>{props.children}</>
  },
}))

describe('OptionsMenu Share', () => {
  it("hands the shared menu Share's words and the forum's name", () => {
    i18n.load('en', {})
    i18n.activate('en')
    render(
      <I18nProvider i18n={i18n}>
        <QueryClientProvider client={new QueryClient()}>
          <OptionsMenu entityId='abcdefghi' canShare name='Allotments' />
        </QueryClientProvider>
      </I18nProvider>
    )
    expect(shared.props.shareLabels).toEqual({
      feed: 'Post to a feed',
      chat: 'Send in a chat',
      copy: 'Copy link',
    })
    expect(shared.props.shareName).toBe('Allotments')
    expect(shared.props.canShare).toBe(true)
    expect((shared.props.shareUrl as () => string)()).toBe(
      'https://example.org/$forum=abcdefghi'
    )
    expect(shared.props).not.toHaveProperty('linkTitle')
  })
})
