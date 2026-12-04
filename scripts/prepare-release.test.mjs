import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import test from 'node:test';
import {
  resolveRelease,
  resolveReleaseInputs,
  validateBuildNumber,
  validateCommit,
  validateVersion,
  writeOutputs,
} from './prepare-release.mjs';

const helper = fileURLToPath(new URL('./prepare-release.mjs', import.meta.url));

function fixture(t) {
  const parent = resolve(tmpdir());
  const cwd = mkdtempSync(join(parent, 'expiryclock-release-test-'));
  t.after(() => {
    assert.equal(dirname(cwd), parent);
    assert.ok(basename(cwd).startsWith('expiryclock-release-test-'));
    rmSync(cwd, { recursive: true, force: true });
  });
  const git = (...args) => execFileSync('git', args, {
    cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
  }).trim();
  git('init', '--initial-branch=main');
  git('config', 'user.name', 'Release Test');
  git('config', 'user.email', 'release-test@example.invalid');
  git('config', 'commit.gpgsign', 'false');
  git('config', 'tag.gpgsign', 'false');
  const commit = (contents) => {
    writeFileSync(join(cwd, 'app.txt'), contents, 'utf8');
    git('add', 'app.txt');
    git('commit', '-m', contents);
    return git('rev-parse', 'HEAD');
  };
  const first = commit('initial');
  const latest = commit('latest');
  const env = {
    GITHUB_EVENT_NAME: 'workflow_dispatch',
    GITHUB_REF: 'refs/heads/main',
    GITHUB_SHA: latest,
    RELEASE_VERSION: '1.2.3',
    RELEASE_BUILD_NUMBER: '123',
  };
  return { cwd, git, commit, first, latest, env };
}

test('release version permits stable x.y.z and rejects malformed or injected values', () => {
  for (const value of ['0.0.0', '1.2.3', '12.34.56']) assert.equal(validateVersion(value), value);
  assert.equal(validateVersion(' 1.2.3 '), '1.2.3');
  for (const value of [undefined, '', 'v1.2.3', '01.2.3', '1.02.3', '1.2.03', '1.2',
    '1.2.3-beta', '1.2.3+1', '-1.2.3', '1.2.3\nsha=evil', '1.2.3;echo bad',
    '1.2.3$(echo bad)', '999999999999999999.0.0']) {
    assert.throws(() => validateVersion(value));
  }
});

test('Android build number enforces integer syntax and platform bounds', () => {
  for (const value of ['1', '100', '2100000000']) assert.equal(validateBuildNumber(value), value);
  for (const value of [undefined, '', '0', '-1', '01', '1.0', '1e2', '+1', '2100000001',
    '999999999999999999999', '1\ntag=evil']) {
    assert.throws(() => validateBuildNumber(value));
  }
});

test('commit input requires a complete hexadecimal SHA', () => {
  assert.equal(validateCommit('A'.repeat(40)), 'a'.repeat(40));
  for (const value of [undefined, '', 'main', 'a'.repeat(39), 'a'.repeat(41),
    'g'.repeat(40), 'a'.repeat(40) + '\ntag=evil']) {
    assert.throws(() => validateCommit(value));
  }
});

test('blank SHA fixes the dispatch snapshot; explicit ancestor resolves without changing Git', (t) => {
  const f = fixture(t);
  const refs = f.git('show-ref');
  const expected = { version: '1.2.3', build_number: '123', tag: 'v1.2.3', sha: f.latest };
  assert.deepEqual(resolveRelease(f.env, f.cwd), expected);
  assert.deepEqual(resolveRelease({ ...f.env, RELEASE_COMMIT: ' ' }, f.cwd), expected);
  assert.equal(resolveRelease({ ...f.env, RELEASE_COMMIT: f.first }, f.cwd).sha, f.first);
  assert.equal(f.git('show-ref'), refs);
  assert.equal(f.git('status', '--porcelain'), '');
  const output = join(f.cwd, 'outputs');
  writeOutputs(expected, output);
  assert.equal(readFileSync(output, 'utf8'),
    'version=1.2.3\nbuild_number=123\ntag=v1.2.3\nsha=' + f.latest + '\n');
});

test('release refuses other events, branches, wrong checkout, unknown SHA and divergent commits', (t) => {
  const f = fixture(t);
  assert.throws(() => resolveRelease({ ...f.env, GITHUB_EVENT_NAME: 'push' }, f.cwd), /수동 배포/);
  assert.throws(() => resolveRelease({ ...f.env, GITHUB_REF: 'refs/heads/feature' }, f.cwd), /main/);
  assert.throws(() => resolveRelease({ ...f.env, GITHUB_SHA: f.first }, f.cwd), /checkout/);
  assert.throws(() => resolveRelease({ ...f.env, RELEASE_COMMIT: '0'.repeat(40) }, f.cwd));
  f.git('checkout', '-b', 'side', f.first);
  const side = f.commit('divergent');
  f.git('checkout', 'main');
  assert.throws(() => resolveRelease({ ...f.env, RELEASE_COMMIT: side }, f.cwd), /main 이력/);
  const blob = f.git('rev-parse', 'HEAD:app.txt');
  assert.throws(() => resolveRelease({ ...f.env, RELEASE_COMMIT: blob }, f.cwd), /커밋이 아닙니다/);
});

test('lightweight and annotated existing tags must resolve to the selected source', (t) => {
  const f = fixture(t);
  f.git('tag', 'v1.2.3', f.latest);
  assert.equal(resolveRelease(f.env, f.cwd).sha, f.latest);
  assert.throws(() => resolveRelease({ ...f.env, RELEASE_COMMIT: f.first }, f.cwd), /다른 커밋/);
  f.git('tag', '-a', 'v1.2.4', '-m', 'annotated', f.first);
  const env = { ...f.env, RELEASE_VERSION: '1.2.4', RELEASE_COMMIT: f.first };
  assert.equal(resolveRelease(env, f.cwd).sha, f.first);
  assert.throws(() => resolveRelease({ ...env, RELEASE_COMMIT: f.latest }, f.cwd), /다른 커밋/);
});

test('CLI writes validated GitHub outputs and fails without outputs on invalid input', (t) => {
  const f = fixture(t);
  const output = join(f.cwd, 'github-output');
  const env = { ...process.env, ...f.env, RELEASE_COMMIT: '', GITHUB_OUTPUT: output };
  const stdout = execFileSync(process.execPath, [helper], {
    cwd: f.cwd, env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
  });
  assert.match(stdout, /v1\.2\.3 \(123\)/);
  assert.ok(readFileSync(output, 'utf8').includes('sha=' + f.latest + '\n'));
  writeFileSync(output, '', 'utf8');
  assert.throws(() => execFileSync(process.execPath, [helper], {
    cwd: f.cwd, env: { ...env, RELEASE_VERSION: '1.2.3\nsha=evil' },
    encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
  }), (error) => error.status === 1 && /release:/.test(error.stderr));
  assert.equal(readFileSync(output, 'utf8'), '');
});


function release(tag, buildNumber, extra = {}) {
  return {
    tag_name: tag,
    draft: false,
    prerelease: false,
    body: 'Source commit: example\nAndroid versionCode: ' + buildNumber + '\n',
    ...extra,
  };
}

test('automatic versions increment the highest numeric stable version, independent of release order', () => {
  assert.deepEqual(resolveReleaseInputs({}, [
    release('v1.0.9', 12), release('1.0.2', 4), release('v1.0.8', 9),
  ]), { version: '1.0.10', build_number: '13' });
  assert.deepEqual(resolveReleaseInputs({}, [
    release('v9.99.99', 100), release('10.0.0', 99), release('v2.30.100', 1),
  ]), { version: '10.0.1', build_number: '101' });
});

test('drafts are excluded; prereleases affect Android numbering but not stable version selection', () => {
  const releases = [
    release('v1.0.9', 7),
    release('v99.0.0', 1000, { draft: true, body: null }),
    release('v50.0.0', 8, { prerelease: true }),
    release('nightly', 9, { prerelease: true }),
  ];
  assert.deepEqual(resolveReleaseInputs({}, releases), { version: '1.0.10', build_number: '10' });
  assert.deepEqual(resolveReleaseInputs({}, [release('v3.0.0', 4, { prerelease: true })], '1.2.0+2'),
    { version: '1.2.0', build_number: '5' });
});

test('manual inputs are normalized and can independently override automatic values', () => {
  const releases = [release('v1.0.9', 10)];
  assert.deepEqual(resolveReleaseInputs({ version: ' 2.0.0 ' }, releases),
    { version: '2.0.0', build_number: '11' });
  assert.deepEqual(resolveReleaseInputs({ buildNumber: ' 20 ' }, releases),
    { version: '1.0.10', build_number: '20' });
  assert.deepEqual(resolveReleaseInputs({ version: ' 3.0.0 ', buildNumber: ' 30 ' }, releases, 'invalid'),
    { version: '3.0.0', build_number: '30' });
  assert.throws(() => resolveReleaseInputs({ version: 'v2.0.0' }, releases));
  assert.throws(() => resolveReleaseInputs({ buildNumber: '10' }, releases), /큰 Android/);
  assert.throws(() => resolveReleaseInputs({ buildNumber: '9' }, releases), /큰 Android/);
});

test('the first release uses pubspec version and build number without incrementing', () => {
  assert.deepEqual(resolveReleaseInputs({}, [], '1.2.3+4'), { version: '1.2.3', build_number: '4' });
  assert.deepEqual(resolveReleaseInputs({ version: '2.0.0' }, [], '1.2.3+4'),
    { version: '2.0.0', build_number: '4' });
  assert.deepEqual(resolveReleaseInputs({ buildNumber: '5' }, [], '1.2.3+4'),
    { version: '1.2.3', build_number: '5' });
  assert.deepEqual(resolveReleaseInputs({}, [release('v99.0.0', 100, { draft: true })], '1.2.3+4'),
    { version: '1.2.3', build_number: '4' });
  for (const fallback of [undefined, '1.0.0', 'v1.0.0+1', '1.0.0+0', '1.0.0+1+2']) {
    assert.throws(() => resolveReleaseInputs({}, [], fallback));
  }
});

test('missing or invalid published build metadata requires manual numbering and preserves known bounds', () => {
  for (const body of [null, '', 'Android versionCode: invalid\n', 'Android versionCode: 0\n',
    'Android versionCode: 2100000001\n', 'Android versionCode: 11\nAndroid versionCode: 12\n']) {
    const releases = [release('v1.0.0', 10), release('v1.0.1', 11, { body })];
    assert.throws(() => resolveReleaseInputs({}, releases), /빌드 번호를 직접 입력/);
    assert.deepEqual(resolveReleaseInputs({ buildNumber: '20' }, releases),
      { version: '1.0.2', build_number: '20' });
    assert.throws(() => resolveReleaseInputs({ buildNumber: '10' }, releases), /큰 Android/);
  }
  const duplicates = [release('v1.0.0', 1, { body: 'Android versionCode: 11\nAndroid versionCode: 12\n' })];
  assert.throws(() => resolveReleaseInputs({ buildNumber: '12' }, duplicates), /큰 Android/);
  assert.deepEqual(resolveReleaseInputs({}, [release('v1.0.0', 1, { body: 'Android versionCode: 10\r\n' })]),
    { version: '1.0.1', build_number: '11' });
});

test('automatic increments respect version and Android integer limits', () => {
  assert.deepEqual(resolveReleaseInputs({}, [release('v1.0.0', 2099999999)]),
    { version: '1.0.1', build_number: '2100000000' });
  assert.throws(() => resolveReleaseInputs({}, [release('v1.0.0', 2100000000)]), /2100000000/);
  assert.throws(() => resolveReleaseInputs({}, [release('v1.0.9007199254740991', 1)]), /x.y.z/);
  assert.throws(() => resolveReleaseInputs({}, {}), /릴리스 배열/);
  assert.throws(() => resolveReleaseInputs({}, [null]), /올바르지 않은 항목/);
});

test('CLI uses JSON release history without requiring pubspec and rejects unreadable history', (t) => {
  const f = fixture(t);
  const history = join(f.cwd, 'releases.json');
  writeFileSync(history, JSON.stringify([release('v1.0.9', 12)]), 'utf8');
  const output = join(f.cwd, 'github-output');
  const env = {
    ...process.env, ...f.env, RELEASE_VERSION: '', RELEASE_BUILD_NUMBER: '', RELEASE_COMMIT: '',
    RELEASE_HISTORY_FILE: history, GITHUB_OUTPUT: output,
  };
  const stdout = execFileSync(process.execPath, [helper], {
    cwd: f.cwd, env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
  });
  assert.match(stdout, /v1\.0\.10 \(13\)/);
  assert.equal(readFileSync(output, 'utf8'),
    'version=1.0.10\nbuild_number=13\ntag=v1.0.10\nsha=' + f.latest + '\n');
  assert.equal(resolveRelease({ ...env, RELEASE_VERSION: '2.0.0', RELEASE_BUILD_NUMBER: '14' }, f.cwd).version, '2.0.0');
  assert.throws(() => resolveRelease({ ...env, RELEASE_HISTORY_FILE: 'missing.json' }, f.cwd), /이력 JSON/);
  writeFileSync(history, '{broken', 'utf8');
  assert.throws(() => resolveRelease(env, f.cwd), /이력 JSON/);
});

test('automatic first-release inputs read a quoted pubspec version only when needed', (t) => {
  const f = fixture(t);
  const env = { ...f.env, RELEASE_VERSION: '', RELEASE_BUILD_NUMBER: '' };
  assert.throws(() => resolveRelease(env, f.cwd), /pubspec.yaml/);
  writeFileSync(join(f.cwd, 'pubspec.yaml'), 'name: fixture\r\nversion: "1.2.3+4" # first release\r\n', 'utf8');
  assert.deepEqual(resolveRelease(env, f.cwd),
    { version: '1.2.3', build_number: '4', tag: 'v1.2.3', sha: f.latest });
  writeFileSync(join(f.cwd, 'pubspec.yaml'), 'version: invalid\n', 'utf8');
  assert.throws(() => resolveRelease(env, f.cwd), /pubspec.yaml/);
  assert.equal(resolveRelease(f.env, f.cwd).build_number, '123');
});
