// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useNavigate } from '@tanstack/react-router'
import { useLingui } from '@lingui/react/macro'
import { CreateEntityDialog, type CreateEntityValues } from '@mochi/web'
import { MessageSquare } from 'lucide-react'
import { useCreateForum } from '@/hooks/use-forums-queries'

type CreateForumDialogProps = {
  open?: boolean
  onOpenChange?: (open: boolean) => void
  hideTrigger?: boolean
}

export function CreateForumDialog({
  open,
  onOpenChange,
  hideTrigger,
}: CreateForumDialogProps) {
  const { t } = useLingui()
  const navigate = useNavigate()
  const createForum = useCreateForum()

  const handleSubmit = async (values: CreateEntityValues) => {
    return new Promise<void>((resolve, reject) => {
      createForum.mutate(
        { name: values.name, privacy: values.privacy ?? 'public' },
        {
          onSuccess: (response) => {
            const forum = response.data?.fingerprint ?? response.data?.id
            if (forum) {
              void navigate({ to: '/$forum', params: { forum } })
            }
            resolve()
          },
          onError: (error) => {
            reject(error)
          },
        }
      )
    })
  }

  return (
    <CreateEntityDialog
      open={open}
      onOpenChange={onOpenChange}
      icon={MessageSquare}
      title={t`Create forum`}
      submitLabel={t`Create forum`}
      showPrivacyToggle
      privacyLabel={t`Allow anyone to search for forum`}
      onSubmit={handleSubmit}
      isPending={createForum.isPending}
      hideTrigger={hideTrigger}
    />
  )
}
