import { readFileSync } from 'node:fs'
import { reviewCost } from './dev-cost.mjs'

const [current, shadow, prior] = process.argv.slice(2)
if (!current || !shadow) throw new Error('需要当前 dev-cost.json、影子清单及可选的前次收据')
const read = (path) => JSON.parse(readFileSync(path, 'utf8'))
console.log(JSON.stringify(reviewCost(read(current), read(shadow), prior && read(prior)), null, 2))
