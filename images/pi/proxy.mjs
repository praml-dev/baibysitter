// Pi provider extension; the stock Pi CLI loads this from the workspace profile.
import { constants, openSync, closeSync, fstatSync, readFileSync } from "node:fs";

const baseUrl = "http://b9r-proxy-llm:8317/v1";
const provider = "b9r-proxy";
const keyFile = "/etc/b9r/inference-key";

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

export default async function (pi) {
  if (process.getuid() === 0) fail("Start Pi as the provisioned non-root user with 'b9r shell'.");
  const key = readKey();
  const ids = await listModels(key);
  // The models endpoint only supplies IDs, not context or capability metadata.
  pi.registerProvider(provider, {
    name: "Baibysitter CLIProxyAPI",
    baseUrl,
    apiKey: key,
    api: "openai-completions",
    compat: { supportsStore: false, supportsDeveloperRole: false, supportsReasoningEffort: false,
      maxTokensField: "max_tokens" },
    models: ids.map((id, rank) => ({
      id, rank, name: id, input: ["text"], reasoning: false,
      contextWindow: 16384, maxTokens: 4096,
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
    })),
  });
}
