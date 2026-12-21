// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { Attachment } from './posts'

// A comment as the server sends it, the one shape for every answer that
// carries comments: a thread's tree, the moderation queue's pending ones.
export interface Comment {
  id: string
  forum: string
  post: string
  parent: string
  member: string
  name: string
  body: string
  up: number
  down: number
  created: number
  edited?: number
  user_vote?: 'up' | 'down' | ''
  // A thread's replies; the moderation queue's comments come flat, with none.
  children: Comment[]
  attachments?: Attachment[]
  // Anchor: the id of one of the post's attachments this comment is about,
  // and its display name (caption or file name). Empty when unanchored.
  attachment?: string
  attachment_name?: string
  attachment_caption?: string
  // The ids its writer picked as mentioned, as the JSON the server keeps;
  // empty where the writer's client sent none.
  mentions?: string
  can_vote: boolean
  can_comment: boolean
  // Moderation fields
  status?: 'approved' | 'pending' | 'removed'
  remover?: string
  reason?: string
}

export interface CreateCommentRequest {
  forum: string
  post: string
  body: string
  parent?: string
  // Anchor the comment to one of the post's attachments
  attachment?: string
  // The id the comment is sent under: the same comment sent again finds it
  id?: string
}

export interface CreateCommentResponse {
  data: {
    id: string
    forum: string
    post: string
  }
}

export interface VoteCommentRequest {
  forum: string
  post: string
  comment: string
  vote: 'up' | 'down' | ''
}

export interface VoteCommentResponse {
  data: {
    forum: string
    post: string
  }
}

export interface EditCommentRequest {
  forum: string
  post: string
  comment: string
  body: string
}

export interface EditCommentResponse {
  data: {
    forum: string
    post: string
    comment: string
  }
}

export interface DeleteCommentRequest {
  forum: string
  post: string
  comment: string
}

export interface DeleteCommentResponse {
  data: {
    forum: string
    post: string
  }
}
