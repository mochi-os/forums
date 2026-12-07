// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useState, useEffect, useRef, useMemo, useCallback } from 'react'
import { useForm } from 'react-hook-form'
import { zodResolver } from '@hookform/resolvers/zod'
import { Trans, useLingui } from '@lingui/react/macro'
import {
  Button,
  ResponsiveDialog,
  ResponsiveDialogContent,
  ResponsiveDialogDescription,
  ResponsiveDialogFooter,
  ResponsiveDialogHeader,
  ResponsiveDialogTitle,
  Input,
  Textarea,
  Form,
  FormControl,
  FormField,
  FormItem,
  FormLabel,
  FormMessage,
  AttachmentComposer,
  AttachmentAddTile,
  cn,
  dropActiveClass,
  useComposerDrop,
  newPendingFiles,
  isMedia,
  isVideo,
  pendingFileKey,
  type ComposerItem,
  moveItem,
  useImageObjectUrls,
  useDiscardGuard,
  UploadProgress,
  type Upload,
} from '@mochi/web'
import { Check } from 'lucide-react'
import type { Post, Attachment as AttachmentData } from '@/api/types/posts'
import { attachmentUrl } from '@/features/forums/attachment-url'
import {
  buildForumPostEditDraft,
  forumPostEditOriginalFromPost,
  isForumPostEditUnchanged,
} from '@/features/forums/edit-compare'
import {
  usePostSchema,
  type PostFormValues,
} from '@/features/forums/post-schema'
import { PostMarks } from './post-marks'

type EditPostFormValues = PostFormValues

// Unified attachment type for editing - can be existing or new
type EditingAttachment =
  { kind: 'existing'; attachment: AttachmentData } | { kind: 'new'; file: File }

type EditPostDialogProps = {
  post: Post
  open: boolean
  onOpenChange: (open: boolean) => void
  onSave: (data: {
    title: string
    body: string
    url: string
    sensitive: boolean
    language: string
    order: string[]
    attachments: File[]
    captions: Record<string, string>
  }) => void
  isPending?: boolean
  /** The save failed; the composer says so and offers the draft back. */
  isError?: boolean
  /** Byte progress of the save upload, when the caller tracks it */
  progress?: Upload | null
}

export function EditPostDialog({
  post,
  open,
  onOpenChange,
  onSave,
  isPending = false,
  isError = false,
  progress,
}: EditPostDialogProps) {
  const { t } = useLingui()
  const [items, setItems] = useState<EditingAttachment[]>([])
  // Keyed by attachment id (existing) or pendingFileKey (new), so neither
  // removal nor reorder can re-attach a caption to the wrong item.
  const [captions, setCaptions] = useState<Record<string, string>>({})
  const fileInputRef = useRef<HTMLInputElement>(null)

  // How many attachments the post keeps, as the schema reads it when it
  // validates: a post with attachments, or a link, needs no body.
  const fileCount = useRef(0)
  const countFiles = useCallback(() => fileCount.current, [])
  const postSchema = usePostSchema(countFiles)

  const form = useForm<EditPostFormValues>({
    resolver: zodResolver(postSchema),
    defaultValues: {
      title: post.title,
      body: post.body,
      url: post.url ?? '',
      sensitive: !!post.sensitive,
      language: post.language ?? '',
    },
  })

  // The attachments changed outside the form's fields: check the body again.
  useEffect(() => {
    if (fileCount.current === items.length) return
    fileCount.current = items.length
    void form.trigger('body')
  }, [items.length, form])

  // Reset the draft when the dialog opens, or when it is switched to a
  // different post. Keyed on post.id (via the ref guard), NOT the post object:
  // a thread refetch hands back an equal-but-new Post object while the dialog
  // is open, and resetting on that identity change wiped the user's edits.
  const lastResetPostId = useRef<string | null>(null)
  useEffect(() => {
    if (!open) {
      lastResetPostId.current = null
      return
    }
    if (lastResetPostId.current === post.id) return
    lastResetPostId.current = post.id
    form.reset({
      title: post.title,
      body: post.body,
      url: post.url ?? '',
      sensitive: !!post.sensitive,
      language: post.language ?? '',
    })
    // Initialize attachment items from existing attachments
    const existingItems: EditingAttachment[] = (post.attachments || []).map(
      (att) => ({
        kind: 'existing' as const,
        attachment: att,
      })
    )
    setItems(existingItems)
    setCaptions(
      Object.fromEntries(
        (post.attachments || []).flatMap((att) =>
          att.caption ? [[att.id, att.caption]] : []
        )
      )
    )
  }, [open, post, form])

  const newFiles = useMemo(
    () => items.flatMap((it) => (it.kind === 'new' ? [it.file] : [])),
    [items]
  )
  const newFileUrls = useImageObjectUrls(newFiles)
  const urlByNewFile = useMemo(() => {
    const m = new Map<File, string | null>()
    newFiles.forEach((f, i) => m.set(f, newFileUrls[i]))
    return m
  }, [newFiles, newFileUrls])

  const watchedTitle = form.watch('title')
  const watchedBody = form.watch('body')
  const watchedSensitive = form.watch('sensitive')
  const watchedLanguage = form.watch('language')
  // The link too: left out, a link added on its own changed nothing the memo
  // saw, and a post with a link read as changed from the moment it opened.
  const watchedUrl = form.watch('url')
  const hasChanges = useMemo(() => {
    const draft = buildForumPostEditDraft(
      items,
      {
        title: watchedTitle,
        body: watchedBody,
        url: watchedUrl,
        sensitive: watchedSensitive,
        language: watchedLanguage,
      },
      captions,
      pendingFileKey
    )
    const original = forumPostEditOriginalFromPost(post)
    return !isForumPostEditUnchanged(original, draft)
  }, [
    items,
    watchedTitle,
    watchedBody,
    watchedUrl,
    watchedSensitive,
    watchedLanguage,
    captions,
    post,
  ])

  const onSubmit = (values: EditPostFormValues) => {
    const draft = buildForumPostEditDraft(
      items,
      values,
      captions,
      pendingFileKey
    )
    const original = forumPostEditOriginalFromPost(post)
    if (isForumPostEditUnchanged(original, draft)) {
      onOpenChange(false)
      return
    }

    onSave({
      title: draft.title,
      body: draft.body,
      url: draft.url ?? '',
      sensitive: draft.sensitive ?? false,
      language: draft.language ?? '',
      order: draft.order ?? [],
      attachments: draft.attachments ?? [],
      captions: draft.captions ?? {},
    })
  }

  // The edit list mixes attachments already on the post with files not yet
  // uploaded, so it maps onto ComposerItem by hand rather than going through
  // the File[] wrapper.
  const attachmentItems = useMemo<ComposerItem[]>(
    () =>
      items.map((item) => {
        if (item.kind === 'existing') {
          const att = item.attachment
          return {
            key: att.id,
            name: att.name,
            size: att.size,
            type: att.type ?? '',
            previewUrl: att.type?.startsWith('image/')
              ? (attachmentUrl(post.forum, att.id, 'thumbnail') ?? null)
              : null,
            caption: captions[att.id],
            // Saved attachments are not part of the save's upload, so they
            // keep the still state while the new files pulse.
            state: 'idle' as const,
          }
        }
        const { file } = item
        return {
          key: pendingFileKey(file),
          name: file.name,
          size: file.size,
          type: file.type,
          previewUrl: isMedia(file.type)
            ? (urlByNewFile.get(file) ?? null)
            : null,
          previewKind: isVideo(file.type)
            ? ('video' as const)
            : ('image' as const),
          caption: captions[pendingFileKey(file)],
          badge: (
            <span className='bg-primary/85 text-primary-foreground rounded px-1.5 py-0.5 text-[10px] font-bold uppercase'>
              <Trans context='new attachment'>New</Trans>
            </span>
          ),
          // Saved attachments are referenced by `order` rather than uploaded,
          // so a slice is addressed by the file's rank in `newFiles` — the
          // array that becomes the body — not by its slot in this mixed list.
          progress: progress?.slices?.[newFiles.indexOf(file)],
        }
      }),
    [items, captions, post.forum, urlByNewFile, newFiles, progress]
  )

  // One staging path for the picker and for a drop. The list mixes saved
  // attachments with new files, so the pick is filtered against the new ones
  // already in it rather than merged into a File[].
  const addFiles = (picked: File[]) => {
    if (picked.length === 0) return
    setItems((prev) => {
      const staged = prev.flatMap((item) =>
        item.kind === 'new' ? [item.file] : []
      )
      const newItems: EditingAttachment[] = newPendingFiles(staged, picked).map(
        (file) => ({ kind: 'new' as const, file })
      )
      return newItems.length > 0 ? [...prev, ...newItems] : prev
    })
  }

  // Claims the drop for the whole dialog. Without this the browser takes it,
  // navigates to the dropped file, and the edit draft goes with it.
  const { isDragActive, dropzoneProps } = useComposerDrop({
    onFiles: addFiles,
    disabled: isPending,
  })

  const handleFileChange = (event: React.ChangeEvent<HTMLInputElement>) => {
    // Copy the FileList before resetting the input: it is live, so clearing
    // the value empties it, and a state updater React defers would then read
    // no files and drop the pick silently.
    const picked = Array.from(event.target.files ?? [])
    event.target.value = ''
    addFiles(picked)
  }

  const removeItem = (index: number) => {
    setItems((prev) => prev.filter((_, i) => i !== index))
  }

  // An editor guards a change to a post that already exists, so it asks only
  // once the draft differs from what was opened, and it names the change
  // rather than the text - the post's own body is not what would be lost.
  const { requestClose, discardDialog } = useDiscardGuard({
    hasText: hasChanges,
    hasFiles: false,
    onDiscard: () => onOpenChange(false),
    locked: isPending,
    desc: t`Your changes will be lost.`,
  })

  return (
    <ResponsiveDialog
      open={open}
      onOpenChange={(next) => {
        if (next) {
          onOpenChange(true)
          return
        }
        requestClose()
      }}
      shouldCloseOnInteractOutside={false}
    >
      <ResponsiveDialogContent className='flex max-h-[90vh] flex-col sm:max-w-[720px]'>
        <ResponsiveDialogHeader>
          <ResponsiveDialogTitle>
            <Trans>Edit post</Trans>
          </ResponsiveDialogTitle>
          <ResponsiveDialogDescription className='sr-only'>
            <Trans>Edit post</Trans>
          </ResponsiveDialogDescription>
        </ResponsiveDialogHeader>
        <Form {...form}>
          <form
            className='flex min-h-0 flex-1 flex-col'
            onSubmit={form.handleSubmit(onSubmit)}
            {...dropzoneProps}
          >
            <div
              className={cn(
                // Room on the right for the scrollbar, taken from the dialog's
                // own padding, so it never lies over the fields' right edge.
                '-ms-1 -me-4 min-h-0 flex-1 space-y-4 overflow-y-auto ps-1 pe-4',
                isDragActive && dropActiveClass
              )}
            >
              <FormField
                control={form.control}
                name='title'
                render={({ field }) => (
                  <FormItem>
                    <FormLabel>
                      <Trans>Title</Trans>
                    </FormLabel>
                    <FormControl>
                      <Input disabled={isPending} {...field} />
                    </FormControl>
                    <FormMessage />
                  </FormItem>
                )}
              />

              <FormField
                control={form.control}
                name='url'
                render={({ field }) => (
                  <FormItem>
                    <FormLabel>
                      <Trans>Link</Trans>
                    </FormLabel>
                    <FormControl>
                      <Input
                        type='url'
                        inputMode='url'
                        placeholder='https://'
                        disabled={isPending}
                        {...field}
                        value={field.value ?? ''}
                      />
                    </FormControl>
                    <FormMessage />
                  </FormItem>
                )}
              />

              <FormField
                control={form.control}
                name='body'
                render={({ field }) => (
                  <FormItem>
                    <FormLabel>
                      <Trans>Content</Trans>
                    </FormLabel>
                    <FormControl>
                      <Textarea
                        className='max-h-[50vh] min-h-[180px]'
                        disabled={isPending}
                        {...field}
                      />
                    </FormControl>
                    <FormMessage />
                  </FormItem>
                )}
              />

              <PostMarks control={form.control} disabled={isPending} />

              {/* Attachments grid. The add tile is the last cell rather than a
                button in the footer, where it sat beside Cancel and Save and
                read as a dialog action instead of something acting on this
                list. */}
              <div className='space-y-2'>
                <AttachmentComposer
                  items={attachmentItems}
                  layout='grid'
                  preview='tile'
                  groupMedia
                  blockLabels={{
                    media: <Trans>Photos and videos</Trans>,
                    files: <Trans>Files</Trans>,
                  }}
                  addSlot={
                    <AttachmentAddTile
                      label={<Trans>Add files</Trans>}
                      onClick={() => fileInputRef.current?.click()}
                      disabled={isPending}
                    />
                  }
                  state={isPending ? 'uploading' : isError ? 'error' : 'idle'}
                  onRetry={form.handleSubmit(onSubmit)}
                  onRemove={removeItem}
                  onReorder={(from, to) =>
                    setItems((prev) => moveItem(prev, from, to))
                  }
                  onCaption={(index, caption) => {
                    const item = items[index]
                    if (!item) return
                    const key =
                      item.kind === 'existing'
                        ? item.attachment.id
                        : pendingFileKey(item.file)
                    setCaptions((prev) => {
                      const next = { ...prev }
                      if (caption) next[key] = caption
                      else delete next[key]
                      return next
                    })
                  }}
                />
              </div>

              {/* Hidden file input */}
              <input
                ref={fileInputRef}
                type='file'
                multiple
                accept='image/*,video/*,.pdf,.doc,.docx,.txt,.md'
                className='hidden'
                onChange={handleFileChange}
                disabled={isPending}
              />
            </div>
            <UploadProgress progress={progress ?? null} className='pt-2' />
            <ResponsiveDialogFooter className='gap-2 pt-4'>
              {/* Through the guard, not onOpenChange: this button closes the
                  dialog itself rather than going back through the root, so it
                  would otherwise be the one exit that still drops the draft. */}
              <Button
                type='button'
                variant='outline'
                onClick={requestClose}
                disabled={isPending}
              >
                <Trans>Cancel</Trans>
              </Button>
              <Button
                type='submit'
                disabled={!form.formState.isValid || !hasChanges}
                loading={isPending}
                icon={<Check className='size-4' />}
              >
                <Trans>Save changes</Trans>
              </Button>
            </ResponsiveDialogFooter>
          </form>
        </Form>
      </ResponsiveDialogContent>
      {discardDialog}
    </ResponsiveDialog>
  )
}
