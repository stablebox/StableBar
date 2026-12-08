// Decides when a pull request gets the deep-review label, which starts a CodeRabbit review, and when
// to retry after CodeRabbit's hourly limit holds a review back. .github/workflows/deep-review.yml
// runs the default branch's copy of this module, so a pull request never runs its own.
import { readFileSync } from "node:fs";
import { matchesGlob } from "node:path";

export const deepReviewPaths = readFileSync(new URL("../deep-review-paths", import.meta.url), "utf8")
  .trim()
  .split("\n")
  .filter(Boolean);

export const LINE_THRESHOLD = 400;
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

// CodeRabbit answers a label it acts on by reviewing, which removes the notice, or by rewriting the
// notice with a new wait. A notice older than the label means CodeRabbit let the label pass, as it
// does on a pull request it has already reviewed, so adding the label again would change nothing.
function codeRabbitRetryState({ comments, checkRuns = [], now, lastLabeledAt = -Infinity }) {
  const crRun = latestCheckRun(checkRuns, (run) => run.app?.slug === "coderabbitai");
  if (crRun && (crRun.status === "queued" || crRun.status === "in_progress")) return "active";
  if (crRun && crRun.status === "completed" && crRun.conclusion === "success") return "reviewed";

  const comment = latestRateLimitComment(comments);
  if (!comment) return "none";

  const noticedAt = Date.parse(comment.updated_at);
  if (noticedAt <= lastLabeledAt) return "passed";
  return now - noticedAt >= parseRetryWaitMs(comment.body) ? "retry" : "cooling";
}

// Whether to add the label anew, which asks CodeRabbit again once its cooldown expires.
// CodeRabbit edits one summary comment per pull request and removes the rate-limit notice once a review runs.
export function needsRetry({ comments, checkRuns = [], now, lastLabeledAt }) {
  return codeRabbitRetryState({ comments, checkRuns, now, lastLabeledAt }) === "retry";
}

export function isRateLimitCooling({ comments, checkRuns = [], now }) {
  return codeRabbitRetryState({ comments, checkRuns, now }) === "cooling";
}

async function listCheckRuns(github, owner, repo, ref) {
  return github.paginate(github.rest.checks.listForRef, { owner, repo, ref, per_page: 100 });
}

async function lastDeepReviewLabelAt(github, owner, repo, number) {
  const events = await github.paginate(github.rest.issues.listEvents, { owner, repo, issue_number: number, per_page: 100 });
  let latest = -Infinity;
  for (const event of events) {
    if (event.event !== "labeled" || event.label?.name !== "deep-review") continue;
    const createdAt = Date.parse(event.created_at ?? "");
    if (createdAt > latest) latest = createdAt;
  }
  return latest;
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

export async function reconcileWorkflowRun({ github, owner, repo, headSha, now = Date.now(), core }) {
  const pulls = await github.paginate(github.rest.pulls.list, {
    owner, repo, state: "open", sort: "created", direction: "asc", per_page: 100,
  });
  const matching = pulls.filter((pr) => !pr.draft && pr.head.sha === headSha
    && !pr.labels.some((label) => label.name === "deep-review"));
  let labeled = 0;
  for (const pr of matching) {
    if (await maybeLabelPullRequest({ github, owner, repo, pr, now, core })) labeled++;
  }
  return { checked: matching.length, labeled };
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
    if (state !== "retry") continue;
    if ((triggered.get(author) ?? 0) >= MAX_TRIGGERS_PER_AUTHOR) continue;
    const lastLabeledAt = await lastDeepReviewLabelAt(github, owner, repo, pr.number);
    if (!needsRetry({ comments, checkRuns, now, lastLabeledAt })) continue;
    // The notice can be from an earlier head: CodeRabbit doesn't retry on a push by itself.
    if (!await isPullRequestReady({ github, owner, repo, pr, checkRuns, now })) continue;
    if (!await isStillAt(github, owner, repo, pr)) continue;

    triggered.set(author, (triggered.get(author) ?? 0) + 1);
    retried++;
    core.info(`Asking CodeRabbit again on #${pr.number}.`);
    await toggleDeepReviewLabel(github, owner, repo, pr.number);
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

  return { retried, labeled };
}
