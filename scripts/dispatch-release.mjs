import { validateBuildNumber, validateCommit, validateVersion } from './prepare-release.mjs';

function requireCondition(condition, message) {
  if (!condition) throw new Error(message);
}

function repository(repo) {
  requireCondition(
    repo && ['owner', 'repo'].every((key) =>
      typeof repo[key] === 'string' && /^[a-zA-Z0-9_.-]+$/.test(repo[key]) && !['.', '..'].includes(repo[key])),
    'GitHub 저장소 정보를 확인할 수 없습니다.',
  );
  return { owner: repo.owner, repo: repo.repo };
}

function runNumber(value) {
  const id = typeof value === 'string' && /^[1-9]\d*$/.test(value) ? Number(value) : value;
  requireCondition(Number.isSafeInteger(id) && id > 0, '배포 실행 ID가 올바르지 않습니다.');
  return id;
}

export async function dispatchRelease({ github, core, repo, version, buildNumber, sha }) {
  const target = repository(repo);
  const inputs = {
    version: validateVersion(version),
    build_number: validateBuildNumber(buildNumber),
    commit: validateCommit(sha),
  };
  // 요청이 서버에 도달한 뒤 응답만 유실될 수 있으므로 dispatch를 재시도하지 않습니다.
  const { data } = await github.request(
    'POST /repos/{owner}/{repo}/actions/workflows/release.yml/dispatches',
    {
      ...target,
      ref: 'main',
      inputs,
      headers: { 'X-GitHub-Api-Version': '2026-03-10' },
      request: { retries: 0 },
    },
  );
  requireCondition(
    Number.isSafeInteger(data?.workflow_run_id) && data.workflow_run_id > 0,
    '배포 실행 ID를 받지 못했습니다. Actions 목록에서 실행 여부를 확인하세요.',
  );
  const path = target.owner + '/' + target.repo + '/actions/runs/' + data.workflow_run_id;
  requireCondition(
    data.run_url === 'https://api.github.com/repos/' + path &&
      data.html_url === 'https://github.com/' + path,
    '배포 실행 링크를 확인하지 못했습니다. Actions 목록에서 실행 여부를 확인하세요.',
  );
  core.setOutput('run_id', data.workflow_run_id);
  await core.summary.addLink('실제 APK 배포 실행', data.html_url).write();
  return data;
}

async function getRun(github, repo, runId) {
  const { data } = await github.rest.actions.getWorkflowRun({ ...repo, run_id: runId });
  requireCondition(typeof data?.status === 'string', '실제 배포 실행 상태를 확인하지 못했습니다.');
  return data;
}

export async function waitForRelease({
  github,
  repo,
  runId,
  sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds)),
  now = Date.now,
  timeoutMs = 50 * 60 * 1000,
  pollIntervalMs = 15000,
}) {
  const target = repository(repo);
  const id = runNumber(runId);
  requireCondition(
    Number.isFinite(timeoutMs) && timeoutMs > 0 &&
      Number.isFinite(pollIntervalMs) && pollIntervalMs > 0,
    '배포 대기 시간 설정이 올바르지 않습니다.',
  );
  const deadline = now() + timeoutMs;
  while (now() < deadline) {
    const run = await getRun(github, target, id);
    if (run.status === 'completed') {
      if (run.conclusion === 'success') return run;
      throw new Error(run.conclusion === 'cancelled'
        ? '실제 APK 배포가 취소됐습니다.'
        : '실제 APK 배포가 성공하지 못했습니다. 연결된 실행 로그를 확인하세요.');
    }
    const remaining = deadline - now();
    if (remaining > 0) await sleep(Math.min(pollIntervalMs, remaining));
  }
  throw new Error('실제 APK 배포 완료를 기다리는 시간이 초과됐습니다.');
}

export async function cancelReleaseIfRunning({ github, repo, runId }) {
  const target = repository(repo);
  const id = runNumber(runId);
  const run = await getRun(github, target, id);
  if (run.status === 'completed') return false;
  await github.rest.actions.cancelWorkflowRun({ ...target, run_id: id });
  return true;
}
