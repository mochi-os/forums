// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.

// What the new post form needs from react-hook-form, zod and the select in
// PostMarks, loaded when the dialog first opens (create-post-dialog.tsx). The
// form's wording stays in create-post-dialog.tsx and post-schema.ts, so the
// catalogs keep finding it where they did.

export { useForm } from 'react-hook-form'
export { zodResolver } from '@hookform/resolvers/zod'
export {
  Form,
  FormControl,
  FormField,
  FormItem,
  FormLabel,
  FormMessage,
} from '@mochi/web'
export { usePostSchema } from '@/features/forums/post-schema'
export { PostMarks } from './post-marks'
