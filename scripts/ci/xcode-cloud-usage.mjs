#!/usr/bin/env node
// Xcode Cloud budget for the lane (issue #237, docs/workflow.md "Xcode Cloud lane").
//
// Apple offers no API for the compute-hour balance, so this sums the durations of the
// actions of every Xcode Cloud build run created since the period start (App Store Connect
// API, read-only). The sum runs a little above the figure App Store Connect shows, so the
// lane stops early rather than late. At or above the limit it turns the pull request
// workflow off (`isEnabled: false`), so Xcode Cloud starts no more builds for pull requests;
// the TestFlight workflow is never touched.
//
// It prints `lane=on`, `lane=off` or `lane=unknown` (and appends it to $GITHUB_OUTPUT when
// set). A request that fails with a server error, a rate limit or a network error is made
// once more after a pause (issue #338: one 500 from App Store Connect sent a pull request's
// iPhone tests to the Mac, though Xcode Cloud tested the same head). `unknown` when it fails
// again: the macOS job then leaves the iPhone tests to Xcode Cloud only if Xcode Cloud has a
// build for the head. `off` at the limit and for any other error (no key, a refused key):
// then the macOS job runs the iPhone tests itself.
//
// Usage: node scripts/ci/xcode-cloud-usage.mjs --key-dir DIR [--limit 220]
//          [--since 2026-12-01T00:00:00Z] [--workflow "PR iPhone Tests"] [--dry-run]
// DIR holds the App Store Connect API key as AuthKey_<key id>.p8 (the newest one is used)
// and the issuer ID in asc-issuer-id.txt. Neither is printed. Finished runs are cached in
// DIR/xcode-cloud-usage-cache.json: a finished run's actions never change.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

/** The start of the counted period: `since` if given, else the first day of `now`'s UTC month. */
export function periodStart(now, since) {
  if (since) {
    const date = new Date(since);
    if (Number.isNaN(date.getTime())) throw new Error('--since is not a date');
    return date;
  }
  return new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 1));
}

/** Hours of a build run: the sum of its actions' durations; an unfinished action counts until `now`. */
export function runHours(actions, now) {
  let seconds = 0;
  for (const action of actions) {
    const started = action.startedDate ? new Date(action.startedDate) : null;
    if (!started) continue;
    const finished = action.finishedDate ? new Date(action.finishedDate) : now;
    seconds += Math.max(0, (finished - started) / 1000);
  }
  return seconds / 3600;
}

/** `true` when every action has finished, so the run's hours can be cached. */
export function isFinished(actions) {
  return actions.every((action) => !action.startedDate || action.finishedDate);
}

/** The lane decision: on below the limit, off at or above it. */
export function decide(hours, limit) {
  return hours < limit ? 'on' : 'off';
}

/** An error that may go away when the request is made again (5xx, 429, no connection). */
export class TransientError extends Error {}

/**
 * Runs `attempt`, and once more after `delayMs` when it fails with a ``TransientError``
 * (`retries` more times in all). Any other error, and the last transient one, is thrown.
 */
export async function withRetry(attempt, { retries = 1, delayMs = 10_000, sleep = defaultSleep, log = console.log } = {}) {
  for (let tries = 0; ; tries++) {
    try {
      return await attempt();
    } catch (error) {
      if (!(error instanceof TransientError) || tries >= retries) throw error;
      log(`${error.message}; trying once more in ${delayMs / 1000} s.`);
      await sleep(delayMs);
    }
  }
}

/** The lane when the budget couldn't be checked: `unknown` after a transient error, else `off`. */
export function laneAfterError(error) {
  return error instanceof TransientError ? 'unknown' : 'off';
}

function defaultSleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function parseArgs(argv) {
  const args = { limit: 220, workflow: 'PR iPhone Tests', dryRun: false };
  for (let i = 0; i < argv.length; i++) {
    const name = argv[i];
    const value = () => {
      if (i + 1 >= argv.length) throw new Error(`${name} needs a value`);
      return argv[++i];
    };
    if (name === '--key-dir') args.keyDir = value();
    else if (name === '--limit') args.limit = Number(value());
    else if (name === '--since') args.since = value() || undefined;
    else if (name === '--workflow') args.workflow = value();
    else if (name === '--dry-run') args.dryRun = true;
    else throw new Error(`unknown argument ${name}`);
  }
  if (!args.keyDir) throw new Error('--key-dir is required');
  if (!(args.limit > 0)) throw new Error('--limit must be a positive number');
  return args;
}

function token(keyDir) {
  const keyFile = fs.readdirSync(keyDir)
    .filter((file) => /^AuthKey_[A-Za-z0-9]+\.p8$/.test(file))
    .map((file) => ({ file, mtime: fs.statSync(path.join(keyDir, file)).mtimeMs }))
    .sort((a, b) => b.mtime - a.mtime)[0]?.file;
  if (!keyFile) throw new Error('no App Store Connect key in the key folder');
  const kid = keyFile.slice('AuthKey_'.length, -'.p8'.length);
  const iss = fs.readFileSync(path.join(keyDir, 'asc-issuer-id.txt'), 'utf8').trim();
  const key = fs.readFileSync(path.join(keyDir, keyFile), 'utf8');
  const part = (object) => Buffer.from(JSON.stringify(object)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const data = `${part({ alg: 'ES256', kid, typ: 'JWT' })}.${part({ iss, iat: now, exp: now + 900, aud: 'appstoreconnect-v1' })}`;
  const signature = crypto.sign('sha256', Buffer.from(data), { key, dsaEncoding: 'ieee-p1363' });
  return `${data}.${signature.toString('base64url')}`;
}

function client(jwt) {
  const base = 'https://api.appstoreconnect.apple.com';
  // Error messages name the endpoint without IDs.
  const label = (url) => url.replace(base, '').split('?')[0].replace(/\/[0-9a-f-]{16,}/gi, '/<id>');
  async function once(method, url, body) {
    let response;
    try {
      response = await fetch(url.startsWith('http') ? url : base + url, {
        method,
        headers: { Authorization: `Bearer ${jwt}`, 'Content-Type': 'application/json' },
        body: body ? JSON.stringify(body) : undefined,
      });
    } catch (error) {
      throw new TransientError(`App Store Connect could not be reached for ${method} ${label(url)} (${error.message})`);
    }
    if (!response.ok) {
      const message = `App Store Connect answered ${response.status} for ${method} ${label(url)}`;
      throw response.status >= 500 || response.status === 429 ? new TransientError(message) : new Error(message);
    }
    return response.status === 204 ? null : response.json();
  }
  const request = (method, url, body) => withRetry(() => once(method, url, body));
  async function all(url) {
    const items = [];
    for (let next = url; next; ) {
      const page = await request('GET', next);
      items.push(...page.data);
      next = page.links?.next;
    }
    return items;
  }
  return { request, all };
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const now = new Date();
  const start = periodStart(now, args.since);
  const cacheFile = path.join(args.keyDir, 'xcode-cloud-usage-cache.json');
  let cache = {};
  try { cache = JSON.parse(fs.readFileSync(cacheFile, 'utf8')); } catch { cache = {}; }

  const api = client(token(args.keyDir));
  let hours = 0;
  let runs = 0;
  const workflowsToStop = [];
  for (const product of await api.all('/v1/ciProducts?limit=50')) {
    for (const workflow of await api.all(`/v1/ciProducts/${product.id}/workflows?limit=50`)) {
      if (workflow.attributes.name === args.workflow) workflowsToStop.push(workflow);
      for (const run of await api.all(`/v1/ciWorkflows/${workflow.id}/buildRuns?limit=200`)) {
        if (new Date(run.attributes.createdDate) < start) continue;
        runs++;
        if (cache[run.id] !== undefined) { hours += cache[run.id]; continue; }
        const actions = (await api.all(`/v1/ciBuildRuns/${run.id}/actions?limit=50`)).map((a) => a.attributes);
        const runTime = runHours(actions, now);
        if (isFinished(actions)) cache[run.id] = runTime;
        hours += runTime;
      }
    }
  }
  fs.writeFileSync(cacheFile, JSON.stringify(cache));

  const lane = decide(hours, args.limit);
  console.log(`Xcode Cloud since ${start.toISOString()}: ${runs} build runs, ${hours.toFixed(1)} h of ${args.limit} h.`);
  if (lane === 'off') {
    console.log(`::warning title=Xcode Cloud budget::${hours.toFixed(1)} h of ${args.limit} h used; the iPhone tests run here. Set UI_TESTS_ON_XCODE_CLOUD to false and remove the Xcode Cloud check from the required checks (docs/workflow.md, "Switching it off").`);
    for (const workflow of workflowsToStop.filter((w) => w.attributes.isEnabled)) {
      if (args.dryRun) {
        console.log(`Limit reached: would turn the workflow "${args.workflow}" off (dry run).`);
      } else {
        await api.request('PATCH', `/v1/ciWorkflows/${workflow.id}`, {
          data: { type: 'ciWorkflows', id: workflow.id, attributes: { isEnabled: false } },
        });
        console.log(`Limit reached: turned the workflow "${args.workflow}" off.`);
      }
    }
  }
  return lane;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  let lane = 'off';
  try {
    lane = await main();
  } catch (error) {
    lane = laneAfterError(error);
    const where = lane === 'unknown'
      ? 'the iPhone tests run on Xcode Cloud if it has a build for this head, otherwise here'
      : 'the iPhone tests run here';
    console.log(`::warning title=Xcode Cloud budget::Could not check the budget (${error.message}); ${where}.`);
  }
  console.log(`lane=${lane}`);
  if (process.env.GITHUB_OUTPUT) fs.appendFileSync(process.env.GITHUB_OUTPUT, `lane=${lane}\n`);
}
