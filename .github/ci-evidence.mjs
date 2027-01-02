// engineering-standard v1: .github/ci-evidence.mjs
// Read GitHub's own job metadata. Never restore files or execute code from a PR run.
import { execFileSync } from 'node:child_process';
import { appendFileSync, readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const git = (...args) => execFileSync('git', args, { encoding: 'utf8' }).trim();
const sha = value => value === String(value) && /^[a-f0-9]{40}$/.test(value);
const positive = n => Number.isSafeInteger(n) && n > 0;
const green = row => row?.status === 'completed' && row.conclusion === 'success';
const only = rows => Array.isArray(rows) && rows.length === 1 ? rows[0] : undefined;

// "Deploy (...)" jobs run on main only, after the checks, so a PR always skips them.
const release = job => job.conclusion === 'skipped' && job.name.startsWith('Deploy (');

const withinDay = (stamp, now) => {
  const age = now - Date.parse(stamp);

  return age >= 0 && age <= 24 * 60 * 60 * 1000;
};

// A shortened PR run, skipped job or older green run cannot qualify.
export async function evidence(event, checkout, get, now = Date.now()) {
  const { repository, before, after } = event;

  if (event.ref !== 'refs/heads/main' || event.forced !== false || event.deleted !== false ||
      repository?.default_branch !== 'main' || !positive(repository.id) ||
      !sha(before) || !sha(after) || after !== checkout.commit ||
      !sha(checkout.tree) || checkout.parent !== before) return;

  const pr = only(await get('commits/' + after + '/pulls'));

  if (!positive(pr?.number) || pr.state !== 'closed' || pr.merge_commit_sha !== after ||
      !withinDay(pr.merged_at, now) || pr.base?.ref !== 'main' ||
      pr.base.repo?.id !== repository.id || pr.head?.repo?.id !== repository.id ||
      !sha(pr.head.sha)) return;

  const query = 'actions/workflows/ci.yml/runs?event=pull_request&per_page=30&head_sha=';
  const history = await get(query + pr.head.sha);

  if (!positive(history.total_count) || history.workflow_runs?.length !== history.total_count) return;
  const run = history.workflow_runs.reduce((a, b) => a.id > b.id ? a : b);

  if (!green(run) || !positive(run.id) || run.run_attempt !== 1 ||
      run.path !== '.github/workflows/ci.yml' || run.event !== 'pull_request' ||
      run.repository?.id !== repository.id || run.head_repository?.id !== repository.id ||
      run.head_sha !== pr.head.sha || !withinDay(run.created_at, now) ||
      Date.parse(run.updated_at) > Date.parse(pr.merged_at) || !withinDay(run.updated_at, now)) return;

  const result = await get('actions/runs/' + run.id + '/attempts/1/jobs?per_page=100');

  if (!positive(result.total_count) || result.jobs?.length !== result.total_count) return;
  const jobs = result.jobs;

  // Every check in the PR run must belong to this run and have succeeded (no skipped/failed jobs).
  if (!jobs.every(job => job.run_id === run.id && (green(job) || release(job)))) return;
  const gate = only(jobs.filter(job => job.name === 'All required checks'));
  const verifies = jobs.filter(job => job.name === 'Verify' || job.name === 'Verify (macOS)');
  const verify = verifies.length ? only(verifies) : gate;

  if (!gate || !verify || !Array.isArray(verify.steps)) return;
  const tested = only(verify.steps.filter(step => step.name === 'Verify'));
  const source = only(verify.steps.filter(step => /^Check out [a-f0-9]{40}$/.test(step.name)));

  if (!green(tested) || !green(source) || !(source.number < tested.number)) return;

  // The pull_request event tests GitHub's temporary merge. Its commit ID
  // differs from a squash merge, even when the entire file tree is identical.
  const merge = source.name.slice('Check out '.length);
  const prior = await get('git/commits/' + merge);

  if (prior.sha !== merge || prior.parents?.length !== 2 ||
      prior.parents[0].sha !== before || prior.parents[1].sha !== pr.head.sha ||
      prior.tree?.sha !== checkout.tree) return;

  return { run: run.id, tree: checkout.tree, number: pr.number };
}

async function main() {
  const env = process.env;
  let proof;

  try {
    if (env.GITHUB_EVENT_NAME === 'push' && env.GITHUB_REF === 'refs/heads/main' &&
        env.GITHUB_RUN_ATTEMPT === '1' && env.GH_TOKEN && env.GITHUB_API_URL === 'https://api.github.com') {
      const event = JSON.parse(readFileSync(env.GITHUB_EVENT_PATH, 'utf8'));
      const repo = env.GITHUB_REPOSITORY;

      if (event.repository?.full_name !== repo || !/^[\w.-]+\/[\w.-]+$/.test(repo) ||
          event.after !== env.GITHUB_SHA) throw Error('Unexpected push');
      // Read parent headers from the commit object even in a shallow checkout.
      const commit = git('rev-parse', 'HEAD');
      const headers = git('cat-file', 'commit', commit).split('\n\n')[0].split('\n');
      const parent = only(headers.filter(h => h.startsWith('parent ')))?.slice(7);
      const tree = git('rev-parse', 'HEAD^{tree}');
      const signal = AbortSignal.timeout(20000);

      const get = async path => {
        const response = await fetch('https://api.github.com/repos/' + repo + '/' + path, {
          headers: { Authorization: 'Bearer ' + env.GH_TOKEN, Accept: 'application/vnd.github+json' },
          redirect: 'error', signal,
        });

        if (!response.ok) throw Error('Evidence unavailable');

        return response.json();
      };

      proof = await evidence(event, { commit, parent, tree }, get);
    }
  } catch {
    // An API error, timeout or unexpected response always runs the full suite.
  }

  const message = proof
    ? 'Reusing full verification for ' + proof.tree + ' from [PR #' + proof.number +
      '](https://github.com/' + env.GITHUB_REPOSITORY + '/actions/runs/' + proof.run + ').'
    : 'No matching full PR verification. Running the full suite.';

  console.log(message);

  if (env.GITHUB_STEP_SUMMARY) appendFileSync(env.GITHUB_STEP_SUMMARY, message + '\n');

  if (env.GITHUB_OUTPUT) appendFileSync(env.GITHUB_OUTPUT, 'verified=' + Boolean(proof) + '\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
