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
  needsFollowUpReview,
  needsRetry,
  ownCommitsIn,
  parseRetryWaitMs,
  reconcileWorkflowRun,
  summarizeCodeRabbitReviews,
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
});

test("summarizeCodeRabbitReviews counts distinct reviewed commits and finds the latest", () => {
  const reviews = [
    { user: { login: "cubic-dev-ai[bot]" }, commit_id: "c0", submitted_at: "2026-12-08T10:00:00Z" },
    { user: { login: "coderabbitai[bot]" }, commit_id: "c1", submitted_at: "2026-12-08T10:05:00Z" },
    { user: { login: "coderabbitai[bot]" }, commit_id: "c1", submitted_at: "2026-12-08T10:06:00Z" },
  ];
  assert.deepEqual(summarizeCodeRabbitReviews(reviews), { reviewedCommitCount: 1, lastReviewedSha: "c1" });
  reviews.push({ user: { login: "coderabbitai[bot]" }, commit_id: "c2", submitted_at: "2026-12-08T11:00:00Z" });
  assert.deepEqual(summarizeCodeRabbitReviews(reviews), { reviewedCommitCount: 2, lastReviewedSha: "c2" });
});

test("needsFollowUpReview triggers one follow-up pass only for substantial PR-scoped post-review changes", () => {
  const oneReview = [{ user: { login: "coderabbitai[bot]" }, commit_id: "c1", submitted_at: "2026-12-08T10:00:00Z" }];
  const twoReviews = [
    ...oneReview,
    { user: { login: "coderabbitai[bot]" }, commit_id: "c2", submitted_at: "2026-12-08T11:00:00Z" },
  ];
  const prFiles = [
    file("Sources/StableBar/Docking/DockedApps.swift", 800),
    file("Tests/StableBarTests/DockedAppsTests.swift", 400),
  ];

  // > 200 production lines in PR files triggers follow-up.
  assert.equal(needsFollowUpReview({
    reviews: oneReview,
    headSha: "c2",
    comparison: { status: "ahead", files: [file("Sources/StableBar/Docking/DockedApps.swift", 201)] },
    prFiles,
  }), true);

  // <= 200 production lines plus large test additions does not.
  assert.equal(needsFollowUpReview({
    reviews: oneReview,
    headSha: "c2",
    comparison: {
      status: "ahead",
      files: [
        file("Sources/StableBar/Docking/DockedApps.swift", 120),
        file("Tests/StableBarTests/DockedAppsTests.swift", 500),
      ],
    },
    prFiles,
  }), false);

  // Unrelated files merged from main are excluded from the delta.
  assert.equal(needsFollowUpReview({
    reviews: oneReview,
    headSha: "c2",
    comparison: {
      status: "ahead",
      files: [
        file("Sources/StableBar/Bar/UnrelatedMainFile.swift", 600),
        file("Sources/StableBar/Docking/DockedApps.swift", 40),
      ],
    },
    prFiles,
  }), false);

  // Touching a deep-review path in the PR triggers follow-up even for a small edit.
  assert.equal(needsFollowUpReview({
    reviews: oneReview,
    headSha: "c2",
    comparison: { status: "ahead", files: [file("Sources/StableBar/System/PrivateAPI.swift", 5)] },
    prFiles: [...prFiles, file("Sources/StableBar/System/PrivateAPI.swift", 5)],
  }), true);

  // Cap at 2 reviewed commits, same head, diverged history (force-push), or 0 reviews all skip.
  assert.equal(needsFollowUpReview({
    reviews: twoReviews, headSha: "c3",
    comparison: { status: "ahead", files: [file("Sources/StableBar/Docking/DockedApps.swift", 500)] }, prFiles,
  }), false);
  assert.equal(needsFollowUpReview({
    reviews: oneReview, headSha: "c1",
    comparison: { status: "ahead", files: [file("Sources/StableBar/Docking/DockedApps.swift", 500)] }, prFiles,
  }), false);
  assert.equal(needsFollowUpReview({
    reviews: oneReview, headSha: "c2",
    comparison: { status: "diverged", files: [file("Sources/StableBar/Docking/DockedApps.swift", 500)] }, prFiles,
  }), false);
  assert.equal(needsFollowUpReview({
    reviews: [], headSha: "c2",
    comparison: { status: "ahead", files: [file("Sources/StableBar/Docking/DockedApps.swift", 500)] }, prFiles,
  }), false);
});

test("a merge from the base branch counts only the pull request's own commits toward a follow-up", () => {
  const reviews = [{ user: { login: "coderabbitai[bot]" }, commit_id: "c1", submitted_at: "2026-12-08T10:00:00Z" }];
  const prFiles = [file("Sources/StableBar/Docking/DockedApps.swift", 800), file(".github/workflows/ci.yml", 3)];
  const comparison = {
    status: "ahead",
    files: [file("Sources/StableBar/Docking/DockedApps.swift", 320), file(".github/workflows/ci.yml", 40)],
    commits: [
      { sha: "main1", parents: [{ sha: "main0" }] },
      { sha: "own1", parents: [{ sha: "c1" }] },
      { sha: "merge", parents: [{ sha: "own1" }, { sha: "main1" }] },
      { sha: "own2", parents: [{ sha: "merge" }] },
    ],
  };
  assert.deepEqual(ownCommitsIn(comparison, "own2", "c1"), ["own2", "own1"]);
  assert.deepEqual(ownCommitsIn({ status: "ahead" }, "own2", "c1"), []);
  // A commit missing from the comparison ends the chain there.
  assert.deepEqual(ownCommitsIn({ commits: comparison.commits.slice(2) }, "own2", "c1"), ["own2"]);

  // The comparison alone qualifies, but the pull request's own commits changed 30 lines.
  assert.equal(needsFollowUpReview({ reviews, headSha: "own2", comparison, prFiles }), true);
  assert.equal(needsFollowUpReview({
    reviews, headSha: "own2", comparison, prFiles,
    ownCommitFiles: [file("Sources/StableBar/Docking/DockedApps.swift", 10), file("Sources/StableBar/Docking/DockedApps.swift", 20)],
  }), false);
  assert.equal(needsFollowUpReview({
    reviews, headSha: "own2", comparison, prFiles,
    ownCommitFiles: [file("Sources/StableBar/Docking/DockedApps.swift", 150), file("Sources/StableBar/Docking/DockedApps.swift", 60)],
  }), true);
});

function mockGitHub({
  pulls, filesByPr = {}, commentsByPr = {}, checksBySha = {}, threadsByPr = {}, reviewsByPr = {}, compareByBasehead = {},
  filesBySha = {}, currentByPr = {},
}) {
  const actions = [];
  const commitsRead = [];
  const github = {
    rest: {
      pulls: {
        list: Symbol("pulls.list"), listFiles: Symbol("pulls.listFiles"), listReviews: Symbol("pulls.listReviews"),
        get: async ({ pull_number }) =>
          ({ data: currentByPr[pull_number] ?? { state: "open", ...pulls.find((pr) => pr.number === pull_number) } }),
      },
      checks: { listForRef: Symbol("checks.listForRef") },
      repos: {
        compareCommitsWithBasehead: async ({ basehead }) => {
          const entry = compareByBasehead[basehead];
          if (entry instanceof Error) throw entry;
          return { data: entry ?? { status: "identical", files: [] } };
        },
        getCommit: async ({ ref }) => {
          commitsRead.push(ref);
          return { data: { files: filesBySha[ref] ?? [] } };
        },
      },
      issues: {
        listComments: Symbol("issues.listComments"),
        addLabels: async ({ issue_number, labels }) => { actions.push({ op: "add", pr: issue_number, labels }); },
        removeLabel: async ({ issue_number, name }) => { actions.push({ op: "remove", pr: issue_number, name }); },
      },
    },
    paginate: async (endpoint, params) => {
      if (endpoint === github.rest.pulls.list) return pulls;
      if (endpoint === github.rest.pulls.listFiles) return filesByPr[params.pull_number] ?? [];
      if (endpoint === github.rest.pulls.listReviews) return reviewsByPr[params.pull_number] ?? [];
      if (endpoint === github.rest.checks.listForRef) return checksBySha[params.ref] ?? [];
      if (endpoint === github.rest.issues.listComments) return commentsByPr[params.issue_number] ?? [];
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
  return { github, actions, commitsRead, core: { info: () => {} } };
}

test("reconcileWorkflowRun labels ready PRs and triggers one follow-up on large post-review rewrites", async () => {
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
    reviewsByPr: {
      2: [{ user: { login: "coderabbitai[bot]" }, commit_id: "sha2-old", submitted_at: "2026-12-08T11:00:00Z" }],
    },
    compareByBasehead: {
      "sha2-old...sha2": { status: "ahead", files: [file("Sources/StableBar/Docking/DockedApps.swift", 250)] },
    },
    checksBySha: { sha1: readyChecks, sha2: readyChecks },
  });

  const first = await reconcileWorkflowRun({
    github, owner: "stablebox", repo: "StableBar", headSha: "sha1",
    now: Date.parse("2026-12-08T12:05:00Z"), core,
  });
  assert.deepEqual(first, { checked: 1, labeled: 1, followedUp: 0 });

  const second = await reconcileWorkflowRun({
    github, owner: "stablebox", repo: "StableBar", headSha: "sha2",
    now: Date.parse("2026-12-08T12:05:00Z"), core,
  });
  assert.deepEqual(second, { checked: 1, labeled: 0, followedUp: 1 });
  assert.deepEqual(actions, [
    { op: "add", pr: 1, labels: ["deep-review"] },
    { op: "remove", pr: 2, name: "deep-review" },
    { op: "add", pr: 2, labels: ["deep-review"] },
  ]);
});

test("reconcileWorkflowRun leaves out changes merged in from the base branch", async () => {
  const readyChecks = [
    { id: 1, app: { slug: "github-actions" }, name: "Test", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
    { id: 2, app: { slug: "cubic-dev-ai" }, name: "cubic · AI code reviewer", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
  ];
  const mergedFromMain = (sha, old) => ({
    status: "ahead",
    files: [file("Sources/StableBar/Docking/DockedApps.swift", 330)],
    commits: [
      { sha: `${sha}-main`, parents: [{ sha: "main0" }] },
      { sha: `${sha}-merge`, parents: [{ sha: old }, { sha: `${sha}-main` }] },
      { sha, parents: [{ sha: `${sha}-merge` }] },
    ],
  });
  const reviewed = (sha) => [{ user: { login: "coderabbitai[bot]" }, commit_id: sha, submitted_at: "2026-12-08T11:00:00Z" }];
  const pr = (number, sha) =>
    ({ number, draft: false, head: { sha }, labels: [{ name: "deep-review" }], user: { login: "alice", type: "User" } });
  const { github, actions, commitsRead, core } = mockGitHub({
    pulls: [pr(3, "s3"), pr(4, "s4")],
    filesByPr: {
      3: [file("Sources/StableBar/Docking/DockedApps.swift", 800)],
      4: [file("Sources/StableBar/Docking/DockedApps.swift", 800)],
    },
    reviewsByPr: { 3: reviewed("s3-old"), 4: reviewed("s4-old") },
    compareByBasehead: { "s3-old...s3": mergedFromMain("s3", "s3-old"), "s4-old...s4": mergedFromMain("s4", "s4-old") },
    filesBySha: {
      s3: [file("Sources/StableBar/Docking/DockedApps.swift", 25)],
      s4: [file("Sources/StableBar/Docking/DockedApps.swift", 240)],
    },
    checksBySha: { s3: readyChecks, s4: readyChecks },
  });
  const now = Date.parse("2026-12-08T12:05:00Z");

  assert.deepEqual(await reconcileWorkflowRun({ github, owner: "stablebox", repo: "StableBar", headSha: "s3", now, core }),
    { checked: 1, labeled: 0, followedUp: 0 });
  assert.deepEqual(await reconcileWorkflowRun({ github, owner: "stablebox", repo: "StableBar", headSha: "s4", now, core }),
    { checked: 1, labeled: 0, followedUp: 1 });
  assert.deepEqual(commitsRead, ["s3", "s4"]);
  assert.deepEqual(actions, [
    { op: "remove", pr: 4, name: "deep-review" },
    { op: "add", pr: 4, labels: ["deep-review"] },
  ]);
});

test("sweepOpenPullRequests caps retries, follow-ups and new labels at two per author and handles unreachable commits", async () => {
  const readyChecks = [
    { id: 1, app: { slug: "github-actions" }, name: "Test", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
    { id: 2, app: { slug: "cubic-dev-ai" }, name: "cubic · AI code reviewer", status: "completed", conclusion: "success", completed_at: "2026-12-08T12:00:00Z" },
  ];
  const notFound = Object.assign(new Error("Not Found"), { status: 404 });
  const { github, actions, core } = mockGitHub({
    pulls: [
      // Alice has one cooling PR (#10) and one ready unlabeled PR (#11): #11 should wait.
      { number: 10, draft: false, head: { sha: "s10" }, labels: [{ name: "deep-review" }], user: { login: "alice", type: "User" } },
      { number: 11, draft: false, head: { sha: "s11" }, labels: [], user: { login: "alice", type: "User" } },
      // Bob has one retryable PR (#20), one force-pushed PR (#21, 404 compare), one follow-up PR (#22), and one ready unlabeled PR (#23):
      // #20 + #22 run (cap 2), #23 waits for next sweep.
      { number: 20, draft: false, head: { sha: "s20" }, labels: [{ name: "deep-review" }], user: { login: "bob", type: "User" } },
      { number: 21, draft: false, head: { sha: "s21" }, labels: [{ name: "deep-review" }], user: { login: "bob", type: "User" } },
      { number: 22, draft: false, head: { sha: "s22" }, labels: [{ name: "deep-review" }], user: { login: "bob", type: "User" } },
      { number: 23, draft: false, head: { sha: "s23" }, labels: [], user: { login: "bob", type: "User" } },
      // Carol's notice expired, but it's from an earlier head and Test failed on the current one.
      { number: 30, draft: false, head: { sha: "s30" }, labels: [{ name: "deep-review" }], user: { login: "carol", type: "User" } },
      // Dave's PR got a push after the sweep listed it, and Erin's was closed.
      { number: 40, draft: false, head: { sha: "s40" }, labels: [], user: { login: "dave", type: "User" } },
      { number: 50, draft: false, head: { sha: "s50" }, labels: [], user: { login: "erin", type: "User" } },
    ],
    currentByPr: {
      40: { state: "open", draft: false, head: { sha: "s40-pushed" } },
      50: { state: "closed", draft: false, head: { sha: "s50" } },
    },
    filesByPr: {
      11: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
      21: [file("Sources/StableBar/Docking/DockedApps.swift", 600)],
      22: [file("Sources/StableBar/Docking/DockedApps.swift", 600)],
      23: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
      40: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
      50: [file("Sources/StableBar/System/PrivateAPI.swift", 5)],
    },
    reviewsByPr: {
      21: [{ user: { login: "coderabbitai[bot]" }, commit_id: "s21-gone", submitted_at: "2026-12-08T11:00:00Z" }],
      22: [{ user: { login: "coderabbitai[bot]" }, commit_id: "s22-old", submitted_at: "2026-12-08T11:00:00Z" }],
    },
    compareByBasehead: {
      "s21-gone...s21": notFound,
      "s22-old...s22": { status: "ahead", files: [file("Sources/StableBar/Docking/DockedApps.swift", 240)] },
    },
    commentsByPr: {
      10: [{
        user: { login: "coderabbitai[bot]" }, updated_at: "2026-12-08T12:05:00Z",
        body: "<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->\n**Next included review available in 9 minutes.**",
      }],
      20: [{
        user: { login: "coderabbitai[bot]" }, updated_at: "2026-12-08T11:55:00Z",
        body: "<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->\n**Next included review available in 9 minutes.**",
      }],
      30: [{
        user: { login: "coderabbitai[bot]" }, updated_at: "2026-12-08T11:00:00Z",
        body: "<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->\n**Next included review available in 9 minutes.**",
      }],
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
  assert.deepEqual(result, { retried: 1, followedUp: 1, labeled: 0 });
  assert.deepEqual(actions, [
    { op: "remove", pr: 20, name: "deep-review" },
    { op: "add", pr: 20, labels: ["deep-review"] },
    { op: "remove", pr: 22, name: "deep-review" },
    { op: "add", pr: 22, labels: ["deep-review"] },
  ]);
});
