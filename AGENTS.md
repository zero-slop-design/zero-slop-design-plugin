<!-- engineering-standard v1: AGENTS.md -->
# zero-slop-design

## What this is

A public plugin marketplace for Claude Code, Codex and other skill-capable
harnesses: 14 design skills, a `DESIGN.md` profile and starter, and
`tools/zsd.mjs`, a bundled Node.js CLI that users run on their own Node 22 or
later without npm. Users install it straight from main (both marketplace
manifests use `source: "./"`, and an install copies the whole repository), so
every merge to main ships to users. Nothing runs as a service.

- `skills/`: the 14 skills (`SKILL.md` and `agents/openai.yaml`), listed in `catalog.json`.
- `references/`, `spec/`, `templates/`: resources the skills read (authoring and
  language rules, the DESIGN.md profile, the starter, a CI example for users).
- `src/`, `packages/zsd-lint/`: the CLI and the ZSD linter. `npm run build`
  bundles them into `tools/zsd.mjs`, which is committed with
  `tools/spec-config.yaml`, `tools/build-info.json` and `THIRD_PARTY_NOTICES.md`.
- `scripts/`: `build.mjs`, `validate.mjs` (package checks), `package.mjs`
  (release archive in `dist/`), `release.sh` and `deploy-gate.sh`.
- `plugin.json`, `.claude-plugin/`, `.codex-plugin/`, `.agents/plugins/`: plugin
  and marketplace manifests.
- `docs/`, `examples/`: format research, the language inspection record, and
  exports of the starter.

## Commands

- Verify: `npm run verify`. CI runs exactly this as its Verify step, and every
  change must pass it before a PR. It is hermetic: no network, secrets or real
  database. It runs ESLint (`npm run lint`) and `scripts/validate.mjs`
  (`npm run validate`): manifests, catalogue, skill metadata, selected language
  conditions, resource paths, build freshness, and the starter through the
  bundled linter.
- Install: `npm ci`, from the lockfile only. `.npmrc` stops install scripts.
- Run locally: `node tools/zsd.mjs help`, or load the plugin with
  `claude --plugin-dir /absolute/path/to/zero-slop-design-plugin`.
- Build: `npm run build` after a change to `src/`, `packages/`, `scripts/build.mjs`,
  `package.json` or `package-lock.json`; commit `tools/` and
  `THIRD_PARTY_NOTICES.md` with the change. After Verify, CI rebuilds and fails
  when the result differs from git, then runs `npm run package`, which validates
  and writes the archive and its SHA-256 to `dist/`.

## Project rules

Each rule names the gate that fails when the rule is broken.

- Toolchain pins agree everywhere: `.nvmrc` (24.24.0), package.json `engines`
  (`>=24.24.0 <25`) and `packageManager` (`npm@11.21.3`), and CI read the same
  version. There is no Dockerfile. Gate: `scripts/standard-check.sh` from the
  engineering standard.
- Those pins are for development and CI. The shipped `tools/zsd.mjs` supports
  Node 22 or later, as README.md says: `.github/oldest-supported-node` names
  that Node, and CI's "Bundled tool on the oldest supported Node" job runs the
  tool on it with no npm packages installed. Gate: that CI job.
- Lint findings are fixed in code. A rule that is wrong for this repo is turned
  off in `eslint.config.mjs` with a reason beside it; inline disables fail lint.
  Gate: `npm run lint` (`noInlineConfig`, `reportUnusedDisableDirectives`,
  `--max-warnings 0`).
- No code reads environment variables (`scripts/package.mjs` only passes the
  environment on to `tar`), so there is no `.env.example`. Code that starts to
  read one declares it in `.env.example` and reads it through one module that
  validates it at startup. Gate: review.
- Keep the product name `zero-slop-design`. The reference validator,
  `@google/design.md`, is an implementation dependency, not the product brand.
  Gate: `npm run validate` checks the manifest and marketplace names.
- All natural language in SKILL.md, skill discovery descriptions, agent prompts
  and shared skill instructions uses ASD-STE100 Issue 9: the approved dictionary
  meanings and parts of speech, and technical terms only in their documented
  categories and meanings. Update `references/technical-terms.json` and
  `docs/language-review.md` with language changes. Never commit a copy of the
  ASD dictionary or standard. Gate: `npm run validate` checks selected sentence,
  paragraph, contraction and verb conditions; meanings and grammar need the
  recorded language inspection (review).
- Keep developer selections and project components. The template is an example.
  Mark proposals and missing data explicitly. Do not claim a lint score proves
  design quality, accessibility conformance or full STE conformance. Gate: review.
- The plugin works from an installed plugin folder without npm. Gate: the
  oldest-supported-Node CI job runs `tools/zsd.mjs` with no `node_modules`.
- Rebuild `tools/zsd.mjs` after source or dependency changes. Gate:
  `npm run validate` fails on a stale build-input hash in `tools/build-info.json`,
  and CI's rebuild-and-compare step fails when the committed bundle differs.
- Keep manifests, catalogue, version and bundled resource paths consistent.
  Gate: `npm run validate`.
- Do not read or publish workspace files outside this repository as plugin
  resources. Gate: `npm run validate` refuses resources outside the plugin
  folder and symbolic links.
- Do not add tests unless the user asks. Gate: review.

## Deploying

Users install from main, so a merge to main is a release to everyone who
installs or updates the plugin. There is no service to deploy.

- Release only with the owner's go-ahead.
- A version changes in one PR: `version` in package.json, `plugin.json`,
  `.claude-plugin/plugin.json`, `.codex-plugin/plugin.json` and `catalog.json`,
  `metadata.version` in `.claude-plugin/marketplace.json`, and the help text in
  `src/cli.mjs`; then `npm run build` and `npm run verify`. Merge it only after
  "All required checks" passed.
- Then tag the merge commit and publish the GitHub release only through the
  deploy gate, which refuses a tag that is not on origin/main or whose commit
  did not pass CI:
  `git switch main && git pull --ff-only && git tag -a v<version> -m "zero-slop-design <version>" && git push origin v<version>`,
  then `git checkout v<version> && scripts/deploy-gate.sh --tag v<version> -- scripts/release.sh <version>`.
  `scripts/release.sh` attaches `dist/zero-slop-design-<version>.tar.gz` and its
  `.sha256`. Never publish around the gate.
- One release at a time.
- After a release, check it and report the version and commit:
  `gh release view v<version> --json assets --jq '.assets[].name'` lists the
  archive and its `.sha256`, and `git ls-remote origin main` shows the commit
  that installs receive.
- Rollback: revert the bad PR on main through a PR; installs and updates get
  the reverted files as soon as it merges. Mark the bad GitHub release as a
  pre-release (`gh release edit v<version> --prerelease`) and ship the fix as a
  new version. Never move or delete a pushed tag.

## Database

This repo has no database.

## Working here

- Branch from `origin/main`. Land changes through a PR whose "All required
  checks" passed, squash-merged.
- No inline lint suppressions (`eslint-disable` or any other `eslint` comment);
  fix the code, or change `eslint.config.mjs` with a reason.
- Secrets never enter git: `.env*` files are ignored except `.env.example`,
  and gitleaks scans every commit on every branch in CI. Never print or paste a
  secret value.
- Read README.md, `spec/zsd-design-md.md` and `references/authoring.md` before
  changes.
- The repository is public, and every file in it reaches users: an install
  copies the whole repository, and `npm run package` archives every top-level
  entry except `.git`, `node_modules` and `dist`. Keep notes, logs and private
  data out (`npm run validate` refuses `.env*` and `*.local.json(l)` files).
- Development is dormant, so Dependabot opens security updates only. A
  Dependabot PR that changes `package-lock.json` fails Verify until
  `npm run build` is committed on it; if `tools/zsd.mjs` changes, it is a new
  version of the tool for users.

## Standard

This repo follows [engineering standard v1](https://github.com/PaulCrossland1/engineering-standard)
at tier **T1**. Waivers: S1 (private remote): public by design, because users
install the plugin from this repository. S10: no code reads environment
variables. S11: no running service, so no `/health` and no alerts; the CLI's
exit codes and JSON reports are its contract. S12: no HTTP surface.
