(() => {
  const pending = new Map()
  let nextId = 0

  function send(message) {
    window.parent.postMessage({ jsonrpc: '2.0', ...message }, '*')
  }

  function call(method, params) {
    const id = nextId++
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        pending.delete(id)
        reject(new Error('Codex 未响应，请重新打开换肤面板'))
      }, 30000)
      pending.set(id, { resolve, reject, timer })
      send({ id, method, params })
    })
  }

  window.addEventListener('message', (event) => {
    if (event.source !== window.parent || event.data?.jsonrpc !== '2.0') return
    const { id, result, error, method } = event.data
    if (method === 'ui/resource-teardown' && id !== undefined) {
      send({ id, result: {} })
      return
    }
    if (method) return
    const response = pending.get(id)
    if (!response) return
    pending.delete(id)
    clearTimeout(response.timer)
    if (error) response.reject(new Error(error.message))
    else response.resolve(result)
  })

  const ready = call('ui/initialize', {
    protocolVersion: '2026-01-26',
    appInfo: { name: 'dreamskin-panel', version: '0.1.0' },
    appCapabilities: {},
  }).then(() => send({ method: 'ui/notifications/initialized' }))

  window.dreamSkinPanelRequest = async (action, args) => {
    await ready
    const result = await call('tools/call', { name: 'dreamskin_' + action, arguments: args })
    const data = result?.structuredContent ?? JSON.parse(result?.content?.[0]?.text || '{}')
    if (result?.isError || data.error) throw new Error(data.error || '换肤操作失败')
    return data
  }
})()
