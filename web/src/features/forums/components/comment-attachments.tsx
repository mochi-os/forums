// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { AttachmentGallery } from '@mochi/web'
import type { Attachment } from '@/api/types/posts'
import { attachmentUrl } from '../attachment-url'

interface CommentAttachmentsProps {
  attachments?: Attachment[]
  forumId: string
  server?: string
}

export function CommentAttachments({
  attachments,
  forumId,
  server,
}: CommentAttachmentsProps) {
  // An attachment whose id cannot be one path segment is left out.
  const shown = (attachments ?? []).filter(
    (att) => attachmentUrl(forumId, att.id) !== undefined
  )
  if (shown.length === 0) return null

  // The addresses carry the viewer's token, as the post gallery's do: inside
  // the sandboxed shell iframe an <img> sends no cookies, so a private
  // container's attachment would 401 and the thumbnail never appear.
  // A gap of its own above the files: the text above ends on its line
  // height alone, which leaves a one-line comment's image too close.
  return (
    <div className='mt-2'>
      <AttachmentGallery
        attachments={shown}
        getUrl={(att) => attachmentUrl(forumId, att.id, '', server) ?? ''}
        getThumbnailUrl={(att) =>
          attachmentUrl(forumId, att.id, 'thumbnail', server) ?? ''
        }
        rowHeight={80}
      />
    </div>
  )
}
