// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
//
// The user's linked Lemmy accounts on the Find page: each brings its
// subscribed communities into forums, or imports its settings export - the
// followed communities, the blocked instances and the saved posts.
import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { plural } from '@lingui/core/macro'
import { Trans, useLingui } from '@lingui/react/macro'
import {
  Button,
  getErrorMessage,
  naturalCompare,
  providerName,
  toast,
  useFormat,
} from '@mochi/web'
import { Download, Plus } from 'lucide-react'
import forumsApi from '@/api/forums'
import { forumsKeys } from '@/hooks/use-forums-queries'

export function LemmyAccounts() {
  const { t } = useLingui()
  const { formatNumber, formatList } = useFormat()
  const queryClient = useQueryClient()
  // Which account's action is running: that button spins, and the account's
  // other one waits, as both write its communities.
  const [busy, setBusy] = useState<{
    account: string
    action: 'add' | 'import'
  } | null>(null)
  const { data } = useQuery({
    queryKey: ['forums', 'accounts', 'lemmy'],
    queryFn: () => forumsApi.listAccounts('social'),
    retry: false,
    refetchOnWindowFocus: false,
  })
  const accounts = (data ?? [])
    .filter((account) => account.type === 'lemmy' && !account.hosted)
    .sort((a, b) => naturalCompare(a.identifier, b.identifier))
  if (accounts.length === 0) return null

  const add = async (account: string) => {
    setBusy({ account, action: 'add' })
    try {
      const answer = await forumsApi.addCommunities(account)
      toast.success(
        plural(answer.added, {
          one: 'Added # community',
          other: 'Added # communities',
        })
      )
      await queryClient.invalidateQueries({ queryKey: forumsKeys.all })
    } catch (err) {
      toast.error(getErrorMessage(err, t`Could not add the communities`))
    } finally {
      setBusy(null)
    }
  }

  const importSettings = async (account: string) => {
    setBusy({ account, action: 'import' })
    try {
      const answer = await forumsApi.importCommunities(account)
      // Each count agrees with its own noun, and the three are joined as
      // the language joins a list.
      const communities = formatNumber(answer.communities)
      const blocks = formatNumber(answer.blocks)
      const saved = formatNumber(answer.saved)
      const imported = formatList([
        plural(answer.communities, {
          one: `${communities} community`,
          other: `${communities} communities`,
        }),
        plural(answer.blocks, {
          one: `${blocks} block`,
          other: `${blocks} blocks`,
        }),
        plural(answer.saved, {
          one: `${saved} saved post`,
          other: `${saved} saved posts`,
        }),
      ])
      toast.success(
        answer.more
          ? t`Imported ${imported} so far; the rest follow`
          : t`Imported ${imported}`
      )
      await queryClient.invalidateQueries({ queryKey: forumsKeys.all })
    } catch (err) {
      toast.error(getErrorMessage(err, t`Could not import`))
    } finally {
      setBusy(null)
    }
  }

  return (
    <div className='mb-6' data-testid='lemmy-accounts'>
      <p className='text-muted-foreground mb-3 text-xs font-medium tracking-wide uppercase'>
        <Trans>Your communities elsewhere</Trans>
      </p>
      <div className='space-y-1'>
        {accounts.map((account) => (
          <div
            key={account.id}
            className='flex items-center justify-between gap-3 rounded-lg p-3'
          >
            <div className='min-w-0'>
              <div className='truncate text-sm font-medium'>
                {account.identifier}
              </div>
              <div className='text-muted-foreground text-xs'>
                {providerName(account.type)}
              </div>
            </div>
            <div className='flex shrink-0 items-center gap-2'>
              <Button
                size='sm'
                variant='outline'
                loading={
                  busy?.account === account.id && busy.action === 'import'
                }
                disabled={busy?.account === account.id}
                icon={<Download className='size-4' />}
                onClick={() => void importSettings(account.id)}
              >
                <Trans>Import settings</Trans>
              </Button>
              <Button
                size='sm'
                loading={busy?.account === account.id && busy.action === 'add'}
                disabled={busy?.account === account.id}
                icon={<Plus className='size-4' />}
                onClick={() => void add(account.id)}
              >
                <Trans>Add communities</Trans>
              </Button>
            </div>
          </div>
        ))}
      </div>
    </div>
  )
}
