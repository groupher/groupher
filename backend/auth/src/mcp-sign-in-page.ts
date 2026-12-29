/**
 * 渲染 MCP 连接的登录入口，复用 Auth.js 签发的 CSRF 和已有身份提供方。
 *
 * 业务位置
 *
 *   MCP 登录跳转 -> Auth.js CSRF -> 身份提供方 -> MCP 同意页
 */

import { OAUTH_PROVIDERS } from './oauth-providers'

const copy = {
  en: {
    title: 'Connect your AI client to Groupher',
    intro: 'Sign in to Groupher to confirm which account you want to connect.',
    next: 'After signing in, you can share your basic profile or allow read-only access to analytics for a community you manage.',
    examples:
      'Analytics include traffic trends, popular pages, visitor sources and activity by time of day.',
    control:
      'On the next page, check the app name and review the requested permissions before approving. You can revoke access later in Workspace Settings → Integrations → MCP.',
    action: 'Continue with {provider}',
    unavailable: 'Sign-in is temporarily unavailable. Reload this page to try again.',
  },
  zh: {
    title: '将 AI 客户端连接到 Groupher',
    intro: '先登录 Groupher，确认要连接的账号。',
    next: '登录后，你可以选择仅共享账号基本信息，或允许只读访问你所管理的一个社区的分析数据。',
    examples: '分析数据包括流量趋势、热门页面、访客来源和活跃时段。',
    control:
      '请在下一页核对客户端名称和权限，再确认授权。你可以随时在 Workspace 设置的集成 MCP 页面撤销连接。',
    action: '使用 {provider} 登录',
    unavailable: '暂时无法登录，请刷新页面重试。',
  },
}

const providerNames = { github: 'GitHub', linuxdo: 'Linux DO' } as const

const escapeHtml = (value: string) =>
  value.replace(
    /[&<>"']/g,
    (character) =>
      ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[character]!,
  )

/** Renders the MCP sign-in step using Auth.js-issued CSRF state and existing provider routes. */
export function mcpSignInPage(
  request: Request,
  callbackUrl: string,
  providers: string[],
  csrfToken?: string,
  cookies: string[] = [],
) {
  const lang = /^zh\b/i.test(request.headers.get('Accept-Language') ?? '') ? 'zh' : 'en'
  const t = copy[lang]
  const nonce = crypto.randomUUID()
  const forms = (Object.keys(providerNames) as Array<keyof typeof providerNames>)
    .filter((provider) => providers.includes(provider))
    .map(
      (provider) => `
      <form method="post" action="/api/auth/signin/${provider}">
        <input type="hidden" name="csrfToken" value="${escapeHtml(csrfToken ?? '')}">
        <input type="hidden" name="callbackUrl" value="${escapeHtml(callbackUrl)}">
        <button>${t.action.replace('{provider}', providerNames[provider])} <span aria-hidden="true">→</span></button>
      </form>`,
    )
    .join('')
  const available = Boolean(csrfToken && forms)
  const callback = new URL(callbackUrl)
  const domain = callback.hostname.slice(4)
  const registrationOrigin = `https://${domain.endsWith('.localhost') ? 'community.' : ''}${domain}`
  // Browsers can apply form-action to redirects as well as the initial POST.
  const providerOrigins = Object.values(OAUTH_PROVIDERS).map(
    ({ endpoints }) => new URL(endpoints.authorization).origin,
  )
  const headers = new Headers({
    'Content-Type': 'text/html; charset=utf-8',
    'Cache-Control': 'no-store',
    'Referrer-Policy': 'no-referrer',
    'Content-Security-Policy': `default-src 'none'; style-src 'nonce-${nonce}'; form-action 'self' ${providerOrigins.join(' ')} ${callback.origin} ${registrationOrigin}; base-uri 'none'; frame-ancestors 'none'`,
  })
  for (const cookie of cookies) headers.append('Set-Cookie', cookie)
  return new Response(
    `<!doctype html>
<html lang="${lang === 'zh' ? 'zh-CN' : 'en'}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${t.title}</title>
  <style nonce="${nonce}">
    :root { color-scheme: light dark; color: #172133; background: #f4f6fb; font: 16px/1.55 system-ui, sans-serif; }
    body { margin: 0; padding: clamp(24px, 7vh, 80px) 16px; }
    main { max-width: 29rem; margin: auto; padding: clamp(24px, 6vw, 44px); border: 1px solid #dce2ef; border-radius: 20px; background: #fff; box-shadow: 0 12px 36px #18264912; }
    .brand { display: flex; align-items: center; gap: 10px; font-size: .95rem; font-weight: 650; }
    .brand span { background: #e5ebff; color: #294693; padding: 3px 8px; border-radius: 6px; font-size: .75rem; }
    h1 { font-size: clamp(1.6rem, 6vw, 2.05rem); line-height: 1.2; letter-spacing: -.02em; margin: 22px 0 12px; }
    p { margin: 0 0 12px; }
    section { background: #f3f6fd; border-radius: 12px; padding: 16px; margin: 22px 0; }
    section p:last-child { margin: 0; font-size: .9rem; }
    form + form { margin-top: 10px; }
    button { display: flex; justify-content: space-between; width: 100%; padding: 12px 16px; border: 1px solid #b8c6e5; border-radius: 10px; background: #fff; color: inherit; cursor: pointer; font: inherit; font-weight: 600; }
    button:hover { background: #e5ebff; }
    button:focus-visible { outline: 2px solid #5473d3; outline-offset: 2px; }
    footer { border-top: 1px solid #dce2ef; margin-top: 22px; padding-top: 16px; color: #4d596f; font-size: .875rem; }
    @media (prefers-color-scheme: dark) {
      :root { color: #f0f3fa; background: #151a25; }
      main, button { background: #202738; border-color: #414d67; }
      section, button:hover { background: #2b354c; }
      footer { border-color: #414d67; color: #c1ccdf; }
    }
  </style>
</head>
<body>
  <main>
    <div class="brand">Groupher <span>MCP</span></div>
    <h1>${t.title}</h1>
    <p>${t.intro}</p>
    <section><p>${t.next}</p><p>${t.examples}</p></section>
    ${available ? forms : `<p role="alert">${t.unavailable}</p>`}
    <footer>${t.control}</footer>
  </main>
</body>
</html>`,
    { headers, status: available ? 200 : 503 },
  )
}
