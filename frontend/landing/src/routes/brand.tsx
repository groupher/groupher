import { createFileRoute } from '@tanstack/react-router'

import Brand from '../widgets/Brand'

const TITLE = 'Brand assets | Groupher'
const DESCRIPTION = 'Preview and download the official Groupher logos.'

export const Route = createFileRoute('/brand')({
  component: Brand,
  head: () => ({
    links: [{ rel: 'canonical', href: 'https://groupher.com/brand' }],
    meta: [
      { title: TITLE },
      { name: 'description', content: DESCRIPTION },
      { property: 'og:title', content: TITLE },
      { property: 'og:description', content: DESCRIPTION },
      { name: 'twitter:title', content: TITLE },
      { name: 'twitter:description', content: DESCRIPTION },
    ],
  }),
})
