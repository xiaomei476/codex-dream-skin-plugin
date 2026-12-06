// Shared read model for the Dream Skin panel. The MCP app and the standalone
// web page both read the same state through this module.
import { readFile, readdir, access } from 'node:fs/promises'
import { execFile } from 'node:child_process'
import { join, dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
export const panelDirectory = join(here, 'ui')
const actionsScript = join(here, 'DreamSkinActions.ps1')

export async function readJson(file) {
  try { return JSON.parse(await readFile(file, 'utf8')) } catch { return null }
}

async function fileExists(file) {
  try { await access(file); return true } catch { return false }
}

// Every write goes through the engine's own validated entry points. The panel
// never edits theme files or the active directory by itself.
export function runAction(action, args = {}, productRoot) {
  const accepted = new Set(['ThemeDirectory', 'ArchivePath', 'ImagePath', 'Version', 'ThemeId', 'Value', 'Name', 'Enabled', 'Language', 'Port'])
  return new Promise((resolvePromise) => {
    const parameters = ['-NoProfile', '-STA', '-ExecutionPolicy', 'RemoteSigned', '-File', actionsScript, '-Action', action]
    for (const [key, value] of Object.entries(args)) {
      if (!accepted.has(key) || !['string', 'number', 'boolean'].includes(typeof value) || value === '') continue
      parameters.push('-' + key, String(value))
    }
    execFile('powershell.exe', parameters, { windowsHide: true, timeout: 180000, env: { ...process.env, DREAMSKIN_PRODUCT_ROOT: productRoot } }, (error, stdout, stderr) => {
      const text = String(stdout || '').trim().split('\n').filter(Boolean).pop() || ''
      let parsed = null
      try { parsed = JSON.parse(text) } catch { parsed = null }
      if (parsed) { resolvePromise(parsed); return }
      resolvePromise({
        ok: false,
        action,
        message: parsed ? '' : (error ? String(error.message) : (String(stderr || '').trim() || 'The action failed.')),
      })
    })
  })
}

export async function listDirectory(directory) {
  try { return await readdir(directory, { withFileTypes: true }) } catch { return [] }
}

// Saved themes. Only the theme library is read; nothing is written here.
export async function readThemeLibrary(stateRoot, preferences = null) {
  const themesRoot = join(stateRoot, 'themes')
  const entries = await listDirectory(themesRoot)
  const themes = []
  for (const entry of entries) {
    if (!entry.isDirectory()) continue
    const directory = join(themesRoot, entry.name)
    const manifest = await readJson(join(directory, 'theme.json'))
    if (!manifest || !manifest.id) continue
    const files = (await listDirectory(directory)).filter((item) => item.isFile()).map((item) => item.name)
    const hasImage = Boolean(manifest.image) && files.includes(String(manifest.image))
    const preference = preferences && preferences.themes ? preferences.themes[String(manifest.id)] : null
    themes.push({
      id: String(manifest.id),
      name: String(manifest.name || manifest.id),
      tagline: manifest.tagline ? String(manifest.tagline) : null,
      appearance: manifest.appearance ? String(manifest.appearance) : null,
      image: manifest.image ? String(manifest.image) : null,
      directory: entry.name,
      path: directory,
      files: files.sort(),
      // A wallpaper-only theme is valid: the engine fills the stylesheet in.
      complete: files.includes('theme.json') && hasImage,
      styleSheet: files.includes('theme.css'),
      transparency: preference && Number.isInteger(preference.transparency) ? preference.transparency : null,
    })
  }
  return themes.sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans-CN'))
}

function processAlive(pid) {
  if (!pid || pid <= 0) return false
  try { process.kill(pid, 0); return true } catch (error) { return error.code === 'EPERM' }
}

// The two managed desktops. Their live identity is the recorded process id plus
// the profile it was launched with; nothing here starts or stops anything.
export async function readDesktops(workRoot) {
  const desktops = []
  for (const mode of ['OpenAI', 'Magpie']) {
    const runRoot = join(workRoot, 'parallel-desktops', mode)
    const launch = await readJson(join(runRoot, 'launch.json'))
    let lastError = null
    try { lastError = (await readFile(join(runRoot, 'launch-error.log'), 'utf8')).trim() || null } catch { }
    const running = launch ? processAlive(Number(launch.processId)) : false
    desktops.push({
      mode,
      label: mode === 'OpenAI' ? 'OpenAI 官方桌面' : 'Magpie 备用桌面',
      port: launch ? Number(launch.port) : null,
      processId: launch ? Number(launch.processId) : null,
      profile: launch ? String(launch.profile) : null,
      taskbarId: launch ? String(launch.taskbarId) : null,
      running,
      // A leftover error file only matters while the desktop is not running.
      lastError: running ? null : lastError,
    })
  }
  return desktops
}

export async function readStatus({ stateRoot, workRoot }) {
  const active = await readJson(join(stateRoot, 'active-theme', 'theme.json'))
  const preferences = await readJson(join(stateRoot, 'theme-preferences.json'))
  const state = await readJson(join(stateRoot, 'state.json'))
  const paused = await fileExists(join(stateRoot, 'paused'))
  let language = 'system'
  try {
    const saved = (await readFile(join(stateRoot, 'language.txt'), 'utf8')).trim()
    if (saved === 'zh-CN' || saved === 'en-US') language = saved
  } catch { }
  const startupShortcut = process.env.APPDATA
    ? join(process.env.APPDATA, 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup', 'Codex Dream Skin.lnk')
    : null
  let engineVersion = null
  try { engineVersion = (await readFile(join(stateRoot, 'engine', 'VERSION'), 'utf8')).trim() || null } catch { }
  const themes = await readThemeLibrary(stateRoot, preferences)
  const activeId = active ? String(active.id || '') : null
  const activePreference = preferences && activeId && preferences.themes ? preferences.themes[activeId] : null
  for (const theme of themes) theme.active = theme.id === activeId
  return {
    stateRoot,
    engineVersion,
    paused,
    language,
    autostart: startupShortcut ? await fileExists(startupShortcut) : false,
    activeTheme: active ? {
      id: activeId,
      name: String(active.name || active.id || ''),
      appearance: active.appearance ? String(active.appearance) : null,
      image: active.image ? String(active.image) : null,
      transparency: activePreference && Number.isInteger(activePreference.transparency)
        ? activePreference.transparency
        : null,
      // Themes without a saved preference use the renderer's 0.70 panel alpha,
      // which is the slider's 30% position; the slider stays editable anyway.
      transparencyConfigured: Boolean(activePreference && Number.isInteger(activePreference.transparency)),
    } : null,
    transparencyDefault: 30,
    preferences: preferences && typeof preferences === 'object' ? preferences : {},
    appliedState: state ? { schemaVersion: state.schemaVersion ?? null } : null,
    themes,
    desktops: await readDesktops(workRoot),
    links: {
      gallery: 'https://dreamskin.cc/gallery',
      studio: 'https://dreamskin.cc/studio',
      site: 'https://dreamskin.cc',
    },
    capabilities: {
      // The write actions are wired to the engine's validated entry points.
      applyTheme: true,
      importZip: true,
      communityTheme: true,
      syncBothDesktops: true,
      transparency: true,
      deleteTheme: true,
    },
  }
}

// The panel markup is shared by the in-chat app and the standalone page. Only
// the transport differs: postMessage inside a chat, fetch on a plain page.
export async function panelHtml(transportFile, bodyClass) {
  const read = (file) => readFile(join(panelDirectory, file), 'utf8')
  const [html, css, transport, app] = await Promise.all(['index.html', 'app.css', transportFile, 'app.js'].map(read))
  return html.replace('<body>', `<body class="${bodyClass}">`)
    .replace('<link rel="stylesheet" href="./app.css">', () => '<style>' + css + '</style>')
    .replace('<script src="./app.js" defer></script>', '')
    .replace('</body>', () => '<script>' + transport + '\n' + app + '</script></body>')
}
