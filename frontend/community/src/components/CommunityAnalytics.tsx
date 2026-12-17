import { useEffect } from 'react'

type TrackerPayload = {
  website: string
  url: string
  name?: string
}

declare global {
  interface Window {
    groupherCommunityPageview?: (type: string, payload: TrackerPayload) => TrackerPayload | false
  }
}

const loadedWebsites = new Set<string>()
let activeWebsite: string | undefined

export default function CommunityAnalytics({ websiteId }: { websiteId: string | undefined }) {
  useEffect(() => {
    if (!websiteId) return

    activeWebsite = websiteId
    window.groupherCommunityPageview = (type, payload) => {
      // An earlier community's tracker can still observe navigation in this document.
      if (type !== 'event' || payload.name || payload.website !== activeWebsite) return false
      if (new URL(payload.url, location.href).pathname !== location.pathname) return false
      return payload
    }

    if (!loadedWebsites.has(websiteId)) {
      const tracker = document.createElement('script')
      tracker.src = 'https://analysis.groupher.com/script.js'
      tracker.dataset.websiteId = websiteId
      tracker.dataset.beforeSend = 'groupherCommunityPageview'
      tracker.dataset.doNotTrack = 'true'
      tracker.onerror = () => {
        loadedWebsites.delete(websiteId)
        tracker.remove()
      }
      loadedWebsites.add(websiteId)
      document.head.append(tracker)
    }

    return () => {
      activeWebsite = undefined
    }
  }, [websiteId])

  return null
}
