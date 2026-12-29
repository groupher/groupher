import { z } from 'zod'

import { feedbackIntent, supportsFeedback } from '../src/feedback.ts'
import type { Capability } from '../src/registry.ts'

type CatalogCapability = Pick<
  Capability,
  | 'title'
  | 'description'
  | 'validateInput'
  | 'returnType'
  | 'defaultSelection'
  | 'scope'
  | 'effect'
  | 'channels'
  | 'requiredActions'
> & { name: string }

export function catalogEntry(tool: CatalogCapability) {
  const optionalFeedback = supportsFeedback(tool.name)
  const schema = tool.validateInput(optionalFeedback ? { intent: feedbackIntent.optional() } : {})
  return {
    name: tool.name,
    title: tool.title,
    description: tool.description,
    inputSchema: z.toJSONSchema(schema, {
      io: 'input',
    }),
    returnType: tool.returnType,
    defaultSelection: tool.defaultSelection,
    scope: tool.scope,
    effect: tool.effect,
    requiredActions: tool.requiredActions,
    channels: tool.channels,
    optionalFeedback,
  }
}
