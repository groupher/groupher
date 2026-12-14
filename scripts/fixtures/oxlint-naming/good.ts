import { Kind } from './missing'
type TArticleType = { type: string; targetType: number }
const type = 1
const fallbackIndex = 2
const read = (node: { type: string }) => node.kind
const labels = { type: "x" }
const value = Kind.FIELD
