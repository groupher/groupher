import type { DraftStore } from '../annotations/storage'
import type { Draft } from '../annotations/types'
import { postingAccess } from './posting-session'
import { uploadWidgetFile } from './upload'

function matchesPendingPost(draft: Draft): boolean {
  const pending = draft.pendingPost
  return (
    !!pending &&
    draft.body === pending.body &&
    draft.category === (pending.category === 'feature' ? 'idea' : pending.category) &&
    (draft.visibility ?? 'public') === (pending.visibility ?? 'public') &&
    JSON.stringify(draft.annotations) ===
      JSON.stringify((pending.marks ?? []).map((mark) => mark.item)) &&
    draft.attachments.length === (pending.files?.length ?? 0) &&
    draft.attachments.every(
      (file, i) =>
        pending.files?.[i]?.id === file.id && pending.files[i].visibility === file.visibility,
    )
  )
}

function captureEnvironment(endpoint: URL) {
  const ua = navigator.userAgent
  const browser = /Edg/.test(ua)
    ? 'edge'
    : /Firefox|FxiOS/.test(ua)
      ? 'firefox'
      : /Chrome|CriOS/.test(ua)
        ? 'chrome'
        : /Safari/.test(ua)
          ? 'safari'
          : 'other'
  const os = /Android/.test(ua)
    ? 'android'
    : /iPhone|iPad|iPod/.test(ua)
      ? 'ios'
      : /Macintosh/.test(ua)
        ? 'macos'
        : /Windows/.test(ua)
          ? 'windows'
          : /Linux/.test(ua)
            ? 'linux'
            : 'other'
  const install = Array.from(document.scripts).find(
    (script) => script.dataset.widgetId === endpoint.searchParams.get('widgetId'),
  )
  const version = install?.dataset.appVersion
  return {
    browser,
    os,
    width: innerWidth,
    height: innerHeight,
    ...(version && /^[A-Za-z0-9._+-]{1,64}$/.test(version) && { appVersion: version }),
  }
}

/** 根据安装的查询参数允许清单生成提交来源路径。 */
export function submissionPath(url: URL, allowed: string[]): string {
  const query = new URLSearchParams()
  for (const [key, value] of url.searchParams) {
    if (allowed.includes(key)) query.append(key, value)
  }
  return query.size ? url.pathname + '?' + query.toString() : url.pathname
}

/** 使用草稿的命令 ID 确认上传并提交帖子或回复。 */
export async function sendPost(endpoint: URL, store: DraftStore): Promise<void> {
  const draft = store.draft
  const reply = draft.target.type === 'comment'
  const ids = reply ? /^comment:([1-9]\d*)(?::([1-9]\d*))?$/.exec(draft.target.key) : null
  if (reply && !ids) throw new Error('回复目标无效。')
  if (!draft.body.trim()) throw new Error(reply ? '请填写回复正文。' : '请填写帖子正文。')
  if (draft.pendingPost && !matchesPendingPost(draft))
    throw new Error('当前草稿与待确认的投稿不一致，已停止重试。')
  if (!draft.pendingPost) {
    if (
      draft.annotations.some(
        (a) => a.screenshot.status === 'pending' || a.screenshot.status === 'failed',
      )
    )
      throw new Error('请等待截图完成，或先确认移除失败的截图。')
    if (
      draft.annotations.some((a) => a.visibility === 'admins_only') &&
      draft.annotations.some((a) => a.visibility !== 'admins_only' && a.screenshot.dataUrl)
    )
      throw new Error('同一草稿含受限标注，请先移除公开标注的截图。')
  }
  const access = await postingAccess(endpoint, store.postingPartition)
  await store.bindSubmission(access.partitionKey)
  const bodyToSend = (draft.pendingPost?.body ?? draft.body).trim().replace(/\r\n?/g, '\n')
  const length = Array.from(
    new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(bodyToSend),
  ).length
  const label = reply ? '回复正文' : '帖子正文'
  if (length < access.bodyLength.min)
    throw new Error(`${label}至少需要 ${access.bodyLength.min} 个字符。`)
  if (length > access.bodyLength.max)
    throw new Error(`${label}最多允许 ${access.bodyLength.max} 个字符。`)
  const pending: NonNullable<Draft['pendingPost']> = draft.pendingPost ?? {
    commandId: crypto.randomUUID(),
    partitionKey: access.partitionKey,
    ...(access.captureEnvironment && { environment: captureEnvironment(endpoint) }),
    path: submissionPath(new URL(location.href), access.urlQueryAllowlist),
    marks: draft.annotations.map((item) => ({ item: structuredClone(item) })),
    files: draft.attachments.map((file) => ({ ...file })),
    category: draft.category,
    ...(!reply && { visibility: draft.visibility ?? 'public' }),
    body: draft.body,
  }
  if (pending.partitionKey !== access.partitionKey)
    throw new Error('投稿身份已更换，原投稿未重试。')
  draft.pendingPost = pending
  await store.flush()
  if (store.storageStatus !== 'saved') throw new Error('暂时无法保存发送记录，请稍后重试。')
  const attachments = []
  for (const file of pending.files ?? []) {
    if (!file.uploadRef) {
      if (!file.blob) throw new Error('附件内容缺失，请重新选择文件。')
      file.uploadRef = await uploadWidgetFile(
        endpoint,
        access.token,
        pending.commandId,
        file.name,
        file.blob,
      )
      await store.flush()
      if (store.storageStatus !== 'saved') throw new Error('文件上传记录尚未保存，请重试。')
    }
    attachments.push({ uploadRef: file.uploadRef, visibility: file.visibility ?? 'inherit' })
  }
  const annotations = []
  for (const mark of pending.marks ?? []) {
    const { item } = mark
    if (item.screenshot.status === 'pending' || item.screenshot.status === 'failed')
      throw new Error('请等待截图完成，或先确认移除失败的截图。')
    if (item.screenshot.dataUrl && (!mark.imageUploadRef || !mark.thumbnailUploadRef)) {
      if (
        item.visibility !== 'admins_only' &&
        pending.marks?.some((other) => other.item.visibility === 'admins_only')
      )
        throw new Error('同一草稿含受限标注，请先移除公开标注的截图。')
      const image = new Image()
      image.src = item.screenshot.dataUrl
      await image.decode()
      for (const field of ['imageUploadRef', 'thumbnailUploadRef'] as const) {
        if (mark[field]) continue
        const canvas = document.createElement('canvas')
        const scale =
          field === 'thumbnailUploadRef'
            ? Math.min(1, 320 / Math.max(image.naturalWidth, image.naturalHeight))
            : 1
        canvas.width = Math.max(1, Math.round(image.naturalWidth * scale))
        canvas.height = Math.max(1, Math.round(image.naturalHeight * scale))
        const ctx = canvas.getContext('2d')
        if (!ctx) throw new Error('无法生成截图。')
        ctx.drawImage(image, 0, 0, canvas.width, canvas.height)
        const blob = await new Promise<Blob | null>((resolve) =>
          canvas.toBlob(resolve, 'image/png'),
        )
        if (!blob) throw new Error('无法生成截图。')
        mark[field] = await uploadWidgetFile(
          endpoint,
          access.token,
          pending.commandId,
          field + '.png',
          blob,
        )
        await store.flush()
        if (store.storageStatus !== 'saved') throw new Error('截图上传记录尚未保存。')
      }
    }
    annotations.push({
      id: item.id,
      note: item.note,
      visibility: item.visibility ?? 'inherit',
      imageUploadRef: mark.imageUploadRef,
      thumbnailUploadRef: mark.thumbnailUploadRef,
      anchor: {
        type: item.type,
        selector: item.target.selector,
        boundaries: item.target.boundaries,
        relativeSelector: item.target.relativeSelector,
        point: item.point,
        region: item.region,
        viewport: item.viewport,
        scroll: item.scroll,
        pageKey: item.identity.pageKey.split(/[?#]/)[0],
        pathname: item.identity.pathname,
        scope: item.identity.scope,
        hostObjectKey: item.identity.hostObjectKey,
        hostStateKey: item.identity.hostStateKey,
        businessObjectKey: item.identity.businessObjectKey,
        stateKey: item.identity.stateKey,
        inner: item.screenshot.inner,
      },
    })
  }
  const url = new URL('/api/content/publish', endpoint)
  url.search = endpoint.search
  const { commandId, path, category, body } = pending
  const response = await fetch(url, {
    method: 'POST',
    credentials: 'omit',
    referrerPolicy: 'origin',
    redirect: 'error',
    headers: { 'content-type': 'application/json', authorization: 'Bearer ' + access.token },
    body: JSON.stringify({
      commandId,
      path,
      body,
      attachments,
      annotations,
      ...(access.captureEnvironment && pending.environment && { environment: pending.environment }),
      ...(ids
        ? { postInnerId: Number(ids[1]), ...(ids[2] && { commentInnerId: Number(ids[2]) }) }
        : { category, ...(pending.visibility && { visibility: pending.visibility }) }),
    }),
  })
  if (response.status === 422) {
    const reason = await response.json().catch(() => null)
    if (reason?.error === 'invalid_body_length') {
      // The publisher rejected this command before writing. Edits can start a new command.
      delete draft.pendingPost
      await store.flush()
      const { min, max } = reason.bodyLength
      throw new Error(`${label}需为 ${min} 至 ${max} 个字符，请返回编辑。`)
    }
  }
  if (!response.ok) throw new Error('发送未确认，草稿已保留。请重试。')
  const receipt = await response.json()
  if (
    receipt.commandId !== commandId ||
    typeof receipt.articleId !== 'string' ||
    (reply && !(Number.isSafeInteger(receipt.commentInnerId) && receipt.commentInnerId > 0)) ||
    !receipt.articleId
  ) {
    throw new Error('未收到对应帖子的回执，请重试。')
  }
  await store.confirmPost(commandId, matchesPendingPost(store.draft))
}
