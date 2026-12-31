import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

import { cli } from './validate.mjs'

test('原生 Playwright 报告保留失败撤销、内部轮询和独立重试', (t) => {
  const directory = mkdtempSync(join(tmpdir(), 'scenario-attempts-'))
  t.after(() => rmSync(directory, { force: true, recursive: true }))
  const config = join(directory, 'playwright.config.cjs')
  const reporter = fileURLToPath(
    new URL('../../frontend/e2e/reporters/scenarios.ts', import.meta.url),
  )
  const report = join(directory, 'evidence.json')
  writeFileSync(
    config,
    `module.exports = { workers: 2, retries: 1, reporter: [[${JSON.stringify(reporter)}]] }`,
  )
  const playwright = createRequire(import.meta.url).resolve('@playwright/test')
  writeFileSync(
    join(directory, 'trial.spec.cjs'),
    `
    const { expect, test } = require(${JSON.stringify(playwright)})
    test('vote probe', {annotation: [
      {type:'e2e-key',description:'vote-probe'},
      {type:'scenario-step',description:'post.upvote'},
      {type:'scenario-step',description:'post.undo-upvote'},
    ]}, async ({}, info) => {
      if (info.retry) throw Error('failed setup')
      info.annotations.push({type:'seed run', description:'e2e-observation-probe'})
      for (const durationMs of [1, 2]) {
        await info.attach('scenario.observation', {
          body: JSON.stringify({stage:'fixture.login', status:'passed', durationMs}),
          contentType:'application/json',
        })
      }
      await info.attach('scenario.poll', {
        body: JSON.stringify({stage:'inbox.mentions.1',requests:[
          {startedMs:0,durationMs:2,status:'passed'},
          {startedMs:502,durationMs:3,status:'passed'},
        ]}), contentType:'application/json',
      })
      await test.step('post.upvote', async () => {
        let polls = 0
        await expect(() => expect(++polls).toBe(2)).toPass({intervals:[0],timeout:2000})
        await info.attach('post.upvote', {body: JSON.stringify({polls}), contentType:'application/json'})
      })
      await test.step('post.undo-upvote', async () => { throw Error('failed undo') })
    })
  `,
  )
  const execution = spawnSync(process.execPath, [cli, 'test', '-c', config], {
    cwd: directory,
    encoding: 'utf8',
    env: { ...process.env, SCENARIO_E2E_REPORT: report, SCENARIO_PLAN_ID: 'standalone-test' },
  })
  assert.equal(execution.status, 1, execution.stderr)
  const evidence = JSON.parse(readFileSync(report, 'utf8'))
  assert.equal(evidence.plan, 'standalone-test')
  assert.equal(evidence.workers, 2)
  const [first, retry] = evidence.attempts
  assert.equal(first.key, 'vote-probe')
  assert.equal(first.file, 'trial.spec.cjs')
  assert.equal(first.seedRun, 'e2e-observation-probe')
  assert.ok(Number.isInteger(first.workerIndex))
  assert.ok(Number.isInteger(first.parallelIndex))
  assert.equal(Date.parse(first.finishedAt) - Date.parse(first.startedAt), first.durationMs)
  assert.deepEqual(
    first.observations.map(({ type, stage }) => [type, stage]),
    [
      ['scenario.observation', 'fixture.login'],
      ['scenario.observation', 'fixture.login'],
      ['scenario.poll', 'inbox.mentions.1'],
    ],
  )
  assert.deepEqual(
    first.observations.slice(0, 2).map(({ durationMs }) => durationMs),
    [1, 2],
  )
  assert.deepEqual(first.observations[2].requests, [
    { startedMs: 0, durationMs: 2, status: 'passed' },
    { startedMs: 502, durationMs: 3, status: 'passed' },
  ])
  assert.equal(first.evidence['post.upvote'].polls, 2)
  assert.deepEqual(
    first.steps.map(({ id, status }) => [id, status]),
    [
      ['post.upvote', 'passed'],
      ['post.undo-upvote', 'failed'],
    ],
  )
  assert.equal(retry.attempt, 1)
  assert.deepEqual(retry.observations, [])
  assert.deepEqual(retry.steps, [])
  assert.deepEqual(retry.evidence, {})
})
