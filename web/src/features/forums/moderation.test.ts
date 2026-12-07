// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { describe, expect, it, vi } from 'vitest'
import {
  clampLimitWindow,
  moderationActionLabel,
  moderationLogReason,
  moderationTargetName,
  runBulk,
} from './moderation'

describe('moderationActionLabel', () => {
  const labels = { remove: 'Removed', restrict: 'Restricted' }

  it('maps a known action to its label', () => {
    expect(moderationActionLabel('remove', labels)).toBe('Removed')
    expect(moderationActionLabel('restrict', labels)).toBe('Restricted')
  })

  it('humanises an unknown action instead of rendering the raw enum', () => {
    // Negative control: the old code interpolated the raw enum, so this would
    // read "resolve_report".
    expect(moderationActionLabel('resolve_report', labels)).toBe(
      'resolve report'
    )
  })
})

describe('moderationTargetName', () => {
  it('prefers the server-resolved name', () => {
    expect(moderationTargetName({ author_name: 'Alice' }, 'Unknown')).toBe(
      'Alice'
    )
  })

  it('shows a person the server could not name as unknown, never by their id', () => {
    expect(moderationTargetName({ author_name: '' }, 'Unknown')).toBe('Unknown')
    expect(moderationTargetName({}, 'Unknown')).toBe('Unknown')
  })
})

// A log entry's reason is often a stored code: a report reason, or a
// resolved report's decision. Each is shown by its label.
describe('moderationLogReason', () => {
  const reasons = { offtopic: 'Off-topic', spam: 'Spam' }
  const decisions = { removed: 'Removed', ignored: 'Dismissed' }

  it('labels a report reason code', () => {
    expect(
      moderationLogReason(
        { action: 'remove', reason: 'offtopic' },
        reasons,
        decisions
      )
    ).toBe('Off-topic')
  })

  it("labels a resolved report's decision", () => {
    expect(
      moderationLogReason(
        { action: 'resolve_report', reason: 'ignored' },
        reasons,
        decisions
      )
    ).toBe('Dismissed')
  })

  it('shows other text as written', () => {
    expect(
      moderationLogReason(
        { action: 'remove', reason: 'Repeated off-topic posts' },
        reasons,
        decisions
      )
    ).toBe('Repeated off-topic posts')
  })
})

describe('runBulk', () => {
  it('continues past a per-item failure and reports both counts', async () => {
    const seen: number[] = []
    const result = await runBulk([1, 2, 3, 4], async (n) => {
      seen.push(n)
      if (n === 2 || n === 4) throw new Error('boom')
    })
    // Negative control: a plain for-await-of loop would stop at 2, never
    // reaching 3 or 4.
    expect(seen).toEqual([1, 2, 3, 4])
    expect(result).toEqual({ succeeded: 2, failed: 2 })
  })

  it('reports all succeeded when nothing throws', async () => {
    const fn = vi.fn(async () => {})
    const result = await runBulk(['a', 'b'], fn)
    expect(result).toEqual({ succeeded: 2, failed: 0 })
    expect(fn).toHaveBeenCalledTimes(2)
  })
})

describe('clampLimitWindow', () => {
  it('raises values below the 60s minimum', () => {
    // Negative control: the raw value 30 would have been saved before the clamp.
    expect(clampLimitWindow(30)).toBe(60)
    expect(clampLimitWindow(0)).toBe(60)
  })

  it('leaves values at or above the minimum alone', () => {
    expect(clampLimitWindow(60)).toBe(60)
    expect(clampLimitWindow(3600)).toBe(3600)
  })

  it('treats NaN as the minimum', () => {
    expect(clampLimitWindow(NaN)).toBe(60)
  })
})
