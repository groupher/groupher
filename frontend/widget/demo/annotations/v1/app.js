const ASSET_ORIGIN = 'http://127.0.0.1:43172'
const WIDGET_ID = 'w_abcdefghijklmnopqrstuv'

const state = {
  route: location.pathname.endsWith('/checkout') ? 'checkout' : 'cart',
  selectedOrder: 'order:1001',
  gap: 40,
  buttonWidth: 120,
  modal: false,
  forceMissingIdentity: false,
  hostCalls: 0,
}

const sampleShot = `data:image/svg+xml,${encodeURIComponent(
  '<svg xmlns="http://www.w3.org/2000/svg" width="240" height="120"><rect width="240" height="120" fill="#eef4ff"/><rect x="20" y="30" width="200" height="60" rx="8" fill="#2563eb"/></svg>',
)}`

const sample = (id, author, target, selector) => ({
  id,
  schemaVersion: 1,
  draftId: 'fixture-sample',
  author,
  kind: 'element',
  note: target,
  createdAt: '2026-01-01T00:00:00.000Z',
  identity: {
    origin: location.origin,
    pageKey: 'shop/cart',
    businessObjectKey: 'order:1001',
  },
  target: { name: target, text: target, selector },
  viewport: { left: 120, top: 260, width: 180, height: 44 },
  scroll: { x: 0, y: 0 },
  devicePixelRatio: 1,
  screenshot: { status: 'ok', dataUrl: sampleShot, width: 240, height: 120 },
})

window.__GROUPHER_ANNOTATION_SAMPLES__ = [
  sample(
    'sample-alice-price',
    { id: 'author-alice', name: 'Alice', initials: 'A', color: '#2563eb' },
    '价格需要更醒目',
    '[data-testid="price-1001"]',
  ),
  sample(
    'sample-bob-button',
    { id: 'author-bob', name: 'Bob', initials: 'B', color: '#b45309' },
    '按钮的点击区域偏小',
    '[data-testid="view-1001"]',
  ),
  sample(
    'sample-alice-lead',
    { id: 'author-alice', name: 'Alice', initials: 'A', color: '#2563eb' },
    '这段说明可以再短一点',
    '[data-testid="note-1001"]',
  ),
]

function pageContext() {
  return {
    pageKey: `shop/${state.route}`,
    title: state.route === 'cart' ? '购物车' : '结算',
    url: location.href,
    ...(state.forceMissingIdentity ? {} : { businessObjectKey: state.selectedOrder }),
    ...(state.modal ? { stateKey: `modal:${state.selectedOrder}` } : {}),
  }
}

function pushContext() {
  window.GroupherWidget?.('update', pageContext())
}

function applyLayout() {
  document.documentElement.style.setProperty('--gap', `${state.gap}px`)
  document.documentElement.style.setProperty('--button-width', `${state.buttonWidth}px`)
  window.dispatchEvent(new Event('resize'))
}

function renderRoute() {
  document.body.dataset.route = state.route
  document.querySelectorAll('[data-route-view]').forEach((section) => {
    section.hidden = section.getAttribute('data-route-view') !== state.route
  })
  document.title = state.route === 'cart' ? '购物车 · Acme Shop' : '结算 · Acme Shop'
}

function navigate(path) {
  if (location.pathname === path) return
  history.pushState({}, '', path)
  state.route = path.endsWith('/checkout') ? 'checkout' : 'cart'
  state.modal = false
  document.querySelector('[data-testid="order-modal"]').hidden = true
  renderRoute()
  pushContext()
}

function selectOrder(key) {
  state.selectedOrder = key
  pushContext()
}

function openModal(order = 'order:1001') {
  state.selectedOrder = order
  state.modal = true
  document.querySelector('[data-testid="order-modal"]').hidden = false
  document.querySelector('[data-testid="order-modal"]').dataset.groupherStateKey = `modal:${order}`
  pushContext()
}

function closeModal() {
  state.modal = false
  document.querySelector('[data-testid="order-modal"]').hidden = true
  pushContext()
}

function reorder() {
  const orders = document.querySelector('[data-testid="orders"]')
  if (!orders) return
  orders.append(orders.firstElementChild)
  applyLayout()
  pushContext()
}

function drawCanvas() {
  const canvas = document.querySelector('[data-testid="canvas"]')
  if (!(canvas instanceof HTMLCanvasElement)) return
  const context = canvas.getContext('2d')
  if (!context) return
  const gradient = context.createLinearGradient(0, 0, canvas.width, canvas.height)
  gradient.addColorStop(0, '#dbeafe')
  gradient.addColorStop(1, '#2563eb')
  context.fillStyle = gradient
  context.fillRect(0, 0, canvas.width, canvas.height)
  context.fillStyle = '#fff'
  context.font = '16px sans-serif'
  context.fillText('Canvas 图表', 34, 46)
}

function wireHostActions() {
  document.addEventListener('click', (event) => {
    const target = event.target.closest(
      '[data-action], [data-nav], [data-select-order], [data-testid="reorder"], [data-testid="gap-48"], [data-testid="gap-49"], [data-testid="widen"], [data-testid="open-modal"], [data-testid="modal-close"], [data-testid="open-menu"]',
    )
    if (!target) return
    if (document.querySelector('[data-groupher-annotation-overlay]')) return

    if (target.matches('[data-nav]')) {
      event.preventDefault()
      navigate(target.getAttribute('data-nav'))
      return
    }
    if (target.matches('[data-select-order]')) {
      selectOrder(target.getAttribute('data-select-order'))
      return
    }
    if (target.matches('[data-testid="reorder"]')) {
      reorder()
      return
    }
    if (target.matches('[data-testid="gap-48"]')) {
      state.gap = 48
      applyLayout()
      return
    }
    if (target.matches('[data-testid="gap-49"]')) {
      state.gap = 49
      applyLayout()
      return
    }
    if (target.matches('[data-testid="widen"]')) {
      state.buttonWidth = 200
      applyLayout()
      return
    }
    if (target.matches('[data-testid="open-modal"]')) {
      openModal(state.selectedOrder)
      return
    }
    if (target.matches('[data-testid="modal-close"]')) {
      closeModal()
      return
    }
    if (target.matches('[data-testid="open-menu"]')) {
      const menu = document.querySelector('[data-testid="menu"]')
      const open = menu.hidden
      menu.hidden = !open
      target.setAttribute('aria-expanded', String(open))
      return
    }
    if (target.matches('[data-action="buy"]')) {
      state.hostCalls += 1
      window.__hostBusinessCalls = state.hostCalls
      return
    }
    if (target.matches('[data-action="view"]')) {
      openModal(target.getAttribute('data-order') || 'order:1001')
    }
  })

  window.addEventListener('popstate', () => {
    state.route = location.pathname.endsWith('/checkout') ? 'checkout' : 'cart'
    renderRoute()
    pushContext()
  })
}

window.__fixture = {
  state,
  pageContext,
  pushContext,
  navigate,
  openModal,
  closeModal,
  reorder,
  selectOrder,
  setGap(value) {
    state.gap = value
    applyLayout()
  },
  setButtonWidth(value) {
    state.buttonWidth = value
    applyLayout()
  },
  missingIdentity(enabled) {
    state.forceMissingIdentity = Boolean(enabled)
    pushContext()
  },
}

renderRoute()
applyLayout()
if (location.pathname.endsWith('/clean')) document.querySelector('.media')?.remove()
drawCanvas()
wireHostActions()
pushContext()

void WIDGET_ID
void ASSET_ORIGIN
