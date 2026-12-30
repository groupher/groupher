import useTrans from '~/hooks/useTrans'

/** 提供镜像选择、影响提示及命令结果的双语文案。 */
export default function useMirrorLabels() {
  const { locale } = useTrans()
  return locale === 'zh'
    ? {
        action: '镜像现有页面',
        target: '目标目录',
        source: '来源社区标识',
        find: '查找集合',
        collection: '来源集合',
        page: '原文',
        choose: '请选择',
        empty: '该集合暂无可选页面',
        audience: '发布后，能访问目标集合的读者将看到此页面。公开社区的访客也可阅读。',
        reuse: '镜像复用原文。任一位置发布的新正文会同步到所有镜像。',
        failed: '无法创建镜像，请核对来源和目标的访问权限及目录状态。',
        unavailable: '无法读取来源，请检查社区、集合和访问权限。',
        pending: '等待目录保存后再创建镜像。',
        created: '已添加镜像，发布目录后生效。',
      }
    : {
        action: 'Mirror a page',
        target: 'Destination',
        source: 'Source community slug',
        find: 'Find collections',
        collection: 'Source collection',
        page: 'Original page',
        choose: 'Select',
        empty: 'No available pages in this collection.',
        audience:
          'After publishing, readers of the destination collection can see this page, including visitors in public communities.',
        reuse:
          'The mirror shares the original content. Publishing an update from any location updates every mirror.',
        failed:
          'Could not create the mirror. Check access to both locations and the destination folder.',
        unavailable: 'Could not load the source. Check the community, collection and permissions.',
        pending: 'Save the folder before creating a mirror.',
        created: 'Mirror added. Publish the directory to make it visible.',
      }
}
