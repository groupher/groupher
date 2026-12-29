const TWEMOJI_VERSION = '14.0.2'

/** Returns twemoji src for the frontend shared workflow. */
export const getTwemojiSrc = (unified: string): string =>
  `https://cdn.jsdelivr.net/gh/twitter/twemoji@${TWEMOJI_VERSION}/assets/svg/${unified}.svg`
