import { execFileSync } from 'node:child_process';
import { appendFileSync, readFileSync } from 'node:fs';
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

function publishedReleases(releases) {
  requireCondition(Array.isArray(releases), '릴리스 이력은 GitHub 릴리스 배열이어야 합니다.');
  requireCondition(
    releases.every((release) => release && typeof release === 'object' && !Array.isArray(release)),
    '릴리스 이력에 올바르지 않은 항목이 있습니다.',
  );
  return releases.filter((release) => !release.draft);
}

function stableVersions(releases) {
  return releases.filter((release) => !release.prerelease).flatMap((release) => {
    if (typeof release.tag_name !== 'string') return [];
    try {
      return [validateVersion(release.tag_name.replace(/^v/, ''))];
    } catch {
      return [];
    }
  });
}

function compareVersions(left, right) {
  const a = left.split('.').map(Number);
  const b = right.split('.').map(Number);
  return a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
}

function buildHistory(releases) {
  let maximum = 0;
  let incomplete = false;
  for (const release of releases) {
    const body = typeof release.body === 'string' ? release.body : '';
    const matches = [...body.matchAll(/^Android versionCode: ([^\r\n]*)\r?$/gm)];
    const numbers = matches.flatMap((match) => {
      try {
        return [Number(validateBuildNumber(match[1]))];
      } catch {
        return [];
      }
    });
    // 누락·오류·중복 메타데이터는 자동 증가를 막고, 확인 가능한 번호는 수동 입력에도 적용합니다.
    if (matches.length !== 1 || numbers.length !== 1) incomplete = true;
    for (const number of numbers) maximum = Math.max(maximum, number);
  }
  return { maximum, incomplete };
}

function parseFallbackVersion(value) {
  const parts = typeof value === 'string' ? value.trim().split('+') : [];
  requireCondition(parts.length === 2, 'pubspec.yaml의 version은 1.0.0+1 형식이어야 합니다.');
  return { version: validateVersion(parts[0]), build_number: validateBuildNumber(parts[1]) };
}

export function resolveReleaseInputs({ version, buildNumber }, releases, fallbackVersion) {
  const published = publishedReleases(releases);
  const versions = stableVersions(published).sort(compareVersions);
  const history = buildHistory(published);
  let resolvedVersion = version?.trim();
  let resolvedBuildNumber = buildNumber?.trim();
  let fallback;
  const getFallback = () => (fallback ??= parseFallbackVersion(fallbackVersion));

  if (!resolvedVersion) {
    if (versions.length) {
      const parts = versions.at(-1).split('.').map(Number);
      parts[2] += 1;
      resolvedVersion = parts.join('.');
    } else {
      resolvedVersion = getFallback().version;
    }
  }
  if (!resolvedBuildNumber) {
    requireCondition(
      !history.incomplete,
      '공개 릴리스의 Android versionCode가 누락되었거나 올바르지 않습니다. 기존 설치보다 큰 빌드 번호를 직접 입력하세요.',
    );
    resolvedBuildNumber = published.length ? String(history.maximum + 1) : getFallback().build_number;
  }
  resolvedVersion = validateVersion(resolvedVersion);
  resolvedBuildNumber = validateBuildNumber(resolvedBuildNumber);
  requireCondition(
    Number(resolvedBuildNumber) > history.maximum,
    '이전에 공개한 릴리스보다 큰 Android 빌드 번호를 입력하세요.',
  );
  return { version: resolvedVersion, build_number: resolvedBuildNumber };
}

function readReleaseHistory(path) {
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch {
    throw new Error('릴리스 이력 JSON 파일을 읽을 수 없습니다.');
  }
}

function readFallbackVersion(cwd) {
  let contents;
  try {
    contents = readFileSync(resolve(cwd, 'pubspec.yaml'), 'utf8');
  } catch {
    throw new Error('첫 배포의 기본 버전을 읽을 pubspec.yaml이 없습니다. 버전과 빌드 번호를 직접 입력하세요.');
  }
  const version = /^version:[ \t]*(['"]?)([^\s#'"]+)\1[ \t]*(?:#[^\r\n]*)?\r?$/m.exec(contents)?.[2];
  requireCondition(version, 'pubspec.yaml의 version을 확인할 수 없습니다.');
  return version;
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
  const releases = env.RELEASE_HISTORY_FILE?.trim()
    ? readReleaseHistory(resolve(cwd, env.RELEASE_HISTORY_FILE.trim()))
    : [];
  const published = publishedReleases(releases);
  const needsFallback = (!env.RELEASE_VERSION?.trim() && !stableVersions(published).length) ||
    (!env.RELEASE_BUILD_NUMBER?.trim() && !published.length);
  const { version, build_number: buildNumber } = resolveReleaseInputs(
    { version: env.RELEASE_VERSION, buildNumber: env.RELEASE_BUILD_NUMBER },
    releases,
    needsFallback ? readFallbackVersion(cwd) : undefined,
  );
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
