import { execFileSync } from 'node:child_process'

export default function prepare() {
  if (process.env.CI)
    execFileSync('pnpm', ['--silent', 'seed', 'home', 'prepare', '--json'], { stdio: 'inherit' })
}
