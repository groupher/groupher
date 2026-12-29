import { readFile, stat } from 'node:fs/promises'
import { createServer } from 'node:http'
import { dirname, extname, join, normalize, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const widgetRoot = resolve(here, '..')
const distDir = resolve(widgetRoot, 'dist')
const demoDir = resolve(widgetRoot, 'demo/annotations/v1')

const HOST_PORT = Number(process.env.ANNOTATION_HOST_PORT || 43171)
const ASSET_PORT = Number(process.env.ANNOTATION_ASSET_PORT || 43172)
const HOST_ORIGIN = `http://127.0.0.1:${HOST_PORT}`
const ASSET_ORIGIN = `http://127.0.0.1:${ASSET_PORT}`
const WIDGET_ID = 'w_abcdefghijklmnopqrstuv'

const csp = [
  "default-src 'none'",
  `script-src 'self' ${ASSET_ORIGIN}`,
  `style-src 'self' 'unsafe-inline' ${ASSET_ORIGIN}`,
  `img-src 'self' ${ASSET_ORIGIN} data: blob:`,
  `connect-src 'self' ${ASSET_ORIGIN}`,
  `frame-src ${ASSET_ORIGIN}`,
  `font-src 'self' ${ASSET_ORIGIN}`,
  "base-uri 'none'",
  "form-action 'none'",
  "object-src 'none'",
].join('; ')

const json = (response, status, value, extra = {}) => {
  response.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    ...extra,
  })
  response.end(JSON.stringify(value))
}

const sendFile = async (response, path, type = 'application/octet-stream', extra = {}) => {
  try {
    const body = await readFile(path)
    response.writeHead(200, {
      'Content-Type': type,
      'Cache-Control': 'no-store',
      ...extra,
    })
    response.end(body)
  } catch {
    json(response, 404, { error: 'Not found' })
  }
}

const typeFor = (path) => {
  switch (extname(path)) {
    case '.js':
      return 'text/javascript; charset=utf-8'
    case '.css':
      return 'text/css; charset=utf-8'
    case '.html':
      return 'text/html; charset=utf-8'
    case '.svg':
      return 'image/svg+xml'
    default:
      return 'application/octet-stream'
  }
}

const within = (base, target) => {
  const root = normalize(base + sep)
  const path = normalize(target)
  return path.startsWith(root)
}

const svg = (fill, label) => `<svg xmlns="http://www.w3.org/2000/svg" width="180" height="80">
  <rect width="180" height="80" rx="8" fill="${fill}"/>
  <text x="20" y="46" fill="#fff" font-family="sans-serif" font-size="14">${label}</text>
</svg>`

const assetHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Cross-Origin-Resource-Policy': 'cross-origin',
  'Cache-Control': 'no-store',
}

const readBody = (request) =>
  new Promise((resolve, reject) => {
    let body = ''
    request.on('data', (chunk) => {
      body += chunk
    })
    request.on('end', () => {
      try {
        resolve(body ? JSON.parse(body) : {})
      } catch (error) {
        reject(error)
      }
    })
    request.on('error', reject)
  })

let writes = 0

const assetServer = createServer(async (request, response) => {
  const url = new URL(request.url || '/', ASSET_ORIGIN)
  if (request.method === 'OPTIONS') {
    response.writeHead(204, {
      ...assetHeaders,
      'Access-Control-Allow-Methods': 'GET, OPTIONS',
      'Access-Control-Allow-Headers': 'Content-Type',
    })
    response.end()
    return
  }
  if (request.method !== 'GET') {
    json(response, 405, { error: 'Method not allowed' }, assetHeaders)
    return
  }

  if (url.pathname === '/image/cors.svg') {
    response.writeHead(200, {
      ...assetHeaders,
      'Content-Type': 'image/svg+xml',
      'Access-Control-Allow-Origin': HOST_ORIGIN,
    })
    response.end(svg('#2563eb', 'CORS allowed'))
    return
  }
  if (url.pathname === '/image/no-cors.svg') {
    response.writeHead(200, {
      ...assetHeaders,
      'Content-Type': 'image/svg+xml',
      'Access-Control-Allow-Origin': '',
    })
    response.end(svg('#b45309', 'CORS denied'))
    return
  }
  if (url.pathname === '/font/allowed.ttf' || url.pathname === '/font/denied.ttf') {
    const headers =
      url.pathname === '/font/allowed.ttf' ? { 'Access-Control-Allow-Origin': HOST_ORIGIN } : {}
    await sendFile(response, join(demoDir, 'matrix.ttf'), 'font/ttf', headers)
    return
  }
  if (url.pathname === '/frame.html') {
    response.writeHead(200, {
      'Content-Type': 'text/html; charset=utf-8',
      'Cache-Control': 'no-store',
    })
    response.end('<!doctype html><title>frame</title><body>cross-origin frame</body>')
    return
  }
  if (url.pathname.startsWith('/assets/')) {
    const path = resolve(distDir, `.${url.pathname}`)
    if (!within(distDir, path)) {
      json(response, 404, { error: 'Not found' }, assetHeaders)
      return
    }
    await sendFile(response, path, typeFor(path), assetHeaders)
    return
  }
  if (url.pathname === '/health') {
    json(response, 200, { ok: true, assetOrigin: ASSET_ORIGIN }, assetHeaders)
    return
  }
  json(response, 404, { error: 'Not found' }, assetHeaders)
})

const hostServer = createServer(async (request, response) => {
  const url = new URL(request.url || '/', HOST_ORIGIN)

  if (request.method === 'POST' && url.pathname === '/api/widget/graphql') {
    const body = await readBody(request)
    let operation = ''
    try {
      operation = typeof body.operation === 'string' ? body.operation : ''
    } catch {
      operation = ''
    }
    if (operation === 'WidgetBootstrap') {
      json(response, 200, {
        data: {
          widgetBootstrap: {
            community: { slug: 'acme', title: 'Acme Shop 社区', logo: null },
            views: ['post'],
            content: {
              view: 'post',
              viewAllUrl: `${HOST_ORIGIN}/strict/cart`,
              items: [],
            },
          },
        },
      })
      return
    }
    if (operation === 'WidgetPostList') {
      json(response, 200, {
        data: {
          widgetPostList: {
            view: 'post',
            viewAllUrl: `${HOST_ORIGIN}/strict/cart`,
            items: [],
          },
        },
      })
      return
    }
    writes += 1
    json(response, 501, {
      errors: [{ message: 'Widget writes are disabled in the phase 1 fixture.' }],
    })
    return
  }

  if (url.pathname === `/api/widgets/${WIDGET_ID}/session/account` && request.method === 'POST') {
    response.writeHead(204, { 'Cache-Control': 'no-store' })
    response.end()
    return
  }
  if (request.method !== 'GET') {
    json(response, 405, { error: 'Method not allowed' })
    return
  }

  if (url.pathname === '/landing/wallpaper/amber-mauve.svg') {
    response.writeHead(200, {
      'Content-Type': 'image/svg+xml',
      'Cache-Control': 'no-store',
    })
    response.end(`<svg xmlns="http://www.w3.org/2000/svg" width="800" height="1000">
      <defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
        <stop stop-color="#334155"/><stop offset="1" stop-color="#9a6bff"/>
      </linearGradient></defs>
      <rect width="800" height="1000" fill="url(#g)"/>
    </svg>`)
    return
  }

  if (url.pathname === '/api/widget/graphql') {
    const widgetId = url.searchParams.get('widgetId')
    if (widgetId !== WIDGET_ID) {
      json(response, 404, { error: 'Unknown Widget' })
      return
    }
    json(response, 200, {
      theme: 'light',
      wallpaper: 'none',
      accentLight: '#2563eb',
      accentDark: '#60a5fa',
      inkLight: '#ffffff',
      inkDark: '#0f172a',
    })
    return
  }

  if (url.pathname === '/health') {
    json(response, 200, { ok: true, hostOrigin: HOST_ORIGIN, assetOrigin: ASSET_ORIGIN, writes })
    return
  }

  if (url.pathname === '/v1.js') {
    const source = await readFile(join(distDir, 'v1.js'), 'utf8')
    const body = source.replaceAll('assets/', `${ASSET_ORIGIN}/assets/`)
    response.writeHead(200, {
      'Content-Type': 'text/javascript; charset=utf-8',
      'Cache-Control': 'no-store',
    })
    response.end(body)
    return
  }

  if (url.pathname === '/' || url.pathname === '') {
    response.writeHead(302, { Location: '/strict/cart' })
    response.end()
    return
  }

  if (url.pathname === '/app.html' || url.pathname.startsWith('/strict/')) {
    const body = await readFile(join(demoDir, 'app.html'))
    response.writeHead(200, {
      'Content-Type': 'text/html; charset=utf-8',
      'Cache-Control': 'no-store',
      'Content-Security-Policy': csp,
      'X-Content-Type-Options': 'nosniff',
    })
    response.end(body)
    return
  }

  const file = resolve(demoDir, `.${url.pathname}`)
  if (within(demoDir, file)) {
    await sendFile(response, file, typeFor(file))
    return
  }
  json(response, 404, { error: 'Not found' })
})

hostServer.listen(HOST_PORT, '127.0.0.1')
assetServer.listen(ASSET_PORT, '127.0.0.1')

console.log(`[annotations-fixture] host ${HOST_ORIGIN} asset ${ASSET_ORIGIN}`)
console.log(`[annotations-fixture] CSP: ${csp}`)
console.log(`[annotations-fixture] dist: ${distDir}`)

const close = () => {
  hostServer.close()
  assetServer.close()
}
process.on('SIGINT', close)
process.on('SIGTERM', close)
