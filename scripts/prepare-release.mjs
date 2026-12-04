import { execFileSync } from 'node:child_process';
import { appendFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

function requireCondition(condition, message) {
  if (!condition) throw new Error(message);
}

export function validateVersion(value) {
  const version = value?.trim() ?? '';
  requireCondition(
    /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version) &&
      version.split('.').every((part) => Number.isSafeInteger(Number(part))),
    '배포 버전은 1.0.0처럼 정식 x.y.z 형식이어야 합니다.',
  );
  return version;
}

export function validateBuildNumber(value) {
  const buildNumber = value?.trim() ?? '';
  requireCondition(
    /^[1-9]\d*$/.test(buildNumber) && Number(buildNumber) <= 2100000000,
    'Android 빌드 번호는 1부터 2100000000까지의 정수여야 합니다.',
  );
  return buildNumber;
}

export function validateCommit(value) {
  const sha = value?.trim().toLowerCase() ?? '';
  requireCondition(/^[a-f0-9]{40}$/.test(sha), '배포 대상은 40자리 커밋 SHA여야 합니다.');
  return sha;
}

function git(cwd, ...args) {
  try {
    return execFileSync('git', args, {
      cwd,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    }).trim();
  } catch {
    throw new Error('Git 저장소에서 배포 대상 정보를 확인하지 못했습니다.');
  }
}

export function resolveRelease(env = process.env, cwd = process.cwd()) {
  requireCondition(env.GITHUB_EVENT_NAME === 'workflow_dispatch', '수동 배포에서만 실행할 수 있습니다.');
  requireCondition(env.GITHUB_REF === 'refs/heads/main', 'main의 workflow에서 실행하세요.');
  const version = validateVersion(env.RELEASE_VERSION);
  const buildNumber = validateBuildNumber(env.RELEASE_BUILD_NUMBER);
  const workflowSha = validateCommit(env.GITHUB_SHA);
  const sha = validateCommit(env.RELEASE_COMMIT?.trim() || workflowSha);
  requireCondition(git(cwd, 'rev-parse', 'HEAD') === workflowSha, 'checkout이 실행 시점 main 커밋과 다릅니다.');
  requireCondition(git(cwd, 'cat-file', '-t', sha) === 'commit', '배포 대상 SHA가 커밋이 아닙니다.');
  requireCondition(
    git(cwd, 'merge-base', sha, workflowSha) === sha,
    '배포 대상 커밋은 실행 시점 main 이력에 있어야 합니다.',
  );
  const tag = 'v' + version;
  // 태그가 이미 있으면 같은 소스만 허용하며 기존 태그를 변경하지 않습니다.
  if (git(cwd, 'tag', '--list', tag)) {
    requireCondition(
      git(cwd, 'rev-parse', 'refs/tags/' + tag + '^{commit}') === sha,
      tag + ' 태그가 다른 커밋을 가리킵니다.',
    );
  }
  return { version, build_number: buildNumber, tag, sha };
}

export function writeOutputs(release, outputPath) {
  if (outputPath) {
    appendFileSync(
      outputPath,
      Object.entries(release).map(([key, value]) => key + '=' + value).join('\n') + '\n',
      'utf8',
    );
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    const release = resolveRelease();
    writeOutputs(release, process.env.GITHUB_OUTPUT);
    console.log('배포 대상: ' + release.tag + ' (' + release.build_number + ') → ' + release.sha);
  } catch (error) {
    console.error('release: ' + error.message);
    process.exitCode = 1;
  }
}
