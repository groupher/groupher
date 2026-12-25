declare module 'cloudflare:workers' {
  export const env: { WORKSPACE_ASSETS?: { fetch(request: Request): Promise<Response> } }

  /** Extends the current Worker request lifetime without delaying the response. */
  export function waitUntil(promise: Promise<unknown>): void
}
