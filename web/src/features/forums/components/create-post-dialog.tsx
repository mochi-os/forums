// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useState, useEffect, useRef, useCallback } from 'react'
import { Trans, useLingui } from '@lingui/react/macro'
import {
  Button,
  ResponsiveDialog,
  ResponsiveDialogClose,
  ResponsiveDialogContent,
  ResponsiveDialogDescription,
  ResponsiveDialogFooter,
  ResponsiveDialogHeader,
  ResponsiveDialogTitle,
  ResponsiveDialogTrigger,
  Input,
  Textarea,
  useImageObjectUrls,
  useDiscardGuard,
  ComposerAttachments,
  AttachmentAddTile,
  cn,
  dropActiveClass,
  useComposerDrop,
  mergePendingFiles,
  removePendingFile,
  moveItem,
  pendingFileKey,
  UploadProgress,
  type Upload,
  reportPartFailure,
  lazyPart,
  prefetchAllowed,
  useFocusOnArrival,
  useLazyPart,
  usePreloadWhenIdle,
} from '@mochi/web'
import { FileEdit, Loader2, Send } from 'lucide-react'
import type { ForumDestination } from '@/api/types/forums'
import type { PostFormValues } from '@/features/forums/post-schema'
import { CommunityDestination } from './community-destination'
import type * as FormModule from './create-post-form-packages'

// The form's packages (react-hook-form, zod and the select in PostMarks, about
// 96 KB) load when the dialog first opens, when a button that opens it is
// pointed at or focused, or once the page has settled. Not with every page:
// the forums layout mounts this dialog only as it opens, and the forum
// overview mounts it closed.
type FormPackages = typeof FormModule
const formPackages = lazyPart<FormPackages>(
  () => import('./create-post-form-packages')
)

// Pointing at or focusing a button that opens the dialog fetches ahead where
// route-prefetch would fetch a page's code ahead, and nowhere else.
export function preloadPostForm() {
  if (prefetchAllowed()) formPackages.preload()
}

/** Asks for the form's packages once the page has settled, for a page that
 * opens the dialog without mounting it first. */
export function usePreloadPostForm() {
  usePreloadWhenIdle(formPackages)
}

type CreatePostFormValues = PostFormValues

const EMPTY_DRAFT: CreatePostFormValues = {
  title: '',
  body: '',
  url: '',
  sensitive: false,
  language: '',
}

type CreatePostDialogProps = {
  forumId: string
  /** Where the post goes, for a community on another network. */
  destination?: ForumDestination
  onCreate: (data: {
    forum: string
    title: string
    body: string
    url?: string
    sensitive?: boolean
    language?: string
    attachments?: File[]
    captions?: string[]
  }) => void
  isPending?: boolean
  isSuccess?: boolean
  /** The create failed; the composer says so and offers the draft back. */
  isError?: boolean
  /** Byte progress of the submit upload, when the caller tracks it */
  progress?: Upload | null
  open?: boolean
  onOpenChange?: (open: boolean) => void
  /** The dialog closed, which throws its draft away, however it closed. */
  onClose?: () => void
  hideTrigger?: boolean
}

export function CreatePostDialog({
  forumId,
  destination,
  onCreate,
  isPending = false,
  isSuccess = false,
  isError = false,
  progress,
  open,
  onOpenChange,
  onClose,
  hideTrigger,
}: CreatePostDialogProps) {
  const [internalOpen, setInternalOpen] = useState(false)
  const isOpen = open ?? internalOpen
  const setIsOpen = onOpenChange ?? setInternalOpen

  const wasOpen = useRef(isOpen)
  useEffect(() => {
    if (wasOpen.current && !isOpen) onClose?.()
    wasOpen.current = isOpen
  }, [isOpen, onClose])

  usePreloadWhenIdle(formPackages)

  // The draft lives here, above the dialog: ResponsiveDialog swaps its root
  // between a dialog and a drawer as the width crosses its breakpoint (a phone
  // turned on its side), which remounts the form, and the draft must survive
  // that. The fields are kept in a ref the form writes as it changes and
  // starts from when it mounts; the files and captions are state it renders.
  const draft = useRef<CreatePostFormValues>(EMPTY_DRAFT)
  const [attachments, setAttachments] = useState<File[]>([])
  // Keyed by pendingFileKey so a reorder or removal never re-attaches a
  // caption to the wrong file.
  const [captions, setCaptions] = useState<Record<string, string>>({})

  // The dialog cannot work without its form. It closes and says why, and the
  // next press asks for the packages again.
  const failed = useCallback(
    (error: unknown) => {
      setIsOpen(false)
      void reportPartFailure(error)
    },
    [setIsOpen]
  )
  const packages = useLazyPart(formPackages, isOpen, failed)
  // The dialog focused its close button while the packages were on their
  // way; the form takes the focus as it arrives.
  const content = useRef<HTMLDivElement>(null)
  useFocusOnArrival(content, packages)

  // The form guards closing while it holds a draft. Before it has loaded
  // there is nothing to lose, so the dialog closes at once.
  const requestCloseRef = useRef<(() => void) | null>(null)
  const setRequestClose = useCallback((requestClose: (() => void) | null) => {
    requestCloseRef.current = requestClose
  }, [])

  const handleOpenChange = (open: boolean) => {
    if (open) {
      setIsOpen(true)
      return
    }
    if (requestCloseRef.current) requestCloseRef.current()
    else setIsOpen(false)
  }

  // One dialog from the first press: its title shows at once, and the form
  // takes the spinner's place when its packages arrive. Every way of closing
  // clears the draft, so each open starts empty.
  return (
    <ResponsiveDialog
      open={isOpen}
      onOpenChange={handleOpenChange}
      shouldCloseOnInteractOutside={false}
    >
      {!hideTrigger && (
        <ResponsiveDialogTrigger asChild>
          <Button
            size='sm'
            className='text-sm'
            onPointerEnter={preloadPostForm}
            onFocus={preloadPostForm}
          >
            <FileEdit className='size-4' />
            <Trans>New post</Trans>
          </Button>
        </ResponsiveDialogTrigger>
      )}
      <ResponsiveDialogContent
        ref={content}
        className='flex max-h-[90vh] flex-col sm:max-w-[720px]'
      >
        <ResponsiveDialogHeader>
          <ResponsiveDialogTitle>
            <Trans>New post</Trans>
          </ResponsiveDialogTitle>
          <ResponsiveDialogDescription className='sr-only'>
            <Trans>Create a new post</Trans>
          </ResponsiveDialogDescription>
          <CommunityDestination destination={destination} />
        </ResponsiveDialogHeader>
        {packages ? (
          <CreatePostForm
            packages={packages}
            forumId={forumId}
            onCreate={onCreate}
            isPending={isPending}
            isSuccess={isSuccess}
            isError={isError}
            progress={progress}
            isOpen={isOpen}
            setIsOpen={setIsOpen}
            setRequestClose={setRequestClose}
            draft={draft}
            attachments={attachments}
            setAttachments={setAttachments}
            captions={captions}
            setCaptions={setCaptions}
          />
        ) : (
          <div className='flex justify-center py-8' aria-busy>
            <Loader2 className='text-muted-foreground size-6 animate-spin' />
          </div>
        )}
      </ResponsiveDialogContent>
    </ResponsiveDialog>
  )
}

type CreatePostFormProps = Pick<
  CreatePostDialogProps,
  'forumId' | 'onCreate' | 'progress'
> & {
  packages: FormPackages
  isPending: boolean
  isSuccess: boolean
  isError: boolean
  isOpen: boolean
  setIsOpen: (open: boolean) => void
  /** Hands the dialog the draft guard, so every way out goes through it. */
  setRequestClose: (requestClose: (() => void) | null) => void
  /** The draft's fields, held by the dialog across a remount of the form */
  draft: React.RefObject<CreatePostFormValues>
  attachments: File[]
  setAttachments: React.Dispatch<React.SetStateAction<File[]>>
  captions: Record<string, string>
  setCaptions: React.Dispatch<React.SetStateAction<Record<string, string>>>
}

// The form inside the dialog, once its packages are here
function CreatePostForm({
  packages,
  forumId,
  onCreate,
  isPending,
  isSuccess,
  isError,
  progress,
  isOpen,
  setIsOpen,
  setRequestClose,
  draft,
  attachments,
  setAttachments,
  captions,
  setCaptions,
}: CreatePostFormProps) {
  const {
    useForm,
    zodResolver,
    usePostSchema,
    Form,
    FormControl,
    FormField,
    FormItem,
    FormLabel,
    FormMessage,
    PostMarks,
  } = packages
  const { t } = useLingui()

  // The form mounts with each open, and again when the dialog turns into a
  // drawer, so a success already showing when it mounts was handled by an
  // earlier mount and is not handled again.
  const [wasSuccessHandled, setWasSuccessHandled] = useState(isSuccess)
  const fileInputRef = useRef<HTMLInputElement>(null)

  // How many files the post carries, as the schema reads it when it
  // validates: a post with files, or a link, needs no body.
  const fileCount = useRef(attachments.length)
  const countFiles = useCallback(() => fileCount.current, [])
  const postSchema = usePostSchema(countFiles)

  const form = useForm<CreatePostFormValues>({
    resolver: zodResolver(postSchema),
    defaultValues: draft.current,
  })

  // Every change to the fields goes to the dialog's copy of the draft.
  useEffect(() => {
    const subscription = form.watch((values) => {
      draft.current = { ...EMPTY_DRAFT, ...values }
    })
    return () => subscription.unsubscribe()
  }, [form, draft])

  // Empties the form and the dialog's copy of the draft alike: a bare reset
  // would go back to the draft the form mounted with.
  const clear = useCallback(() => {
    draft.current = EMPTY_DRAFT
    form.reset(EMPTY_DRAFT)
    setAttachments([])
    setCaptions({})
  }, [draft, form, setAttachments, setCaptions])

  // The files changed outside the form's fields: check the body again, so a
  // file added makes an empty body acceptable at once.
  useEffect(() => {
    if (fileCount.current === attachments.length) return
    fileCount.current = attachments.length
    void form.trigger('body')
  }, [attachments.length, form])

  const onSubmit = (values: CreatePostFormValues) => {
    onCreate({
      forum: forumId,
      title: values.title,
      body: values.body,
      url: values.url?.trim() || undefined,
      sensitive: values.sensitive || undefined,
      language: values.language || undefined,
      attachments: attachments.length > 0 ? attachments : undefined,
      captions:
        attachments.length > 0
          ? attachments.map((file) => captions[pendingFileKey(file)] ?? '')
          : undefined,
    })
  }

  // Close dialog and reset form when post creation succeeds
  useEffect(() => {
    if (isSuccess && isOpen && !wasSuccessHandled) {
      setWasSuccessHandled(true)
      setIsOpen(false)
      clear()
    }
    // Reset the handled flag when isSuccess becomes false (mutation reset)
    if (!isSuccess && wasSuccessHandled) {
      setWasSuccessHandled(false)
    }
  }, [isSuccess, isOpen, wasSuccessHandled, clear, setIsOpen])

  // One staging path for the picker and for a drop, so the two cannot come to
  // disagree about what counts as a file already staged.
  const addFiles = (picked: File[]) => {
    if (picked.length === 0) return
    setAttachments((prev) => mergePendingFiles(prev, picked))
  }

  // Claims the drop for the whole dialog. Without this the browser takes it,
  // navigates to the dropped file, and the draft goes with it.
  const { isDragActive, dropzoneProps } = useComposerDrop({
    onFiles: addFiles,
    disabled: isPending,
  })

  const handleFileChange = (event: React.ChangeEvent<HTMLInputElement>) => {
    // Copy the FileList before resetting the input: it is live, so clearing
    // the value empties it, and a state updater React defers would then read
    // no files and drop the pick silently.
    const picked = Array.from(event.target.files ?? [])
    // Reset input to allow selecting the same file again
    event.target.value = ''
    addFiles(picked)
  }

  const watchedTitle = form.watch('title')
  const watchedBody = form.watch('body')
  const watchedUrl = form.watch('url')

  const closeAndReset = useCallback(() => {
    setIsOpen(false)
    clear()
  }, [clear, setIsOpen])

  // Guarding the root's onOpenChange covers every way out of the dialog at
  // once - Escape, the close button, Cancel, and a drag down on the mobile
  // drawer - rather than only the one Escape fires.
  const { requestClose, discardDialog } = useDiscardGuard({
    hasText: Boolean(
      watchedTitle?.trim() || watchedBody?.trim() || watchedUrl?.trim()
    ),
    hasFiles: attachments.length > 0,
    onDiscard: closeAndReset,
    locked: isPending,
  })

  useEffect(() => {
    setRequestClose(requestClose)
    return () => setRequestClose(null)
  }, [requestClose, setRequestClose])

  // Tracks object URLs for image previews and revokes them on change/unmount
  const attachmentPreviewUrls = useImageObjectUrls(attachments)

  return (
    <>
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
                      placeholder={t`Markdown supported`}
                      disabled={isPending}
                      {...field}
                    />
                  </FormControl>
                  <FormMessage />
                </FormItem>
              )}
            />

            <PostMarks control={form.control} disabled={isPending} />

            {/* Attachments - handled separately from react-hook-form. Same
                shape as the edit dialog: labelled blocks, and the add tile as
                the last cell of the grid rather than a button under it. */}
            <div className='space-y-2'>
              <ComposerAttachments
                files={attachments}
                previewUrls={attachmentPreviewUrls}
                state={isPending ? 'uploading' : isError ? 'error' : 'idle'}
                onRetry={form.handleSubmit(onSubmit)}
                progress={progress?.slices}
                onRemove={(file) =>
                  setAttachments((prev) => removePendingFile(prev, file))
                }
                onReorder={(from, to) =>
                  setAttachments((prev) => moveItem(prev, from, to))
                }
                captions={captions}
                onCaption={(file, caption) =>
                  setCaptions((prev) => {
                    const next = { ...prev }
                    if (caption) next[pendingFileKey(file)] = caption
                    else delete next[pendingFileKey(file)]
                    return next
                  })
                }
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
              />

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
          </div>
          <UploadProgress progress={progress ?? null} className='pt-2' />
          <ResponsiveDialogFooter className='gap-2 pt-4'>
            <ResponsiveDialogClose asChild>
              <Button type='button' variant='outline' disabled={isPending}>
                <Trans>Cancel</Trans>
              </Button>
            </ResponsiveDialogClose>
            <Button
              type='submit'
              disabled={!form.formState.isValid}
              loading={isPending}
              icon={<Send className='size-4' />}
            >
              <Trans>Publish post</Trans>
            </Button>
          </ResponsiveDialogFooter>
        </form>
      </Form>
      {discardDialog}
    </>
  )
}
