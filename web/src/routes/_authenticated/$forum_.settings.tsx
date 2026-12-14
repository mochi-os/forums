// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { createFileRoute, useNavigate } from '@tanstack/react-router'
import { parseForumParams } from '@/config/routes'
import { Trans, useLingui } from '@lingui/react/macro'
import {
  Button,
  ConfirmDialog,
  PageHeader,
  Main,
  Tabs,
  TabsList,
  TabsTrigger,
  usePageTitle,
  AccessDialog,
  AccessList,
  coerceObjectArray,
  type AccessLevel,
  type Account,
  type AccessRule,
  getErrorMessage,
  toast,
  toastAction,
  Input,
  Switch,
  EmptyState,
  Skeleton,
  Section,
  FieldRow,
  EditableFieldRow,
  DataChip,
  useAccounts,
  getAppPath,
  GeneralError,
  BannerSection,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
  naturalCompare,
  AiPromptsEditor as SharedAiPromptsEditor,
  type AiPromptType,
  DISALLOWED_NAME_CHARS,
  MemberList,
  path,
  tryPath,
} from '@mochi/web'
import {
  Plus,
  Globe,
  Hash,
  Settings,
  Shield,
  Trash2,
  Gavel,
  Ban,
  UserMinus,
} from 'lucide-react'
import forumsApi from '@/api/forums'
import type { Forum, InfoEntityResponse } from '@/api/types/forums'
import { getErrorStatus } from '@/lib/errors'
import { forumPath } from '@/lib/forum-path'
import { useStepUp } from '@/lib/use-step-up'
import {
  forumsKeys,
  useBlockForumMember,
  useDeleteForum,
  useForumAccess,
  useForumInfo,
  useForumMembers,
  useGroups,
  useRemoveForumMember,
  useUserSearch,
} from '@/hooks/use-forums-queries'
import { clampLimitWindow } from '@/features/forums/moderation'

type TabId = 'general' | 'access' | 'moderation'

type SettingsSearch = {
  tab?: TabId
}

export const Route = createFileRoute('/_authenticated/$forum_/settings')({
  params: { parse: parseForumParams },
  validateSearch: (search: Record<string, unknown>): SettingsSearch => ({
    tab:
      search.tab === 'general' ||
      search.tab === 'access' ||
      search.tab === 'moderation'
        ? search.tab
        : undefined,
  }),
  component: ForumSettingsPage,
})

// The forum as the information answer sends it, with the fingerprint and the
// caller's manage permission beside it: built from the answer's whole forum,
// so a field added to the answer (its address, its sensitive mark) cannot be
// lost here.
type ForumData = Forum & {
  fingerprint: string
  can_manage: boolean
  ai_mode: string
  ai_account: string
}

// The page's forum, from the information answer (read by the page's test).
export function settingsForum(answer: InfoEntityResponse['data']): ForumData {
  return {
    ...answer.forum,
    fingerprint: answer.fingerprint,
    can_manage: answer.permissions.manage,
    ai_mode: answer.forum.ai_mode ?? '',
    ai_account: answer.forum.ai_account ?? '',
  }
}

interface Tab {
  id: TabId
  label: string
  icon: React.ReactNode
}

function useTabs(): Tab[] {
  const { t } = useLingui()
  return [
    {
      id: 'general',
      label: t`Settings`,
      icon: <Settings className='h-4 w-4' />,
    },
    {
      id: 'moderation',
      label: t`Moderation`,
      icon: <Gavel className='h-4 w-4' />,
    },
    { id: 'access', label: t`Access`, icon: <Shield className='h-4 w-4' /> },
  ]
}

// Access levels for forums (without manage)
function useForumsAccessLevels(): AccessLevel[] {
  const { t } = useLingui()
  return [
    { value: 'moderate', label: t`Moderate, post, comment, vote, and view` },
    { value: 'post', label: t`Post, comment, vote, and view` },
    { value: 'comment', label: t`Comment, vote, and view` },
    { value: 'vote', label: t`Vote and view` },
    { value: 'view', label: t`View only` },
    { value: 'none', label: t`No access` },
  ]
}

function ForumSettingsPage() {
  const { t } = useLingui()
  const tabs = useTabs()
  const params = Route.useParams()
  const forumId = 'forum' in params ? params.forum : ''
  const navigate = useNavigate()
  const navigateSettings = Route.useNavigate()
  const { tab } = Route.useSearch()
  const activeTab = tab ?? 'general'

  const setActiveTab = (newTab: TabId) => {
    void navigateSettings({ search: { tab: newTab }, replace: true })
  }
  const goBackToForum = () =>
    navigate({ to: '/$forum', params: { forum: forumId } })
  const [isUnsubscribing, setIsUnsubscribing] = useState(false)
  const [showDeleteDialog, setShowDeleteDialog] = useState(false)

  // Get forum info (lightweight, single-forum query)
  const {
    data: forumInfoData,
    isLoading: isLoadingForum,
    error: forumInfoErrorRaw,
    refetch: refreshForumInfo,
  } = useForumInfo(forumId)

  const queryClient = useQueryClient()

  const removal = useForumRemoval(() => {
    void navigate({ to: '/' })
  })

  const selectedForum: ForumData | null = useMemo(
    () => (forumInfoData?.data ? settingsForum(forumInfoData.data) : null),
    [forumInfoData]
  )

  const forumInfoStatus = getErrorStatus(forumInfoErrorRaw)
  const forumLookupError =
    forumInfoErrorRaw && forumInfoStatus !== 403 && forumInfoStatus !== 404
      ? forumInfoErrorRaw
      : null
  const forumNotFound =
    !selectedForum &&
    (forumInfoStatus === 403 ||
      forumInfoStatus === 404 ||
      (!isLoadingForum && !forumInfoErrorRaw))

  // Update page title when forum is loaded
  usePageTitle(
    selectedForum?.name ? t`${selectedForum.name} settings` : t`Settings`
  )

  // Register with sidebar context to keep forum expanded in sidebar
  const handleUnsubscribe = useCallback(async () => {
    if (!selectedForum || isUnsubscribing) return

    setIsUnsubscribing(true)
    try {
      await toastAction(forumsApi.unsubscribeForum(selectedForum.id), {
        loading: t`Unsubscribing...`,
        success: t`Unsubscribed`,
        error: (e) => getErrorMessage(e, t`Failed to unsubscribe`),
      })
      void queryClient.invalidateQueries({ queryKey: forumsKeys.all })
      void navigate({ to: '/' })
    } catch {
      // toast already shown
    } finally {
      setIsUnsubscribing(false)
    }
  }, [selectedForum, isUnsubscribing, queryClient, navigate, t])

  const handleDelete = () => {
    if (selectedForum) removal.remove(selectedForum)
  }

  const handleRename = useCallback(
    async (name: string) => {
      if (!selectedForum || !selectedForum.can_manage) return

      await toastAction(forumsApi.renameForum(selectedForum.id, name), {
        loading: t`Renaming forum...`,
        success: t`Forum renamed`,
        error: (e) => getErrorMessage(e, t`Failed to rename forum`),
      })
      // Invalidate every forum query: the sidebar reads the info-list query,
      // which the refetch below does not cover.
      void queryClient.invalidateQueries({ queryKey: forumsKeys.all })
      void refreshForumInfo()
    },
    [selectedForum, refreshForumInfo, queryClient, t]
  )

  // Can unsubscribe if subscribed and not the owner
  const canUnsubscribe = !!(selectedForum && !selectedForum.can_manage)

  if (isLoadingForum && !selectedForum) {
    return (
      <>
        <PageHeader
          title={<Skeleton className='h-8 w-48' />}
          icon={<Skeleton className='size-4 rounded-md md:size-5' />}
          back={{ label: t`Back to forum`, onFallback: goBackToForum }}
        />
        <Main className='space-y-6'>
          <Skeleton className='h-12 w-full rounded-md' />
          <Skeleton className='h-64 w-full rounded-xl' />
        </Main>
      </>
    )
  }

  if (!selectedForum) {
    return (
      <>
        <PageHeader
          title={t`Settings`}
          back={{ label: t`Back to forum`, onFallback: goBackToForum }}
        />
        <Main>
          {forumLookupError ? (
            <GeneralError
              error={forumLookupError}
              minimal
              mode='inline'
              reset={() => {
                void refreshForumInfo()
              }}
            />
          ) : (
            <EmptyState
              icon={Hash}
              title={forumNotFound ? t`Forum not found` : t`Forum unavailable`}
              description={
                forumNotFound
                  ? t`This forum may have been deleted or you don't have access to it.`
                  : t`This forum could not be loaded right now.`
              }
            />
          )}
        </Main>
      </>
    )
  }

  return (
    <>
      <PageHeader
        title={
          selectedForum.name ? t`${selectedForum.name} settings` : t`Settings`
        }
        icon={<Settings className='size-4 md:size-5' />}
        back={{ label: t`Back to forum`, onFallback: goBackToForum }}
      />
      <Main>
        {/* The panels sit inside Tabs with the strip: a sticky strip only
            holds for as long as its parent is on screen. */}
        <Tabs
          variant='underline'
          value={activeTab}
          onValueChange={(value) => setActiveTab(value as TabId)}
          className='gap-6'
        >
          {/* Tabs - only show for owners */}
          {selectedForum.can_manage && (
            <TabsList sticky aria-label={t`Forum settings sections`}>
              {tabs.map((tab) => (
                <TabsTrigger key={tab.id} value={tab.id} className='gap-2'>
                  {tab.icon}
                  {tab.label}
                </TabsTrigger>
              ))}
            </TabsList>
          )}

          {/* Tab content */}
          <div
            id={`forum-settings-${activeTab}-tabpanel`}
            role='tabpanel'
            className='pt-2'
          >
            {activeTab === 'general' && (
              <GeneralTab
                forum={selectedForum}
                canUnsubscribe={canUnsubscribe}
                isUnsubscribing={isUnsubscribing}
                isDeleting={removal.isPending}
                showDeleteDialog={showDeleteDialog}
                setShowDeleteDialog={setShowDeleteDialog}
                onUnsubscribe={handleUnsubscribe}
                onDelete={handleDelete}
                onRename={handleRename}
                onRefresh={refreshForumInfo}
              />
            )}
            {activeTab === 'access' && selectedForum.can_manage && (
              <AccessTab forumId={selectedForum.id} />
            )}
            {activeTab === 'moderation' && selectedForum.can_manage && (
              <ModerationTab forumId={selectedForum.id} />
            )}
          </div>
        </Tabs>
      </Main>
      {removal.dialog}
    </>
  )
}

// Deleting a forum. One published as a community takes the community with
// it, with what it published and its followers, which signing in again does
// not bring back, so the user first confirms it is them. Exported for its
// test; not a route entry point.
export function useForumRemoval(onDeleted: () => void) {
  const deleteForum = useDeleteForum(onDeleted)
  const stepUp = useStepUp()
  const remove = (forum: ForumData) => {
    if (!forum.can_manage || deleteForum.isPending) return
    if (forum.hosted) {
      stepUp.request((token) => deleteForum.mutate({ forum: forum.id, token }))
      return
    }
    deleteForum.mutate({ forum: forum.id })
  }
  return { remove, isPending: deleteForum.isPending, dialog: stepUp.dialog }
}

interface GeneralTabProps {
  forum: ForumData
  canUnsubscribe: boolean
  isUnsubscribing: boolean
  isDeleting: boolean
  showDeleteDialog: boolean
  setShowDeleteDialog: (show: boolean) => void
  onUnsubscribe: () => void
  onDelete: () => void
  onRename: (name: string) => Promise<void>
  onRefresh: () => void
}

function GeneralTab({
  forum,
  canUnsubscribe,
  isUnsubscribing,
  isDeleting,
  showDeleteDialog,
  setShowDeleteDialog,
  onUnsubscribe,
  onDelete,
  onRename,
  onRefresh,
}: GeneralTabProps) {
  const { t } = useLingui()

  const validateName = (name: string): string | null => {
    if (!name.trim()) return t`Forum name is required`
    if (name.length > 1000) return t`Name must be 1000 characters or less`
    if (DISALLOWED_NAME_CHARS.test(name))
      return t`Name cannot contain < or > characters`
    return null
  }

  return (
    <div className='space-y-6'>
      <Section title={t`Identity`}>
        <div className='divide-y-0'>
          <EditableFieldRow
            label={t`Name`}
            value={forum.name}
            canEdit={forum.can_manage}
            onSave={onRename}
            validate={validateName}
            emphasize
          />

          <FieldRow label={t`Entity ID`}>
            <DataChip value={forum.id} truncate='middle' />
          </FieldRow>

          {forum.fingerprint && (
            <FieldRow label={t`Fingerprint`}>
              <DataChip value={forum.fingerprint} truncate='middle' />
            </FieldRow>
          )}

          {forum.address && (
            <FieldRow label={t`Community`}>
              <DataChip value={forum.address} truncate='middle' />
            </FieldRow>
          )}
        </div>
      </Section>

      {forum.can_manage && (
        <BannerSection entityId={forum.id} api={forumsApi} />
      )}

      {forum.can_manage && (
        <CommunitySection forumId={forum.id} onChanged={onRefresh} />
      )}

      {forum.can_manage && (
        <SensitiveSection
          forumId={forum.id}
          sensitive={!!forum.sensitive}
          onChanged={onRefresh}
        />
      )}

      {forum.can_manage && (
        <AiSettingsSection
          forumId={forum.id}
          aiMode={forum.ai_mode}
          aiAccount={forum.ai_account}
          onSave={onRefresh}
        />
      )}

      {canUnsubscribe && (
        <Section
          title={t`Unsubscribe from forum`}
          description={t`Remove this forum from your sidebar.`}
          action={
            <Button
              variant='outline'
              onClick={onUnsubscribe}
              loading={isUnsubscribing}
              size='sm'
            >
              <Trans>Unsubscribe</Trans>
            </Button>
          }
        />
      )}

      {forum.can_manage && (
        <Section
          title={t`Delete forum`}
          action={
            <Button
              variant='outline'
              onClick={() => setShowDeleteDialog(true)}
              loading={isDeleting}
              icon={<Trash2 className='me-2 size-4' />}
              size='sm'
            >
              <Trans>Delete</Trans>
            </Button>
          }
        />
      )}

      <ConfirmDialog
        open={showDeleteDialog}
        onOpenChange={setShowDeleteDialog}
        title={t`Delete forum?`}
        desc={t`This will permanently delete "${forum.name}" and all its posts and comments. This action cannot be undone.`}
        confirmText={t`Delete forum`}
        icon={<Trash2 className='size-4' />}
        destructive
        handleConfirm={onDelete}
      />
    </div>
  )
}

// The forum as a community on the fediverse (phase 20): published on a
// community name the owner takes - a bare name against their limit, a name
// under their handle free - on one of the domains they may take names on, or
// withdrawn, which frees the name and tells the followers.
// Whether every post of the forum is sensitive: readers here see them behind
// a warning, and the community says so to other networks.
export function SensitiveSection({
  forumId,
  sensitive,
  onChanged,
}: {
  forumId: string
  sensitive: boolean
  onChanged: () => void
}) {
  const { t } = useLingui()
  const [value, setValue] = useState(sensitive)
  const [busy, setBusy] = useState(false)
  useEffect(() => setValue(sensitive), [sensitive])

  const change = async (checked: boolean) => {
    setValue(checked)
    setBusy(true)
    try {
      await forumsApi.setSensitive(forumId, checked)
      onChanged()
    } catch (err) {
      setValue(!checked)
      toast.error(getErrorMessage(err, t`Could not save`))
    } finally {
      setBusy(false)
    }
  }

  return (
    <Section title={t`Content`}>
      <FieldRow label={t({ message: 'Sensitive', context: 'content warning' })}>
        <Switch
          checked={value}
          loading={busy}
          onCheckedChange={(checked) => void change(checked)}
          aria-label={t({ message: 'Sensitive', context: 'content warning' })}
        />
      </FieldRow>
    </Section>
  )
}

export function CommunitySection({
  forumId,
  onChanged,
}: {
  forumId: string
  onChanged: () => void
}) {
  const { t } = useLingui()
  const queryClient = useQueryClient()
  const stepUp = useStepUp()
  const { data, isLoading, error, refetch } = useQuery({
    queryKey: ['forums', 'publish', forumId],
    queryFn: () => forumsApi.getPublish(forumId),
    retry: false,
  })
  const [name, setName] = useState('')
  const [domain, setDomain] = useState('')
  const [busy, setBusy] = useState(false)
  const state = data?.data
  const domains = state?.domains ?? []
  const chosen = domain || domains[0] || ''

  // Nothing where the server hosts no accounts on the fediverse, unless the
  // forum is a community already and may be withdrawn; nothing while that is
  // asked, so a server that offers none never shows the section at all.
  if (!error && (isLoading || !state || (!state.published && !state.offered))) {
    return null
  }

  const changed = async () => {
    await queryClient.invalidateQueries({
      queryKey: ['forums', 'publish', forumId],
    })
    onChanged()
  }

  const publish = async () => {
    setBusy(true)
    try {
      await forumsApi.setPublish(forumId, name.trim().toLowerCase(), chosen)
      toast.success(t`Forum published as a community`)
      setName('')
      await changed()
    } catch (err) {
      toast.error(getErrorMessage(err, t`Could not publish the forum`))
    } finally {
      setBusy(false)
    }
  }

  // The community goes with what it published and its followers, which
  // signing in again does not bring back, so the user confirms it is them.
  const withdraw = () => {
    setBusy(true)
    stepUp.request(
      (token) => {
        void (async () => {
          try {
            await forumsApi.clearPublish(forumId, token)
            toast.success(t`Community withdrawn`)
            await changed()
          } catch (err) {
            toast.error(
              getErrorMessage(err, t`Could not withdraw the community`)
            )
          } finally {
            setBusy(false)
          }
        })()
      },
      () => setBusy(false)
    )
  }

  return (
    <Section
      title={t`Community`}
      action={
        state?.published ? (
          <Button
            variant='outline'
            size='sm'
            loading={busy}
            onClick={withdraw}
          >
            <Trans>Withdraw</Trans>
          </Button>
        ) : undefined
      }
    >
      {error ? (
        <GeneralError error={error} minimal mode='inline' reset={refetch} />
      ) : state?.published ? (
        <div className='divide-y-0'>
          <FieldRow label={t`Address`}>
            <DataChip value={state.identifier} />
          </FieldRow>
          <FieldRow label={t`Link`}>
            <DataChip value={state.address} truncate='middle' />
          </FieldRow>
        </div>
      ) : (
        <div className='flex flex-col gap-2 sm:flex-row'>
          <Input
            value={name}
            onChange={(e) => setName(e.target.value)}
            aria-label={t`Community name`}
            placeholder='books'
            disabled={busy}
          />
          {domains.length > 1 && (
            <Select value={chosen} onValueChange={setDomain}>
              <SelectTrigger aria-label={t`Domain`} className='sm:w-64'>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {[...domains].sort(naturalCompare).map((d) => (
                  <SelectItem key={d} value={d}>
                    {d}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          )}
          <Button
            onClick={() => void publish()}
            loading={busy}
            disabled={!name.trim() || !chosen}
            icon={<Globe className='me-2 size-4' />}
          >
            <Trans>Publish</Trans>
          </Button>
        </div>
      )}
      {stepUp.dialog}
    </Section>
  )
}

// Exported for its test; not a route entry point.
export function AiSettingsSection({
  forumId,
  aiMode,
  aiAccount,
  onSave,
}: {
  forumId: string
  aiMode: string
  aiAccount: string
  onSave: () => void
}) {
  const { t } = useLingui()
  // The owner's own AI settings, read before anything is offered: the forum
  // row leaves the account out, and a mode change sends the account held
  // here, so a choice made from the row set the account back to the default.
  // A server that does not send them leaves the row's values in place.
  const { data, error, refetch } = useQuery({
    queryKey: ['forums', 'ai', forumId],
    queryFn: () => forumsApi.getAiPrompts(forumId),
    retry: false,
  })
  const { accounts, isLoading } = useAccounts(getAppPath(), 'ai')

  if (!isLoading && accounts.length === 0) return null
  if (error) {
    return (
      <Section title={t`AI`}>
        <GeneralError error={error} minimal mode='inline' reset={refetch} />
      </Section>
    )
  }
  if (!data) return null
  return (
    <AiSettingsForm
      forumId={forumId}
      aiMode={data.mode ?? aiMode}
      aiAccount={data.account ?? aiAccount}
      accounts={accounts}
      isLoading={isLoading}
      onSave={onSave}
    />
  )
}

function AiSettingsForm({
  forumId,
  aiMode,
  aiAccount,
  accounts,
  isLoading,
  onSave,
}: {
  forumId: string
  aiMode: string
  aiAccount: string
  accounts: Account[]
  isLoading: boolean
  onSave: () => void
}) {
  const { t } = useLingui()
  const queryClient = useQueryClient()
  const normalizeMode = (m: string) => {
    if (m === 'score') return 'tag'
    return m || 'off'
  }
  const [mode, setMode] = useState(normalizeMode(aiMode))
  // Account id is an opaque string. Empty (and legacy "0") both mean "use default account".
  const DEFAULT_ACCOUNT = 'default'
  const isDefaultAccount = (id: string) => id === '' || id === '0'
  const [account, setAccount] = useState(aiAccount)

  // What was saved, so the section opened again starts from it rather than
  // from the answer cached before the change.
  const remember = (savedMode: string, savedAccount: string) =>
    queryClient.setQueryData(
      ['forums', 'ai', forumId],
      (old: Awaited<ReturnType<typeof forumsApi.getAiPrompts>> | undefined) =>
        old ? { ...old, mode: savedMode, account: savedAccount } : old
    )

  const handleModeChange = async (val: string) => {
    const apiMode = val === 'off' ? '' : val
    try {
      await forumsApi.setAiSettings(forumId, apiMode, account)
      setMode(val)
      remember(apiMode, account)
      onSave()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to update AI settings`))
    }
  }

  const handleAccountChange = async (val: string) => {
    const newAccount = val === DEFAULT_ACCOUNT ? '' : val
    const apiMode = mode === 'off' ? '' : mode
    try {
      await forumsApi.setAiSettings(forumId, apiMode, newAccount)
      setAccount(newAccount)
      remember(apiMode, newAccount)
      onSave()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to update AI settings`))
    }
  }

  const showPrompts = mode !== 'off'

  return (
    <Section title={t`AI`}>
      <FieldRow label={t`AI actions on posts`}>
        <Select
          value={mode}
          onValueChange={handleModeChange}
          disabled={isLoading}
        >
          <SelectTrigger className='w-full max-w-xs'>
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value='off'>
              <Trans>Disabled</Trans>
            </SelectItem>
            <SelectItem value='tag'>
              <Trans context='AI mode'>Tag</Trans>
            </SelectItem>
          </SelectContent>
        </Select>
      </FieldRow>
      {mode !== 'off' && (
        <FieldRow label={t`Account`}>
          <Select
            value={isDefaultAccount(account) ? DEFAULT_ACCOUNT : account}
            onValueChange={handleAccountChange}
            disabled={isLoading}
          >
            <SelectTrigger className='w-full max-w-xs'>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value={DEFAULT_ACCOUNT}>
                <Trans>Default account</Trans>
              </SelectItem>
              {[...accounts]
                .sort((a, b) =>
                  naturalCompare(
                    a.label || a.identifier,
                    b.label || b.identifier
                  )
                )
                .map((acc) => (
                  <SelectItem key={acc.id} value={String(acc.id)}>
                    {acc.label || acc.identifier}
                  </SelectItem>
                ))}
            </SelectContent>
          </Select>
        </FieldRow>
      )}
      {mode !== 'off' && (
        <AiPromptsEditor forumId={forumId} showPrompts={showPrompts} />
      )}
    </Section>
  )
}

// Template placeholder names, not UI labels, so they are not translated.
const TAG_VARIABLES = '{{posts}}'
const SCORE_VARIABLES = '{{interests}}, {{posts}}'

// The editor itself is AiPromptsEditor in @mochi/web, shared with the feeds
// app. What stays here is which prompts this app offers and their wording.
function AiPromptsEditor({
  forumId,
  showPrompts,
}: {
  forumId: string
  showPrompts: boolean
}) {
  const { t } = useLingui()
  const types: AiPromptType[] = showPrompts
    ? [
        { type: 'tag', label: t`Tag prompt`, variables: TAG_VARIABLES },
        { type: 'score', label: t`Score prompt`, variables: SCORE_VARIABLES },
      ]
    : []

  return (
    <SharedAiPromptsEditor entityId={forumId} types={types} api={forumsApi} />
  )
}

interface AccessTabProps {
  forumId: string
}

function AccessTab({ forumId }: AccessTabProps) {
  const { t } = useLingui()
  const FORUMS_ACCESS_LEVELS = useForumsAccessLevels()
  const [dialogOpen, setDialogOpen] = useState(false)
  const [userSearchQuery, setUserSearchQuery] = useState('')

  const {
    data: accessData,
    isLoading: isLoadingRules,
    error: rulesErrorRaw,
    refetch: refetchRules,
  } = useForumAccess(forumId)

  const {
    data: userSearchData,
    isLoading: userSearchLoading,
    error: userSearchErrorRaw,
    refetch: refetchUserSearch,
  } = useUserSearch(userSearchQuery)

  const {
    data: groupsData,
    error: groupsErrorRaw,
    refetch: refetchGroups,
  } = useGroups()

  const rules = useMemo<AccessRule[]>(() => {
    const accessList = coerceObjectArray<{
      id: string
      level: string | null
      name?: string
      owner?: boolean
    }>(accessData?.data?.access)
    return accessList
      .filter((item) => item.level !== null || item.owner)
      .map((item) => ({
        subject: item.id,
        operation: item.level ?? '*',
        grant: 1,
        name: item.name,
        owner: item.owner,
      }))
  }, [accessData])
  const rulesError = rulesErrorRaw ?? null
  const userSearchError =
    userSearchQuery.length >= 1 && userSearchErrorRaw
      ? userSearchErrorRaw
      : null
  const groupsError = groupsErrorRaw ?? null
  const canManageRules = !rulesError && !isLoadingRules && !!accessData
  const userSearchResults = coerceObjectArray<{ id: string; name: string }>(
    userSearchData?.data?.results
  )
  // Read as the list it is typed as: a wrong shape fails visibly rather than
  // becoming one nameless row.
  const groups = groupsData?.data?.groups ?? []

  const handleAdd = async (
    subject: string,
    subjectName: string,
    level: string
  ) => {
    if (!canManageRules) return
    try {
      await forumsApi.setAccess({
        forum: forumId,
        user: subject,
        level: level as 'view' | 'vote' | 'comment' | 'post' | 'none',
      })
      toast.success(t`Access set for ${subjectName}`)
      await refetchRules()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to set access level`))
      throw error
    }
  }

  const handleRevoke = async (subject: string) => {
    if (!canManageRules) return
    try {
      await forumsApi.revokeAccess({ forum: forumId, user: subject })
      toast.success(t`Access removed`)
      await refetchRules()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to remove access`))
    }
  }

  const handleLevelChange = async (subject: string, newLevel: string) => {
    if (!canManageRules) return
    try {
      await forumsApi.setAccess({
        forum: forumId,
        user: subject,
        level: newLevel as 'view' | 'vote' | 'comment' | 'post' | 'none',
      })
      toast.success(t`Access level updated`)
      await refetchRules()
    } catch (error) {
      toast.error(getErrorMessage(error, t`Failed to update access level`))
    }
  }

  const ownerId = rules.find((rule) => rule.owner)?.subject

  return (
    <div className='space-y-6'>
      <Section
        title={t`Access management`}
        action={
          <Button
            onClick={() => setDialogOpen(true)}
            size='sm'
            variant='outline'
            disabled={!canManageRules}
          >
            <Plus className='me-2 size-4' />
            <Trans>Add rule</Trans>
          </Button>
        }
      >
        <div className='space-y-4'>
          <AccessDialog
            open={dialogOpen}
            onOpenChange={setDialogOpen}
            onAdd={handleAdd}
            levels={FORUMS_ACCESS_LEVELS.filter((l) => l.value !== 'none')}
            defaultLevel='post'
            userSearchResults={userSearchResults}
            userSearchLoading={userSearchLoading}
            userSearchError={userSearchError}
            onRetryUserSearch={() => {
              void refetchUserSearch()
            }}
            onUserSearch={setUserSearchQuery}
            groups={groups}
            groupsError={groupsError}
            onRetryGroups={() => {
              void refetchGroups()
            }}
          />

          {rulesError ? (
            <GeneralError
              error={rulesError}
              minimal
              mode='inline'
              reset={() => {
                void refetchRules()
              }}
            />
          ) : (
            <AccessList
              rules={rules}
              levels={FORUMS_ACCESS_LEVELS}
              onLevelChange={handleLevelChange}
              onRevoke={handleRevoke}
              isLoading={isLoadingRules}
              error={null}
            />
          )}
        </div>
      </Section>
      <MembersSection
        forumId={forumId}
        ownerId={ownerId}
        canRemove={canManageRules}
      />
    </div>
  )
}

interface MembersSectionProps {
  forumId: string
  ownerId?: string
  canRemove: boolean
}

// Removing a member drops their membership and nothing more: a public forum's
// wildcard grants still admit them, and they may join again. Blocking is the
// "No access" level from the Access tab, offered here on the row: a deny on
// every level, and the server drops the membership with it. Either way the
// member's own host purges its replica and tells them. `canRemove` follows the
// access rules query, which is the only source of the owner's id; without it
// the owner's own row could offer a removal the server ignores.
// Exported for its test; not a route entry point.
export function MembersSection({
  forumId,
  ownerId,
  canRemove,
}: MembersSectionProps) {
  const { t } = useLingui()
  const { data, isLoading, error, refetch } = useForumMembers(forumId)
  const removeMember = useRemoveForumMember(forumId)
  const blockMember = useBlockForumMember(forumId)
  const [pending, setPending] = useState<{
    id: string
    name: string
    kind: 'remove' | 'block'
  } | null>(null)

  const busy = removeMember.isPending || blockMember.isPending
  const name = pending?.name ?? ''
  // A member id that cannot be one path segment gives no address: initials.
  const assetUrl = (id: string, asset: 'avatar' | 'style') =>
    tryPath(
      () =>
        `${getAppPath()}/${path`${forumPath(forumId)}/-/members/${id}/asset/${asset}`}`
    ) ?? ''

  return (
    <Section title={t`Members`}>
      {/* No currentUserId: the Access tab needs manage, which only the owner
          holds, so the viewer is always the row already tagged Owner. */}
      <MemberList
        members={coerceObjectArray<{ id: string; name: string }>(
          data?.data?.members
        )}
        ownerId={ownerId}
        avatarUrls={(id) => ({
          src: assetUrl(id, 'avatar'),
          styleUrl: assetUrl(id, 'style'),
        })}
        onRemove={
          canRemove
            ? (member) =>
                setPending({
                  id: member.id,
                  name:
                    member.name || t({ message: 'Unknown', context: 'person' }),
                  kind: 'remove',
                })
            : undefined
        }
        onBlock={
          canRemove
            ? (member) =>
                setPending({
                  id: member.id,
                  name:
                    member.name || t({ message: 'Unknown', context: 'person' }),
                  kind: 'block',
                })
            : undefined
        }
        disabled={busy}
        isLoading={isLoading}
        error={error ?? null}
        onRetry={() => {
          void refetch()
        }}
      />

      <ConfirmDialog
        open={pending !== null}
        onOpenChange={(open) => {
          if (!open && !busy) setPending(null)
        }}
        title={
          pending?.kind === 'block' ? t`Block ${name}?` : t`Remove ${name}?`
        }
        desc={
          pending?.kind === 'block'
            ? t`They can no longer view this forum.`
            : t`Their votes in this forum are deleted.`
        }
        confirmText={pending?.kind === 'block' ? t`Block` : t`Remove`}
        icon={
          pending?.kind === 'block' ? (
            <Ban className='size-4' />
          ) : (
            <UserMinus className='size-4' />
          )
        }
        destructive
        isLoading={busy}
        handleConfirm={() => {
          if (!pending) return
          const done = { onSuccess: () => setPending(null) }
          if (pending.kind === 'block') blockMember.mutate(pending.id, done)
          else removeMember.mutate(pending.id, done)
        }}
      />
    </Section>
  )
}

interface ModerationTabProps {
  forumId: string
}

// Exported for the revert-on-rejection test; not a route entry point.
export function ModerationTab({ forumId }: ModerationTabProps) {
  const { t } = useLingui()
  const [isLoading, setIsLoading] = useState(true)
  const [loadError, setLoadError] = useState<unknown>(null)
  const [settings, setSettings] = useState({
    moderation_posts: false,
    moderation_comments: false,
    moderation_new: false,
    new_user_days: 0,
    post_limit: 0,
    comment_limit: 0,
    limit_window: 3600,
  })
  // The settings as the server last stored them: what a refused save rolls
  // back to. Not `settings`, which a number field's keystrokes have already
  // changed to the value being refused.
  const saved = useRef(settings)

  const loadSettings = useCallback(async () => {
    setIsLoading(true)
    setLoadError(null)
    try {
      const response = await forumsApi.getModerationSettings({ forum: forumId })
      if (response.data?.settings) {
        saved.current = response.data.settings
        setSettings(response.data.settings)
      }
    } catch (error) {
      setLoadError(error)
    } finally {
      setIsLoading(false)
    }
  }, [forumId])

  useEffect(() => {
    void loadSettings()
  }, [loadSettings])

  const saveSettings = useCallback(
    async (newSettings: typeof settings) => {
      try {
        await forumsApi.saveModerationSettings({
          forum: forumId,
          ...newSettings,
        })
        saved.current = newSettings
      } catch (error) {
        // The server rejected the change: roll back to what is stored so the
        // UI reflects it, not the value that failed.
        setSettings(saved.current)
        toast.error(
          getErrorMessage(error, t`Failed to save moderation settings`)
        )
      }
    },
    [forumId, t]
  )

  const updateSetting = <K extends keyof typeof settings>(
    key: K,
    value: (typeof settings)[K]
  ) => {
    const nextValue =
      key === 'limit_window'
        ? (clampLimitWindow(value as number) as (typeof settings)[K])
        : value
    const next = { ...settings, [key]: nextValue }
    // Apply optimistically, then fire the network save OUTSIDE the state
    // updater: the updater must stay a pure function React can call twice.
    setSettings(next)
    void saveSettings(next)
  }

  if (isLoading) {
    return (
      <div className='space-y-6'>
        <Skeleton className='h-48 w-full rounded-xl' />
        <Skeleton className='h-48 w-full rounded-xl' />
      </div>
    )
  }

  if (loadError) {
    return (
      <GeneralError
        error={loadError}
        minimal
        mode='inline'
        reset={() => {
          void loadSettings()
        }}
      />
    )
  }

  return (
    <div className='space-y-6'>
      <Section
        title={t`Pre-moderation`}
        description={t`Require approval before content becomes visible`}
      >
        <div className='space-y-4 py-2 text-sm'>
          <label className='border-border/40 flex items-center justify-between border-b py-2'>
            <div className='space-y-0.5'>
              <span className='font-medium'>
                <Trans>Require approval for new posts</Trans>
              </span>
              <p className='text-muted-foreground text-xs'>
                <Trans>New threads must be approved</Trans>
              </p>
            </div>
            <Switch
              checked={settings.moderation_posts}
              onCheckedChange={(checked) =>
                updateSetting('moderation_posts', checked)
              }
            />
          </label>

          <label className='border-border/40 flex items-center justify-between border-b py-2'>
            <div className='space-y-0.5'>
              <span className='font-medium'>
                <Trans>Require approval for new comments</Trans>
              </span>
              <p className='text-muted-foreground text-xs'>
                <Trans>Replies must be approved</Trans>
              </p>
            </div>
            <Switch
              checked={settings.moderation_comments}
              onCheckedChange={(checked) =>
                updateSetting('moderation_comments', checked)
              }
            />
          </label>

          <label className='flex items-center justify-between py-2'>
            <div className='space-y-0.5'>
              <span className='font-medium'>
                <Trans>Require approval for new users</Trans>
              </span>
              <p className='text-muted-foreground text-xs'>
                <Trans>
                  Content from users below a threshold must be approved
                </Trans>
              </p>
            </div>
            <Switch
              checked={settings.moderation_new}
              onCheckedChange={(checked) =>
                updateSetting('moderation_new', checked)
              }
            />
          </label>

          {!!settings.moderation_new && (
            <div className='bg-muted/40 mt-4 flex items-center gap-3 rounded-lg p-4'>
              <span className='text-sm font-medium'>
                <Trans>New user threshold:</Trans>
              </span>
              <div className='flex items-center gap-2'>
                <Input
                  type='number'
                  min={0}
                  value={settings.new_user_days}
                  onChange={(e) =>
                    setSettings((s) => ({
                      ...s,
                      new_user_days: parseInt(e.target.value) || 0,
                    }))
                  }
                  onBlur={(e) =>
                    updateSetting(
                      'new_user_days',
                      parseInt(e.target.value) || 0
                    )
                  }
                  className='h-8 w-16 text-center'
                />
                <span className='text-muted-foreground text-xs font-medium'>
                  <Trans>days</Trans>
                </span>
              </div>
            </div>
          )}
        </div>
      </Section>

      <Section
        title={t`Rate limiting`}
        description={t`Prevent spam by limiting how often users can post`}
      >
        <div className='space-y-4 py-2 text-sm'>
          <div className='border-border/40 flex items-center justify-between border-b py-2'>
            <span className='font-medium'>
              <Trans>Post limit</Trans>
            </span>
            <div className='flex items-center gap-2'>
              <Input
                type='number'
                min={0}
                value={settings.post_limit}
                onChange={(e) =>
                  setSettings((s) => ({
                    ...s,
                    post_limit: parseInt(e.target.value) || 0,
                  }))
                }
                onBlur={(e) =>
                  updateSetting('post_limit', parseInt(e.target.value) || 0)
                }
                className='h-8 w-16 text-center'
              />
              <span className='text-muted-foreground text-xs'>
                <Trans>posts</Trans>
              </span>
            </div>
          </div>

          <div className='border-border/40 flex items-center justify-between border-b py-2'>
            <span className='font-medium'>
              <Trans>Comment limit</Trans>
            </span>
            <div className='flex items-center gap-2'>
              <Input
                type='number'
                min={0}
                value={settings.comment_limit}
                onChange={(e) =>
                  setSettings((s) => ({
                    ...s,
                    comment_limit: parseInt(e.target.value) || 0,
                  }))
                }
                onBlur={(e) =>
                  updateSetting('comment_limit', parseInt(e.target.value) || 0)
                }
                className='h-8 w-16 text-center'
              />
              <span className='text-muted-foreground text-xs'>
                <Trans>replies</Trans>
              </span>
            </div>
          </div>

          <div className='flex items-center justify-between py-2'>
            <span className='font-medium'>
              <Trans>Window duration</Trans>
            </span>
            <div className='flex items-center gap-2'>
              <Input
                type='number'
                min={60}
                value={settings.limit_window}
                onChange={(e) =>
                  setSettings((s) => ({
                    ...s,
                    limit_window: parseInt(e.target.value) || 0,
                  }))
                }
                onBlur={(e) =>
                  updateSetting('limit_window', parseInt(e.target.value) || 0)
                }
                className='h-8 w-24 text-center'
              />
              <span className='text-muted-foreground text-xs'>
                <Trans>seconds</Trans>
              </span>
            </div>
          </div>
        </div>
      </Section>
    </div>
  )
}
