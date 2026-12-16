// Reverse proxies new-api's models endpoints and enriches /v1/models entries
// with model metadata fetched periodically from models.dev.

import http from "node:http";
import zlib from "node:zlib";

const LISTEN_HOST = "::";
const LISTEN_PORT = 3002;
const UPSTREAM_HOST = "127.0.0.1";
const UPSTREAM_PORT = 3000;
const MODELS_DEV_URL = "https://models.dev/api.json";
const REFRESH_INTERVAL_MS = 6 * 60 * 60 * 1000;
const RETRY_INTERVAL_MS = 5 * 1000;
const MAX_RETRIES = 2;
const FETCH_TIMEOUT_MS = 30 * 1000;
const MATCH_THRESHOLD = 0.6;

let modelIndex = null;
let refreshTimer = null;
const matchCache = new Map();

function scoreEntry(entry, canonical, canonicalProvider, canonicalKey) {
  let score = 0;
  if (`${entry.providerId}/${entry.key}` === canonical) score += 4;
  if (entry.providerId === canonicalProvider) score += 2;
  if (entry.key === canonicalKey) score += 1;
  return score;
}

function modelTimestamp(model) {
  const value = Date.parse(String(model.last_updated ?? model.release_date ?? ""));
  return Number.isNaN(value) ? 0 : value;
}

function compareCandidates(a, b) {
  if (a.score !== b.score) return a.score - b.score;
  if (a.updated !== b.updated) return a.updated - b.updated;
  return b.entryId.localeCompare(a.entryId);
}

function similarity(a, b) {
  if (a === b) return 1;
  const maxLen = Math.max(a.length, b.length);
  if (maxLen === 0) return 1;
  const minLen = Math.min(a.length, b.length);
  if (minLen / maxLen < MATCH_THRESHOLD) return 0;

  let previous = new Array(b.length + 1);
  let current = new Array(b.length + 1);
  for (let j = 0; j <= b.length; j++) previous[j] = j;

  for (let i = 1; i <= a.length; i++) {
    current[0] = i;
    const ca = a.charCodeAt(i - 1);
    for (let j = 1; j <= b.length; j++) {
      const cost = ca === b.charCodeAt(j - 1) ? 0 : 1;
      current[j] = Math.min(
        previous[j] + 1,
        current[j - 1] + 1,
        previous[j - 1] + cost,
      );
    }
    [previous, current] = [current, previous];
  }
  return 1 - previous[b.length] / maxLen;
}

function buildIndex(raw) {
  const groups = new Map();
  for (const [providerId, provider] of Object.entries(raw)) {
    const models = provider?.models;
    if (!models || typeof models !== "object") continue;
    for (const [key, model] of Object.entries(models)) {
      if (!model || typeof model !== "object") continue;
      const canonical =
        typeof model.canonical_model_id === "string" && model.canonical_model_id !== ""
          ? model.canonical_model_id
          : `${providerId}/${key}`;
      let group = groups.get(canonical);
      if (!group) {
        group = { canonical, entries: [] };
        groups.set(canonical, group);
      }
      group.entries.push({ providerId, key, model });
    }
  }

  const indexed = [];
  for (const group of groups.values()) {
    const slash = group.canonical.indexOf("/");
    const canonicalProvider = slash === -1 ? "" : group.canonical.slice(0, slash);
    const canonicalKey = slash === -1 ? group.canonical : group.canonical.slice(slash + 1);

    const ranked = group.entries
      .map((entry) => ({
        ...entry,
        score: scoreEntry(entry, group.canonical, canonicalProvider, canonicalKey),
        updated: modelTimestamp(entry.model),
        entryId: `${entry.providerId}/${entry.key}`,
      }))
      .sort((a, b) => compareCandidates(b, a));
    const primary = ranked[0];
    if (!primary) continue;

    const candidates = new Set();
    for (const value of [
      group.canonical,
      primary.entryId,
      primary.key,
      primary.model.id,
      primary.model.name,
    ]) {
      if (typeof value === "string" && value.trim() !== "") {
        candidates.add(value.trim().toLowerCase());
      }
    }

    indexed.push({
      model: primary.model,
      candidates: [...candidates],
      score: primary.score,
      updated: primary.updated,
      entryId: primary.entryId,
    });
  }

  indexed.sort((a, b) => compareCandidates(b, a));
  const exact = new Map();
  for (const group of indexed) {
    for (const candidate of group.candidates) {
      if (!exact.has(candidate)) exact.set(candidate, group.model);
    }
  }

  return { groups: indexed, exact, modelCount: indexed.length };
}

function findModel(id) {
  if (!modelIndex || typeof id !== "string" || id === "") return null;
  if (matchCache.has(id)) return matchCache.get(id);

  const query = id.trim().toLowerCase();
  let matched = modelIndex.exact.get(query) ?? null;
  if (!matched) {
    let bestScore = MATCH_THRESHOLD;
    for (const group of modelIndex.groups) {
      let groupScore = 0;
      for (const candidate of group.candidates) {
        const score = similarity(query, candidate);
        if (score > groupScore) groupScore = score;
      }
      if (groupScore > bestScore) {
        bestScore = groupScore;
        matched = group.model;
      }
    }
  }

  matchCache.set(id, matched);
  return matched;
}

function openAICompatibleFields(metadata) {
  const fields = {};

  const inputModalities = metadata.modalities?.input;
  if (Array.isArray(inputModalities) && inputModalities.length > 0) {
    fields.input_modalities = [...inputModalities];
  }

  const contextLength = metadata.limit?.context;
  if (typeof contextLength === "number" && contextLength > 0) {
    fields.context_length = contextLength;
  }

  const maxOutputTokens = metadata.limit?.output;
  if (typeof maxOutputTokens === "number" && maxOutputTokens > 0) {
    fields.max_output_tokens = maxOutputTokens;
  }

  if (Array.isArray(metadata.reasoning_options)) {
    const levels = [];
    for (const option of metadata.reasoning_options) {
      if (!option || typeof option !== "object" || !Array.isArray(option.values)) continue;
      for (const value of option.values) {
        if (typeof value === "string" && !levels.includes(value)) levels.push(value);
      }
    }
    if (levels.length > 0) {
      fields.supported_reasoning_levels = levels;
    }
  }

  return fields;
}

function enrichResponse(body) {
  let changed = false;
  const data = body.data.map((item) => {
    if (!item || typeof item !== "object" || typeof item.id !== "string") return item;
    const metadata = findModel(item.id);
    if (!metadata) return item;
    // Keep fields reported by new-api authoritative and emit only the
    // OpenAI/omp-compatible aliases, not the raw models.dev schema.
    changed = true;
    const merged = {
      ...openAICompatibleFields(metadata),
      ...item,
    };
    const displayName = typeof metadata.name === "string" ? metadata.name.trim() : "";
    if (displayName) {
      const existingMetadata =
        item.metadata && typeof item.metadata === "object" && !Array.isArray(item.metadata)
          ? item.metadata
          : {};
      merged.metadata = { display_name: displayName, ...existingMetadata };
    }
    return merged;
  });
  return changed ? { ...body, data } : null;
}

function writeHead(res, upstreamRes, headers) {
  const status = upstreamRes.statusCode ?? 502;
  if (upstreamRes.statusMessage) {
    res.writeHead(status, upstreamRes.statusMessage, headers);
  } else {
    res.writeHead(status, headers);
  }
}

function sendJson(res, status, payload) {
  const body = Buffer.from(JSON.stringify(payload));
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": String(body.length),
  });
  res.end(body);
}

function sendUpstreamBody(res, upstreamRes, body, modified) {
  const headers = { ...upstreamRes.headers };
  delete headers.connection;
  delete headers["keep-alive"];
  delete headers["transfer-encoding"];
  delete headers["content-length"];
  if (modified) {
    delete headers["content-encoding"];
    delete headers.etag;
  }
  headers["content-length"] = String(body.length);
  writeHead(res, upstreamRes, headers);
  res.end(body);
}

function decodeBody(body, encodingHeader) {
  const encoding = String(encodingHeader ?? "").trim().toLowerCase();
  if (!encoding || encoding === "identity") return body;
  if (encoding === "gzip" || encoding === "x-gzip") return zlib.gunzipSync(body);
  if (encoding === "deflate") return zlib.inflateSync(body);
  if (encoding === "br") return zlib.brotliDecompressSync(body);
  throw new Error(`unsupported content-encoding: ${encoding}`);
}

function isModelsListPath(rawUrl) {
  if (typeof rawUrl !== "string") return false;
  const question = rawUrl.indexOf("?");
  const pathname = question === -1 ? rawUrl : rawUrl.slice(0, question);
  return pathname === "/v1/models" || pathname === "/v1/models/";
}

function proxyRequest(req, res) {
  const upstreamReq = http.request(
    {
      hostname: UPSTREAM_HOST,
      port: UPSTREAM_PORT,
      method: req.method,
      path: req.url,
      headers: req.headers,
    },
    (upstreamRes) => {
      const shouldInspect =
        req.method === "GET" &&
        isModelsListPath(req.url) &&
        upstreamRes.statusCode === 200;

      if (!shouldInspect) {
        writeHead(res, upstreamRes, upstreamRes.headers);
        upstreamRes.on("error", (error) => res.destroy(error));
        upstreamRes.pipe(res);
        return;
      }

      const chunks = [];
      upstreamRes.on("data", (chunk) => chunks.push(chunk));
      upstreamRes.on("error", (error) => {
        if (!res.headersSent) {
          sendJson(res, 502, {
            error: { message: `upstream response error: ${error.message}`, type: "new_api_models_proxy_error" },
          });
        } else {
          res.destroy(error);
        }
      });
      upstreamRes.on("end", () => {
        const original = Buffer.concat(chunks);
        let enriched = null;
        try {
          const decoded = decodeBody(original, upstreamRes.headers["content-encoding"]);
          const parsed = JSON.parse(decoded.toString("utf8"));
          if (parsed && typeof parsed === "object" && Array.isArray(parsed.data)) {
            const body = enrichResponse(parsed);
            if (body) enriched = Buffer.from(JSON.stringify(body));
          }
        } catch {
          // Not a normal model list response; send upstream response as-is.
        }

        if (enriched) {
          sendUpstreamBody(res, upstreamRes, enriched, true);
        } else {
          sendUpstreamBody(res, upstreamRes, original, false);
        }
      });
    },
  );

  upstreamReq.on("error", (error) => {
    if (!res.headersSent) {
      sendJson(res, 502, {
        error: { message: `upstream request error: ${error.message}`, type: "new_api_models_proxy_error" },
      });
    } else {
      res.destroy(error);
    }
  });
  res.on("close", () => {
    if (!res.writableEnded) upstreamReq.destroy();
  });
  req.pipe(upstreamReq);
}

function scheduleRefresh(delayMs, retriesLeft = MAX_RETRIES) {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(() => refreshModelsDev(retriesLeft), delayMs);
}

async function refreshModelsDev(retriesLeft = MAX_RETRIES) {
  try {
    const response = await fetch(MODELS_DEV_URL, {
      headers: { accept: "application/json", "user-agent": "new-api-models-proxy" },
      signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
    });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const raw = await response.json();
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
      throw new Error("unexpected payload");
    }
    modelIndex = buildIndex(raw);
    matchCache.clear();
    console.log(`models-proxy: loaded models.dev metadata (${modelIndex.modelCount} model entries)`);
    scheduleRefresh(REFRESH_INTERVAL_MS);
  } catch (error) {
    console.error(`models-proxy: failed to refresh models.dev: ${error.message}`);
    if (retriesLeft > 0) {
      scheduleRefresh(RETRY_INTERVAL_MS, retriesLeft - 1);
    } else {
      console.error("models-proxy: retries exhausted, keeping previous data until next scheduled refresh");
      scheduleRefresh(REFRESH_INTERVAL_MS);
    }
  }
}

const server = http.createServer(proxyRequest);
server.on("error", (error) => {
  console.error(`models-proxy: server error: ${error.message}`);
  process.exit(1);
});
server.listen(LISTEN_PORT, LISTEN_HOST, () => {
  console.log(`models-proxy: listening on [${LISTEN_HOST}]:${LISTEN_PORT}`);
});
void refreshModelsDev();

for (const signal of ["SIGINT", "SIGTERM"]) {
  process.on(signal, () => {
    clearTimeout(refreshTimer);
    server.close(() => process.exit(0));
  });
}
