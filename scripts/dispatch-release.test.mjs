import assert from 'node:assert/strict';
import test from 'node:test';
import { cancelReleaseIfRunning, dispatchRelease, waitForRelease } from './dispatch-release.mjs';

const repo = { owner: 'expiryclock', repo: 'expiryclock' };
const sha = 'a'.repeat(40);
const details = {
  workflow_run_id: 47263396891,
  run_url: 'https://api.github.com/repos/expiryclock/expiryclock/actions/runs/47263396891',
  html_url: 'https://github.com/expiryclock/expiryclock/actions/runs/47263396891',
};

function reporter() {
  const outputs = [];
  const links = [];
  let writes = 0;
  const core = {
    setOutput: (...args) => outputs.push(args),
    summary: {
      addLink: (...args) => {
        links.push(args);
        return { write: async () => { writes++; } };
      },
    },
  };
  return { core, outputs, links, writes: () => writes };
}

function clock() {
  let time = 0;
  const sleeps = [];
  return {
    now: () => time,
    sleep: async (duration) => { sleeps.push(duration); time += duration; },
    sleeps,
  };
}

function actionsMock(states) {
  const reads = [];
  const cancels = [];
  const github = { rest: { actions: {
    getWorkflowRun: async (args) => {
      reads.push(args);
      return { data: states[Math.min(reads.length - 1, states.length - 1)] };
    },
    cancelWorkflowRun: async (args) => { cancels.push(args); },
  } } };
  return { github, reads, cancels };
}

test('dispatch sends normalized explicit inputs and records the exact child run link', async () => {
  const report = reporter();
  const calls = [];
  const github = { request: async (...args) => { calls.push(args); return { data: details }; } };
  const result = await dispatchRelease({
    github, core: report.core, repo, version: ' 1.2.3 ', buildNumber: ' 42 ', sha: sha.toUpperCase(),
  });
  assert.deepEqual(calls, [[
    'POST /repos/{owner}/{repo}/actions/workflows/release.yml/dispatches',
    {
      ...repo,
      ref: 'main',
      inputs: { version: '1.2.3', build_number: '42', commit: sha },
      headers: { 'X-GitHub-Api-Version': '2026-03-10' },
      request: { retries: 0 },
    },
  ]]);
  assert.deepEqual(result, details);
  assert.deepEqual(report.outputs, [['run_id', details.workflow_run_id]]);
  assert.deepEqual(report.links, [['실제 APK 배포 실행', details.html_url]]);
  assert.equal(report.writes(), 1);
});

test('invalid release inputs do not dispatch anything', async () => {
  const report = reporter();
  let calls = 0;
  const github = { request: async () => { calls++; return { data: details }; } };
  const defaults = { github, core: report.core, repo, version: '1.2.3', buildNumber: '42', sha };
  for (const invalid of [
    { version: 'v1.2.3' }, { version: '1.2.3\nname=bad' },
    { buildNumber: '0' }, { buildNumber: '2100000001' },
    { sha: 'main' }, { sha: 'b'.repeat(39) },
    { repo: { owner: '../outside', repo: 'expiryclock' } },
  ]) {
    await assert.rejects(dispatchRelease({ ...defaults, ...invalid }));
  }
  assert.equal(calls, 0);
  assert.deepEqual(report.outputs, []);
});

test('missing or malformed response details are rejected without dispatch retries', async () => {
  for (const data of [
    undefined, {}, { id: details.workflow_run_id },
    { ...details, workflow_run_id: String(details.workflow_run_id) },
    { ...details, workflow_run_id: 0 },
    { ...details, workflow_run_id: Number.MAX_SAFE_INTEGER + 1 },
    { ...details, run_url: undefined },
    { ...details, run_url: details.run_url + '?extra=1' },
    { ...details, run_url: details.run_url.replace('api.github.com', 'attacker.invalid') },
    { ...details, html_url: details.html_url.replace('https:', 'http:') },
    { ...details, html_url: details.html_url.replace('/expiryclock/', '/another-owner/') },
    { ...details, html_url: details.html_url.replace('47263396891', '123') },
  ]) {
    let calls = 0;
    const report = reporter();
    const github = { request: async () => { calls++; return { data }; } };
    await assert.rejects(dispatchRelease({
      github, core: report.core, repo, version: '1.2.3', buildNumber: '42', sha,
    }), /Actions 목록/);
    assert.equal(calls, 1);
    assert.deepEqual(report.outputs, []);
    assert.deepEqual(report.links, []);
  }
});

test('a lost dispatch response is propagated and never retried', async () => {
  let calls = 0;
  const error = new Error('connection lost after send');
  const github = { request: async () => { calls++; throw error; } };
  const report = reporter();
  await assert.rejects(dispatchRelease({
    github, core: report.core, repo, version: '1.2.3', buildNumber: '42', sha,
  }), (received) => received === error);
  assert.equal(calls, 1);
  assert.deepEqual(report.outputs, []);
});

test('wait polls the selected run until success using the injected clock', async () => {
  const done = { id: 12, status: 'completed', conclusion: 'success' };
  const mock = actionsMock([{ status: 'queued' }, { status: 'in_progress' }, done]);
  const timer = clock();
  const result = await waitForRelease({ github: mock.github, repo, runId: '12', ...timer });
  assert.equal(result, done);
  assert.deepEqual(mock.reads, Array(3).fill({ ...repo, run_id: 12 }));
  assert.deepEqual(timer.sleeps, [15000, 15000]);
  assert.deepEqual(mock.cancels, []);
});

test('completed failed, cancelled or indeterminate runs cannot report success', async () => {
  for (const conclusion of ['failure', 'cancelled', 'timed_out', 'neutral', 'skipped', null]) {
    const mock = actionsMock([{ status: 'completed', conclusion }]);
    const timer = clock();
    await assert.rejects(waitForRelease({ github: mock.github, repo, runId: 12, ...timer }),
      conclusion === 'cancelled' ? /취소/ : /성공하지 못했습니다/);
    assert.equal(mock.reads.length, 1);
    assert.deepEqual(timer.sleeps, []);
  }
});

test('wait timeout stops polling and does not oversleep its deadline', async () => {
  const mock = actionsMock([{ status: 'in_progress' }]);
  const timer = clock();
  await assert.rejects(waitForRelease({
    github: mock.github, repo, runId: 12, ...timer, timeoutMs: 35, pollIntervalMs: 15,
  }), /시간이 초과/);
  assert.equal(mock.reads.length, 3);
  assert.deepEqual(timer.sleeps, [15, 15, 5]);
  assert.equal(timer.now(), 35);
});

test('invalid IDs or wait settings fail before API polling', async () => {
  const mock = actionsMock([{ status: 'completed', conclusion: 'success' }]);
  for (const invalid of [
    { runId: '' }, { runId: '1.5' }, { runId: 0 }, { runId: -1 },
    { runId: Number.MAX_SAFE_INTEGER + 1 }, { timeoutMs: 0 }, { pollIntervalMs: 0 },
  ]) {
    await assert.rejects(waitForRelease({ github: mock.github, repo, runId: 12, ...invalid }));
  }
  assert.equal(mock.reads.length, 0);
});

test('poll failures and malformed responses are surfaced instead of reporting success', async () => {
  const error = new Error('GitHub unavailable');
  const github = { rest: { actions: { getWorkflowRun: async () => { throw error; } } } };
  await assert.rejects(waitForRelease({ github, repo, runId: 12 }), (received) => received === error);
  const mock = actionsMock([{}]);
  await assert.rejects(waitForRelease({ github: mock.github, repo, runId: 12 }), /상태/);
});

test('cleanup leaves completed releases untouched', async () => {
  for (const conclusion of ['success', 'failure', 'cancelled']) {
    const mock = actionsMock([{ status: 'completed', conclusion }]);
    assert.equal(await cancelReleaseIfRunning({ github: mock.github, repo, runId: '12' }), false);
    assert.deepEqual(mock.reads, [{ ...repo, run_id: 12 }]);
    assert.deepEqual(mock.cancels, []);
  }
});

test('cleanup cancels only the selected unfinished release', async () => {
  for (const status of ['queued', 'in_progress', 'waiting']) {
    const mock = actionsMock([{ status }]);
    assert.equal(await cancelReleaseIfRunning({ github: mock.github, repo, runId: 12 }), true);
    assert.deepEqual(mock.reads, [{ ...repo, run_id: 12 }]);
    assert.deepEqual(mock.cancels, [{ ...repo, run_id: 12 }]);
  }
  const malformed = actionsMock([{}]);
  await assert.rejects(cancelReleaseIfRunning({ github: malformed.github, repo, runId: 12 }), /상태/);
  assert.deepEqual(malformed.cancels, []);
});
