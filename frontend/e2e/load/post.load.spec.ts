import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

import { expect, test } from '@playwright/test'
import { JSDOM } from 'jsdom'

import targets from '../../../scripts/scenarios/load-targets.json'
import { repoRoot, seed, seedAs } from '../fixtures/seed'

const run = 'scenario-load'

test('measure public Post reads against the scheduled isolated API', () => {
  const side = process.env.SCENARIO_LOAD_SIDE ?? 'candidate'
  const round = process.env.SCENARIO_LOAD_ROUND ?? '1'
  const plan = process.env.SCENARIO_LOAD_PLAN ?? resolve(repoRoot, 'scenario-plan.json')
  const output = resolve(
    repoRoot,
    process.env.SCENARIO_LOAD_OUTPUT ?? `nightly-load/${side}-${round}`,
  )
  const fixture = process.env.SCENARIO_LOAD_FIXTURE
  if (!fixture) throw new Error('Missing isolated Load fixture path')
  if (process.env.SCENARIO_LOAD_PHASE === 'prepare') {
    return prepareFixture(plan, side, round, fixture)
  }
  if (process.env.SCENARIO_LOAD_PHASE !== 'measure') throw new Error('Unknown Load phase')

  execFileSync(
    process.env.SCENARIO_JS_RUNTIME ?? 'node',
    [
      'scripts/scenarios/run.mjs',
      '--plan',
      plan,
      '--side',
      side,
      '--check',
      'load',
      '--output',
      output,
    ],
    {
      cwd: repoRoot,
      stdio: 'inherit',
    },
  )
})

async function prepareFixture(planPath: string, side: string, round: string, fixture: string) {
  const plan = JSON.parse(readFileSync(planPath, 'utf8'))
  const keys = Object.keys(plan.selected.load) as (keyof typeof targets)[]
  const titles = keys.flatMap((key) =>
    Array.from({ length: targets[key].distribution }, (_, index) => `Scenario ${key} ${index + 1}`),
  )

  await seed(run, 'user', 'create', '--alias', 'owner')
  await seed(
    run,
    'user',
    'grant',
    '--as',
    'owner',
    '--scope',
    'global',
    '--permissions',
    'community.create',
  )
  const { accessToken } = await seed<{ accessToken: string }>(run, 'user', 'login', '--as', 'owner')
  await seedAs(
    run,
    accessToken,
    'community',
    'create',
    '--owner',
    'owner',
    '--slug',
    run,
    '--title',
    'Scenario Load',
  )
  for (const [index, title] of titles.entries()) {
    await seedAs(
      run,
      accessToken,
      'article',
      'create',
      '--as',
      'owner',
      '--community',
      run,
      '--thread',
      'post',
      '--key',
      `post-${index + 1}`,
      '--title',
      title,
      '--markdown',
      'Scenario Load Article body',
      '--publish',
    )
  }

  const listing = await fetch(`http://127.0.0.1:3107/${run}/post`, {
    headers: { host: new URL(process.env.E2E_COMMUNITY_URL!).host },
    redirect: 'error',
    signal: AbortSignal.timeout(10_000),
  })
  expect(listing.ok()).toBe(true)
  const document = new JSDOM(await listing.text()).window.document
  const anchors = [...document.querySelectorAll('a[href]')]
  const ids = titles.map((title) => {
    const matching = anchors.flatMap((anchor) => {
      if (anchor.textContent?.trim() !== title) return []
      const match = anchor.getAttribute('href')?.match(/^\/scenario-load\/post\/([1-9]\d*)$/)
      return match ? [match[1]] : []
    })
    const unique = [...new Set(matching)]
    expect(unique, title).toHaveLength(1)
    return unique[0]
  })
  expect(new Set(ids).size).toBe(titles.length)
  writeFileSync(
    fixture,
    JSON.stringify(
      {
        version: 1,
        plan: plan.id,
        side,
        round,
        community: run,
        ids,
      },
      null,
      2,
    ),
  )
}
