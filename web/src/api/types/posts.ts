// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { Comment } from './comments'
import type { Forum, Member } from './forums'

export interface Tag {
  id: string
  label: string
  qid?: string
  source?: string
  relevance?: number
  interest?: number
}

// Match info for relevance scoring
interface RelevanceMatch {
  qid: string
  label: string
  score: number
}

// Attachment interface based on API response
export interface Attachment {
  id: string
  caption: string
  content_type: string
  created: number
  creator: string
  description: string
  entity: string
  image: boolean
  name: string
  object: string
  rank: number
  size: number
  thumbnail_url: string
  preview_url?: string
  type: string
  url: string
}

export interface Post {
  id: string
  forum: string
  fingerprint?: string
  member: string
  name: string
  title: string
  body: string
  body_markdown?: string
  // How many comments the post has.
  comments: number
  up: number
  down: number
  created: number
  updated: number
  edited?: number
  user_vote?: 'up' | 'down' | ''
  attachments?: Attachment[]
  forumName?: string
  // The server of the post's forum where it is a community on another network.
  forumServer?: string
  tags?: Tag[]
  matches?: RelevanceMatch[]
  // Moderation fields
  status?: 'approved' | 'pending' | 'removed'
  locked?: boolean
  pinned?: boolean
  remover?: string
  reason?: string
  // A link post: the link, its thumbnail and the card's words as JSON
  // ({title, description, site, page}), and the post's id on another network.
  url?: string
  thumbnail?: string
  embed?: string
  remote?: string
  // Whether the post is sensitive and the language it is in (phase 21).
  sensitive?: number
  language?: string
  // The other posts here carrying the same link, on a post's own view.
  crossposts?: Crosspost[]
}

// A post elsewhere carrying the same link as the one viewed.
export interface Crosspost {
  post: string
  title: string
  forum: string
  forum_name: string
  // The forum's handle where it is a community on another network.
  handle?: string
  fingerprint: string
}

// The words of a link's card, decoded from a post's embed.
export interface PostEmbed {
  title?: string
  description?: string
  site?: string
  page?: string
  // The link's media type where its network gave one (image/jpeg).
  type?: string
}

export function postEmbed(post: Pick<Post, 'embed'>): PostEmbed {
  if (!post.embed) return {}
  try {
    const parsed: unknown = JSON.parse(post.embed)
    return parsed && typeof parsed === 'object' ? (parsed as PostEmbed) : {}
  } catch {
    return {}
  }
}

// Helper to safely get comment count
export function getCommentCount(comments: number | undefined): number {
  return typeof comments === 'number' ? comments : 0
}

// Slim point-in-time snapshot stored for the "Saved" (read-later) feature.
// Intentionally excludes comments/thread data — just enough to render a
// read-only card and link back to the live post.
export interface SavedPostSnapshot {
  id: string
  forum: string
  fingerprint?: string
  forumName?: string
  member: string
  name: string
  title: string
  body: string
  body_markdown?: string
  created: number
  up: number
  down: number
  tags?: Tag[]
  attachments?: Attachment[]
}

// One entry from the saved/list response: the stored snapshot plus the
// server-side saved-at time (unix seconds).
export interface SavedItem {
  post: SavedPostSnapshot
  created: number
}

export interface CreatePostRequest {
  forum: string
  title: string
  body: string
  url?: string
  sensitive?: boolean
  language?: string
  attachments?: File[]
  captions?: string[] // aligned with attachments' order
  // The id the post is sent under: the same post sent again finds it
  id?: string
}

export interface CreatePostResponse {
  data: {
    id: string
    forum: string
  }
}

export interface ViewPostParams {
  forum: string
  post: string
  server?: string
  /** The post as the forum's list shows it, without its thread. */
  listed?: boolean
}

export interface ViewPostResponse {
  data: {
    forum: Forum
    post: Post
    comments: Comment[]
    member: Member
    can_vote: boolean
    can_comment: boolean
    can_moderate: boolean
    /** Whether the signed-in reader follows the post; absent for a post in a
     * forum they do not hold, which they cannot follow. */
    following?: boolean
  }
}

export interface FollowPostResponse {
  data: { following: boolean }
}

export interface VotePostRequest {
  forum: string
  post: string
  vote: 'up' | 'down' | ''
}

export interface VotePostResponse {
  data: {
    forum: string
    post: string
  }
}

export interface EditPostRequest {
  forum: string
  post: string
  title: string
  body: string
  // Absent leaves the post's link alone; empty clears it.
  url?: string
  // Absent leaves each alone; an empty language clears it.
  sensitive?: boolean
  language?: string
  order?: string[] // Array of attachment IDs (existing) or "new:N" placeholders
  attachments?: File[] // New files to upload
  captions?: Record<string, string> // keyed by attachment id or "new:N" placeholder
}

export interface EditPostResponse {
  data: {
    forum: string
    post: string
  }
}

export interface DeletePostRequest {
  forum: string
  post: string
}

export interface DeletePostResponse {
  data: {
    forum: string
  }
}
