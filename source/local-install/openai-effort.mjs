import { createHash, randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

const source = fileURLToPath(import.meta.url);
const pipeEnv = 'DREAMSKIN_OPENAI_EFFORT_PIPE';
const matcher = '.*';
const hookTimeout = 3;
const routeTimeout = 900;
const hookTimeoutMs = 1500;
const validId = /^[\w-]{8,128}$/;
const supportedModel = /^gpt-6(?:\.\d+)?-(?:astra|sol|terra|luna)$/;
const writeLine = (stream, value) => stream.write(JSON.stringify(value) + '\n');
const hashSource = () => createHash('sha256').update(fs.readFileSync(source)).digest('hex');
const quotePowerShell = value => "'" + value.replaceAll("'", "''") + "'";

function hookDefinition(node) {
  const command = '& ' + quotePowerShell(node) + ' ' + quotePowerShell(source) + ' --hook';
  const config = 'hooks.PostToolUse=[{matcher=' + JSON.stringify(matcher) +
    ',hooks=[{type="command",command=' + JSON.stringify(command) + ',timeout=' + hookTimeout + '}]}]';
  return { command, config };
}

function flags(definition, approval) {
  const values = [definition.config, 'features.step_model_switching=true', 'features.reasoning_effort_override=true'];
  if (approval) {
    values.push('hooks.state={' + JSON.stringify(approval.key) +
      '={trusted_hash=' + JSON.stringify(approval.currentHash) + '}}');
  }
  return values.flatMap(value => ['-c', value]);
}

function listOwnHook(native, cwd, env, definition, approval) {
  return new Promise((resolve, reject) => {
    const child = spawn(native, ['app-server', ...flags(definition, approval), '--listen', 'stdio://'], {
      cwd, env, stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true,
    });
    const lines = readline.createInterface({ input: child.stdout });
    const deadline = setTimeout(() => { child.kill(); reject(new Error('Hook discovery timed out')); }, 10000);
    child.stdin.on('error', reject);
    child.on('error', reject);
    child.on('exit', () => { clearTimeout(deadline); reject(new Error('Hook discovery exited early')); });
    lines.on('line', line => {
      let message;
      try { message = JSON.parse(line); } catch { return; }
      if (message.id === 1 && message.result) {
        writeLine(child.stdin, { method: 'initialized' });
        writeLine(child.stdin, { id: 2, method: 'hooks/list', params: { cwds: [cwd] } });
      }
      if (message.id !== 2) return;
      const matches = message.result?.data?.flatMap(entry => entry.hooks).filter(hook =>
        hook.source === 'sessionFlags' && hook.eventName === 'postToolUse' && hook.command === definition.command);
      clearTimeout(deadline);
      child.stdin.end();
      if (matches?.length !== 1) reject(new Error('Expected one owned PostToolUse hook'));
      else resolve(matches[0]);
    });
    writeLine(child.stdin, { id: 1, method: 'initialize', params: {
      clientInfo: { name: 'dreamskin-openai-effort-setup', version: '1.0' }, capabilities: { experimentalApi: true },
    } });
  });
}

async function prepare(native, scratch, destination) {
  const env = { ...process.env, CODEX_HOME: path.join(scratch, 'profile'),
    TEMP: path.join(scratch, 'tmp'), TMP: path.join(scratch, 'tmp') };
  fs.mkdirSync(env.CODEX_HOME, { recursive: true });
  fs.mkdirSync(env.TEMP, { recursive: true });
  const definition = hookDefinition(process.execPath);
  const found = await listOwnHook(native, scratch, env, definition);
  if (!/^[^\r\n]+:post_tool_use:\d+:\d+$/.test(found.key) || !/^sha256:[0-9a-f]{64}$/.test(found.currentHash)) {
    throw new Error('Unexpected hook identity');
  }
  const approval = { key: found.key, currentHash: found.currentHash };
  const checked = await listOwnHook(native, scratch, env, definition, approval);
  if (checked.trustStatus !== 'trusted' || checked.currentHash !== approval.currentHash) {
    throw new Error('The scoped hook did not verify as trusted');
  }
  fs.writeFileSync(destination, JSON.stringify({ ...approval, sourceHash: hashSource(), command: definition.command }) + '\n', { flag: 'wx' });
  console.log('Scoped PostToolUse trust verified.');
}

export function toolOutcome(input) {
  const output = input.tool_response;
  const parts = Array.isArray(output?.content) ? output.content : [];
  const text = (typeof output === 'string' ? output : parts.length
    ? parts.slice(0, 12).map(part => typeof part?.text === 'string' ? part.text.slice(0, 4000) : '').join('\n')
    : JSON.stringify(output ?? '')).slice(0, 16000);
  if (/\b(?:process running|session id|still running)\b/i.test(text) && !/\bexit(?:ed with)? code\b/i.test(text)) return { signal: 'pending' };
  const hint = (String(input.tool_input?.command ?? '') + ' ' + String(input.tool_name ?? '').replaceAll('_', ' ')).slice(0, 1000);
  const specifiedExit = output?.exit_code ?? output?.exitCode;
  const parsedExit = text.match(/(?:process exited with|exit)\s+code\s*[:=]?\s*(-?\d+)/i)?.[1];
  const args = input.tool_input;
  const explicit = args?.command ?? args?.code ?? (typeof args === 'string' ? args : null);
  const identity = explicit ?? (input.tool_name && !/^(?:exec|exec_command|write_stdin)$/i.test(input.tool_name) ? args ?? {} : null);
  const key = identity === null ? undefined : createHash('sha256').update(JSON.stringify([
    input.tool_name, args?.workdir ?? input.cwd ?? '', identity,
  ])).digest('hex');
  if ((specifiedExit !== undefined && Number(specifiedExit) !== 0) ||
      (parsedExit !== undefined && Number(parsedExit) !== 0) || output?.isError === true || output?.success === false ||
      /(?:^|\n)(?:FAIL(?:ED)?\b|Test failed\b|Error:|Traceback \(most recent call last\))/i.test(text)) return { signal: 'failure', key };
  const passed = Number(specifiedExit ?? parsedExit) === 0 || output?.success === true ||
    /\b(?:passed|success(?:ful)?|0 errors)\b/i.test(text);
  const signal = passed && /\b(?:tests?|pytest|ctest|cargo test|git diff --check|npm run (?:lint|build)|dotnet build|cmake --build|verify|check)\b/i.test(hint)
    ? 'verified' : 'ordinary';
  return { signal, key, passed };
}

const effortOrder = ['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra'];

export function nextEffort(state, { signal, key, passed }) {
  const floor = effortOrder.indexOf(state.floor);
  if (floor < 0 || floor >= effortOrder.indexOf('high') || signal === 'pending') return state.effort;
  const failures = state.failures ??= new Set();
  if (signal === 'failure') failures.add(key);
  const resolved = passed && key && failures.delete(key);
  if (failures.size) return 'high';
  if (resolved) return state.floor;
  const recommended = state.complex ? 'medium' : 'low';
  return effortOrder[Math.max(floor, effortOrder.indexOf(recommended))];
}

async function runHook() {
  const name = process.env[pipeEnv];
  if (!name || !/^\\\\\.\\pipe\\dreamskin-effort-[\w-]+$/.test(name)) return;
  let raw = '';
  for await (const chunk of process.stdin) {
    raw += chunk;
    if (raw.length > 1024 * 1024) return;
  }
  try {
    const input = JSON.parse(raw);
    if (!validId.test(input.turn_id ?? '') || !validId.test(input.session_id ?? '')) return;
    const outcome = toolOutcome(input);
    if (outcome.signal === 'pending') return;
    const socket = net.createConnection(name);
    await new Promise(resolve => {
      const done = () => { socket.destroy(); resolve(); };
      socket.setTimeout(hookTimeoutMs, done);
      socket.on('error', done);
      socket.on('end', done);
      socket.on('data', done);
      socket.on('connect', () => socket.write(JSON.stringify({ turnId: input.turn_id, threadId: input.session_id, ...outcome }) + '\n'));
    });
  } catch { /* Tool output continues unchanged if routing is unavailable. */ }
}

function chooseModel(params, previous) {
  return params?.collaborationMode?.settings?.model ?? params?.model ?? previous?.model;
}

function chooseEffort(params, previous) {
  return params?.collaborationMode?.settings?.reasoning_effort ??
    params?.collaborationMode?.settings?.reasoningEffort ?? params?.effort ?? params?.reasoningEffort ?? previous?.effort;
}

async function serve(manifestPath, native, args) {
  const definition = hookDefinition(process.execPath);
  let approval;
  try {
    const candidate = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    if (candidate.command === definition.command && candidate.sourceHash === hashSource() &&
        /^sha256:[0-9a-f]{64}$/.test(candidate.currentHash) && /^[^\r\n]+:post_tool_use:\d+:\d+$/.test(candidate.key)) {
      approval = candidate;
    }
  } catch { /* Run the stock backend if the scoped installation does not verify. */ }
  const name = '\\\\.\\pipe\\dreamskin-effort-' + randomUUID();
  let diagnosticPath = process.env.DREAMSKIN_OPENAI_EFFORT_LOG;
  let linesLogged = 0;
  function diagnostic(event, data = {}) {
    if (!diagnosticPath || linesLogged++ >= 400) return;
    try { fs.appendFileSync(diagnosticPath, JSON.stringify({ event, ...data }) + '\n'); }
    catch { diagnosticPath = undefined; }
  }

  const nextRequests = new Map();
  const turns = new Map();
  const starts = new Map();
  const threads = new Map();
  const pending = new Map();
  const internal = 'dreamskin-effort-' + randomUUID() + '-';
  let counter = 0;
  let child;
  const pipe = net.createServer(socket => {
    let raw = '';
    socket.setTimeout(hookTimeoutMs, () => socket.destroy());
    socket.on('error', () => {});
    socket.on('data', chunk => {
      raw += chunk;
      if (raw.length > 512) { socket.destroy(); return; }
      if (!raw.includes('\n')) return;
      socket.removeAllListeners('data');
      let event;
      try { event = JSON.parse(raw); } catch { socket.end('skip'); return; }
      const running = turns.get(event.turnId);
      if (!running || running.threadId !== event.threadId || !['ordinary', 'failure', 'verified'].includes(event.signal)) {
        diagnostic('tool-ignored', { reason: 'unmatched-turn' });
        socket.end('skip');
        return;
      }
      const queued = running.queue.then(async () => {
        if (socket.destroyed || !turns.has(event.turnId)) return;
        const effort = nextEffort(running, { signal: event.signal,
          key: typeof event.key === 'string' && /^[a-f0-9]{64}$/.test(event.key) ? event.key : undefined,
          passed: event.passed === true });
        if (effort === running.effort) return;
        const id = internal + (++counter);
        const result = await new Promise(resolve => {
          const timer = setTimeout(() => { pending.delete(id); resolve(null); }, routeTimeout);
          pending.set(id, reply => { clearTimeout(timer); resolve(reply); });
          writeLine(child.stdin, { id, method: 'turn/settings/update',
            params: { threadId: event.threadId, turnId: event.turnId, effort } });
        });
        const status = result?.status ?? 'unavailable';
        if (status === 'applied') running.effort = effort;
        diagnostic('effort-update', { threadId: event.threadId, turnId: event.turnId, signal: event.signal, effort, status });
      });
      running.queue = queued.catch(() => {});
      running.queue.then(() => socket.end('ok'));
    });
  });
  if (approval) {
    try {
      await new Promise((resolve, reject) => {
        pipe.once('error', reject);
        pipe.listen(name, resolve);
      });
    } catch { approval = undefined; }
  }
  if (approval) {
    pipe.on('error', () => {});
    diagnostic('routing-ready');
  } else {
    diagnostic('native-fallback');
  }

  const launchArgs = approval ? [...args, ...flags(definition, approval)] : args;
  child = spawn(native, launchArgs, {
    env: { ...process.env, [pipeEnv]: approval ? name : '' },
    windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'],
  });
  child.stderr.pipe(process.stderr);
  child.on('error', () => { pipe.close(); process.exit(1); });
  child.stdin.on('error', () => {});
  child.on('exit', code => { pipe.close(); process.exit(code ?? 1); });
  if (!approval) {
    process.stdin.pipe(child.stdin);
    child.stdout.pipe(process.stdout);
    return;
  }

  readline.createInterface({ input: process.stdin }).on('line', line => {
    let message;
    try { message = JSON.parse(line); } catch { child.stdin.write(line + '\n'); return; }
    const { method, params, id } = message;
    if (method === 'initialize' && params) {
      params.capabilities = { ...params.capabilities, experimentalApi: true };
    } else if ((method === 'thread/start' || method === 'thread/resume' || method === 'turn/start') && id != null) {
      let start;
      if (method === 'turn/start' && params?.threadId) {
        const previous = threads.get(params.threadId);
        const task = params.input?.filter(item => item.type === 'text').map(item => item.text).join(' ').slice(0, 2000) ?? '';
        const effort = chooseEffort(params, previous);
        start = { threadId: params.threadId, model: chooseModel(params, previous), effort, floor: effort,
          complex: /调试|排查|死锁|竞态|迁移|根因|推导|\b(?:debug|diagnose|regression|race condition|migration)\b/i.test(task),
          queue: Promise.resolve() };
        starts.set(params.threadId, start);
      }
      nextRequests.set(id, { method, start });
    }
    writeLine(child.stdin, message);
  }).on('close', () => child.stdin.end());

  readline.createInterface({ input: child.stdout }).on('line', line => {
    let message;
    try { message = JSON.parse(line); } catch { process.stdout.write(line + '\n'); return; }
    const { method, params, id, result } = message;
    if (method === undefined && typeof id === 'string' && id.startsWith(internal)) {
      const complete = pending.get(id);
      pending.delete(id);
      complete?.(result);
      return;
    }
    if (method === undefined && nextRequests.has(id)) {
      const request = nextRequests.get(id);
      nextRequests.delete(id);
      if (result?.thread?.id && request.method !== 'turn/start') {
        threads.set(result.thread.id, { model: result.model, effort: result.reasoningEffort });
      } else if (request.start && starts.get(request.start.threadId) === request.start) {
        starts.delete(request.start.threadId);
        if (result?.turn?.id && supportedModel.test(request.start.model ?? '')) turns.set(result.turn.id, request.start);
      }
    } else if (method === 'turn/started') {
      const start = starts.get(params.threadId);
      if (start && supportedModel.test(start.model ?? '')) turns.set(params.turn.id, start);
    } else if (method === 'turn/completed') {
      turns.delete(params.turn.id);
    } else if (method === 'model/rerouted') {
      turns.delete(params.turnId);
    }
    process.stdout.write(line + '\n');
  });
}

if (process.argv[1] && path.resolve(process.argv[1]) === source) {
  const [mode, ...args] = process.argv.slice(2);
  try {
    if (mode === '--prepare') await prepare(...args);
    else if (mode === '--server') await serve(args[0], args[1], args.slice(2));
    else if (mode === '--hook') await runHook();
    else process.exitCode = 2;
  } catch {
    if (mode !== '--hook') {
      process.stderr.write('OpenAI adaptive effort could not initialize.\n');
      process.exitCode = 1;
    }
  }
}
