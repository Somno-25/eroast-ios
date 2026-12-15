#!/usr/bin/env node
/**
 * 本地极速发布脚本（Windows + WSL2 omarchy-apple-dev）：
 * 1. 读取 project.yml 的 MARKETING_VERSION，并按 GitHub Releases 最新构建号 +1
 * 2. 在 WSL 中编译 Release-iphoneos 真机包并打包成 ERoast-v<VER>.<BUILD>-unsigned.ipa
 * 3. 通过 gh release create 创建 Release 并上传 IPA
 * 4. 运行 scripts/build-source.mjs 并直接推送 source.json 到 source 分支刷新自签源
 *
 * 用法：node scripts/release-local.mjs [--dry-run] [--notes "本次更新说明"]
 */
import { execFileSync, execSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoDir = path.resolve(__dirname, '..');
const repoSlug = 'Somno-25/eroast-ios';
const args = process.argv.slice(2);
const dryRun = args.includes('--dry-run');
const allowDirty = args.includes('--allow-dirty');
const notesIdx = args.indexOf('--notes');
const customNotes = notesIdx >= 0 ? args[notesIdx + 1] : '';

function run(cmd, opts = {}) {
  return execSync(cmd, { cwd: repoDir, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], ...opts }).trim();
}

// 0. 正式发版前校验工作区干净，防止未提交/未跟踪文件混入正式包
if (!dryRun && !allowDirty) {
  const dirty = run('git status --porcelain');
  if (dirty) {
    throw new Error(`工作区存在未提交改动，请先提交后再发版（或显式传 --allow-dirty）：\n${dirty}`);
  }
}

// 1. 读取标准 SemVer 版本号（MARKETING_VERSION）与构建号（CURRENT_PROJECT_VERSION）
const projectYml = fs.readFileSync(path.join(repoDir, 'project.yml'), 'utf8');
const verMatch = projectYml.match(/MARKETING_VERSION:\s*["']?([^"'\s]+)["']?/);
if (!verMatch) throw new Error('无法从 project.yml 读取 MARKETING_VERSION');
const version = verMatch[1];

const buildMatch = projectYml.match(/CURRENT_PROJECT_VERSION:\s*["']?(\d+)["']?/);
const buildNumber = buildMatch ? Number(buildMatch[1]) : 1;

// 2. 规范三段式 Tag（v<MAJOR>.<MINOR>.<PATCH>），防止重复发布同一版本
const tag = `v${version}`;
const ipaName = `ERoast-${tag}-unsigned.ipa`;
if (!dryRun) {
  try {
    run(`gh release view ${tag} -R ${repoSlug} --json tagName`);
    throw new Error(`Release ${tag} 已存在，请先在 project.yml 中递增 MARKETING_VERSION 与 CURRENT_PROJECT_VERSION`);
  } catch (e) {
    if (e.message.includes('已存在')) throw e;
  }
}
console.log(`=== 准备本地发布 ${tag} (build ${buildNumber}, ${ipaName}) ===`);

// 3. 在 WSL 中编译 Release-iphoneos 并打包 IPA
const wslRepoPath = '/mnt/' + repoDir[0].toLowerCase() + repoDir.slice(2).replace(/\\/g, '/');
const outDir = path.join(repoDir, 'dist');
fs.mkdirSync(outDir, { recursive: true });
const wslOutIpa = '/mnt/' + path.join(outDir, ipaName)[0].toLowerCase() + path.join(outDir, ipaName).slice(2).replace(/\\/g, '/');

const buildScript = `#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/swift-6.4.0-RELEASE-ubuntu24.04/usr/bin:$PATH"
export PKG_CONFIG_PATH=/usr/local/usr/lib/pkgconfig
KIT="$HOME/omarchy-apple-dev"
WORK="$HOME/eroast-src"
mkdir -p "$WORK"
# 同步前先清空旧源码目录，避免已删除或重命名的 Swift 文件残留编进正式包
rm -rf "$WORK/ERoast" "$WORK/ERoastWidget" "$WORK/ERoastTests" "$WORK/ERoastUITests" "$WORK/project.yml" "$WORK/ERoast.xcodeproj"
(cd "${wslRepoPath}" && tar --exclude=.git --exclude=build --exclude=build-sim --exclude=build-rel --exclude=dist --exclude=shots --exclude=.build -cf - .) | (cd "$WORK" && tar -xf -)
cd "$WORK"
"$KIT/xcodegen/bin/xcodegen" generate > /tmp/eroast-xcodegen.log 2>&1
START=$(date +%s)
"$KIT/linux-bin/xcodebuild" \\
  -project ERoast.xcodeproj \\
  -scheme ERoast \\
  -configuration Release \\
  -destination 'generic/platform=iOS' \\
  -derivedDataPath build-rel \\
  CODE_SIGNING_ALLOWED=NO \\
  MARKETING_VERSION="${version}" \\
  CURRENT_PROJECT_VERSION="${buildNumber}" \\
  build > /tmp/eroast-release.log 2>&1
APP="build-rel/Build/Products/Release-iphoneos/ERoast.app"
test -d "$APP"
rm -rf /tmp/eroast-ipa && mkdir -p /tmp/eroast-ipa/Payload
cp -R "$APP" /tmp/eroast-ipa/Payload/
find /tmp/eroast-ipa/Payload -name '_CodeSignature' -type d -exec rm -rf {} +
(cd /tmp/eroast-ipa && zip -qry "${wslOutIpa}" Payload)
echo "BUILD_AND_IPA_OK ($(( $(date +%s) - START ))s)"
ls -lh "${wslOutIpa}"
`;

const tmpScript = path.join(outDir, '_release_wsl.sh');
fs.writeFileSync(tmpScript, buildScript.replace(/\r\n/g, '\n'), 'utf8');
const wslTmpScript = '/mnt/' + tmpScript[0].toLowerCase() + tmpScript.slice(2).replace(/\\/g, '/');

console.log('→ 正在 WSL 本地编译 Release 真机包并打包 IPA…');
const wslOut = execFileSync('wsl', ['-d', 'Ubuntu', '--', 'bash', wslTmpScript], { encoding: 'utf8' });
console.log(wslOut.trim());
fs.unlinkSync(tmpScript);

const ipaPath = path.join(outDir, ipaName);
if (!fs.existsSync(ipaPath)) throw new Error(`未生成 IPA: ${ipaPath}`);

if (dryRun) {
  console.log('--dry-run 模式：跳过上传 Release 与更新自签源。IPA 位于:', ipaPath);
  process.exit(0);
}

// 4. 创建 GitHub Release 并上传 IPA
const body = [
  `**烘豆 ERoast 未签名 IPA**（本地 WSL Release 编译，用 Sideloadly / 自签源安装；iPhone / iPad Universal 通用包）。`,
  `- 版本：\`${version}\` · 构建号：\`${buildNumber}\``,
  `- 架构：arm64，iOS / iPadOS 17+`,
  customNotes ? `- 更新：${customNotes}` : '',
].filter(Boolean).join('\n');

console.log(`→ 正在上传 ${ipaName} 到 GitHub Release (${tag})…`);
execFileSync('gh', [
  'release', 'create', tag, ipaPath,
  '-R', repoSlug,
  '--title', `烘豆 ${tag}`,
  '--notes', body,
], { cwd: repoDir, stdio: 'inherit' });

// 5. 生成并推送 source.json 到 source 分支（暂存于 dist/ 下避免污染仓库根目录）
console.log('→ 正在刷新 source 分支自签源 (source.json)…');
const token = run('gh auth token');
const sourceJsonPath = path.join(outDir, 'source.json');
execFileSync('node', ['scripts/build-source.mjs'], {
  cwd: repoDir,
  env: { ...process.env, GH_TOKEN: token, GITHUB_REPOSITORY: repoSlug, SOURCE_OUT: sourceJsonPath },
  stdio: 'inherit',
});

const contentB64 = fs.readFileSync(sourceJsonPath).toString('base64');
let sha = '';
try {
  sha = run(`gh api "repos/${repoSlug}/contents/source.json?ref=source" --jq .sha`);
} catch {}

const payloadPath = path.join(outDir, '_put_source.json');
const putBody = { message: `更新 source.json (${tag})`, content: contentB64, branch: 'source' };
if (sha) putBody.sha = sha;
fs.writeFileSync(payloadPath, JSON.stringify(putBody), 'utf8');
execFileSync('gh', [
  'api', '--method', 'PUT', `repos/${repoSlug}/contents/source.json`,
  '--input', payloadPath, '--silent',
], { cwd: repoDir, stdio: 'inherit' });
fs.unlinkSync(payloadPath);

console.log(`✓ 本地极速发布完成：${tag}（Release 与 source 分支已同步）`);
