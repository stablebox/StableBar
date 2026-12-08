// Decides when a pull request gets the deep-review label, which starts a CodeRabbit review,
// when a large post-review rewrite gets one automatic follow-up pass, and when to retry after
// CodeRabbit's hourly limit holds a review back. .github/workflows/deep-review.yml runs the
// default branch's copy of this module, so a pull request never runs its own.
import { readFileSync } from "node:fs";
import { matchesGlob } from "node:path";

export const deepReviewPaths = readFileSync(new URL("../deep-review-paths", import.meta.url), "utf8")
  .trim()
  .split("\n")
  .filter(Boolean);

export const LINE_THRESHOLD = 400;
export const FOLLOW_UP_LINE_THRESHOLD = 200;
export const MAX_AUTO_REVIEWS = 2;
export const MAX_FOLLOW_UP_COMMITS = 20;
export const UNCOUNTED_LINE_PATHS = ["Tests/**", "scenes/**", "docs/**", "examples/**"];
export const CUBIC_GRACE_MS = 30 * 60 * 1000;
export const DEFAULT_RETRY_WAIT_MS = 30 * 60 * 1000;
export const RETRY_BUFFER_MS = 60 * 1000;
export const MAX_RETRY_WAIT_MS = 2 * 60 * 60 * 1000;
export const MAX_TRIGGERS_PER_AUTHOR = 2;

const CUBIC_LOGINS = new Set(["cubic-dev-ai", "cubic-dev-ai[bot]"]);
const CODERABBIT_LOGINS = new Set(["coderabbitai", "coderabbitai[bot]"]);

export function isBotUser(user) {
  if (!user) return true;
  if (user.type === "Bot" || user.__typename === "Bot") return true;
  return !user.login || /\[bot\]$/i.test(user.login);
}

export function isCountedPath(path) {
  return !UNCOUNTED_LINE_PATHS.some((pattern) => matchesGlob(path, pattern));
}

export function countedChangedLines(files) {
  let total = 0;
  for (const file of files) {
    const counted = isCountedPath(file.filename)
      || (file.previous_filename ? isCountedPath(file.previous_filename) : false);
    if (!counted) continue;
    if (typeof file.additions === "number" || typeof file.deletions === "number") {
      total += (file.additions ?? 0) + (file.deletions ?? 0);
    } else if (typeof file.changes === "number") {
      total += file.changes;
    }
  }
  return total;
}

export function needsDeepReview(files, lineThreshold = LINE_THRESHOLD) {
  const paths = files.flatMap((file) =>
    file.previous_filename ? [file.filename, file.previous_filename] : [file.filename]);
  return countedChangedLines(files) > lineThreshold
    || paths.some((file) => deepReviewPaths.some((path) => matchesGlob(file, path)));
}

export function summarizeCodeRabbitReviews(reviews) {
  const commits = new Set();
  let lastReviewedSha = null;
  let lastSubmittedAt = -Infinity;
  for (const review of reviews) {
    if (!CODERABBIT_LOGINS.has(review.user?.login) || !review.commit_id) continue;
    commits.add(review.commit_id);
    const submittedAt = Date.parse(review.submitted_at ?? "");
    const timestamp = Number.isFinite(submittedAt) ? submittedAt : lastSubmittedAt;
    if (lastReviewedSha === null || timestamp >= lastSubmittedAt) {
      lastReviewedSha = review.commit_id;
      lastSubmittedAt = timestamp;
    }
  }
  return { reviewedCommitCount: commits.size, lastReviewedSha };
}

// One automatic follow-up pass when post-review commits rewrite a substantial slice of the PR
// (> 200 production lines or a deep-review path). `ownCommitFiles`, when given, replaces the
// comparison's files: a merge from the base branch puts the base's changes into the comparison.
export function needsFollowUpReview({ reviews, headSha, comparison, prFiles, ownCommitFiles }) {
  const { reviewedCommitCount, lastReviewedSha } = summarizeCodeRabbitReviews(reviews);
  if (reviewedCommitCount === 0 || reviewedCommitCount >= MAX_AUTO_REVIEWS) return false;
  if (!lastReviewedSha || lastReviewedSha === headSha) return false;
  if (!comparison || comparison.status !== "ahead") return false;

  const prPaths = new Set(prFiles.flatMap((file) =>
    file.previous_filename ? [file.filename, file.previous_filename] : [file.filename]));
  const deltaFiles = (ownCommitFiles ?? comparison.files ?? []).filter((file) =>
    prPaths.has(file.filename) || (file.previous_filename ? prPaths.has(file.previous_filename) : false));
  return needsDeepReview(deltaFiles, FOLLOW_UP_LINE_THRESHOLD);
}

// The pull request's own commits in a comparison, newest first: the first-parent chain from the
// head back to the reviewed commit, without merge commits. A merge from the base branch brings the
// base's commits in through its second parent, and its own diff carries their changes.
export function ownCommitsIn(comparison, headSha, reviewedSha) {
  const commits = new Map((comparison?.commits ?? []).map((commit) => [commit.sha, commit]));
  const own = [];
  for (let commit = commits.get(headSha); commit && commit.sha !== reviewedSha;
    commit = commits.get(commit.parents?.[0]?.sha)) {
    if ((commit.parents?.length ?? 1) < 2) own.push(commit.sha);
  }
  return own;
}

function checkRunTimestamp(run) {
  const parsed = Date.parse(run.completed_at || run.started_at || "");
  return Number.isFinite(parsed) ? parsed : -1;
}

function latestCheckRun(checkRuns, predicate) {
  let best = null;
  for (const run of checkRuns) {
    if (!predicate(run)) continue;
    if (!best) {
      best = run;
      continue;
    }
    if (typeof run.id === "number" && typeof best.id === "number" && run.id !== best.id) {
      if (run.id > best.id) best = run;
      continue;
    }
    if (checkRunTimestamp(run) >= checkRunTimestamp(best)) best = run;
  }
  return best;
}

function hasUnresolvedCubicThread(reviewThreads) {
  return reviewThreads.some((thread) => {
    if (thread.isResolved) return false;
    const author = thread.comments?.nodes?.[0]?.author?.login ?? thread.authorLogin;
    return CUBIC_LOGINS.has(author);
  });
}

// Stage deep-review after CI's Test job passes and cubic finishes with no unresolved threads,
// so CodeRabbit reviews settled code once instead of competing with cubic on early pushes.
export function isReadyForDeepReview({ checkRuns = [], reviewThreads = [], isBotAuthor = false, now }) {
  const testRun = latestCheckRun(
    checkRuns,
    (run) => run.app?.slug === "github-actions" && run.name === "Test",
  );
  if (!testRun || testRun.status !== "completed" || testRun.conclusion !== "success") return false;

  // cubic skips bot-authored pull requests such as Dependabot.
  if (isBotAuthor) return true;
  if (hasUnresolvedCubicThread(reviewThreads)) return false;

  const cubicRun = latestCheckRun(checkRuns, (run) => run.app?.slug === "cubic-dev-ai");
  if (cubicRun) return cubicRun.status === "completed";

  const completedAt = Date.parse(testRun.completed_at ?? "");
  return Number.isFinite(completedAt) && now - completedAt >= CUBIC_GRACE_MS;
}

// Reads the cooldown from CodeRabbit's rate-limit notice ("Next included review available in 9 minutes."),
// adding a small buffer so rounded minutes don't immediately hit the limit again.
export function parseRetryWaitMs(body) {
  const match = /(?:available in|please wait)\s+([^.\n*]+)/i.exec(body ?? "");
  if (!match) return DEFAULT_RETRY_WAIT_MS;
  const phrase = match[1];
  const hours = /(\d+)\s*hours?/i.exec(phrase);
  const minutes = /(\d+)\s*minutes?/i.exec(phrase);
  const seconds = /(\d+)\s*seconds?/i.exec(phrase);
  if (!hours && !minutes && !seconds) {
    if (/\b(?:less than a|a|one)\s+minute\b/i.test(phrase)) return 60_000 + RETRY_BUFFER_MS;
    return DEFAULT_RETRY_WAIT_MS;
  }
  const totalMs = (hours ? Number(hours[1]) * 3_600_000 : 0)
    + (minutes ? Number(minutes[1]) * 60_000 : 0)
    + (seconds ? Number(seconds[1]) * 1_000 : 0);
  return Math.min(MAX_RETRY_WAIT_MS, totalMs + RETRY_BUFFER_MS);
}

function latestRateLimitComment(comments) {
  let latest = null;
  for (const comment of comments) {
    if (!CODERABBIT_LOGINS.has(comment.user?.login)) continue;
    if (!comment.body?.includes("rate limited by coderabbit.ai")) continue;
    const updatedAt = Date.parse(comment.updated_at ?? "");
    if (!Number.isFinite(updatedAt)) continue;
    if (!latest || updatedAt > Date.parse(latest.updated_at)) latest = comment;
  }
  return latest;
}

function codeRabbitRetryState({ comments, checkRuns = [], now }) {
  const crRun = latestCheckRun(checkRuns, (run) => run.app?.slug === "coderabbitai");
  if (crRun && (crRun.status === "queued" || crRun.status === "in_progress")) return "active";
  if (crRun && crRun.status === "completed" && crRun.conclusion === "success") return "reviewed";

  const comment = latestRateLimitComment(comments);
  if (!comment) return "none";

  const elapsed = now - Date.parse(comment.updated_at);
  return elapsed >= parseRetryWaitMs(comment.body) ? "retry" : "cooling";
}

// Whether to add the label anew, which asks CodeRabbit again once its cooldown expires.
// CodeRabbit edits one summary comment per pull request and removes the rate-limit notice once a review runs.
export function needsRetry({ comments, checkRuns = [], now }) {
  return codeRabbitRetryState({ comments, checkRuns, now }) === "retry";
}

export function isRateLimitCooling({ comments, checkRuns = [], now }) {
  return codeRabbitRetryState({ comments, checkRuns, now }) === "cooling";
}

async function listCheckRuns(github, owner, repo, ref) {
  return github.paginate(github.rest.checks.listForRef, { owner, repo, ref, per_page: 100 });
}

async function listReviewThreads(github, owner, repo, number) {
  const threads = [];
  let cursor = null;
  while (true) {
    const { repository } = await github.graphql(
      `query($owner: String!, $repo: String!, $number: Int!, $cursor: String) {
        repository(owner: $owner, name: $repo) {
          pullRequest(number: $number) {
            reviewThreads(first: 100, after: $cursor) {
              pageInfo { hasNextPage endCursor }
              nodes {
                isResolved
                comments(first: 1) { nodes { author { login } } }
              }
            }
          }
        }
      }`,
      { owner, repo, number, cursor },
    );
    const connection = repository?.pullRequest?.reviewThreads;
    if (!connection) break;
    threads.push(...connection.nodes);
    if (!connection.pageInfo.hasNextPage) break;
    cursor = connection.pageInfo.endCursor;
  }
  return threads;
}

async function maybeLabelPullRequest({ github, owner, repo, pr, now, core }) {
  const files = await github.paginate(github.rest.pulls.listFiles, { owner, repo, pull_number: pr.number, per_page: 100 });
  if (!needsDeepReview(files)) return false;

  const isBotAuthor = isBotUser(pr.user);
  const [checkRuns, reviewThreads] = await Promise.all([
    listCheckRuns(github, owner, repo, pr.head.sha),
    isBotAuthor ? Promise.resolve([]) : listReviewThreads(github, owner, repo, pr.number),
  ]);
  if (!isReadyForDeepReview({ checkRuns, reviewThreads, isBotAuthor, now })) return false;
  if (!await isStillAt(github, owner, repo, pr)) return false;

  core.info(`Adding deep-review label to #${pr.number}.`);
  await github.rest.issues.addLabels({ owner, repo, issue_number: pr.number, labels: ["deep-review"] });
  return true;
}

// The checks were read for the head the pull request had when it was listed. After a push, the
// label would start a review of a head whose Test hasn't passed; the next run decides that one.
async function isStillAt(github, owner, repo, pr) {
  const { data } = await github.rest.pulls.get({ owner, repo, pull_number: pr.number });
  return data.state === "open" && !data.draft && data.head.sha === pr.head.sha;
}

async function isPullRequestReady({ github, owner, repo, pr, checkRuns, now }) {
  const isBotAuthor = isBotUser(pr.user);
  const reviewThreads = isBotAuthor ? [] : await listReviewThreads(github, owner, repo, pr.number);
  return isReadyForDeepReview({ checkRuns, reviewThreads, isBotAuthor, now });
}

async function toggleDeepReviewLabel(github, owner, repo, number) {
  try {
    await github.rest.issues.removeLabel({ owner, repo, issue_number: number, name: "deep-review" });
  } catch (error) {
    if (error?.status !== 404) throw error;
  } finally {
    await github.rest.issues.addLabels({ owner, repo, issue_number: number, labels: ["deep-review"] });
  }
}

async function compareCommits(github, owner, repo, baseSha, headSha) {
  try {
    const { data } = await github.rest.repos.compareCommitsWithBasehead({
      owner, repo, basehead: `${baseSha}...${headSha}`,
    });
    return data;
  } catch (error) {
    // Force-pushes can make the previously reviewed commit unreachable or uncomparable.
    if (error?.status === 404 || error?.status === 422) return null;
    throw error;
  }
}

// The comparison alone decides unless it includes commits merged in from the base branch; then
// only the pull request's own commits count, reading at most the newest MAX_FOLLOW_UP_COMMITS.
async function ownCommitsNeedFollowUp({ github, owner, repo, pr, reviews, comparison, prFiles, reviewedSha }) {
  const own = ownCommitsIn(comparison, pr.head.sha, reviewedSha);
  if (own.length === (comparison.commits ?? []).length) return true;

  const ownCommitFiles = [];
  for (const ref of own.slice(0, MAX_FOLLOW_UP_COMMITS)) {
    const { data } = await github.rest.repos.getCommit({ owner, repo, ref });
    ownCommitFiles.push(...(data.files ?? []));
    if (needsFollowUpReview({ reviews, headSha: pr.head.sha, comparison, prFiles, ownCommitFiles })) return true;
  }
  return false;
}

async function maybeFollowUpPullRequest({ github, owner, repo, pr, checkRuns, now, core }) {
  const reviews = await github.paginate(github.rest.pulls.listReviews, {
    owner, repo, pull_number: pr.number, per_page: 100,
  });
  const { reviewedCommitCount, lastReviewedSha } = summarizeCodeRabbitReviews(reviews);
  if (reviewedCommitCount === 0 || reviewedCommitCount >= MAX_AUTO_REVIEWS) return false;
  if (!lastReviewedSha || lastReviewedSha === pr.head.sha) return false;

  const [comparison, prFiles] = await Promise.all([
    compareCommits(github, owner, repo, lastReviewedSha, pr.head.sha),
    github.paginate(github.rest.pulls.listFiles, { owner, repo, pull_number: pr.number, per_page: 100 }),
  ]);
  if (!needsFollowUpReview({ reviews, headSha: pr.head.sha, comparison, prFiles })) return false;
  if (!await ownCommitsNeedFollowUp({
    github, owner, repo, pr, reviews, comparison, prFiles, reviewedSha: lastReviewedSha,
  })) return false;

  if (!await isPullRequestReady({ github, owner, repo, pr, checkRuns, now })) return false;
  if (!await isStillAt(github, owner, repo, pr)) return false;

  core.info(`Triggering follow-up CodeRabbit review on #${pr.number}.`);
  await toggleDeepReviewLabel(github, owner, repo, pr.number);
  return true;
}

export async function reconcileWorkflowRun({ github, owner, repo, headSha, now = Date.now(), core }) {
  const pulls = await github.paginate(github.rest.pulls.list, {
    owner, repo, state: "open", sort: "created", direction: "asc", per_page: 100,
  });
  const matching = pulls.filter((pr) => !pr.draft && pr.head.sha === headSha);
  let labeled = 0;
  let followedUp = 0;
  for (const pr of matching) {
    const hasLabel = pr.labels.some((label) => label.name === "deep-review");
    if (!hasLabel) {
      if (await maybeLabelPullRequest({ github, owner, repo, pr, now, core })) labeled++;
      continue;
    }
    const [comments, checkRuns] = await Promise.all([
      github.paginate(github.rest.issues.listComments, { owner, repo, issue_number: pr.number, per_page: 100 }),
      listCheckRuns(github, owner, repo, pr.head.sha),
    ]);
    if (codeRabbitRetryState({ comments, checkRuns, now }) !== "none") continue;
    if (await maybeFollowUpPullRequest({ github, owner, repo, pr, checkRuns, now, core })) followedUp++;
  }
  return { checked: matching.length, labeled, followedUp };
}

export async function sweepOpenPullRequests({ github, owner, repo, now = Date.now(), core }) {
  const pulls = await github.paginate(github.rest.pulls.list, {
    owner, repo, state: "open", sort: "created", direction: "asc", per_page: 100,
  });
  const openReady = pulls.filter((pr) => !pr.draft);
  const triggered = new Map();
  const coolingAuthors = new Set();
  const labeledPulls = [];
  const unlabeledPulls = [];

  for (const pr of openReady) {
    if (pr.labels.some((label) => label.name === "deep-review")) labeledPulls.push(pr);
    else unlabeledPulls.push(pr);
  }

  let retried = 0;
  const followUpCandidates = [];
  for (const pr of labeledPulls) {
    const author = pr.user?.login ?? "";
    const [comments, checkRuns] = await Promise.all([
      github.paginate(github.rest.issues.listComments, { owner, repo, issue_number: pr.number, per_page: 100 }),
      listCheckRuns(github, owner, repo, pr.head.sha),
    ]);
    const state = codeRabbitRetryState({ comments, checkRuns, now });
    if (state === "cooling") {
      coolingAuthors.add(author);
      continue;
    }
    if (state === "none") {
      followUpCandidates.push({ pr, checkRuns });
      continue;
    }
    if (state !== "retry") continue;
    if ((triggered.get(author) ?? 0) >= MAX_TRIGGERS_PER_AUTHOR) continue;
    // The notice can be from an earlier head: CodeRabbit doesn't retry on a push by itself.
    if (!await isPullRequestReady({ github, owner, repo, pr, checkRuns, now })) continue;
    if (!await isStillAt(github, owner, repo, pr)) continue;

    triggered.set(author, (triggered.get(author) ?? 0) + 1);
    retried++;
    core.info(`Asking CodeRabbit again on #${pr.number}.`);
    await toggleDeepReviewLabel(github, owner, repo, pr.number);
  }

  let followedUp = 0;
  for (const { pr, checkRuns } of followUpCandidates) {
    const author = pr.user?.login ?? "";
    if (coolingAuthors.has(author)) continue;
    if ((triggered.get(author) ?? 0) >= MAX_TRIGGERS_PER_AUTHOR) continue;
    if (await maybeFollowUpPullRequest({ github, owner, repo, pr, checkRuns, now, core })) {
      triggered.set(author, (triggered.get(author) ?? 0) + 1);
      followedUp++;
    }
  }

  let labeled = 0;
  for (const pr of unlabeledPulls) {
    const author = pr.user?.login ?? "";
    if (coolingAuthors.has(author)) continue;
    if ((triggered.get(author) ?? 0) >= MAX_TRIGGERS_PER_AUTHOR) continue;
    if (await maybeLabelPullRequest({ github, owner, repo, pr, now, core })) {
      triggered.set(author, (triggered.get(author) ?? 0) + 1);
      labeled++;
    }
  }

  return { retried, followedUp, labeled };
}
