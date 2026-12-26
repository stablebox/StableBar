// Reruns a CI run whose jobs never got a Mac: when GitHub is short of them, it fails a job after about
// 15 minutes in the queue. .github/workflows/rerun-unacquired.yml runs the default branch's copy of
// this module, so a pull request never runs its own.

/** Reruns `run`'s jobs without a runner, and says what it did. */
export async function rerunUnacquired({ github, owner, repo, run }) {
  const jobs = await github.paginate(github.rest.actions.listJobsForWorkflowRunAttempt, {
    owner, repo, run_id: run.id, attempt_number: run.run_attempt, per_page: 100,
  });
  for (const job of jobs.filter(({ conclusion }) => conclusion !== "success" && conclusion !== "skipped")) {
    const annotations = await github.paginate(github.rest.checks.listAnnotations, { owner, repo, check_run_id: job.id, per_page: 100 });
    if (!annotations.some(({ message }) => message.startsWith("The job was not acquired by Runner"))) {
      return `Left alone: ${job.name} ended with ${job.conclusion} for another reason.`;
    }
  }
  if (run.event === "pull_request") {
    const { data: open } = await github.rest.pulls.list({ owner, repo, state: "open", head: `${run.head_repository.owner.login}:${run.head_branch}` });
    if (open.length === 0) return "Left alone: its pull request is closed.";
  }
  // A rerun joins its branch's concurrency group, where it would cancel the run of a newer push.
  const { data } = await github.rest.actions.listWorkflowRuns({
    owner, repo, workflow_id: run.workflow_id, event: run.event, branch: run.head_branch, per_page: 100,
  });
  if (data.workflow_runs.some((other) => other.head_repository?.id === run.head_repository.id && other.run_number > run.run_number)) {
    return "Left alone: a newer push has its own run.";
  }
  await github.rest.actions.reRunWorkflowFailedJobs({ owner, repo, run_id: run.id });
  return `Started attempt ${run.run_attempt + 1}.`;
}
