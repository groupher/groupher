import fs from 'node:fs'
import path from 'node:path'
import { randomUUID } from 'node:crypto'
import { appendEvent } from './events.mjs'
import { assertPlan, binding, digest } from './plan.mjs'

const idPattern = /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/
const terminal = new Set(['finished', 'cancelled', 'unknown'])
const initiators = new Set(['local', 'cli', 'agent', 'hub', 'ci', 'unknown'])

function check(condition, message) {
  if (!condition) throw new Error(message)
}

function safeId(value) {
  check(typeof value === 'string' && idPattern.test(value), 'invalid verification ID')
  return value
}

function directory(dir, create = false) {
  if (create) {
    try {
      fs.mkdirSync(dir, { mode: 0o700 })
    } catch (error) {
      if (error.code !== 'EEXIST') throw error
    }
  }
  const stat = fs.lstatSync(dir)
  check(stat.isDirectory(), 'unsafe verification directory')
  return stat
}

function privateDirectory(dir, create = false) {
  const stat = directory(dir, create)
  check(stat.uid === process.getuid() && !(stat.mode & 0o077), 'insecure verification directory')
}

function fileStat(file) {
  const stat = fs.lstatSync(file)
  check(
    stat.isFile() && stat.nlink === 1 && stat.uid === process.getuid() && !(stat.mode & 0o077),
    'unsafe verification file',
  )
  return stat
}

function encode(bind, kind, value) {
  const data = { version: 1, bind, kind, value }
  return JSON.stringify({ ...data, digest: digest(data) })
}

function load(file, bind, kind, limit, optional = false) {
  let fd
  try {
    fileStat(file)
    fd = fs.openSync(
      file,
      fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK,
    )
  } catch (error) {
    if (optional && error.code === 'ENOENT') return null
    throw error
  }
  try {
    const stat = fs.fstatSync(fd)
    check(stat.isFile() && stat.size <= limit, 'invalid verification file size')
    const buffer = Buffer.alloc(stat.size)
    check(fs.readSync(fd, buffer, 0, buffer.length, 0) === buffer.length, 'short verification read')
    const raw = buffer.toString()
    const data = JSON.parse(raw)
    check(
      data.version === 1 &&
        data.kind === kind &&
        digest(data.bind) === digest(bind) &&
        encode(data.bind, kind, data.value) === raw,
      'invalid verification digest or binding',
    )
    return data.value
  } finally {
    fs.closeSync(fd)
  }
}

function write(lock, file, body) {
  const temp = path.join(lock, '.tmp-' + randomUUID())
  const fd = fs.openSync(temp, 'wx', 0o600)
  try {
    try {
      fs.writeFileSync(fd, body)
      fs.fsyncSync(fd)
    } finally {
      fs.closeSync(fd)
    }
    fs.renameSync(temp, file)
  } catch (error) {
    if (fs.existsSync(temp)) fs.unlinkSync(temp)
    throw error
  }
}

function size(dir) {
  let total = 0
  for (const name of fs.readdirSync(dir)) {
    if (name.startsWith('.claim-')) continue
    const entry = path.join(dir, name)
    if (fs.lstatSync(entry).isDirectory()) {
      privateDirectory(entry)
      total += size(entry)
    } else {
      total += fileStat(entry).size
    }
  }
  return total
}

function referenceIds(value) {
  return (value?.references ?? []).map((ref) =>
    safeId(typeof ref === 'string' ? ref : ref.verificationId),
  )
}

/**
 * 打开当前 checkout 的证据目录。保留期以毫秒计，容量以字节计。
 * autoCollect 仅在写入时回收同工作树中过期且未受保护的记录。
 * references 可列出被引用的运行 ID 或含 verificationId 的引用对象。
 */
export function openStore(
  root,
  {
    maxFileBytes = 8 * 1024 * 1024,
    maxBytes = 256 * 1024 * 1024,
    retentionMs = 30 * 86400000,
    now = Date.now,
    pinned = [],
    autoCollect = false,
    readOnly = false,
  } = {},
) {
  check(
    path.isAbsolute(root) && path.normalize(root) === root && root !== '/',
    'invalid verification root',
  )
  for (const value of [maxFileBytes, maxBytes, retentionMs]) {
    check(Number.isSafeInteger(value) && value >= 0, 'invalid verification limit')
  }
  let current = '/'
  for (const part of root.split('/').filter(Boolean)) {
    current = path.join(current, part)
    directory(current, !readOnly)
  }
  privateDirectory(root)
  const lock = path.join(root, '.lock')

  function release(owner) {
    // 每个持有者的标识唯一，过期锁的清理者不能移除后来取得的锁。
    try {
      fs.rmSync(path.join(lock, owner), { recursive: true })
      fs.rmdirSync(lock)
    } catch (error) {
      if (!['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(error.code)) throw error
    }
  }

  function recoverLock() {
    const owners = fs.readdirSync(lock)
    if (owners.length === 0) return
    const owner = owners[0]
    const match = /^(\d+)-[a-f0-9-]{36}$/.exec(owner)
    check(owners.length === 1 && match && Number(match[1]) > 0, 'invalid verification lock')
    try {
      process.kill(Number(match[1]), 0)
    } catch (error) {
      if (error.code !== 'ESRCH') throw error
      release(owner)
    }
  }

  function exclusive(fn) {
    check(!readOnly, 'read-only verification store')
    check(fs.realpathSync(root) === root, 'unsafe verification root')
    privateDirectory(root)
    const deadline = Date.now() + 3000
    const owner = process.pid + '-' + randomUUID()
    const candidate = path.join(root, '.claim-' + owner)
    privateDirectory(candidate, true)
    try {
      privateDirectory(path.join(candidate, owner), true)
      while (true) {
        try {
          fs.renameSync(candidate, lock)
          break
        } catch (error) {
          if (!['ENOTEMPTY', 'EEXIST'].includes(error.code)) throw error
          try {
            privateDirectory(lock)
            recoverLock()
          } catch (failure) {
            if (failure.code !== 'ENOENT') throw failure
          }
          check(Date.now() < deadline, 'verification store busy')
          Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10)
        }
      }
    } finally {
      fs.rmSync(candidate, { recursive: true, force: true })
    }
    try {
      return fn(path.join(lock, owner))
    } finally {
      release(owner)
    }
  }

  function runPath(id) {
    check(fs.realpathSync(root) === root, 'unsafe verification root')
    privateDirectory(root)
    const dir = path.join(root, safeId(id))
    privateDirectory(dir)
    return dir
  }

  function run(id) {
    const dir = runPath(id)
    const identity = { verificationId: id }
    const manifest = load(path.join(dir, 'manifest.json'), identity, 'manifest', maxFileBytes)
    const plan = assertPlan(load(path.join(dir, 'plan.json'), identity, 'plan', maxFileBytes))
    check(digest(manifest.bind) === digest(binding(plan, id, 1)), 'invalid verification manifest')
    const attempts = path.join(dir, 'attempts')
    privateDirectory(attempts)
    const names = fs.readdirSync(attempts)
    if (readOnly) {
      const numbers = names
        .filter((name) => /^[1-9]\d*$/.test(name))
        .map(Number)
        .filter(Number.isSafeInteger)
      const count = numbers.reduce((max, n) => Math.max(max, n), 0)
      // 只遍历真实目录，避免异常编号放大读取次数。
      const unavailable =
        names.length - numbers.length + Number(!names.length || count !== numbers.length)
      return { manifest, plan, attempts, count, numbers, unavailable }
    }
    check(
      names.length > 0 &&
        names.every((name) => /^[1-9]\d*$/.test(name) && Number(name) <= names.length),
      'invalid verification attempts',
    )
    return { manifest, plan, attempts, count: names.length }
  }

  function locate(info, bind) {
    check(
      Number.isSafeInteger(bind.attempt) && bind.attempt > 0 && bind.attempt <= info.count,
      'invalid attempt',
    )
    check(
      digest(binding(info.plan, info.manifest.bind.verificationId, bind.attempt)) === digest(bind),
      'invalid verification binding',
    )
    const dir = path.join(info.attempts, String(bind.attempt))
    privateDirectory(dir)
    return dir
  }

  function readAttempt(info, bind) {
    const dir = locate(info, bind)
    load(path.join(dir, 'attempt.json'), bind, 'attempt', maxFileBytes)
    const get = (kind) => load(path.join(dir, kind + '.json'), bind, kind, maxFileBytes, true)
    const result = get('result')
    const checkpoint = get('snapshot')
    if (!result)
      return {
        snapshot: checkpoint?.snapshot ?? null,
        evidence: checkpoint?.evidence ?? null,
        result: null,
      }
    const evidence = get('evidence')
    check(evidence && digest(evidence) === result.evidenceDigest, 'invalid sealed evidence')
    if (readOnly) {
      check(
        checkpoint && digest(checkpoint.snapshot) === digest(result.value),
        'invalid sealed result',
      )
    }
    if (checkpoint) check(digest(checkpoint) === result.snapshotDigest, 'invalid sealed snapshot')
    return {
      snapshot: checkpoint?.snapshot ?? null,
      evidence,
      result: result.value,
      endedAt: result.endedAt,
    }
  }

  function catalog() {
    return fs
      .readdirSync(root)
      .filter((id) => !id.startsWith('.claim-') && id !== '.lock')
      .map((id) => {
        const info = run(id)
        const references = referenceIds(info.plan)
        let active = false
        let endedAt
        for (let attempt = 1; attempt <= info.count; attempt++) {
          const data = readAttempt(info, binding(info.plan, id, attempt))
          references.push(...referenceIds(data.evidence))
          active ||= !data.result || data.result.cleanupPending
          endedAt = data.endedAt
        }
        return { id, info, references, active, endedAt }
      })
  }

  // 调用方持有写锁，目录快照、引用保护和待写入容量检查之间不能插入另一位写者。
  function collect(lock, runs, workspaceId, incoming = []) {
    const protectedIds = new Set([...pinned.map(safeId), ...incoming])
    for (const entry of runs) {
      if (entry.active) protectedIds.add(entry.id)
      for (const id of entry.references) protectedIds.add(id)
    }
    const removed = []
    const cutoff = now() - retentionMs
    let bytes = size(root)
    for (const entry of runs.sort((a, b) => a.endedAt - b.endedAt)) {
      if (protectedIds.has(entry.id)) continue
      if (workspaceId && entry.info.plan.workspaceId !== workspaceId) continue
      // 只有显式 gc 可以为压低存量而提前逐出尚在保留期内的记录。
      const expired = Number.isSafeInteger(entry.endedAt) && entry.endedAt <= cutoff
      if (!expired && (workspaceId || bytes <= maxBytes)) continue
      const dir = runPath(entry.id)
      bytes -= size(dir)
      const retired = path.join(lock, entry.id)
      fs.renameSync(dir, retired)
      fs.rmSync(retired, { recursive: true })
      removed.push(entry.id)
    }
    return { removed, bytes }
  }

  function reserve(bodies, bytes = size(root), reclaim) {
    let pending = 0
    for (const body of bodies) {
      const length = Buffer.byteLength(body)
      check(length <= maxFileBytes, 'verification file limit exceeded')
      pending += length
    }
    if (autoCollect && bytes + pending > maxBytes && reclaim) bytes = reclaim().bytes
    check(bytes + pending <= maxBytes, 'verification storage full')
  }

  function claim(plan, runs) {
    for (const { active, info } of runs) {
      if (!active) continue
      for (const resource of plan.resources) {
        check(
          !info.plan.resources.some(
            (other) =>
              other.id === resource.id &&
              (other.isolation === 'exclusive' || resource.isolation === 'exclusive'),
          ),
          'verification resource conflict',
        )
      }
    }
  }

  function stage(lock, target, fn) {
    const temp = path.join(lock, '.stage-' + randomUUID())
    privateDirectory(temp, true)
    try {
      fn(temp)
      fs.renameSync(temp, target)
    } catch (error) {
      fs.rmSync(temp, { recursive: true, force: true })
      throw error
    }
  }

  function addAttempt(lock, dir, bind, requestId) {
    privateDirectory(path.join(dir, 'events'), true)
    const body = encode(bind, 'attempt', { requestId })
    reserve([body])
    write(lock, path.join(dir, 'attempt.json'), body)
  }

  return {
    // 只读查询逐个打开运行，单个损坏目录不会阻断其他记录。
    ...(readOnly && {
      ids() {
        privateDirectory(root)
        return fs.readdirSync(root).filter((id) => id !== '.lock' && !id.startsWith('.claim-'))
      },
      inspect(id) {
        const { numbers, unavailable, plan, manifest } = run(id)
        return { numbers, unavailable, plan, manifest }
      },
    }),
    create(plan, { label, initiator } = {}) {
      assertPlan(plan)
      const references = referenceIds(plan)
      return exclusive((lock) => {
        const runs = catalog()
        claim(plan, runs)
        const id = randomUUID()
        const bind = binding(plan, id, 1)
        const target = path.join(root, id)
        check(!fs.existsSync(target), 'verification ID collision')
        const manifest = {
          bind,
          startedAt: now(),
          initiator: initiators.has(initiator) ? initiator : 'unknown',
        }
        if (label !== undefined)
          check(
            typeof label === 'string' && [...label].length <= 64 && !/\p{Cc}/u.test(label),
            'invalid verification label',
          )
        if (
          typeof label === 'string' &&
          !/token|secret|bearer|password|auth|授权|密码|密钥|令牌|凭据/i.test(label) &&
          /^[\p{L}\p{N} _-]{1,64}$/u.test(label)
        )
          manifest.label = label
        const identity = { verificationId: id }
        const bodies = [encode(identity, 'manifest', manifest), encode(identity, 'plan', plan)]
        const usage = autoCollect ? collect(lock, runs, plan.workspaceId, references) : null
        reserve(bodies, usage?.bytes)
        stage(lock, target, (dir) => {
          write(lock, path.join(dir, 'manifest.json'), bodies[0])
          write(lock, path.join(dir, 'plan.json'), bodies[1])
          const attempts = path.join(dir, 'attempts')
          privateDirectory(attempts, true)
          const first = path.join(attempts, '1')
          privateDirectory(first, true)
          addAttempt(lock, first, bind, null)
        })
        return bind
      })
    },

    retry(bind, requestId, plan) {
      safeId(requestId)
      assertPlan(plan)
      return exclusive((lock) => {
        const info = run(bind.verificationId)
        locate(info, bind)
        check(digest(plan) === digest(info.plan), 'verification plan changed')
        for (let attempt = 2; attempt <= info.count; attempt++) {
          const next = binding(plan, bind.verificationId, attempt)
          const meta = load(
            path.join(locate(info, next), 'attempt.json'),
            next,
            'attempt',
            maxFileBytes,
          )
          if (meta.requestId === requestId) {
            check(attempt === bind.attempt + 1, 'retry request conflict')
            return next
          }
        }
        const { result } = readAttempt(info, bind)
        check(
          bind.attempt === info.count && result && !result.cleanupPending,
          'verification not ready for retry',
        )
        claim(plan, catalog())
        const next = binding(plan, bind.verificationId, info.count + 1)
        stage(lock, path.join(info.attempts, String(next.attempt)), (dir) =>
          addAttempt(lock, dir, next, requestId),
        )
        return next
      })
    },

    publish(bind, { snapshot, evidence, result }) {
      exclusive((lock) => {
        const info = run(bind.verificationId)
        const dir = locate(info, bind)
        const previous = readAttempt(info, bind)
        check(bind.attempt === info.count && !previous.result, 'verification already sealed')
        if (snapshot !== undefined) {
          check(
            snapshot &&
              typeof snapshot.cleanupPending === 'boolean' &&
              ['planned', 'running', 'finished', 'cancelled', 'unknown'].includes(snapshot.state) &&
              ['passed', 'failed', 'unknown', 'incomplete'].includes(snapshot.verdict),
            'invalid verification snapshot',
          )
        }
        const nextSnapshot = snapshot ?? previous.snapshot
        const nextEvidence = evidence ?? previous.evidence
        const files = []
        if (evidence !== undefined) {
          check(evidence && Array.isArray(evidence.reports), 'invalid verification evidence')
          referenceIds(evidence)
        }
        const checkpoint = { snapshot: nextSnapshot, evidence: nextEvidence }
        // 未封存时只读取同一份检查点。终态最后发布，绑定独立证据和检查点。
        if (result != null) {
          check(
            terminal.has(result.state) &&
              typeof result.cleanupPending === 'boolean' &&
              nextEvidence &&
              nextSnapshot &&
              nextSnapshot.state === result.state &&
              nextSnapshot.verdict === result.verdict &&
              nextSnapshot.cleanupPending === result.cleanupPending,
            'invalid verification result',
          )
          files.push(
            ['evidence', nextEvidence],
            ['snapshot', checkpoint],
            [
              'result',
              {
                value: result,
                endedAt: now(),
                snapshotDigest: digest(checkpoint),
                evidenceDigest: digest(nextEvidence),
              },
            ],
          )
        } else {
          files.push(['snapshot', checkpoint])
        }
        const bodies = files.map(([kind, value]) => encode(bind, kind, value))
        reserve(bodies, size(root), () =>
          collect(lock, catalog(), info.plan.workspaceId, referenceIds(nextEvidence)),
        )
        files.forEach(([kind], index) => write(lock, path.join(dir, kind + '.json'), bodies[index]))
      })
    },

    hasAttempt(id, attempt) {
      return run(safeId(id)).count >= attempt
    },
    resolve(id, attempt = 1) {
      const info = run(safeId(id))
      const bind = binding(info.plan, id, attempt)
      locate(info, bind)
      return bind
    },

    read(bind) {
      const info = run(bind.verificationId)
      const { snapshot, evidence, result } = readAttempt(info, bind)
      return { manifest: info.manifest, plan: info.plan, snapshot, evidence, result }
    },

    append(bind, event) {
      exclusive((lock) => {
        const info = run(bind.verificationId)
        const previous = readAttempt(info, bind)
        check(!previous.result && bind.attempt === info.count, 'verification already sealed')
        check(
          Object.keys(bind).every((key) => event[key] === bind[key]),
          'invalid event binding',
        )
        check(
          info.plan.producers.some(
            (p) => p.producerId === event.producerId && p.items.length === event.planned,
          ),
          'invalid event producer',
        )
        const dir = path.join(locate(info, bind), 'events')
        privateDirectory(dir)
        const file = path.join(dir, safeId(event.producerId) + '.ndjson')
        const bytes = fs.existsSync(file) ? fileStat(file).size : 0
        const append = (used) =>
          appendEvent(file, event, Math.min(maxBytes - used, maxFileBytes - bytes))
        try {
          append(size(root))
        } catch (error) {
          // appendEvent 仅在写入前报告容量不足，其他异常不得重放事件。
          if (!autoCollect || error.message !== 'verification storage full') throw error
          append(collect(lock, catalog(), info.plan.workspaceId).bytes)
        }
      })
    },

    eventsPath(bind, producerId) {
      const info = run(bind.verificationId)
      check(
        info.plan.producers.some((producer) => producer.producerId === producerId),
        'unknown verification producer',
      )
      const events = path.join(locate(info, bind), 'events')
      privateDirectory(events)
      return path.join(events, safeId(producerId) + '.ndjson')
    },

    gc() {
      return exclusive((lock) => collect(lock, catalog()))
    },
  }
}
