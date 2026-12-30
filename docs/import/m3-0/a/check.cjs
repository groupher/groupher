const assert = require("node:assert/strict")
const { createHash } = require("node:crypto")
const { readFileSync } = require("node:fs")
const { join } = require("node:path")
const Ajv = require("../../../../node_modules/.pnpm/ajv@8.20.0/node_modules/ajv/dist/2020.js").default

const validate = new Ajv().compile(require("./manifest.schema.json"))
const digest = bytes => createHash("sha256").update(bytes).digest("hex")

function load(name) {
  const manifest = structuredClone(require("./" + name + "/manifest.json"))
  const files = new Map()
  for (const { path } of [...manifest.contents, ...manifest.assets]) {
    files.set(path, readFileSync(join(__dirname, name, path)))
  }
  return { manifest, files }
}

function unique(map, key, value, reason) {
  if (map.has(key)) return reason
  map.set(key, value)
}

function semantic({ manifest, files }) {
  const contents = new Map()
  const assets = new Map()
  const collections = new Map()
  const links = []
  const references = []

  for (const item of manifest.contents) {
    if (unique(contents, item.contentKey, item, "重复正文键")) return "重复正文键"
    if (!files.has(item.path)) return "缺少正文文件"
    if (digest(files.get(item.path)) !== item.digest) return "正文摘要不符"
  }
  for (const item of manifest.assets) {
    if (unique(assets, item.assetKey, item, "重复资源键")) return "重复资源键"
    if (!files.has(item.path)) return "缺少资源文件"
    if (digest(files.get(item.path)) !== item.digest) return "资源摘要不符"
  }
  for (const collection of manifest.collections) {
    const pages = new Map()
    if (unique(collections, collection.sourceCollectionKey, pages, "重复集合键")) return "重复集合键"
    const keys = new Set()
    const positions = new Set()
    const pending = [...collection.tabs]
    while (pending.length) {
      const node = pending.pop()
      if (keys.has(node.nodeKey)) return "重复节点键"
      keys.add(node.nodeKey)
      if (node.type === "page") {
        if (!contents.has(node.contentKey)) return "缺失正文引用"
        if (positions.has(node.contentKey)) return "重复正式位置"
        positions.add(node.contentKey)
        pages.set(node.nodeKey, node.contentKey)
      }
      if (node.type === "link") links.push(node.target)
      pending.push(...(node.groups ?? node.pages ?? []))
    }
    for (const pin of collection.pins) {
      if (!pages.has(pin.nodeKey)) return "缺失 Pin 目标"
    }
  }
  for (const target of links) {
    const content = collections.get(target.sourceCollectionKey)?.get(target.nodeKey)
    if (!content) return "缺失 Link 目标"
    if (content !== target.contentKey) return "目标与正文不一致"
  }
  for (const { path } of contents.values()) {
    const pending = JSON.parse(files.get(path))
    while (pending.length) {
      const node = pending.pop()
      if (node.type === "img" && !assets.has(node.assetKey)) return "缺失图片引用"
      if ("anchor" in node && (node.type !== "a" || "url" in node || typeof node.anchor !== "string" ||
        !node.anchor || /[\\\s#]/.test(node.anchor) || [...node.anchor].some(char => char.charCodeAt(0) < 32 || char.charCodeAt(0) === 127))) {
        return "链接锚点无效"
      }
      if (node.type === "a") references.push(node.target)
      pending.push(...(node.children ?? []))
    }
  }
  for (const target of references) {
    if (!target || typeof target !== "object" || Array.isArray(target)) return "正文链接目标无效"
    if (Object.keys(target).some(key => !["sourceCollectionKey", "nodeKey", "contentKey"].includes(key))) {
      return "正文链接目标无效"
    }
    const { sourceCollectionKey, nodeKey, contentKey } = target
    const isKey = value => typeof value === "string" && value.length > 0
    if (sourceCollectionKey === undefined && nodeKey === undefined) {
      if (!isKey(contentKey)) return "正文链接目标无效"
      if (!contents.has(contentKey)) return "缺失正文内容键链接"
      continue
    }
    if (!isKey(sourceCollectionKey) || !isKey(nodeKey)) return "正文链接目标无效"
    if (contentKey !== undefined && !isKey(contentKey)) return "正文链接目标无效"
    const resolved = collections.get(sourceCollectionKey)?.get(nodeKey)
    if (!resolved) return "缺失跨集合正文链接"
    if (contentKey !== undefined && resolved !== contentKey) return "目标与正文不一致"
  }
}

function mutate(pkg, test) {
  const item = pkg.manifest.contents.find(entry => entry.contentKey === test.body)
  const data = item ? JSON.parse(pkg.files.get(item.path)) : pkg.manifest
  const path = test.path.split(".")
  const field = path.pop()
  const parent = path.reduce((value, key) => value[key], data)
  if (test.value === null) delete parent[field]
  else parent[field] = test.value
  if (item) {
    const bytes = Buffer.from(JSON.stringify(data))
    pkg.files.set(item.path, bytes)
    item.digest = digest(bytes)
  }
}

function checkSample({ manifest, files }) {
  const [desktop, cloud] = manifest.collections
  const pages = desktop.tabs[0].groups[0].pages
  const rich = JSON.parse(files.get("content/setup.json"))
  assert.equal(rich[0].children[1].bold, true)
  assert.equal(rich[1].assetKey, "diagram")
  assert.equal(desktop.pins[0].nodeKey, "intro")
  if (manifest.scope === "public") {
    assert.equal(manifest.collections.length, 1)
    assert.equal(pages[0].contentKey, "setup")
    return
  }

  assert.equal(manifest.collections.length, 2)
  const other = cloud.tabs[0].groups[0].pages
  assert.deepEqual(pages.map(node => node.type), ["page", "group", "link"])
  assert.equal(pages[0].nodeKey, other[0].nodeKey)
  assert.equal(pages[0].title, other[0].title)
  assert.notEqual(pages[0].contentKey, other[0].contentKey)
  const shared = pages[1].pages[0]
  assert.equal(shared.contentKey, other[1].contentKey)
  assert.equal(shared.hidden, true)
  assert.equal(other[1].unlisted, true)
  assert.notEqual(shared.title, other[1].title)
  assert.equal(pages[2].target.contentKey, shared.contentKey)
  for (const [from, to] of [["desktop", "cloud"], ["cloud", "desktop"]]) {
    const body = JSON.parse(files.get("content/" + from + "-intro.json"))
    assert.deepEqual(body[0].children[1].target, { sourceCollectionKey: to, nodeKey: "intro" })
  }
}

for (const name of ["A", "B"]) {
  const pkg = load(name)
  assert.ok(validate(pkg.manifest), JSON.stringify(validate.errors))
  assert.equal(semantic(pkg), undefined)
  checkSample(pkg)
  console.log(name, "通过")
}

const matching = load("B")
mutate(matching, {
  body: "desktop-intro",
  path: "0.children.1.target",
  value: { sourceCollectionKey: "cloud", nodeKey: "intro", contentKey: "cloud-intro" },
})
assert.ok(validate(matching.manifest), JSON.stringify(validate.errors))
assert.equal(semantic(matching), undefined)
console.log("B 正文链接三键一致通过")

const anchored = load("B")
mutate(anchored, { path: "collections.0.tabs.0.groups.0.pages.2.anchor", value: "setup" })
mutate(anchored, { body: "desktop-intro", path: "0.children.1.anchor", value: "intro" })
assert.ok(validate(anchored.manifest), JSON.stringify(validate.errors))
assert.equal(semantic(anchored), undefined)
console.log("B 导航与正文锚点通过")

const cases = require("./C.json")
const counts = { schema: 0, semantic: 0 }
for (const test of cases) {
  const pkg = load("B")
  mutate(pkg, test)
  const valid = validate(pkg.manifest)
  assert.equal(valid, test.stage === "semantic", test.reason)
  if (valid) {
    assert.equal(semantic(pkg), test.reason)
  } else {
    const pointer = "/" + test.path.replaceAll(".", "/")
    const matches = validate.errors.some(error => {
      const property = error.params.missingProperty ?? error.params.additionalProperty
      return (property ? error.instancePath + "/" + property : error.instancePath) === pointer
    })
    assert.ok(matches, test.reason)
  }
  counts[test.stage]++
}
console.log("C", cases.length, "例按预期拒绝", counts)
