import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

export const COPY_ACTIONS = [
  {
    key: 'link',
    title: 'Copy link',
    desc: 'Copy the current page URL',
    Icon: Icon.Link,
    external: false,
  },
  {
    key: 'markdown',
    title: 'Copy as Markdown',
    desc: 'Copy the .md version for AI context',
    Icon: Logo.Markdown,
    external: false,
  },
  {
    key: 'view-md',
    title: 'View as Markdown',
    desc: 'Open the plain Markdown page',
    Icon: Icon.OpenExternal,
    external: false,
  },
  {
    key: 'chatgpt',
    title: 'Open in ChatGPT',
    desc: 'Ask questions with this page as context',
    Icon: Icon.Robot,
    external: true,
  },
  {
    key: 'claude',
    title: 'Open in Claude',
    desc: 'Start an AI conversation from this doc',
    Icon: Icon.ChatCircleText,
    external: true,
  },
] as const

export const SHARE_ACTIONS = [
  {
    key: 'wechat',
    title: 'WeChat QR',
    desc: 'Share this page by QR code',
    Icon: Logo.WeChat,
  },
  {
    key: 'weibo',
    title: 'Share to Weibo',
    desc: 'Post this document link to Weibo',
    Icon: Logo.Weibo,
  },
  {
    key: 'linkedin',
    title: 'Share to LinkedIn',
    desc: 'Share with your professional network',
    Icon: Logo.LinkedIn,
  },
  {
    key: 'image',
    title: 'Share image',
    desc: 'Create a wallpaper-style long image',
    Icon: Icon.FileImage,
  },
  {
    key: 'download',
    title: 'Download image',
    desc: 'Save the generated social card',
    Icon: Icon.DownloadSimple,
  },
  {
    key: 'native',
    title: 'System share',
    desc: 'Use the browser or mobile share sheet',
    Icon: Icon.ShareNetwork,
  },
] as const
