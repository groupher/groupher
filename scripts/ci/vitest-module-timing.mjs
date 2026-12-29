import { writeFileSync } from 'node:fs'

/** Capture Vitest's native worker occupancy diagnostics beside the JSON results. */
export default class ModuleTimingReporter {
  onTestRunEnd(modules) {
    const results = modules.map((module) => {
      const d = module.diagnostic()
      const phases = {
        environmentSetupDuration: d.environmentSetupDuration,
        prepareDuration: d.prepareDuration,
        collectDuration: d.collectDuration,
        setupDuration: d.setupDuration,
        duration: d.duration,
      }
      return {
        file: module.moduleId,
        status: module.state(),
        workerId: d.workerId,
        phases,
        durationMs: Object.values(phases).reduce((sum, value) => sum + (value || 0), 0),
      }
    })
    const file = process.env.VITEST_MODULE_REPORT
    if (!file) throw new Error('Missing VITEST_MODULE_REPORT')
    writeFileSync(file, JSON.stringify(results, null, 2) + '\n')
  }
}
