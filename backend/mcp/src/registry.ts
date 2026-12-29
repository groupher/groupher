import { PUBLIC_TOOLS } from './public-contract.ts'

export const CAPABILITY_REGISTRY = PUBLIC_TOOLS
export type Capability = (typeof CAPABILITY_REGISTRY)[number]
