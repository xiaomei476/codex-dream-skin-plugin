import assert from 'node:assert/strict';
import test from 'node:test';
import { nextEffort, toolOutcome } from '../openai-effort.mjs';

const toolSignal = input => toolOutcome(input).signal;

test('uses actual shell exit and test results', () => {
  assert.equal(toolSignal({ tool_response: 'Process exited with code 7\nOutput: diagnostic' }), 'failure');
  assert.equal(toolSignal({ tool_input: { command: 'npm test' }, tool_response: { exit_code: 0 } }), 'verified');
  assert.equal(toolSignal({ tool_input: { command: 'Get-Content log.txt' }, tool_response: 'Process exited with code 0' }), 'ordinary');
  assert.equal(toolSignal({ tool_response: { isError: true, content: [] } }), 'failure');
  assert.equal(toolSignal({ tool_response: 'Process running with session ID 42' }), 'pending');
});

test('resolves only passing retries of all outstanding failures in their original directory', () => {
  const state = { complex: true, floor: 'low', effort: 'low' };
  const tool = (command, code, cwd = 'C:/test') => toolOutcome({
    tool_name: 'exec_command', tool_input: { command }, cwd, tool_response: { exit_code: code },
  });
  assert.equal(nextEffort(state, tool('Get-Content log.txt', 0)), 'medium');
  assert.equal(nextEffort(state, tool('npm test', 1)), 'high');
  assert.equal(nextEffort(state, tool('npm test', 0, 'C:/other')), 'high');
  assert.equal(nextEffort(state, tool('git diff --check', 0)), 'high');
  assert.equal(nextEffort(state, tool('dotnet build', 1)), 'high');
  assert.equal(nextEffort(state, tool('npm test', 0)), 'high');
  assert.equal(nextEffort(state, tool('dotnet build', 0)), 'low');
});

test('uses the manual effort as the floor and keeps High and Ultra fixed', () => {
  for (const floor of ['low', 'medium', 'high', 'ultra']) {
    const state = { floor, effort: floor };
    const failure = { signal: 'failure', key: 'a' };
    const verified = { signal: 'verified', key: 'a', passed: true };
    assert.equal(nextEffort(state, { signal: 'ordinary' }), floor);
    state.effort = nextEffort(state, failure);
    assert.equal(state.effort, floor === 'ultra' ? 'ultra' : 'high');
    assert.equal(nextEffort(state, { signal: 'pending' }), state.effort);
    assert.equal(nextEffort(state, verified), floor);
  }
});
