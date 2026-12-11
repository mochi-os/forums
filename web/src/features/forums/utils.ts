// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import DOMPurify from 'dompurify'

const ALLOWED_IFRAME_HOSTS = [
  'www.youtube.com',
  'www.youtube-nocookie.com',
  'player.vimeo.com',
]

// Enforce the iframe host allowlist on the PARSED DOM, so an unquoted or oddly
// formatted src can't slip a disallowed iframe past a regex. Registered around
// each sanitize call so it doesn't leak into unrelated DOMPurify usage.
const iframeHostFilter = (node: Node, data: { tagName: string }): void => {
  if (data.tagName !== 'iframe') return
  let host = ''
  try {
    host = new URL((node as Element).getAttribute('src') ?? '').hostname
  } catch {
    host = ''
  }
  if (!ALLOWED_IFRAME_HOSTS.includes(host)) {
    node.parentNode?.removeChild(node)
  }
}

// A posted image is fetched by every reader's browser, so an author who points
// one at a server they control collects each reader's IP and the thread URL
// from the Referer header. Set on the parsed DOM for the same reason the iframe
// allowlist is: a regex over the serialized output misses odd markup.
// 'referrerpolicy' is deliberately NOT in ALLOWED_ATTR below, so an
// author-supplied value is stripped first and cannot survive as unsafe-url.
const forceImageNoReferrer = (node: Element): void => {
  if (node.tagName === 'IMG') {
    node.setAttribute('referrerpolicy', 'no-referrer')
  }
}

// `rel` is in ALLOWED_ATTR so a post can keep rel="nofollow" etc., but that
// also lets remote HTML ship <a target="_blank" rel="opener"> and reach
// window.opener on the app (reverse-tabnabbing). A named target opens a window
// that keeps the opener even with no rel at all, and _top or _parent has no
// use in a post. So every anchor carrying any target is made a new tab with
// the safe rel, after DOMPurify has finished with its attributes, overriding
// whatever the author supplied.
const targetBlankRelFilter = (node: Node): void => {
  if (!(node instanceof Element) || node.tagName !== 'A') return
  if (node.hasAttribute('target')) {
    node.setAttribute('target', '_blank')
    node.setAttribute('rel', 'noopener noreferrer')
  }
}

export const sanitizeHtml = (html: string): string => {
  DOMPurify.addHook('uponSanitizeElement', iframeHostFilter)
  DOMPurify.addHook('afterSanitizeAttributes', targetBlankRelFilter)
  DOMPurify.addHook('afterSanitizeAttributes', forceImageNoReferrer)
  try {
    return sanitizeWithConfig(html)
  } finally {
    DOMPurify.removeHook('uponSanitizeElement')
    // Both are named so each comes off by identity: a bare removeHook pops a
    // single entry, which would leave the other registered for the next caller.
    DOMPurify.removeHook('afterSanitizeAttributes', targetBlankRelFilter)
    DOMPurify.removeHook('afterSanitizeAttributes', forceImageNoReferrer)
  }
}

const sanitizeWithConfig = (html: string): string => {
  return DOMPurify.sanitize(html, {
    ALLOWED_TAGS: [
      'b',
      'i',
      'em',
      'strong',
      'a',
      'p',
      'br',
      'ul',
      'ol',
      'li',
      'code',
      'pre',
      'blockquote',
      'img',
      'figure',
      'figcaption',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'iframe',
      'div',
      'span',
      'table',
      'thead',
      'tbody',
      'tr',
      'th',
      'td',
      'hr',
      'del',
      'sup',
      'sub',
      'details',
      'summary',
    ],
    // No 'style': author-supplied inline styles are a clickjacking-overlay
    // vector (position:fixed/opacity), and DOMPurify doesn't strip those. The
    // app's own video-embed styles are added by embedVideos AFTER sanitizing,
    // so they're unaffected; images size via width/height. No 'class' or
    // 'id' either: the app's own utilities (fixed, inset-0, z-50, opacity-0)
    // are in the stylesheet, so a class is the same overlay by another route,
    // and an id can shadow the app's own anchors.
    ALLOWED_ATTR: [
      'href',
      'target',
      'rel',
      'src',
      'alt',
      'title',
      'width',
      'height',
      'allow',
      'allowfullscreen',
      'frameborder',
      'colspan',
      'rowspan',
    ],
    ADD_ATTR: ['target'],
  })
}

/**
 * Convert standalone YouTube/Vimeo links in HTML to responsive iframe embeds.
 * Only replaces <a> tags that are the sole content of their <p> tag.
 */
export const embedVideos = (html: string): string => {
  return html.replace(
    /<p>\s*<a[^>]+href="(https?:\/\/(?:www\.)?(?:youtube\.com\/watch\?v=|youtu\.be\/|vimeo\.com\/)([^"&\s]+)[^"]*)"[^>]*>[^<]*<\/a>\s*<\/p>/gi,
    (_match, url: string, id: string) => {
      let embedUrl: string | null = null

      if (url.includes('youtube.com/watch') || url.includes('youtu.be/')) {
        const ytMatch = url.match(
          /(?:youtube\.com\/watch\?v=|youtu\.be\/)([a-zA-Z0-9_-]+)/
        )
        if (ytMatch) {
          embedUrl = `https://www.youtube.com/embed/${ytMatch[1]}`
        }
      } else if (url.includes('vimeo.com/')) {
        embedUrl = `https://player.vimeo.com/video/${id}`
      }

      if (!embedUrl) return _match

      return `<div style="position:relative;padding-bottom:56.25%;height:0;overflow:hidden;max-width:100%;border-radius:8px"><iframe src="${embedUrl}" style="position:absolute;top:0;left:0;width:100%;height:100%" frameborder="0" allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture" allowfullscreen></iframe></div>`
    }
  )
}
