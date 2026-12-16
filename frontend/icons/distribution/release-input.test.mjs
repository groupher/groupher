import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { test } from 'node:test'

test('Gallery and CDN-only inputs change only their own channel digest', (t) => {
  const repo = mkdtempSync(join(tmpdir(), 'icons-release-input-'))
  t.after(() => rmSync(repo, { recursive: true, force: true }))
  const script = 'frontend/icons/distribution/release-input.mjs'
  const git = (...args) => execFileSync('git', args, { cwd: repo, stdio: 'pipe' })
  const write = (file, body) => {
    const dest = join(repo, file)
    mkdirSync(dirname(dest), { recursive: true })
    writeFileSync(dest, body)
  }
  const commit = () => {
    git('add', '.')
    git(
      '-c',
      'user.name=Icons Test',
      '-c',
      'user.email=icons@example.test',
      '-c',
      'commit.gpgsign=false',
      'commit',
      '--no-verify',
      '-m',
      'Fixture',
    )
  }
  const digests = () =>
    Object.fromEntries(
      ['resources', 'gallery'].map((channel) => [
        channel,
        execFileSync(process.execPath, [script, channel], { cwd: repo, encoding: 'utf8' }).trim(),
      ]),
    )

  git('init', '-q')
  mkdirSync(dirname(join(repo, script)), { recursive: true })
  copyFileSync(new URL('./release-input.mjs', import.meta.url), join(repo, script))
  const galleryFile = 'frontend/icons/app/src/styles.css'
  const cdnFile = 'frontend/icons/generated/svg/site/Close.svg'
  const preview = 'frontend/icons/providers/previews/lucide.png'
  const provider = 'frontend/icons/providers/lucide/bookmark.svg'
  const sprite = 'frontend/icons/generated/svg/logos.sprite.svg'
  for (const file of [galleryFile, cdnFile, preview, provider, sprite]) write(file, 'original')
  commit()
  const baseline = digests()

  write(galleryFile, 'updated')
  commit()
  const galleryOnly = digests()
  assert.equal(galleryOnly.resources, baseline.resources)
  assert.notEqual(galleryOnly.gallery, baseline.gallery)

  write(cdnFile, 'updated')
  commit()
  const cdnOnly = digests()
  assert.notEqual(cdnOnly.resources, galleryOnly.resources)
  assert.equal(cdnOnly.gallery, galleryOnly.gallery)

  write(preview, 'updated')
  commit()
  const previewOnly = digests()
  assert.notEqual(previewOnly.resources, cdnOnly.resources)
  assert.equal(previewOnly.gallery, cdnOnly.gallery)

  write(provider, 'updated')
  commit()
  const providerOnly = digests()
  assert.notEqual(providerOnly.resources, previewOnly.resources)
  assert.notEqual(providerOnly.gallery, previewOnly.gallery)

  write(sprite, 'updated')
  commit()
  const shared = digests()
  assert.notEqual(shared.resources, providerOnly.resources)
  assert.notEqual(shared.gallery, providerOnly.gallery)
})
