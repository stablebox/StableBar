import { test } from "node:test";
import assert from "node:assert/strict";
import { rerunUnacquired } from "./rerun-unacquired.mjs";

const run = { id: 7, run_attempt: 1, run_number: 40, workflow_id: 3, event: "pull_request", head_branch: "fix/clock", head_repository: { id: 1, owner: { login: "stablebox" } } };
const unacquired = "The job was not acquired by Runner of type hosted even after multiple attempts";

/** Reruns `run` against jobs given as [name, conclusion, annotation], beside the branch's `others` and `open` pull requests. */
async function rerun(jobs, others = [], open = [{ number: 12 }]) {
  const reruns = [];
  const github = {
    paginate: (method, parameters) => method(parameters),
    rest: {
      actions: {
        listJobsForWorkflowRunAttempt: async () => jobs.map(([name, conclusion], id) => ({ id, name, conclusion })),
        listWorkflowRuns: async () => ({ data: { workflow_runs: [run, ...others] } }),
        reRunWorkflowFailedJobs: async ({ run_id }) => reruns.push(run_id),
      },
      pulls: { list: async () => ({ data: open }) },
      checks: { listAnnotations: async ({ check_run_id }) => [{ message: jobs[check_run_id][2] }] },
    },
  };
  await rerunUnacquired({ github, owner: "stablebox", repo: "StableBar", run });
  return reruns;
}

test("a run whose only unfinished jobs never got a runner runs them again", async () => {
  assert.deepEqual(await rerun([["Commit messages", "success"], ["Test", "cancelled", unacquired], ["Draw screens", "skipped"]]), [7]);
});

test("a run with a real failure stays failed", async () => {
  assert.deepEqual(await rerun([["Test", "failure", "Process completed with exit code 1."], ["Build release", "cancelled", unacquired]]), []);
});

test("a run whose pull request merged or closed stays failed", async () => {
  assert.deepEqual(await rerun([["Draw screens", "cancelled", unacquired]], [], []), []);
});

test("a run stays failed once a newer push has its own, but not for a fork's branch of the same name", async () => {
  const jobs = [["Test", "cancelled", unacquired]];
  assert.deepEqual(await rerun(jobs, [{ ...run, id: 8, run_number: 41 }]), []);
  assert.deepEqual(await rerun(jobs, [{ ...run, id: 8, run_number: 41, head_repository: { id: 2 } }]), [7]);
});
