export const PHOENIX_ORIGIN = 'https://groupher-api.fly.dev'

export const phoenixUrl = (base: string, pathname: string, search: string): URL => {
  const url = new URL(base)
  url.pathname = pathname
  url.search = search
  return url
}

export const tokenDigest = async (token: string): Promise<string> => {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(token))
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, '0')).join('')
}
