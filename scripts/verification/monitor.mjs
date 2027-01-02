import { execFileSync } from 'node:child_process'
import { watch } from 'node:fs/promises'
import { lstatSync, writeFileSync, unlinkSync } from 'node:fs'
import { resolve, relative, dirname, join, basename, sep } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { randomUUID } from 'node:crypto'
import { inspectWorkspace } from './workspace.mjs'

// 以独立标记确认递归事件已抵达。文件元数据补充合并事件，不能用首尾摘要替代事件流。
/** 从发现前持续监测源码和 Git 引用。掉线或无法跨过标记时永久撤销本轮签收。 */
export async function monitor(root, dir, base = 'HEAD') {
  const git = (...args) =>
    execFileSync('git', args, { cwd: root, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
  const diagnose = (...details) => {
    if (process.env.TESTGRAPH_DEBUG_DRIFT === '1') console.warn('[输入监测]', ...details)
  }
  const controller = new AbortController()
  const pending = new Set()
  const renamed = new Set()
  let changed = false,
    gap = false,
    marker,
    flushed
  const refPaths = new Set([resolve(root, git('rev-parse', '--git-path', 'HEAD').trim())])
  const ref = git('rev-parse', '--symbolic-full-name', 'HEAD').trim()
  // packed-refs 是所有工作树共享的索引。只核对当前分支，保留独立引用和日志的瞬时变化检测。
  const packed = resolve(root, git('rev-parse', '--git-path', 'packed-refs').trim())
  const initialHead = git('rev-parse', '--verify', 'HEAD').trim()
  if (ref !== 'HEAD') {
    refPaths.add(resolve(root, git('rev-parse', '--git-path', ref).trim()))
    refPaths.add(packed)
    refPaths.add(resolve(root, git('rev-parse', '--git-path', 'logs/' + ref).trim()))
  }
  const start = async (path, recursive) => {
    try {
      for await (const { filename, eventType } of watch(path, {
        recursive,
        signal: controller.signal,
        maxQueue: 65536,
        overflow: 'error',
      })) {
        if (!filename) {
          gap = true
          continue
        }
        const file = resolve(path, filename)
        if (file === packed) {
          if (git('rev-parse', '--verify', 'HEAD').trim() !== initialHead) changed = true
          continue
        }
        if (!recursive || refPaths.has(file)) {
          if (refPaths.has(file)) changed = true
          continue
        }
        if (file === marker) flushed = true
        const name = relative(root, file).split(sep).join('/')
        if (/^\.git\/(?:(?:logs\/)?refs\/|packed-refs\.(?:new|lock)$)/.test(name)) continue
        if (!name || name.startsWith('../')) gap = true
        else if (!name.startsWith('.playwright/')) {
          pending.add(name)
          if (eventType === 'rename') renamed.add(name)
        }
      }
    } catch {
      if (!controller.signal.aborted) gap = true
    } finally {
      if (!controller.signal.aborted) gap = true
    }
  }
  const watches = [start(root, true)]
  for (const parent of new Set([...refPaths].map((file) => dirname(file)))) {
    // 非递归祖先不能覆盖以后创建的嵌套引用。缺少直接父目录时本轮不得签收。
    try {
      if (!lstatSync(parent, { throwIfNoEntry: false })?.isDirectory()) gap = true
      else watches.push(start(parent, false))
    } catch {
      gap = true
    }
  }
  async function flush() {
    marker = join(dir, randomUUID())
    flushed = false
    writeFileSync(marker, '', { flag: 'wx' })
    try {
      for (let i = 0; i < 100 && !flushed && !gap; i++) await delay(15)
      if (!flushed) {
        diagnose('标记未收到')
        gap = true
      }
    } finally {
      unlinkSync(marker)
    }
    if (pending.size) {
      // pnpm 在根目录成对探测文件系统。只过滤同 PID、已消失的根级临时探针。
      // macOS 还会把根目录自身的 change 通知映射到其 basename。
      const probes = new Map()
      for (const name of renamed) {
        const match = /^_tmp_(\d+)_[a-f0-9]{8}$/.exec(name)
        if (!match || lstatSync(join(root, name), { throwIfNoEntry: false })) continue
        if (!probes.has(match[1])) probes.set(match[1], [])
        probes.get(match[1]).push(name)
      }
      const temporary = [...probes.values()].filter((group) => group.length === 2).flat()
      if (temporary.length) {
        for (const name of temporary) pending.delete(name)
        if (
          process.platform === 'darwin' &&
          !renamed.has(basename(root)) &&
          !lstatSync(join(root, basename(root)), { throwIfNoEntry: false })
        )
          pending.delete(basename(root))
      }
      const names = [...pending]
      pending.clear()
      renamed.clear()
      if (!names.length) return
      let ignored = ''
      try {
        ignored = execFileSync('git', ['check-ignore', '--stdin', '-z'], {
          input: names.join('\0') + '\0',
          cwd: root,
          encoding: 'utf8',
        })
      } catch (e) {
        if (e.status !== 1) gap = true
      }
      const skip = new Set(ignored.split('\0'))
      const inputs = names.filter((name) => !skip.has(name))
      if (inputs.length) {
        diagnose('输入事件', inputs.slice(0, 8))
        changed = true
      }
    }
  }
  function stamps() {
    return [
      ...refPaths,
      ...git('ls-files', '-z', '--cached', '--others', '--exclude-standard')
        .split('\0')
        .filter(Boolean)
        .map((file) => join(root, file)),
    ]
      .map((file) => {
        if (file === packed) return git('rev-parse', '--verify', 'HEAD').trim()
        const s = lstatSync(file, { bigint: true, throwIfNoEntry: false })
        return s ? [s.ino, s.ctimeNs].join(':') : '-'
      })
      .join(',')
  }
  const close = () => {
    controller.abort()
    return Promise.all(watches)
  }
  try {
    await flush()
    const initial = stamps()
    const version = inspectWorkspace(root, base)
    return {
      version,
      close,
      async checkpoint(producerId) {
        let current = null
        try {
          current = inspectWorkspace(root, version.baseCommit)
          if (stamps() !== initial) {
            diagnose('文件元数据变化')
            changed = true
          }
          await flush()
        } catch {
          gap = true
        }
        return { producerId, coverage: gap ? 'sampled' : 'monitored', version: current, changed }
      },
    }
  } catch (e) {
    await close()
    throw e
  }
}
