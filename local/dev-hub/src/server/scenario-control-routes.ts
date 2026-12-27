import { Hono } from 'hono'
import { bodyLimit } from 'hono/body-limit'

import {
  ScenarioControlError,
  ScenarioRunMissing,
  type ScenarioRunControl,
} from './scenario-run-control.ts'

/** 场景写入口只接受当前隔离 Hub 的显式实例授权。 */
export function scenarioControlRoutes(
  instance: string | undefined,
  origins: ReadonlySet<string>,
  control: ScenarioRunControl | undefined,
) {
  const routes = new Hono()
  routes.use('*', async (context, next) => {
    context.header('Cache-Control', 'no-store')
    const origin = context.req.header('origin')
    if (
      !control ||
      !instance ||
      context.req.header('x-groupher-instance-id') !== instance ||
      (context.req.method !== 'GET' && (!origin || !origins.has(origin)))
    )
      return context.json({ error: '需要当前隔离 Hub 的场景授权' }, 403)
    await next()
  })
  routes.use('/preview', bodyLimit({ maxSize: 4096 }))
  routes.onError((error, context) =>
    context.json(
      {
        error: error instanceof ScenarioControlError ? error.message : '场景计划或隔离环境不可用',
        ...(error instanceof ScenarioRunMissing ? { code: 'scenario_run_missing' } : {}),
      },
      error instanceof ScenarioRunMissing ? 404 : 409,
    ),
  )
  routes.post('/preview', async (context) => {
    const body = await context.req.json().catch(() => null)
    if (!(
      body &&
      typeof body === 'object' &&
      'ids' in body &&
      Object.keys(body).length === 1 &&
      Array.isArray(body.ids)
    ))
      return context.json({ error: '场景范围无效' }, 400)
    return context.json(await control!.preview(instance!, body.ids))
  })
  routes.post('/:id/start', (context) =>
    context.json(control!.start(instance!, context.req.param('id')), 202),
  )
  routes.post('/:id/cancel', (context) =>
    context.json(control!.cancel(instance!, context.req.param('id'))),
  )
  routes.get('/:id', (context) => context.json(control!.status(instance!, context.req.param('id'))))
  return routes
}
