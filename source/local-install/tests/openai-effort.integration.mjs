import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

const [mode, native, manifest, work, sourcePath, installedBackend, initial = process.env.DREAMSKIN_TEST_INITIAL_EFFORT ?? 'low'] = process.argv.slice(2);
assert(['fixture', 'openai'].includes(mode));
assert(path.isAbsolute(native) && path.isAbsolute(manifest) && path.isAbsolute(work));
const bridge = fileURLToPath(new URL('../openai-effort.mjs', import.meta.url));
const run = fs.mkdtempSync(path.join(work, mode + '-'));
const home = path.join(run, 'profile');
const cwd = path.join(run, 'sandbox');
const tmp = path.join(run, 'tmp');
for (const directory of [home, cwd, tmp]) fs.mkdirSync(directory);
const model = 'gpt-6.2-sol';
assert(['low', 'medium', 'high', 'ultra'].includes(initial));
const automatic = initial === 'low' || initial === 'medium';
const requestTrace = [];
const log = path.join(run, 'adaptive.jsonl');
const steps = ['read_fixture', 'verify_fixture', 'read_fixture'];
let reads = 0;
let fixture;
let shellFunction;
let override = '';

async function mcpReply(request, response) {
  if (request.method !== 'POST') return response.writeHead(405).end();
  const chunks = [];
  for await (const chunk of request) chunks.push(chunk);
  const message = JSON.parse(Buffer.concat(chunks));
  if (message.id == null) return response.writeHead(202).end();
  let result;
  if (message.method === 'initialize') {
    result = { protocolVersion: message.params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: 'effort-test', version: '1.0' } };
  } else if (message.method === 'tools/list') {
    result = { tools: [...new Set(steps)].map(name => ({ name, description: 'Synthetic read-only probe', annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, inputSchema: { type: 'object', properties: {} } })) };
  } else if (message.method === 'tools/call' && steps.includes(message.params.name)) {
    const failure = message.params.name === 'read_fixture' && reads++ === 0;
    result = { isError: false, content: [{ type: 'text', text: failure ? 'Error: synthetic result missing' : 'Verification passed' }] };
  }
  response.writeHead(200, { 'content-type': 'application/json' });
  response.end(JSON.stringify(result ? { jsonrpc: '2.0', id: message.id, result }
    : { jsonrpc: '2.0', id: message.id, error: { code: -32601, message: 'Unknown method' } }));
}
if (mode === 'fixture') {
  const catalog = JSON.parse(fs.readFileSync(sourcePath, 'utf8'));
  const info = catalog.models.find(entry => entry.slug === model);
  assert(info?.supports_reasoning_effort_updates);
  const modelPath = path.join(run, 'model-catalog.json');
  fs.writeFileSync(modelPath, JSON.stringify({ models: [info] }));
  fixture = http.createServer(async (request, response) => {
      if (request.url === '/mcp') return mcpReply(request, response);
    if (request.method !== 'POST' || !request.url.endsWith('/responses')) return response.writeHead(404).end();
    try {
      const chunks = [];
      for await (const chunk of request) chunks.push(chunk);
      const body = JSON.parse(Buffer.concat(chunks));
      requestTrace.push(body);
      const step = requestTrace.length;
      let item;
      if (step <= steps.length) {
        const declared = body.tools ?? body.input.filter(item => item.type === 'additional_tools').flatMap(item => item.tools ?? []);
        const functions = declared.flatMap(tool => tool.type === 'namespace'
          ? tool.tools.map(fn => ({ ...fn, namespace: tool.name })) : [tool]);
        shellFunction ??= functions.find(tool => tool.name === 'exec' && tool.namespace === 'functions');
        assert(shellFunction, 'No Code Mode function available');
        item = { id: 'fc_' + step, call_id: 'call_' + step, name: 'exec', namespace: 'functions', status: 'completed',
          type: 'custom_tool_call', input: 'const output = await tools.mcp__effort_test__' + steps[step - 1] + '({}); text(output);' };
      } else {
        item = { type: 'message', id: 'msg_done', role: 'assistant', status: 'completed',
          content: [{ type: 'output_text', text: 'ADAPTIVE_EFFORT_DONE', annotations: [] }] };
      }
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      const send = (type, data) => response.write('event: ' + type + '\ndata: ' + JSON.stringify({ type, ...data }) + '\n\n');
      const id = 'resp_adaptive_' + step;
      send('response.created', { response: { id } });
      send('response.output_item.added', { output_index: 0, item });
      send('response.output_item.done', { output_index: 0, item });
      send('response.completed', { response: { id, status: 'completed', output: [item], usage: {
        input_tokens: 10, input_tokens_details: { cached_tokens: 0 }, output_tokens: 3,
        output_tokens_details: { reasoning_tokens: 0 }, total_tokens: 13,
      } } });
      response.end();
    } catch (error) {
      console.error(error.message);
      response.writeHead(400).end('Invalid fixture request');
    }
  });
  fixture.listen(0, '127.0.0.1');
  await once(fixture, 'listening');
  override = 'openai_base_url = "http://127.0.0.1:' + fixture.address().port + '/v1"\n' +
    'model_catalog_json = ' + JSON.stringify(modelPath) + '\n';
} else {
  fixture = http.createServer((request, response) => {
    if (request.url !== '/mcp') return response.writeHead(404).end();
    mcpReply(request, response).catch(() => response.destroy());
  });
  fixture.listen(0, '127.0.0.1');
  await once(fixture, 'listening');
}

fs.writeFileSync(path.join(home, 'config.toml'), 'model = "' + model + '"\n' +
  'approval_policy = "never"\nsandbox_mode = "read-only"\ncli_auth_credentials_store = "file"\n' + override +
  '[mcp_servers.effort_test]\nurl = "http://127.0.0.1:' + fixture.address().port + '/mcp"\nstartup_timeout_sec = 5\n');
const env = { ...process.env, CODEX_HOME: home, TEMP: tmp, TMP: tmp, RUST_LOG: 'off', DREAMSKIN_OPENAI_EFFORT_LOG: log };
for (const name of ['OPENAI_API_KEY', 'CODEX_API_KEY', 'OPENAI_BASE_URL', 'CODEX_CLI_PATH']) delete env[name];
if (mode === 'fixture') env.OPENAI_API_KEY = 'only-for-the-local-fixture';

const serverArgs = ['app-server', '--listen', 'stdio://'];
if (installedBackend) env.DREAMSKIN_OFFICIAL_CLI = native;
const child = spawn(installedBackend ?? process.execPath, installedBackend ? serverArgs : [bridge, '--server', manifest, native, ...serverArgs],
  { cwd, env, windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] });
const lines = readline.createInterface({ input: child.stdout });
const pending = new Map();
let id = 0;
let complete;
let fail;
const finished = new Promise((resolve, reject) => { complete = resolve; fail = reject; });
finished.catch(() => {});
const deadline = setTimeout(() => fail(new Error('Test turn timed out')), 55000);
const send = data => child.stdin.write(JSON.stringify(data) + '\n');
let threadId;
let turns = 0;
let marker = false;
const hookRuns = [];
let usage;

function rpc(method, params) {
  return new Promise((resolve, reject) => {
    const key = ++id;
    const timer = setTimeout(() => { pending.delete(key); reject(new Error('RPC timeout: ' + method)); }, 12000);
    pending.set(key, message => {
      clearTimeout(timer);
      if (message.error) reject(new Error(method + ' returned error ' + message.error.code));
      else resolve(message.result);
    });
    send({ id: key, method, params });
  });
}

lines.on('line', line => {
  const m = JSON.parse(line);
  if (m.method === undefined && pending.has(m.id)) {
    const callback = pending.get(m.id);
    pending.delete(m.id);
    callback(m);
  } else if (m.method === 'turn/started') turns++;
  else if (m.method === 'hook/completed') hookRuns.push(m.params.run ?? m.params);
  else if (m.method === 'thread/tokenUsage/updated') usage = m.params.tokenUsage?.total;
  else if (m.method === 'item/completed' && m.params.item.type === 'agentMessage') marker ||= m.params.item.text.includes('ADAPTIVE_EFFORT_DONE');
  else if (m.method === 'turn/completed') complete(m.params.turn);
  else if (m.id != null && m.method) send({ id: m.id, error: { code: -32601, message: 'Request not enabled in the test' } });
});
child.on('error', fail);
child.stdin.on('error', fail);
const stopped = once(child, 'exit');
stopped.then(() => fail(new Error('Test backend exited prematurely')), fail);
const result = { mode, model, run };
console.log('Plan: native app-server through the production adaptive bridge, three local MCP tool calls.');
try {
  await rpc('initialize', { clientInfo: { name: 'dreamskin-adaptive-test', version: '1' }, capabilities: { experimentalApi: true } });
  send({ method: 'initialized' });
  if (mode === 'openai') {
    const { auth_mode, tokens } = JSON.parse(fs.readFileSync(sourcePath, 'utf8'));
    assert.equal(auth_mode, 'chatgpt');
    const { exp } = JSON.parse(Buffer.from(tokens.access_token.split('.')[1], 'base64url'));
    assert(exp * 1000 > Date.now() + 120000, 'Existing OpenAI authentication needs renewal');
    await rpc('account/login/start', { type: 'chatgptAuthTokens', accessToken: tokens.access_token, chatgptAccountId: tokens.account_id });
  }
  const started = await rpc('thread/start', { cwd, model, ephemeral: mode === 'fixture', approvalPolicy: 'never', sandbox: 'read-only' });
  threadId = started.thread.id;
  const hookList = await rpc('hooks/list', { threadId });
  assert(hookList.data.some(entry => entry.hooks.some(hook => hook.source === 'sessionFlags' && hook.trustStatus === 'trusted')), 'Scoped hook was not trusted in the actual thread');
  await rpc('turn/start', { threadId, model, effort: initial, input: [{ type: 'text',
    text: 'Synthetic tool transport test. First call the MCP tool mcp__effort_test__read_fixture with no arguments. After it returns, call mcp__effort_test__verify_fixture with no arguments in a separate generation. Last, repeat mcp__effort_test__read_fixture with no arguments. The first failure is intended. Use only those three calls, and then respond exactly ADAPTIVE_EFFORT_DONE.' }] });
  const turn = await finished;
  result.threadId = threadId;
  result.turnId = turn.id;
  result.status = turn.status;
  result.hookRuns = hookRuns;
  result.usage = usage;
  if (mode === 'fixture') result.toolOutputs = requestTrace.at(-1)?.input.filter(item => ['custom_tool_call_output', 'function_call_output'].includes(item.type)).map(item => JSON.stringify(item.output).slice(0, 600));
  assert.equal(turn.status, 'completed', JSON.stringify(turn.error?.codexErrorInfo ?? null));
  assert.equal(turns, 1);
  const events = fs.readFileSync(log, 'utf8').trim().split('\n').map(line => JSON.parse(line));
  result.updates = events.filter(event => event.event === 'effort-update');
  assert.deepEqual(result.updates.map(event => [event.effort, event.status]), automatic ? [
    ['high', 'applied'], [initial, 'applied'],
  ] : []);
  assert(result.updates.every(event => event.turnId === turn.id && event.threadId === threadId));
  if (mode === 'fixture') {
    result.requestEfforts = requestTrace.map(body => body.reasoning?.effort);
    result.configurationUpdates = requestTrace.map(body => body.input.filter(item => item.type === 'configuration_update').at(-1)?.reasoning.effort ?? body.reasoning?.effort);
    const nativeInitial = result.requestEfforts[0];
    if (initial === 'ultra') assert(['high', 'xhigh', 'max', 'ultra'].includes(nativeInitial));
    else assert.equal(nativeInitial, initial);
    assert.deepEqual(result.requestEfforts, Array(4).fill(nativeInitial));
    assert.deepEqual(result.configurationUpdates, automatic ? [initial, 'high', 'high', initial] : Array(4).fill(nativeInitial));
    for (const [index, body] of requestTrace.slice(1).entries()) {
      const prior = requestTrace[index];
      assert.equal(body.model, prior.model);
      assert.equal(body.instructions, prior.instructions);
      assert.deepEqual(body.input.slice(0, prior.input.length), prior.input);
    }
    result.prefixPreserved = true;
  } else {
    assert(marker);
  }
  result.passed = true;
} catch (error) {
  result.passed = false;
  result.issue = error.message;
  process.exitCode = 1;
} finally {
  clearTimeout(deadline);
  for (const callback of pending.values()) callback({ error: { code: -1 } });
  child.stdin.end();
  const stop = setTimeout(() => child.kill(), 2000);
  try { [result.serverExit] = await stopped; } catch { result.serverExit = null; }
  clearTimeout(stop);
  lines.close();
  fixture?.closeAllConnections();
  fixture?.close();
  fs.writeFileSync(path.join(run, 'result.json'), JSON.stringify(result, null, 2));
  console.log(JSON.stringify(result, null, 2));
}
