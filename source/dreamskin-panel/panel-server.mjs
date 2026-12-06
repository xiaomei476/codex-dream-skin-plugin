// Standalone skin panel. It serves the same page as the in-chat app on a local
// loopback port so the browser tab panel can open it by URL.
import { createServer } from 'node:http'
import { resolve, join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { readStatus, panelHtml, runAction } from './panel-core.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const productRoot = process.env.DREAMSKIN_PRODUCT_ROOT
  || (process.argv[2] ? resolve(process.argv[2]) : resolve(here, '..', '..'))
const stateRoot = process.env.DREAMSKIN_STATE_ROOT || join(productRoot, 'Data')
const workRoot = process.env.DREAMSKIN_WORK_ROOT || join(productRoot, 'work')
const panelPort = Number(process.env.DREAMSKIN_PANEL_PORT || 9339)

const server = createServer(async (request, response) => {
  try {
    const origin = 'http://127.0.0.1:' + panelPort
    if (request.headers.host !== new URL(origin).host) {
      response.writeHead(403).end()
      return
    }
    const url = new URL(request.url, origin)
    if (url.pathname === '/api/status') {
      const body = JSON.stringify(await readStatus({ stateRoot, workRoot }))
      response.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
      response.end(body)
      return
    }
    if (url.pathname.startsWith('/api/')) {
      if (request.method !== 'POST' || request.headers.origin !== origin ||
          request.headers['content-type']?.split(';')[0] !== 'application/json') {
        response.writeHead(403).end()
        return
      }
      const action = url.pathname.slice('/api/'.length)
      const payload = await readBody(request)
      const result = await runAction(action, payload, productRoot)
      response.writeHead(result.ok ? 200 : 400, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
      response.end(JSON.stringify(result))
      return
    }
    if (url.pathname === '/' || url.pathname === '/index.html') {
      const body = await panelHtml('web-client.js', 'web-panel')
      response.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' })
      response.end(body)
      return
    }
    response.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' })
    response.end('not found')
  } catch (error) {
    response.writeHead(500, { 'content-type': 'text/plain; charset=utf-8' })
    response.end(String(error && error.message ? error.message : error))
  }
})

async function readBody(request) {
  let body = ''
  request.setEncoding('utf8')
  for await (const chunk of request) {
    body += chunk
    if (body.length > 32768) throw new Error('Request body is too large.')
  }
  const data = JSON.parse(body)
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    throw new Error('Expected a JSON object.')
  }
  return data
}

server.on('error', (error) => {
  process.stderr.write(`[dreamskin-panel] web panel not started: ${error.message}\n`)
  process.exit(0)
})
server.listen(panelPort, '127.0.0.1', () => {
  process.stderr.write(`[dreamskin-panel] web panel on http://127.0.0.1:${panelPort}/\n`)
})
