#!/usr/bin/env node
// Generates this repository's self-sign feed (source.json) from its own Releases.
// The build workflow writes the result to the `source` branch, the same way
// brew-guide does, so a new release shows up in signing apps immediately.
//   GH_TOKEN           token used by `gh`
//   DRY_RUN=1          print what would be written, write nothing
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';

const dryRun = process.env.DRY_RUN === '1';
const repo = process.env.GITHUB_REPOSITORY || 'Somno-25/eroast-ios';
const outputPath = process.env.SOURCE_OUT || 'source.json';
const keep = 6;

const description = '通过低功耗蓝牙读取 E-Meter 烘豆机的温度、计时、火力和风力，实时画成曲线，自动记录每一锅并可标记脱水、一爆、二爆与出豆，导出 Artisan .alog；支持导入 Artisan 曲线跟随、目标 RoR 接管与直控火风。';

function gh(args) {
  return execFileSync('gh', args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] });
}

function parseVersion(release) {
  const match = (release.tag_name || '').match(/(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?$/);
  if (!match) {
    return { version: release.tag_name || release.name || '0.0.0', build: '1', tuple: [0, 0, 0, 0] };
  }
  const bodyBuild = (release.body || '').match(/构建号[：:]\s*`?(\d+)`?/);
  const build = match[4] || (bodyBuild ? bodyBuild[1] : '1');
  return {
    version: `${match[1]}.${match[2]}.${match[3]}`,
    build,
    tuple: [Number(match[1]), Number(match[2]), Number(match[3]), Number(build) || 0],
  };
}

function compareTuplesDesc(a, b) {
  for (let i = 0; i < 4; i++) {
    if (a[i] !== b[i]) return b[i] - a[i];
  }
  return 0;
}

function extractChangelog(release) {
  const lines = (release.body || '')
    .split('\n')
    .map((line) => line.trim().replace(/\*/g, ''))
    .filter(Boolean);
  const updateLine = lines.find((line) => /^[-•]?\s*更新[：:]/.test(line));
  if (updateLine) return updateLine.replace(/^[-•]?\s*/, '');
  const meaningful = lines.find((line) => !line.startsWith('烘豆 ERoast') && !/^[-•]?\s*(版本|架构|编译 SDK)[：:]/.test(line));
  return meaningful || lines[0] || release.name || release.tag_name;
}

const releases = JSON.parse(gh(['api', `repos/${repo}/releases?per_page=30`]))
  .filter((release) => !release.draft && !release.prerelease && (release.assets || []).some((asset) => asset.name.toLowerCase().endsWith('.ipa')))
  .map((release) => ({ release, parsed: parseVersion(release) }))
  .sort((a, b) => compareTuplesDesc(a.parsed.tuple, b.parsed.tuple));

const versions = releases.slice(0, keep).map(({ release, parsed }) => {
  const asset = release.assets.find((item) => item.name.toLowerCase().endsWith('.ipa'));
  return {
    version: parsed.version,
    buildVersion: parsed.build,
    date: release.published_at,
    minOSVersion: '17.0',
    localizedDescription: extractChangelog(release),
    downloadURL: asset.browser_download_url,
    size: asset.size,
  };
});

const base = `https://raw.githubusercontent.com/${repo}/source/`;
const source = {
  name: '烘豆 自签源',
  identifier: 'com.somno25.eroast.source',
  sourceURL: `${base}source.json`,
  iconURL: `${base}icon.png`,
  apps: versions.length === 0 ? [] : [{
    name: '烘豆',
    bundleIdentifier: 'com.somno25.eroast',
    developerName: 'Somno',
    subtitle: 'E-Meter 烘豆机伴侣',
    localizedDescription: description,
    iconURL: `${base}icon.png`,
    tintColor: '8C5A2B',
    version: versions[0].version,
    versionDate: versions[0].date,
    versionDescription: versions[0].localizedDescription,
    downloadURL: versions[0].downloadURL,
    size: versions[0].size,
    versions,
  }],
  news: [],
};

const json = `${JSON.stringify(source, null, 2)}\n`;
if (dryRun) {
  process.stdout.write(json);
} else {
  fs.writeFileSync(outputPath, json);
  console.log(`${outputPath} · ${versions.length} 个版本，最新 ${versions[0]?.version ?? '（无）'}`);
}
