export const PHOENIX_ORIGIN = 'https://groupher-api.fly.dev'

export const phoenixUrl = (base: string, pathname: string, search: string): URL => {
  const url = new URL(base)
  url.pathname = pathname
  url.search = search
  return url
}
