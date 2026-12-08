import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { matchesGlob } from "node:path";
import {
  countedChangedLines,
  deepReviewPaths,
  isCountedPath,
  isReadyForDeepReview,
  needsDeepReview,
  needsRetry,
  parseRetryWaitMs,
  reconcileWorkflowRun,
  sweepOpenPullRequests,
} from "./deep-review.mjs";

const file = (filename, additions = 1, deletions = 0, previous_filename) =>
  ({ filename, additions, deletions, ...(previous_filename ? { previous_filename } : {}) });

test("needsDeepReview counts only production and infra lines toward the 400-line threshold", () => {
  assert.equal(needsDeepReview([file("Sources/StableBar/Bar/BarView.swift", 400, 0)]), false);
  assert.equal(needsDeepReview([file("Sources/StableBar/Bar/BarView.swift", 401, 0)]), true);
  assert.equal(needsDeepReview([
    file("Sources/StableBar/Bar/BarView.swift", 250, 50),
    file("Tests/StableBarTests/BarViewTests.swift", 500, 0),
    file("scenes/bar.json", 200, 0),
    file("docs/widgets.md", 300, 0),
    file("examples/minimal/config.json", 200, 0),
  ]), false);
  assert.equal(countedChangedLines([
    file("Sources/StableBar/Bar/BarView.swift", 250, 50),
    file("Tests/StableBarTests/BarViewTests.swift", 500, 0),
    file("site/index.html", 120, 0),
  ]), 420);
  assert.equal(isCountedPath("Tests/StableBarTests/FooTests.swift"), false);
  assert.equal(isCountedPath("scenes/bar.json"), false);
  assert.equal(isCountedPath("docs/widgets.md"), false);
  assert.equal(isCountedPath("examples/minimal/config.json"), false);
  assert.equal(isCountedPath("Sources/StableBar/Bar/BarView.swift"), true);
});

test("needsDeepReview matches the listed paths even for small changes or renames", () => {
  for (const path of [
    "Sources/StableBar/System/PrivateAPI.swift",
    "Sources/StableBar/Settings/ICloudSyncSettings.swift",
    ".github/workflows/ci.yml",
    ".github/scripts/fixtures/screens.json",
    "scripts/build.sh",
    "Package.resolved",
  ]) {
    assert.equal(needsDeepReview([file("docs/widgets.md", 10), file(path, 1)]), true, path);
  }
  assert.equal(
    needsDeepReview([file("Sources/StableBar/System/Renamed.swift", 1, 0, "Sources/StableBar/System/PrivateAPI.swift")]),
    true,
  );
  for (const path of [
    "Sources/StableBar/BarStore.swift",
    "Sources/StableBar/Settings/PrivateAPI.swift",
    "docs/scripts.md",
    "Tests/StableBarTests/UninstallTests.swift",
  ]) {
    assert.equal(needsDeepReview([file(path, 10)]), false, path);
  }
});

test("every listed path matches a file", () => {
  const files = execFileSync("git", ["ls-files"],
    { cwd: new URL("../..", import.meta.url), encoding: "utf8", timeout: 60_000 }).split("\n");
  for (const path of deepReviewPaths) assert.ok(files.some((candidate) => matchesGlob(candidate, path)), path);
});

test("isReadyForDeepReview waits for Test and cubic with no unresolved cubic threads", () => {
  const now = Date.parse("2026-12-08T12:10:00Z");
  const testPassed = {
    id: 10, app: { slug: "github-actions" }, name: "Test",
    status: "completed", conclusion: "success", completed_at: "2026-12-08T12:05:00Z",
  };
  const cubicDone = {
    id: 11, app: { slug: "cubic-dev-ai" }, name: "cubic · AI code reviewer",
    status: "completed", conclusion: "success", completed_at: "2026-12-08T12:04:00Z",
  };
  const thread = (author, isResolved) => ({ isResolved, comments: { nodes: [{ author: { login: author } }] } });

  assert.equal(isReadyForDeepReview({ checkRuns: [testPassed, cubicDone], reviewThreads: [], now }), true);
  assert.equal(isReadyForDeepReview({
    checkRuns: [testPassed, { ...cubicDone, conclusion: "neutral" }], reviewThreads: [], now,
  }), true);
  // Test not passed yet or latest rerun still running.
  assert.equal(isReadyForDeepReview({ checkRuns: [cubicDone], reviewThreads: [], now }), false);
  assert.equal(isReadyForDeepReview({
    checkRuns: [testPassed, { ...testPassed, id: 20, status: "in_progress", conclusion: null }, cubicDone],
    reviewThreads: [], now,
  }), false);
  // cubic still running.
  assert.equal(isReadyForDeepReview({
    checkRuns: [testPassed, { ...cubicDone, status: "in_progress", conclusion: null }], reviewThreads: [], now,
  }), false);
  // Unresolved cubic thread blocks, resolved cubic or human thread does not.
  assert.equal(isReadyForDeepReview({
    checkRuns: [testPassed, cubicDone], reviewThreads: [thread("cubic-dev-ai", false)], now,
  }), false);
  assert.equal(isReadyForDeepReview({
    checkRuns: [testPassed, cubicDone], reviewThreads: [thread("cubic-dev-ai", true), thread("M4n0x", false)], now,
  }), true);
  // Bot-authored pull requests (e.g. Dependabot) skip cubic.
  assert.equal(isReadyForDeepReview({ checkRuns: [testPassed], reviewThreads: [], isBotAuthor: true, now }), true);
  // Missing cubic check run waits 30 minutes after Test completed before falling back.
  assert.equal(isReadyForDeepReview({ checkRuns: [testPassed], reviewThreads: [], now }), false);
  assert.equal(isReadyForDeepReview({
    checkRuns: [testPassed], reviewThreads: [], now: Date.parse("2026-12-08T12:35:00Z"),
  }), true);
});

test("parseRetryWaitMs reads CodeRabbit's cooldown with a 1-minute buffer and falls back to 30 minutes", () => {
  assert.equal(parseRetryWaitMs("**Next included review available in 9 minutes.**"), 10 * 60 * 1000);
  assert.equal(parseRetryWaitMs("**Next included review available in 1 minute.**"), 2 * 60 * 1000);
  assert.equal(parseRetryWaitMs("**Next included review available in less than a minute.**"), 2 * 60 * 1000);
  assert.equal(parseRetryWaitMs("Please wait 1 hour and 12 minutes."), 73 * 60 * 1000);
  assert.equal(parseRetryWaitMs("Next included review available in 30 seconds."), 90 * 1000);
  assert.equal(parseRetryWaitMs("Rate limited without a duration."), 30 * 60 * 1000);
  assert.equal(parseRetryWaitMs("Next included review available in 10 hours."), 2 * 60 * 60 * 1000);
});

test("needsRetry waits for the parsed cooldown and skips active or already reviewed heads", () => {
  const limited = (user, body, updated_at = "2026-12-08T09:00:00Z") => ({ user: { login: user }, updated_at, body });
  const rateLimit9m = limited(
    "coderabbitai[bot]",
    "<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->\n**Next included review available in 9 minutes.**",
  );
  const rateLimitFallback = limited(
    "coderabbitai[bot]",
    "<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->\nbetween a1 and b2.",
  );
  const summary = limited("coderabbitai[bot]", "<!-- This is an auto-generated comment: summarize by coderabbit.ai -->");

  assert.equal(needsRetry({ comments: [rateLimit9m], now: Date.parse("2026-12-08T09:09:59Z") }), false);
  assert.equal(needsRetry({ comments: [rateLimit9m], now: Date.parse("2026-12-08T09:10:00Z") }), true);
  assert.equal(needsRetry({ comments: [rateLimitFallback], now: Date.parse("2026-12-08T09:29:00Z") }), false);
  assert.equal(needsRetry({ comments: [rateLimitFallback], now: Date.parse("2026-12-08T09:30:00Z") }), true);
  assert.equal(needsRetry({ comments: [summary], now: Date.parse("2026-12-08T10:00:00Z") }), false);
  assert.equal(needsRetry({
    comments: [limited("cubic-dev-ai[bot]", rateLimit9m.body)], now: Date.parse("2026-12-08T10:00:00Z"),
  }), false);
  // Active or successful CodeRabbit check on head skips retry.
  assert.equal(needsRetry({
    comments: [rateLimit9m],
    checkRuns: [{ app: { slug: "coderabbitai" }, status: "in_progress", conclusion: null }],
    now: Date.parse("2026-12-08T10:00:00Z"),
  }), false);
  assert.equal(needsRetry({
    comments: [rateLimit9m],
    checkRuns: [{ app: { slug: "coderabbitai" }, status: "completed", conclusion: "success" }],
    now: Date.parse("2026-12-08T10:00:00Z"),
  }), false);
  // Neutral conclusion (what CodeRabbit posts on rate limit) still retries.
  assert.equal(needsRetry({
    comments: [rateLimit9m],
    checkRuns: [{ app: { slug: "coderabbitai" }, status: "completed", conclusion: "neutral" }],
    now: Date.parse("2026-12-08T09:10:00Z"),
  }), true);
  // A notice older than the last label means CodeRabbit let that label pass: retry once per notice.
  assert.equal(needsRetry({
    comments: [rateLimit9m], now: Date.parse("2026-12-08T10:00:00Z"), lastLabeledAt: Date.parse("2026-12-08T08:59:00Z"),
  }), true);
  assert.equal(needsRetry({
    comments: [rateLimit9m], now: Date.parse("2026-12-08T10:00:00Z"), lastLabeledAt: Date.parse("2026-12-08T09:10:00Z"),
  }), false);
});

function mockGitHub({
  pulls, filesByPr = {}, commentsByPr = {}, eventsByPr = {}, checksBySha = {}, threadsByPr = {}, currentByPr = {},
}) {
  const actions = [];
  const github = {
    rest: {
      pulls: {
        list: Symbol("pulls.list"), listFiles: Symbol("pulls.listFiles"),
        get: async ({ pull_number }) =>
          ({ data: currentByPr[pull_number] ?? { state: "open", ...pulls.find((pr) => pr.number === pull_number) } }),
      },
      checks: { listForRef: Symbol("checks.listForRef") },
      issues: {
        listComments: Symbol("issues.listComments"),
        listEvents: Symbol("issues.listEvents"),
        addLabels: async ({ issue_number, labels }) => { actions.push({ op: "add", pr: issue_number, labels }); },
        removeLabel: async ({ issue_number, name }) => { actions.push({ op: "remove", pr: issue_number, name }); },
      },
    },
    paginate: async (endpoint, params) => {
      if (endpoint === github.rest.pulls.list) return pulls;
      if (endpoint === github.rest.pulls.listFiles) return filesByPr[params.pull_number] ?? [];
      if (endpoint === github.rest.checks.listForRef) return checksBySha[params.ref] ?? [];
      if (endpoint === github.rest.issues.listComments) return commentsByPr[params.issue_number] ?? [];
      if (endpoint === github.rest.issues.listEvents) return eventsByPr[params.issue_number] ?? [];
      throw new Error("Unexpected endpoint");
    },
    graphql: async (_query, { number }) => ({
      repository: {
        pullRequest: {
          reviewThreads: {
            pageInfo: { hasNextPage: false, endCursor: null },
            nodes: threadsByPr[number] ?? [],
          },
        },
      },
    }),
  };
  return { github, actions, core: { info: () => {} } };
}

test("reconcileWorkflowRun labels ready PRs and leaves labeled ones to the sweep", async () => {
  const readyChecks = [
    { id: 1, app: { slug: "github-actions" }, name: "Test", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
    { id: 2, app: { slug: "cubic-dev-ai" }, name: "cubic · AI code reviewer", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
  ];
  const { github, actions, core } = mockGitHub({
    pulls: [
      { number: 1, draft: false, head: { sha: "sha1" }, labels: [], user: { login: "alice", type: "User" } },
      { number: 2, draft: false, head: { sha: "sha2" }, labels: [{ name: "deep-review" }], user: { login: "alice", type: "User" } },
    ],
    filesByPr: {
      1: [file("Sources/StableBar/Bar/BarView.swift", 450)],
      2: [file("Sources/StableBar/Docking/DockedApps.swift", 800)],
    },
    checksBySha: { sha1: readyChecks, sha2: readyChecks },
  });
  const now = Date.parse("2026-12-08T12:05:00Z");

  assert.deepEqual(await reconcileWorkflowRun({ github, owner: "stablebox", repo: "StableBar", headSha: "sha1", now, core }),
    { checked: 1, labeled: 1 });
  assert.deepEqual(await reconcileWorkflowRun({ github, owner: "stablebox", repo: "StableBar", headSha: "sha2", now, core }),
    { checked: 0, labeled: 0 });
  assert.deepEqual(actions, [{ op: "add", pr: 1, labels: ["deep-review"] }]);
});

test("sweepOpenPullRequests retries each notice once and caps triggers at two per author", async () => {
  const readyChecks = [
    { id: 1, app: { slug: "github-actions" }, name: "Test", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
    { id: 2, app: { slug: "cubic-dev-ai" }, name: "cubic · AI code reviewer", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
  ];
  const notice = (updated_at) => [{
    user: { login: "coderabbitai[bot]" }, updated_at,
    body: "<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->\n**Next included review available in 9 minutes.**",
  }];
  const labeledAt = (created_at, name = "deep-review") => ({ event: "labeled", label: { name }, created_at });
  const pr = (number, login, labels = [{ name: "deep-review" }]) =>
    ({ number, draft: false, head: { sha: `s${number}` }, labels, user: { login, type: "User" } });
  const { github, actions, core } = mockGitHub({
    pulls: [
      // Alice has one cooling PR (#10) and one ready unlabeled PR (#11): #11 waits.
      pr(10, "alice"), pr(11, "alice", []),
      // Bob's #21 notice predates its last label, so CodeRabbit let that label pass. #20 and #22
      // retry (cap 2), and #23 waits for the next sweep.
      pr(20, "bob"), pr(21, "bob"), pr(22, "bob"), pr(23, "bob", []),
      // Carol's notice expired, but it's from an earlier head and Test failed on the current one.
      pr(30, "carol"),
      // Dave's PR got a push after the sweep listed it, and Erin's was closed.
      pr(40, "dave", []), pr(50, "erin", []),
    ],
    currentByPr: {
      40: { state: "open", draft: false, head: { sha: "s40-pushed" } },
      50: { state: "closed", draft: false, head: { sha: "s50" } },
    },
    filesByPr: {
      11: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
      23: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
      40: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
      50: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
    },
    commentsByPr: {
      10: notice("2026-12-08T12:05:00Z"),
      20: notice("2026-12-08T11:55:00Z"),
      21: notice("2026-12-08T11:50:00Z"),
      22: notice("2026-12-08T11:55:00Z"),
      30: notice("2026-12-08T11:00:00Z"),
    },
    eventsByPr: {
      20: [labeledAt("2026-12-08T11:00:00Z")],
      21: [labeledAt("2026-12-08T11:00:00Z"), labeledAt("2026-12-08T11:58:00Z")],
      22: [labeledAt("2026-12-08T11:00:00Z"), labeledAt("2026-12-08T12:00:00Z", "visual-ok")],
    },
    checksBySha: {
      s10: readyChecks, s11: readyChecks, s20: readyChecks, s21: readyChecks, s22: readyChecks, s23: readyChecks,
      s30: [{ ...readyChecks[0], conclusion: "failure" }, readyChecks[1]], s40: readyChecks, s50: readyChecks,
    },
  });

  const result = await sweepOpenPullRequests({
    github, owner: "stablebox", repo: "StableBar",
    now: Date.parse("2026-12-08T12:10:00Z"), core,
  });
  assert.deepEqual(result, { retried: 2, labeled: 0 });
  assert.deepEqual(actions, [
    { op: "remove", pr: 20, name: "deep-review" },
    { op: "add", pr: 20, labels: ["deep-review"] },
    { op: "remove", pr: 22, name: "deep-review" },
    { op: "add", pr: 22, labels: ["deep-review"] },
  ]);
});
