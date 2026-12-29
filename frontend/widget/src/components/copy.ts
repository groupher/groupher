const en = {
  open: 'Community',
  post: 'Post',
  kanban: 'Kanban',
  changelog: 'Changelog',
  doc: 'Doc',
  loading: 'Loading…',
  empty: 'Nothing published here yet.',
  unavailable: 'Content could not be loaded.',
  retry: 'Try again',
  noViews: 'No public content is available.',
  expand: 'Expand',
  reduce: 'Reduce size',
  close: 'Close',
  more: 'View all',
  todo: 'To do',
  wip: 'In progress',
  done: 'Done',
}

const zh: typeof en = {
  open: '社区动态',
  post: '讨论',
  kanban: '看板',
  changelog: '更新日志',
  doc: '文档',
  loading: '加载中…',
  empty: '这里还没有已发布的内容。',
  unavailable: '暂时无法加载内容。',
  retry: '重试',
  noViews: '暂无公开内容。',
  expand: '放大',
  reduce: '还原',
  close: '关闭',
  more: '查看全部',
  todo: '待处理',
  wip: '进行中',
  done: '已完成',
}

/** Select panel copy from the host page language or the visitor's browser locale. */
export function widgetCopy() {
  return (document.documentElement.lang || navigator.language).toLowerCase().startsWith('zh')
    ? zh
    : en
}
