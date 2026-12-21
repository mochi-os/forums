// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useMemo } from 'react'
import { z } from 'zod'
import { useLingui } from '@lingui/react/macro'

// Characters disallowed in post titles (matches backend validation for "name" type)
const DISALLOWED_CHARS = /[<>\r\n]/

/**
 * Post form validation, built in a hook: the lingui macro only rewrites a `t`
 * destructured from useLingui in the same scope, so a `t` passed as an argument
 * never reaches the catalogs and resolves to an empty string.
 *
 * A body is required only of a post with no link and no attachment, as the
 * server requires it: a link post, or one of pictures alone, says what it is
 * without words. files() answers how many attachments the post has; the form
 * keeps them outside its fields.
 */
export function usePostSchema(files: () => number = () => 0) {
  const { t } = useLingui()
  return useMemo(
    () =>
      z
        .object({
          title: z
            .string()
            .min(1, t`Title is required`)
            .max(1000, t`Title must be 1000 characters or less`)
            .refine((val) => !DISALLOWED_CHARS.test(val), {
              message: t`Title cannot contain < or > characters`,
            }),
          body: z.string(),
          url: z
            .string()
            .trim()
            .max(2048, t`The link must be 2048 characters or less`)
            .refine((val) => val === '' || /^https?:\/\/\S+$/i.test(val), {
              message: t`The link must be a web address`,
            })
            .optional(),
          // Whether the post is sensitive and its language (phase 21).
          sensitive: z.boolean().optional(),
          language: z.string().optional(),
        })
        .superRefine((values, context) => {
          if (values.body === '' && !values.url && files() === 0) {
            context.addIssue({
              code: 'custom',
              path: ['body'],
              message: t`Content is required`,
            })
          }
        }),
    [t, files]
  )
}

export type PostFormValues = z.infer<ReturnType<typeof usePostSchema>>
