// Transport for the standalone web page. The MCP app panel uses the
// postMessage bridge in mcp-client.js; both expose the same request function.
(() => {
  // The page is normally served over loopback, but it also works as a local
  // file, so the API address stays absolute.
  const base = location.protocol === 'http:' || location.protocol === 'https:'
    ? location.origin
    : 'http://127.0.0.1:9339'

  async function request(action, args) {
    const response = await fetch(base + '/api/' + action, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(args || {}),
    })
    let data = null
    try { data = await response.json() } catch { data = null }
    if (!response.ok) {
      throw new Error((data && data.message) || ('换肤服务返回 ' + response.status))
    }
    if (data && data.error) throw new Error(data.error)
    return data
  }

  window.dreamSkinPanelRequest = request
})()
