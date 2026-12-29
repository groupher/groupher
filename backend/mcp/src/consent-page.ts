interface ConsentPage {
  clientName: string
  redirectHost: string
  redirectIsLoopback: boolean
  handle: string
  login: string
  avatar?: string | null
  userId: string
  communities: readonly string[]
}

function escapeHtml(value: string) {
  return value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('"', '&quot;')
}

// Palette follows Core's tailwind/tokens/color.css and AccountUnit's dialog.
const styles = `
  :root {
    color-scheme: light dark;
    --page: #fff; --modal: #fff; --title: oklch(27.8% 0.033 256.848);
    --digest: oklch(55.1% 0.027 264.364); --divider: #eae9e9; --sandbox: #f9f9f9;
    --link: #5073c6; --selection: #e7edf7; --primary: #333333;
    --on-primary: #fff; --error: #a74636; --error-bg: #ffebec;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --page: #212121; --modal: #222; --title: #f5f5f5;
      --digest: #aaa; --divider: #3d3d3d; --sandbox: #2a2a2a;
      --link: #8eb6ed; --selection: #27324c; --primary: #f1f1f1;
      --on-primary: #222; --error: #f3a290; --error-bg: #462b28;
    }
  }
  * { box-sizing: border-box; }
  body {
    margin: 0; min-height: 100svh; display: grid; align-content: start;
    justify-items: center; background: var(--page); color: var(--title);
    font: .875rem/1.55 system-ui, -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
    padding: clamp(1.25rem, 8vh, 5rem) 1rem 2rem;
  }
  .shell { width: min(100%, 30rem); overflow-wrap: anywhere; }
  .brand {
    display: flex; align-items: center; gap: .5rem; margin: 0 0 1rem;
    color: var(--digest); font-size: .95rem; font-weight: 650;
  }
  .viewer { display:flex; align-items:center; gap:.5rem; margin-top:.75rem; color:var(--title); }
  .viewer img { width:1.75rem; height:1.75rem; border-radius:50%; object-fit:cover; }
  .viewer b { display:grid; place-items:center; width:1.75rem; height:1.75rem; border-radius:50%; background:var(--selection); color:var(--link); }
  .brand img { border-radius: .375rem; }
  main {
    background: var(--modal); border: 1px solid var(--divider);
    border-radius: .5rem; box-shadow: 0 4px 18px #0000000b;
  }
  header { padding: 1.5rem 1.5rem 1.25rem; border-bottom: 1px solid var(--divider); }
  h1 { font-size: 1.25rem; line-height: 1.35; margin: 0 0 .5rem; }
  p { margin: 0; color: var(--digest); }
  strong { color: var(--title); }
  .permissions { border: 0; margin: 0; padding: 1.125rem 1.5rem; min-width: 0; }
  legend { float: left; width: 100%; margin-bottom: .75rem; padding: 0; font-weight: 650; }
  .choices { clear: both; }
  .choice {
    display: flex; align-items: flex-start; gap: .625rem; padding: .625rem .75rem;
    border: 1px solid var(--divider); border-radius: .5rem; cursor: pointer;
  }
  .choice + .choice { margin-top: .5rem; }
  .choice:hover { background: var(--sandbox); }
  .choice:has(input:checked) { border-color: var(--link); background: var(--selection); }
  .choice input { flex: none; margin: .25rem 0 0; accent-color: var(--link); }
  .choice small { display: block; margin-top: .125rem; color: var(--digest); font-size: .8125rem; }
  .details { margin-top: .875rem; font-size: .8125rem; }
  .notice {
    margin: 1.125rem 1.5rem; padding: .75rem .875rem; border-radius: .5rem;
    background: var(--error-bg); color: var(--error);
  }
  .notice p { margin-top: .25rem; color: inherit; }
  footer {
    display: flex; flex-wrap: wrap; justify-content: flex-end; align-items: center;
    gap: .625rem; padding: 1rem 1.5rem; border-top: 1px solid var(--divider);
  }
  footer small { margin-inline-end: auto; color: var(--digest); }
  button {
    font: inherit; font-weight: 600; min-height: 2.25rem; padding: .375rem .875rem;
    cursor: pointer; border: 1px solid var(--divider); border-radius: .5rem;
    background: var(--modal); color: var(--title);
  }
  button:hover { background: var(--sandbox); }
  .allow, .allow:hover { background: var(--primary); color: var(--on-primary); border-color: transparent; }
  :focus-visible { outline: 2px solid var(--link); outline-offset: 2px; }
`

function page(title: string, content: string, headers: Headers, status: number, logo: URL | null) {
  const nonce = crypto.randomUUID()
  const images = `; img-src https://avatars.githubusercontent.com ${logo?.origin ?? ''}`
  headers.set('Content-Type', 'text/html; charset=utf-8')
  headers.set('Cache-Control', 'no-store')
  headers.set('Referrer-Policy', 'origin')
  headers.set(
    'Content-Security-Policy',
    `default-src 'none'; style-src 'nonce-${nonce}'; base-uri 'none'; frame-ancestors 'none'${images}`,
  )
  return new Response(
    `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${title} · Groupher</title>
  <style nonce="${nonce}">${styles}</style>
</head>
<body>
  <div class="shell">
    <div class="brand">${logo ? `<img src="${escapeHtml(logo.href)}" alt="" width="24" height="24">` : ''}Groupher</div>
    <main>${content}</main>
  </div>
</body>
</html>`,
    { headers, status },
  )
}

function permissionChoice(value: string, title: string, detail: string) {
  return `<label class="choice">
    <input type="radio" name="community" value="${escapeHtml(value)}" required>
    <span><strong>${escapeHtml(title)}</strong><small>${detail}</small></span>
  </label>`
}

/** Renders the read-only permissions available to this signed-in viewer. */
export function consentPage(consent: ConsentPage, headers: Headers, logo: URL | null) {
  const avatar = URL.parse(consent.avatar ?? '')
  const portrait =
    avatar?.origin === 'https://avatars.githubusercontent.com' &&
    !avatar.username &&
    !avatar.password
      ? `<img alt="" referrerpolicy="no-referrer" src="${escapeHtml(avatar.href)}">`
      : `<b aria-hidden="true">${escapeHtml(Array.from(consent.login)[0].toUpperCase())}</b>`
  const canAuthorize = consent.communities.length > 0
  const permissions = canAuthorize
    ? `<fieldset class="permissions">
      <legend>选择读取权限</legend>
      <div class="choices">
        ${permissionChoice('', '仅本人身份摘要', '读取当前登录账号的用户名。')}
        ${consent.communities.map((slug) => permissionChoice(slug, slug, '读取本人身份摘要，以及此社区的流量概览、页面、来源和时段。')).join('')}
      </div>
      <p class="details">每次授权独立生效。你可以在 Groupher 凭据管理中增减社区权限或撤销业务授权。断开客户端不会撤销业务授权。</p>
    </fieldset>`
    : `<section class="notice" aria-label="连接条件">
      <strong>当前账号没有可授权的社区</strong>
      <p>连接 MCP 需要至少管理一个社区（Lord）。仅本人身份摘要也适用这一条件。</p>
    </section>`
  return page(
    '授权连接',
    `<header>
      <h1>授权 MCP 连接</h1>
      <p><strong>${escapeHtml(consent.clientName)}</strong> 请求访问 Groupher。</p>
      <div class="viewer">${portrait}当前账号 @${escapeHtml(consent.login)}</div>
    </header>
    <form method="post" action="/authorize">
      <input type="hidden" name="handle" value="${escapeHtml(consent.handle)}">
      <input type="hidden" name="viewer" value="${escapeHtml(consent.userId)}">
      ${permissions}
      <footer>
        <small title="${escapeHtml(consent.redirectHost)}">${consent.redirectIsLoopback ? '授权后返回本机客户端' : `返回 ${escapeHtml(consent.redirectHost)}`}</small>
        <button name="decision" value="deny" formnovalidate>取消连接</button>
        ${canAuthorize ? '<button class="allow" name="decision" value="allow">允许读取</button>' : ''}
      </footer>
    </form>`,
    headers,
    200,
    logo,
  )
}

/** Explains a failed consent submission without echoing protocol details. */
export function consentError(
  logo: URL | null,
  message: string,
  headers = new Headers(),
  status = 403,
) {
  return page(
    '连接未完成',
    `<header><h1>连接未完成</h1><p>Groupher MCP 授权</p></header>
    <section class="notice" aria-label="连接失败原因">
      <strong>${escapeHtml(message)}</strong>
      <p>回到发起连接的客户端，重新发起授权。</p>
    </section>`,
    headers,
    status,
    logo,
  )
}
