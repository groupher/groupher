export const LOCAL_SERVICE_ENDPOINTS = {
  assetsHub: 'http://127.0.0.1:8002',
  assetsHubRead: 'http://127.0.0.1:8002',
  assetsReadWorker: 'http://127.0.0.1:8787',
  apply: 'http://127.0.0.1:3006',
  auth: 'http://127.0.0.1:3004',
  community: 'http://127.0.0.1:3007',
  import: 'http://127.0.0.1:8001',
  workspace: 'http://127.0.0.1:3005',
  converter: 'http://127.0.0.1:8000',
  devGateway: 'http://127.0.0.1:3003',
  landing: 'http://127.0.0.1:3002',
  phoenix: 'http://127.0.0.1:4001',
  press: 'http://127.0.0.1:8003',
} as const

export const LOCAL_SERVICE_AUTH_ISSUER = 'https://auth.groupher.localhost'

export const LOCAL_SERVICE_GRAPHQL_ENDPOINTS = {
  phoenix: `${LOCAL_SERVICE_ENDPOINTS.phoenix}/graphql`,
} as const
