// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { stepUpClient } from './step-up-client'

const state = vi.hoisted(() => ({ post: vi.fn(), get: vi.fn() }))

vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  createAppClient: () => ({ get: state.get, post: state.post }),
}))

beforeEach(() => {
  state.get.mockReset()
  state.post.mockReset()
})

// The dialog checks the factors through forums' own actions, which answer
// inside data, as every forums action does.
describe('forums step-up client', () => {
  it('asks for the factors the server names over those the states imply', async () => {
    state.get.mockResolvedValue({
      data: {
        methods: { email: { state: 'allowed' }, totp: { state: 'required' } },
        required: ['email', 'totp'],
      },
    })
    expect(await stepUpClient.methods()).toEqual(['email', 'totp'])
    expect(state.get).toHaveBeenCalledWith('-/reauthentication/methods')
  })

  it('offers every usable factor when none is required', async () => {
    state.get.mockResolvedValue({
      data: {
        methods: {
          email: { state: 'allowed' },
          passkey: { state: 'disabled' },
          totp: { state: 'allowed' },
        },
      },
    })
    expect(await stepUpClient.methods()).toEqual(['email', 'totp'])
  })

  it("checks a code through forums' own action and hands back its proof", async () => {
    state.post.mockResolvedValue({ data: { token: 'proof' } })
    expect(await stepUpClient.verifyEmail('123456')).toEqual({ token: 'proof' })
    expect(state.post).toHaveBeenCalledWith('-/reauthentication/code/verify', {
      code: '123456',
    })
    state.post.mockResolvedValue({ data: { remaining: ['totp'] } })
    expect(await stepUpClient.verifyTotp('654321')).toEqual({
      remaining: ['totp'],
    })
    expect(state.post).toHaveBeenCalledWith('-/reauthentication/totp', {
      code: '654321',
    })
  })
})
