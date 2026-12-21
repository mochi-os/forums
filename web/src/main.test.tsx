// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
// The router's basepath, for each shape of page core serves the app in. A
// signed-out visitor opens /forums/<fingerprint> as the top window, and core
// marks that page with the forum's fingerprint: a basepath holding it left
// the routes "/", the class-level index, whose information is refused to
// anyone not signed in, so the forum's own link said "Access denied". Each
// case loads main.tsx as the page would and routes its address through the
// app's real route tree with the basepath main gave the router.
import { QueryClient } from '@tanstack/react-query'
import { createMemoryHistory } from '@tanstack/react-router'
import {
  afterEach,
  beforeAll,
  beforeEach,
  describe,
  expect,
  it,
  vi,
} from 'vitest'

const state = vi.hoisted(() => ({
  options: undefined as undefined | { basepath?: string },
}))

vi.mock('react-dom/client', () => ({
  default: { createRoot: () => ({ render: vi.fn() }) },
}))
vi.mock('@tanstack/react-router', async (original) => ({
  ...(await original<typeof import('@tanstack/react-router')>()),
  createRouter: (options: { basepath?: string }) => {
    state.options = options
    return {}
  },
}))
vi.mock('@mochi/web', async (original) => ({
  ...(await original<typeof import('@mochi/web')>()),
  startRoutePrefetch: vi.fn(),
}))
vi.mock('./routeTree.gen', () => ({ routeTree: {} }))

const FINGERPRINT = 'm575cNuKc'

function meta(name: string, content: string) {
  const element = document.createElement('meta')
  element.name = name
  element.content = content
  document.head.append(element)
}

// The app's real route tree and router, which main's mocks stand in for.
// Loaded once: the tree brings every page.
let real: {
  routeTree: typeof import('./routeTree.gen').routeTree
  createRouter: typeof import('@tanstack/react-router').createRouter
}
beforeAll(async () => {
  const [{ routeTree }, { createRouter }] = await Promise.all([
    vi.importActual<typeof import('./routeTree.gen')>('./routeTree.gen'),
    vi.importActual<typeof import('@tanstack/react-router')>(
      '@tanstack/react-router'
    ),
  ])
  real = { routeTree, createRouter }
}, 60_000)

// The route main's basepath gives the page's own address.
async function routed(address: string) {
  vi.resetModules()
  await import('./main')
  const basepath = state.options?.basepath ?? '/'
  const router = real.createRouter({
    routeTree: real.routeTree,
    context: { queryClient: new QueryClient() },
    basepath,
    history: createMemoryHistory({ initialEntries: [address] }),
  })
  const matches = router.matchRoutes(router.state.location)
  return { basepath, route: matches[matches.length - 1]?.routeId }
}

beforeEach(() => {
  state.options = undefined
  document.body.innerHTML = '<div id="root"></div>'
})

afterEach(() => {
  for (const element of document.head.querySelectorAll(
    'meta[name^="mochi:"]'
  )) {
    element.remove()
  }
  window.history.replaceState(null, '', '/')
})

describe('forums router basepath', () => {
  it("routes a signed-out visitor's forum link to the forum", async () => {
    window.history.replaceState(null, '', `/forums/${FINGERPRINT}`)
    meta('mochi:app', 'forums')
    meta('mochi:fingerprint', FINGERPRINT)
    meta('mochi:anonymous', 'true')
    const { basepath, route } = await routed(`/forums/${FINGERPRINT}`)
    expect(basepath).toBe('/forums/')
    expect(route).toBe('/_authenticated/$forum/')
  })

  it("routes the shell's frame, which carries no metas, to the forum", async () => {
    window.history.replaceState(null, '', `/forums/${FINGERPRINT}`)
    const { basepath, route } = await routed(`/forums/${FINGERPRINT}`)
    expect(basepath).toBe('/forums/')
    expect(route).toBe('/_authenticated/$forum/')
  })

  it("routes a forum's domain to the index, which shows the routed forum", async () => {
    window.history.replaceState(null, '', '/')
    meta('mochi:app', 'forums')
    meta('mochi:domain', '/')
    meta('mochi:fingerprint', FINGERPRINT)
    const { basepath, route } = await routed('/')
    expect(basepath).toBe('/')
    expect(route).toBe('/_authenticated/')
  })
})
