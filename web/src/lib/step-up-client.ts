// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import {
  createAppClient,
  type StepUpClient,
  type StepUpResult,
} from '@mochi/web'
import endpoints from '@/api/endpoints'

const client = createAppClient({ appName: 'forums' })

const routes = endpoints.reauthentication

type MethodStateMap = Record<string, { state: string }>

type MethodStates = { methods: MethodStateMap; required?: string[] }

async function get<T>(url: string): Promise<T> {
  return (await client.get<{ data: T }>(url)).data // method-ok: called with the reauthentication methods and oauth routes alone, both marked read
}

async function post<T>(url: string, body: object = {}): Promise<T> {
  return (await client.post<{ data: T }>(url, body)).data
}

function fetchMethodStates(): Promise<MethodStates> {
  return get<MethodStates>(routes.methods)
}

// The required step-up factors, with OAuth re-verified as its own oauth
// factor. The server names them: a run of wrong authenticator codes adds the
// emailed code, which no method's state shows. A server that does not name
// them is read from the states: those "required", recovery excluded. Empty
// when nothing is required.
function requiredFactors({ methods, required }: MethodStates): string[] {
  if (Array.isArray(required)) return Array.from(new Set(required))
  const derived = Object.entries(methods)
    .filter(([, info]) => info.state === 'required')
    .map(([method]) => method)
    .filter((m) => m !== 'recovery')
  return Array.from(new Set(derived))
}

// base64url(bytes), no padding - matches Go's base64.RawURLEncoding so the
// server can recompute the challenge from the verifier.
function base64url(bytes: Uint8Array): string {
  let binary = ''
  for (const b of bytes) binary += String.fromCharCode(b)
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

function randomVerifier(): string {
  const bytes = new Uint8Array(48)
  crypto.getRandomValues(bytes)
  return base64url(bytes)
}

// challenge = base64url(sha256(verifier)); the dialog holds the verifier and
// sends only the challenge to begin, then presents the verifier to finish.
async function challengeFor(verifier: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    'SHA-256',
    new TextEncoder().encode(verifier)
  )
  return base64url(new Uint8Array(digest))
}

// StepUpClient for the forums app: wires lib/web's StepUpDialog to forums' own
// re-authentication actions, as the settings app wires it to its own.
export const stepUpClient: StepUpClient = {
  methods: async () => {
    const states = await fetchMethodStates()
    const map = states.methods
    const required = requiredFactors(states)
    // OAuth is offered separately via oauthProviders, never as a code field.
    // An oauth-only requirement leaves no code factor - the dialog then shows
    // just the provider button(s).
    if (required.length) return required.filter((m) => m !== 'oauth')
    // Nothing is required: offer every usable code/credential factor so any
    // one satisfies the step-up. A factor's state is "disabled" when the user
    // turned it off or its credential is missing.
    return ['email', 'passkey', 'totp'].filter(
      (m) => map[m] && map[m].state !== 'disabled'
    )
  },
  send: async () => {
    await post<{ ok: boolean }>(routes.code)
  },
  verifyEmail: (code) => post<StepUpResult>(routes.codeVerify, { code }),
  verifyTotp: (code) => post<StepUpResult>(routes.totp, { code }),
  passkeyBegin: () =>
    post<{ ceremony: string; options: unknown }>(routes.passkeyBegin),
  passkeyFinish: (ceremony, assertion) =>
    post<StepUpResult>(routes.passkeyFinish, { ceremony, assertion }),
  oauthProviders: async () => {
    // OAuth satisfies a step-up only when oauth is required, or nothing is
    // required and the user has not disabled it; a required email factor needs
    // a real code, so hide the provider buttons then.
    const states = await fetchMethodStates()
    const map = states.methods
    const required = requiredFactors(states)
    const acceptable =
      required.includes('oauth') ||
      (required.length === 0 &&
        Boolean(map.oauth) &&
        map.oauth.state !== 'disabled')
    if (!acceptable) return []
    const { identities } = await get<{
      identities: Array<{ provider: string; verify?: boolean }>
    }>(routes.oauth)
    // Only the providers the server can confirm an identity through.
    return Array.from(
      new Set(
        (identities ?? [])
          .filter((i) => i.verify !== false)
          .map((i) => i.provider)
      )
    )
  },
  oauthVerify: async (provider, signal) => {
    const verifier = randomVerifier()
    const challenge = await challengeFor(verifier)
    const { url } = await post<{ url: string }>(routes.oauthBegin, {
      provider,
      challenge,
    })
    // In the sandboxed shell iframe window.open returns null even though the
    // popup opens, so null is not failure: poll for the proof either way, and
    // use popup.closed for fast cancellation only when a handle exists. The
    // dialog aborts `signal` when it is dismissed, which ends the polling.
    const popup = window.open(url, 'mochi-oauth-stepup', 'width=520,height=680') // method-ok: the provider's sign-in page, which returns to core
    signal.addEventListener('abort', () => popup?.close(), { once: true })
    const deadline = Date.now() + 120_000
    let closedAt = 0
    for (;;) {
      await pause(800, signal)
      const result = await post<StepUpResult>(routes.oauthFinish, { verifier })
      if (result && (result.token || result.remaining)) return result
      if (popup && popup.closed) {
        if (!closedAt) closedAt = Date.now()
        else if (Date.now() - closedAt > 2500)
          throw new Error('oauth-cancelled')
      }
      if (Date.now() > deadline) throw new Error('oauth-timeout')
    }
  },
}

// Waits `ms`, or rejects as soon as `signal` aborts.
function pause(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal.aborted) {
      reject(new Error('oauth-cancelled'))
      return
    }
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', stop)
      resolve()
    }, ms)
    const stop = () => {
      clearTimeout(timer)
      reject(new Error('oauth-cancelled'))
    }
    signal.addEventListener('abort', stop, { once: true })
  })
}
