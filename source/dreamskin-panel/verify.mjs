// Local contract test for the Dream Skin panel MCP server. It speaks the same
// JSON-RPC surface Codex uses, without starting Codex.
import { spawn } from 'node:child_process'
import { get as httpGet } from 'node:http'
import { resolve, dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const productRoot = process.env.DREAMSKIN_PRODUCT_ROOT || resolve(here, '..', '..')
const panelPort = Number(process.env.DREAMSKIN_PANEL_PORT || (9400 + Math.floor(Math.random() * 400)))
const child = spawn(process.execPath, [join(here, 'mcp.mjs'), productRoot], {
  stdio: ['pipe', 'pipe', 'inherit'],
  env: { ...process.env, DREAMSKIN_PANEL_PORT: String(panelPort) },
})

let buffer = ''
const replies = new Map()
child.stdout.on('data', (chunk) => {
  buffer += chunk
  let index
  while ((index = buffer.indexOf('\n')) >= 0) {
    const line = buffer.slice(0, index).trim()
    buffer = buffer.slice(index + 1)
    if (!line) continue
    const message = JSON.parse(line)
    if (message.id !== undefined && replies.has(message.id)) {
      replies.get(message.id)(message)
      replies.delete(message.id)
    }
  }
})

let nextId = 0
let web = null
function request(method, params = {}) {
  const id = nextId++
  return new Promise((resolvePromise, rejectPromise) => {
    const timer = setTimeout(() => rejectPromise(new Error('timeout on ' + method)), 15000)
    replies.set(id, (message) => {
      clearTimeout(timer)
      if (message.error) rejectPromise(new Error(message.error.message))
      else resolvePromise(message.result)
    })
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n')
  })
}

const failures = []
function check(name, condition, detail = '') {
  if (condition) console.log('  PASS  ' + name)
  else { console.log('  FAIL  ' + name + (detail ? ' :: ' + detail : '')); failures.push(name) }
}

try {
  const initialize = await request('initialize', { protocolVersion: '2025-11-25' })
  check('initialize returns a server identity', initialize.serverInfo?.name === 'dreamskin-panel')

  const tools = await request('tools/list')
  const names = tools.tools.map((tool) => tool.name)
  check('exposes the panel entrypoint', names.includes('open_skin_panel'))
  check('exposes the status tool', names.includes('dreamskin_status'))
  const entry = tools.tools.find((tool) => tool.name === 'open_skin_panel')
  check('entrypoint declares a thread panel',
    entry?._meta?.['openai/ui']?.entrypoints?.[0]?.type === 'thread')
  check('entrypoint declares its resource', typeof entry?._meta?.ui?.resourceUri === 'string')

  const resources = await request('resources/list')
  check('publishes one ui resource', resources.resources?.length === 1)

  const read = await request('resources/read', { uri: resources.resources[0].uri })
  const html = read.contents?.[0]?.text || ''
  check('panel html is inline', html.includes('<html') && html.includes('Dream Skin 换肤'))
  check('panel html inlines its stylesheet', html.includes('<style>'))
  check('panel html inlines its scripts', html.includes('dreamSkinPanelRequest'))
  check('panel html has no external references', !/src="http|href="http/.test(html))

  const status = await request('tools/call', { name: 'dreamskin_status', arguments: {} })
  const data = status.structuredContent
  check('status reports the state root', typeof data.stateRoot === 'string' && data.stateRoot.length > 0)
  check('status reports the theme library', Array.isArray(data.themes))
  check('status reports both desktops', data.desktops?.length === 2)
  check('status reports the active theme', data.activeTheme !== undefined)
  check('status marks apply as available', data.capabilities?.applyTheme === true)
  check('status marks transparency as available', data.capabilities?.transparency === true)
  check('status marks delete as available', data.capabilities?.deleteTheme === true)
  check('status reports the paused flag', typeof data.paused === 'boolean')
  check('status reports the language', typeof data.language === 'string')

  let unknownRejected = false
  try { await request('tools/call', { name: 'dreamskin_nonsense', arguments: {} }) }
  catch { unknownRejected = true }
  check('unknown tools are rejected', unknownRejected)

  let badResourceRejected = false
  try { await request('resources/read', { uri: 'ui://dreamskin/other.html' }) }
  catch { badResourceRejected = true }
  check('unknown resources are rejected', badResourceRejected)

  // The standalone web page runs as its own process on its own port.
  web = spawn(process.execPath, [join(here, 'panel-server.mjs'), productRoot], {
    stdio: ['ignore', 'inherit', 'inherit'],
    env: { ...process.env, DREAMSKIN_PANEL_PORT: String(panelPort) },
  })
  // Plain http without keep-alive so the test can exit without a lingering socket.
  const httpText = (url) => new Promise((resolve, reject) => {
    const request = httpGet(url, { agent: false }, (response) => {
      let body = ''
      response.setEncoding('utf8')
      response.on('data', (chunk) => { body += chunk })
      response.on('end', () => resolve(body))
    })
    request.on('error', reject)
  })
  const waitFor = async (url, tries = 25) => {
    for (let i = 0; i < tries; i++) {
      try { return await httpText(url) } catch { await new Promise((r) => setTimeout(r, 400)) }
    }
    throw new Error('the web panel did not answer on ' + url)
  }
  const page = await waitFor(`http://127.0.0.1:${panelPort}/`)
  check('web panel serves a page', page.includes('<html') && page.includes('Dream Skin 换肤'))
  check('web panel inlines the http transport', page.includes('dreamSkinPanelRequest'))
  const api = JSON.parse(await waitFor(`http://127.0.0.1:${panelPort}/api/status`))
  check('web panel status matches the read model', Array.isArray(api.themes) && api.desktops?.length === 2)
  check('web panel reports the state root', typeof api.stateRoot === 'string' && api.stateRoot.length > 0)
  web.kill()
} catch (error) {
  console.log('  FAIL  harness error :: ' + error.message)
  failures.push('harness')
} finally {
  child.stdin.end()
}

console.log(failures.length ? `\n${failures.length} check(s) failed` : '\nall checks passed')
process.exit(failures.length ? 1 : 0)
