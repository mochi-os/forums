// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { createFileRoute, useRouter } from '@tanstack/react-router'
import { t } from '@lingui/core/macro'
import { getErrorMessage } from '@mochi/web'
import type { Forum, ForumPermissions } from '@/api/types/forums'
import { forumsInfoQueryOptions } from '@/hooks/use-forums-queries'
import { EntityForumPage, ForumsListPage } from '@/features/forums/pages'

// Response type for info endpoint
interface InfoResponse {
  entity: boolean
  forums?: Forum[]
  forum?: Forum
  permissions?: ForumPermissions
  fingerprint?: string
}

export const Route = createFileRoute('/_authenticated/')({
  loader: async ({ context }) => {
    let info: InfoResponse | null = null
    let loaderError: string | null = null

    try {
      // Go through the same react-query cache the layout's useForumsInfo reads,
      // so `-/information` is fetched once on landing, not once here and again
      // in the sidebar.
      const response = await context.queryClient.ensureQueryData(
        forumsInfoQueryOptions()
      )
      // Backend returns { data: { entity, forums/forum, ... } }
      // createAppClient unwraps the response's data, so response = { data: { entity, ... } }
      info = response.data as InfoResponse
    } catch (error) {
      loaderError = getErrorMessage(error, t`Failed to load forums`)
    }

    return { info, loaderError }
  },
  component: IndexPage,
})

function IndexPage() {
  const { info, loaderError } = Route.useLoaderData()
  const router = useRouter()

  // If we're in entity context, show the forum page directly
  if (info?.entity && info.forum) {
    return (
      <EntityForumPage
        forum={info.forum}
        permissions={info.permissions}
        entityContext={true}
      />
    )
  }

  // Class context - show forums list
  return (
    <ForumsListPage
      loaderError={loaderError}
      onRetryLoader={() => void router.invalidate()}
    />
  )
}
