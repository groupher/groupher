import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

import useTwBelt from '~/hooks/useTwBelt'

import { SHARE_TYPE } from '../../constant'

export default function useSalon() {
  const { cn, fg, fill, cut, hover } = useTwBelt()

  return {
    wrapper: 'px-5 pb-4 w-full min-h-44 trans-all-200',
    header: 'row items-end mt-4 pl-6 mb-5',
    hint: cn('text-xs', fg('digest')),
    article: cn('text-sm mx-1', cut('w-44'), fg('title')),
    inner: 'row wrap',
    //
    media: cn('size-20 column-align-both', hover('bg')),
    logoBox: 'size-8 align-both',
    icon: cn('size-7', fill('digest'), hover('icon')),
    title: cn('text-xs mt-1', hover('fg')),
  }
}

export const PlatformGlyph = {
  [SHARE_TYPE.LINKS]: Icon.Link,
  [SHARE_TYPE.EMBED]: Icon.Code,
  [SHARE_TYPE.WECHAT]: Logo.WeChat,
  [SHARE_TYPE.TWITTER]: Logo.Twitter,
  [SHARE_TYPE.EMAIL]: Icon.Envelope,
  [SHARE_TYPE.TELEGRAM]: Logo.Telegram,
  [SHARE_TYPE.WEIBO]: Logo.Weibo,
  [SHARE_TYPE.DOUBAN]: Logo.Douban,
  [SHARE_TYPE.FACEBOOK]: Logo.Facebook,
}
