#!/usr/bin/env node
import { constants, chmodSync, closeSync, existsSync, fchmodSync, fstatSync, fsyncSync, mkdirSync, openSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const baseUrl = 'http://b9r-proxy-llm:8317/v1';
const providerId = 'b9r-proxy';
const key = process.env.B9R_LLM_API_KEY;
const profile = process.env.PI_CODING_AGENT_DIR;

function fail(message) {
  console.error(`b9r pi: ${message}`);
  process.exitCode = 1;
}

function readJson(path) {
  if (!existsSync(path)) return {};
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile() || stat.uid !== process.getuid() || stat.size > 1024 * 1024) {
      throw new Error('not a regular user-owned file');
    }
    const value = JSON.parse(readFileSync(fd, 'utf8'));
    if (!value || Array.isArray(value) || typeof value !== 'object') throw new Error('not a JSON object');
    return value;
  } finally {
    closeSync(fd);
  }
}

function writeJson(path, value) {
  const temp = `${path}.tmp-${process.pid}`;
  let fd;
  try {
    fd = openSync(temp, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 0o600);
    writeFileSync(fd, `${JSON.stringify(value, null, 2)}\n`, 'utf8');
    fchmodSync(fd, 0o600);
    fsyncSync(fd);
    closeSync(fd);
    fd = undefined;
    renameSync(temp, path);
    chmodSync(path, 0o600);
  } finally {
    if (fd !== undefined) closeSync(fd);
    try { unlinkSync(temp); } catch {}
  }
}

if (typeof key !== 'string' || !/^[A-Za-z0-9._~+/-]+={0,2}$/.test(key) || !profile || !profile.startsWith(`${process.env.HOME}/`)) {
  fail('workspace inference credentials or Pi profile are unavailable.');
} else {
  try {
    const response = await fetch(`${baseUrl}/models`, {
      headers: { Authorization: `Bearer ${key}` },
      redirect: 'error',
      signal: AbortSignal.timeout(5000),
    });
    if (!response.ok) throw new Error(`model catalog returned HTTP ${response.status}`);
    const payload = await response.json();
    const ids = [...new Set((Array.isArray(payload?.data) ? payload.data : [])
      .map(item => item?.id)
      .filter(id => typeof id === 'string' && /^[A-Za-z0-9][A-Za-z0-9_.:/@+\[\]-]*$/.test(id)))].sort();
    if (ids.length === 0) throw new Error('model catalog contains no usable IDs');

    mkdirSync(profile, { recursive: true, mode: 0o700 });
    const modelsPath = join(profile, 'models.json');
    const modelsConfig = readJson(modelsPath);
    if (modelsConfig.providers !== undefined &&
        (!modelsConfig.providers || Array.isArray(modelsConfig.providers) || typeof modelsConfig.providers !== 'object')) {
      throw new Error('Pi models.json has an invalid providers object');
    }
    modelsConfig.providers ??= {};
    modelsConfig.providers[providerId] = {
      baseUrl,
      api: 'openai-completions',
      apiKey: '$B9R_LLM_API_KEY',
      models: ids.map(id => ({
        id,
        name: id,
        input: ['text'],
        contextWindow: 16384,
        maxTokens: 4096,
      })),
    };
    writeJson(modelsPath, modelsConfig);

    const settingsPath = join(profile, 'settings.json');
    const settings = readJson(settingsPath);
    if (settings.defaultProvider === undefined) settings.defaultProvider = providerId;
    if (settings.defaultProvider === providerId &&
        (settings.defaultModel === undefined || !ids.includes(settings.defaultModel))) {
      settings.defaultModel = ids[0];
    }
    writeJson(settingsPath, settings);
    console.error(`b9r pi: proxy configured; selected ${ids[0]} (${ids.length} available model${ids.length === 1 ? '' : 's'}).`);
  } catch (error) {
    fail(`could not configure the proxy model catalog (${error?.message ?? 'unknown error'}).`);
  }
}
