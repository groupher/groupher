import type { ScenarioRunControl } from '../../local/dev-hub/src/server/scenario-run-control.ts'

export function hubScenarioRunner(
  instance: string,
): ConstructorParameters<typeof ScenarioRunControl>[0]
