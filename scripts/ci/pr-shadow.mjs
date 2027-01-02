#!/usr/bin/env node
import { readFileSync, writeFileSync } from 'node:fs'

import { classify, domains } from './pr-plan.mjs'
const fixture = JSON.parse(readFileSync(new URL('./fixtures/pr-history.json', import.meta.url)))
const cases = fixture.cases.map((row) => {
  if (row.changes.length !== row.changedFiles)
    throw Error(`PR ${row.pr}: incomplete historical inventory`)
  const forecast = classify(row.changes)
  const selected = domains.filter((d) => forecast.domains[d].selected)
  const missing = row.requiredDomains.filter((d) => !selected.includes(d))
  return {
    pr: row.pr,
    source: row.url,
    head: row.head,
    changedFiles: row.changedFiles,
    forecastMode: forecast.mode,
    selected,
    requiredNativeCoverage: row.requiredDomains,
    missing,
    fullComparison: { selected: domains, preservesAllDomains: true },
    forecastOnly: true,
    executionPolicy: 'baseline-missing-or-ci-change-runs-full',
  }
})
const report = {
  schema: 1,
  cases,
  success: cases.every((r) => !r.missing.length),
  limitations: [
    '历史真实文件分类与必跑集对照，不是未执行任务的零漏检证明',
    '本轮跨基础设施PR固定全量，预测结果不能免检',
    '仅受信策略签发的独立测试文件允许局部执行，生产图证据不足仍全量',
  ],
}
writeFileSync(process.argv[2] || 'ci-plan-shadow.json', JSON.stringify(report, null, 2) + '\n')
console.log(JSON.stringify({ cases: cases.length, success: report.success }))
if (!report.success) process.exitCode = 1
