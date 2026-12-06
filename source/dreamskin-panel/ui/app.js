const telemetry = document.getElementById('telemetry')
let busy = false
let currentStatus = null
let transparencyTimer = null
let transparencyPending = null

function note(message, bad = false) {
  telemetry.textContent = message || ''
  telemetry.classList.toggle('bad', bad)
}

function element(tag, className, text) {
  const node = document.createElement(tag)
  if (className) node.className = className
  if (text !== undefined) node.textContent = text
  return node
}

function openLink(url) {
  if (!url) return
  try {
    const opened = window.open(url, '_blank', 'noopener')
    if (!opened) note('浏览器拦截了新标签页，地址：' + url, true)
  } catch {
    note('请在浏览器中打开：' + url, true)
  }
}

function renderActive(status) {
  const host = document.getElementById('active')
  host.replaceChildren()
  const active = status.activeTheme
  if (!active) {
    host.append(element('p', 'muted', '当前没有已应用的主题。'))
    return
  }
  host.append(element('span', 'name', active.name || active.id))
  host.append(element('span', 'pill on', active.id))
  host.append(element('span', 'pill ' + (status.paused ? 'off' : 'on'), status.paused ? '已暂停' : '显示中'))
  const meta = []
  if (active.appearance) meta.push('外观模式 ' + active.appearance)
  if (active.image) meta.push('壁纸 ' + active.image)
  if (meta.length) host.append(element('span', 'meta', meta.join(' · ')))

  const slider = document.getElementById('transparency')
  const value = document.getElementById('transparencyValue')
  const fallback = Number.isInteger(status.transparencyDefault) ? status.transparencyDefault : 30
  const known = Number.isInteger(active.transparency)
  slider.disabled = false
  slider.value = String(known ? active.transparency : fallback)
  value.textContent = known ? active.transparency + '%' : '默认 ' + fallback + '%'
}

function renderDesktops(status) {
  const host = document.getElementById('desktops')
  host.replaceChildren()
  for (const desktop of status.desktops || []) {
    const row = element('div', 'row')
    row.append(element('span', 'label', desktop.label))
    row.append(element('span', 'state', desktop.port ? '端口 ' + desktop.port : '未配置'))
    row.append(element('span', 'pill ' + (desktop.running ? 'on' : 'off'), desktop.running ? '运行中' : '未运行'))
    const close = element('button', 'danger', '关闭')
    close.type = 'button'
    close.disabled = !desktop.port
    close.addEventListener('click', () => {
      if (!window.confirm('关闭' + desktop.label + '？窗口关掉后后台进程也会一起结束。')) return
      perform('close', { port: desktop.port }, close)
    })
    row.append(close)
    host.append(row)
    if (desktop.lastError) {
      const error = element('div', 'row')
      error.append(element('span', 'state', '最近错误：' + desktop.lastError))
      host.append(error)
    }
  }
}

function themeRow(theme) {
  const row = element('div', 'theme' + (theme.active ? ' current' : ''))
  const label = element('div', 'label')
  label.append(element('div', 'name', theme.name))
  if (theme.tagline) label.append(element('div', 'tagline', theme.tagline))
  row.append(label)
  if (theme.appearance) row.append(element('span', 'state', theme.appearance))
  if (!theme.styleSheet) row.append(element('span', 'pill soft', '纯壁纸'))
  row.append(element('span', 'pill ' + (theme.complete ? 'on' : 'off'), theme.complete ? '完整' : '缺件'))
  if (theme.active) row.append(element('span', 'pill on', '当前'))
  row.append(element('span', 'state', Number.isInteger(theme.transparency) ? theme.transparency + '%' : '—'))

  const apply = element('button', 'apply', '应用')
  apply.type = 'button'
  apply.disabled = !theme.complete || busy
  apply.addEventListener('click', () => perform('apply', { themeDirectory: theme.path || theme.directory }, apply))
  row.append(apply)

  const remove = element('button', 'danger', '删除')
  remove.type = 'button'
  remove.disabled = busy || theme.active
  remove.title = theme.active ? '正在使用的主题不能删除' : '删除该主题'
  remove.addEventListener('click', () => {
    if (!window.confirm('删除主题「' + theme.name + '」？此操作不可撤销。')) return
    perform('delete', { themeDirectory: theme.path || theme.directory }, remove)
  })
  row.append(remove)
  return row
}

function renderThemes(status) {
  const host = document.getElementById('themes')
  host.replaceChildren()
  const themes = status.themes || []
  if (!themes.length) {
    host.append(element('p', 'muted', '主题库为空。'))
    return
  }
  for (const theme of themes) host.append(themeRow(theme))
}

function renderPending(status) {
  const host = document.getElementById('pending')
  const caps = status.capabilities || {}
  const rows = []
  rows.push(caps.transparency ? '透明度按主题保存，拖动滑块后约一秒两端刷新。' : '透明度未接入。')
  rows.push(caps.deleteTheme ? '删除主题只清理主题库目录，正在使用的主题不能删。' : '删除未接入。')
  rows.push('应用会让两端同时切换；如果皮肤处于暂停状态，应用会自动恢复显示。')
  rows.push(status.autostart ? '登录时启动已开启。' : '登录时启动未开启。')
  host.textContent = rows.join(' ')
}

function renderTools(status) {
  const autostart = document.getElementById('autostart')
  autostart.checked = Boolean(status.autostart)
  const language = document.getElementById('language')
  language.value = status.language || 'system'
}

async function perform(action, payload, button) {
  if (busy) return
  busy = true
  if (button) button.disabled = true
  note('正在执行…')
  try {
    const result = await window.dreamSkinPanelRequest(action, payload)
    note(result && result.message ? result.message : '完成')
    await refresh()
  } catch (error) {
    note((error && error.message ? error.message : String(error)) || '操作失败', true)
  } finally {
    busy = false
    if (button) button.disabled = false
  }
}

function flushTransparency() {
  const value = transparencyPending
  transparencyPending = null
  if (value === null) return
  const active = currentStatus && currentStatus.activeTheme
  if (!active) return
  perform('transparency', { themeId: active.id, value })
}

function wireForms() {
  const zip = document.getElementById('zipPath')
  const zipButton = document.getElementById('import')
  if (zipButton) {
    zipButton.addEventListener('click', () => {
      if (!zip || !zip.value.trim()) { note('请先填写 ZIP 的完整路径', true); return }
      perform('import', { archivePath: zip.value.trim() })
    })
  }
  const image = document.getElementById('imagePath')
  const imageButton = document.getElementById('setImage')
  if (imageButton) {
    imageButton.addEventListener('click', () => {
      if (!image || !image.value.trim()) { note('请先填写图片的完整路径', true); return }
      perform('image', { imagePath: image.value.trim() })
    })
  }
  const version = document.getElementById('communityVersion')
  const communityButton = document.getElementById('community')
  if (communityButton) {
    communityButton.addEventListener('click', () => {
      if (!version || !version.value.trim()) { note('请先填写社区主题版本号，或粘贴主题详情页地址', true); return }
      perform('community', { version: version.value.trim() })
    })
  }
  document.getElementById('pause').addEventListener('click', () => perform('pause', {}))
  document.getElementById('resume').addEventListener('click', () => perform('resume', {}))

  const slider = document.getElementById('transparency')
  const output = document.getElementById('transparencyValue')
  slider.addEventListener('input', () => {
    output.textContent = slider.value + '%'
    transparencyPending = Number(slider.value)
    clearTimeout(transparencyTimer)
    transparencyTimer = setTimeout(flushTransparency, 220)
  })

  document.getElementById('gallery').addEventListener('click', () => openLink('https://dreamskin.cc/gallery'))
  document.getElementById('studio').addEventListener('click', () => openLink('https://dreamskin.cc/studio'))
  document.getElementById('site').addEventListener('click', () => openLink('https://dreamskin.cc'))

  document.getElementById('saveTheme').addEventListener('click', () => {
    const name = window.prompt('保存当前主题，起一个名字：', '')
    if (!name || !name.trim()) return
    perform('save', { name: name.trim() })
  })
  document.getElementById('openThemes').addEventListener('click', () => perform('openThemes', {}))
  document.getElementById('openImages').addEventListener('click', () => perform('openImages', {}))
  document.getElementById('checkUpdate').addEventListener('click', () => perform('checkUpdate', {}))
  document.getElementById('autostart').addEventListener('change', (event) => {
    perform('autostart', { enabled: event.target.checked ? 'true' : 'false' })
  })
  document.getElementById('language').addEventListener('change', (event) => {
    perform('language', { language: event.target.value })
  })
}

async function refresh() {
  try {
    const status = await window.dreamSkinPanelRequest('status', {})
    currentStatus = status
    renderActive(status)
    renderDesktops(status)
    renderThemes(status)
    renderPending(status)
    renderTools(status)
    if (!telemetry.classList.contains('bad')) note('')
  } catch (error) {
    note((error && error.message ? error.message : String(error)) || '读取失败', true)
  }
}

document.getElementById('refresh').addEventListener('click', refresh)
wireForms()
refresh()
