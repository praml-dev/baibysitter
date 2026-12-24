#!/usr/bin/env node
import { constants, openSync, closeSync, fstatSync, readFileSync } from "node:fs";
import { userInfo } from "node:os";
import { join } from "node:path";

const baseUrl = "http://b9r-proxy-llm:8317/v1";
const provider = "b9r-proxy";
const keyFile = "/etc/b9r/inference-key";
const args = process.argv.slice(2);
const helpOnly = args.length === 1 && ["--version", "-v", "--help", "-h"].includes(args[0]);

function fail(message) {
  console.error(`b9r pi: ${message}`);
  process.exit(1);
}

function readKey() {
  let fd;
  try {
    fd = openSync(keyFile, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const stat = fstatSync(fd);
    if (!stat.isFile() || (stat.mode & 0o777) !== 0o600 || stat.uid !== process.getuid() ||
        stat.size === 0 || stat.size > 4096) throw new Error();
    const key = readFileSync(fd, "utf8").replace(/\n$/, "");
    if (!/^[A-Za-z0-9._~+\/-]+={0,2}$/.test(key)) throw new Error();
    return key;
  } catch {
    fail(`No usable workspace key at ${keyFile}. Run 'b9r llm-proxy setup' on the local Docker host, then retry from 'b9r shell' as the provisioned user.`);
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

async function listModels(key) {
  let response;
  try {
    response = await fetch(`${baseUrl}/models`, {
      headers: { Authorization: `Bearer ${key}` },
      redirect: "error",
      signal: AbortSignal.timeout(5000),
    });
  } catch {
    fail("Cannot reach b9r-proxy-llm:8317. Check 'b9r llm-proxy status' on the local Docker host and run 'b9r llm-proxy setup' if needed.");
  }
  if (response.status === 401 || response.status === 403) {
    fail("CLIProxyAPI rejected the workspace key. Run 'b9r llm-proxy setup' on the local Docker host to reconcile it.");
  }
  if (!response.ok) {
    fail(`CLIProxyAPI /v1/models returned HTTP ${response.status}. Check 'b9r llm-proxy status' and the proxy configuration on the host.`);
  }
  const payload = await response.json().catch(() => undefined);
  const ids = Array.isArray(payload?.data) ? payload.data.map(model => model?.id) : [];
  const models = [...new Set(ids.filter(id => typeof id === "string" &&
    /^[A-Za-z0-9][A-Za-z0-9_.:/@+\[\]-]*$/.test(id)))].sort();
  if (models.length === 0) {
    fail("CLIProxyAPI advertised no usable model IDs. Check that the host proxy has an enabled chat model and valid provider configuration; then restart Pi.");
  }
  return models;
}

// Keep workspace sessions/settings separate. Never populate ~/.pi/agent or
// copy credentials to a config file, child environment, or command line.
if (!helpOnly && process.getuid() === 0) fail("Start Pi as the provisioned non-root user with 'b9r shell'.");
process.env.PI_CODING_AGENT_DIR = join(userInfo().homedir, ".b9r", "pi");
const extensionFactories = [];
const defaults = [];
if (!helpOnly) {
  const key = readKey();
  const ids = await listModels(key);
  defaults.push("--provider", provider, "--model", ids[0], "--skill", "/opt/b9r-pi/skills");
  for (const name of ["subagent", "webfetch", "websearch"]) {
    defaults.push("--extension", `/opt/b9r-pi/upstream/npm/node_modules/@pi-plugins/${name}/dist/index.mjs`);
  }
  // The models endpoint only supplies IDs, not context or capability metadata.
  extensionFactories.push(pi => pi.registerProvider(provider, {
    name: "Baibysitter CLIProxyAPI",
    baseUrl,
    apiKey: key,
    api: "openai-completions",
    compat: { supportsStore: false, supportsDeveloperRole: false, supportsReasoningEffort: false,
      maxTokensField: "max_tokens" },
    models: ids.map(id => ({
      id, name: id, input: ["text"], reasoning: false,
      contextWindow: 16384, maxTokens: 4096,
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
    })),
  }));
}

// Use Pi's CLI in the same process so neither the key nor the provider needs
// to cross a process boundary. Subagent can re-enter this launcher normally.
const { setupCli } = await import("./node_modules/@earendil-works/pi-coding-agent/dist/cli/setup.js");
const { main } = await import("@earendil-works/pi-coding-agent");
setupCli();
await main([...defaults, ...args], { extensionFactories });
