export type Query = {
  verificationId?: string
  attempt?: number
  history?: boolean
  runner?: string
  status?: string
  businessId?: string
  serviceId?: string
  windowMs?: number
  entryId?: string
  file?: string
  depth?: number
  errorId?: string
  limit?: number
  page?: string
  after?: string
  waitMs?: number
}
export type Ref = (type: 'error' | 'entry' | 'service', key: string) => string
export type Projection = {
  summary: Record<string, unknown>
  items?: Record<string, unknown>[]
  error?: 'no_data' | 'unauthorized'
}
