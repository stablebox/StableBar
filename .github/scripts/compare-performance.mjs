// Compares what two builds of StableBar spend on the workloads in `performance`:
//   node compare-performance.mjs BASE.app HEAD.app WORKLOADS [--json]
// scripts/compare-performance.sh builds the two and runs it. It prints a table and a verdict, or both as JSON, and
// exits with 0 when HEAD is no worse, 1 when it's worse, and 2 when it couldn't measure.
import { execFile, execFileSync } from "node:child_process";
import { readdirSync } from "node:fs";
import { basename, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

/** How often each build does each workload. The median of an odd number is one of the runs. */
const rounds = 3;
/** The bar is set up the same way by several workloads: its launch is read from this one. */
const launchFrom = "quiet-updates";
/**
 * What HEAD may spend over BASE before it counts as worse: `ratio` times as much and `least` more, which keeps small
 * counts from failing on one more layout. A build compared with itself stays within 0.2 % on work and 0.5 % on memory.
 */
export const limits = {
  instructions: { ratio: 1.03, least: 20e6 },
  layouts: { ratio: 1.1, least: 3 },
  peakMemory: { ratio: 1.1, least: 4 * 1024 * 1024 },
};

export function median(values) {
  const sorted = [...values].sort((a, b) => a - b);
  return sorted[Math.floor(sorted.length / 2)];
}

const exceeds = (from, to, { ratio, least }) => to > from * ratio && to - from > least;

/** The rows to compare, from each workload's reports by name: the launch, then each workload. */
function measured(reports) {
  const rows = {};
  const row = (runs, part) => ({
    instructions: median(runs.map((run) => run[part].instructions)),
    layouts: median(runs.map((run) => run[part].layouts)),
    peakMemory: median(runs.map((run) => run.peakMemory)),
  });
  if (reports[launchFrom]) rows.launch = row(reports[launchFrom], "launch");
  for (const [name, runs] of Object.entries(reports)) rows[name] = row(runs, "work");
  return rows;
}

/** How HEAD's reports compare with BASE's: a verdict, `worse`, `better` or `same`, over all rows and metrics. */
export function compare(baseReports, headReports) {
  const base = measured(baseReports), head = measured(headReports);
  const rows = Object.keys(base).map((name) => {
    const metrics = Object.fromEntries(Object.keys(limits).map((metric) => {
      const from = base[name][metric], to = head[name][metric];
      const verdict = exceeds(from, to, limits[metric]) ? "worse" : exceeds(to, from, limits[metric]) ? "better" : "same";
      return [metric, { base: from, head: to, verdict }];
    }));
    return { name, ...metrics };
  });
  const verdicts = rows.flatMap((row) => Object.keys(limits).map((metric) => row[metric].verdict));
  return { verdict: ["worse", "better"].find((verdict) => verdicts.includes(verdict)) ?? "same", rows };
}

/** `second` with only the worse and better metrics that `first` found too, so one odd run changes no verdict. */
export function confirmed(first, second) {
  const rows = second.rows.map((row, index) => ({
    ...row,
    ...Object.fromEntries(Object.keys(limits).map((metric) => {
      const agrees = first.rows[index][metric].verdict === row[metric].verdict;
      return [metric, agrees ? row[metric] : { ...row[metric], verdict: "same" }];
    })),
  }));
  const verdicts = rows.flatMap((row) => Object.keys(limits).map((metric) => row[metric].verdict));
  return { verdict: ["worse", "better"].find((verdict) => verdicts.includes(verdict)) ?? "same", rows };
}

/** The Mac and its macOS, since costs that depend on the frames drawn differ between Macs. */
function mac() {
  const read = (command, ...options) => execFileSync(command, options, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
  try {
    return `${read("sysctl", "-n", "machdep.cpu.brand_string")}, macOS ${read("sw_vers", "-productVersion")}`;
  } catch {
    return "unknown";
  }
}

const names = { instructions: "work", layouts: "layouts", peakMemory: "memory" };
const shown = {
  instructions: ({ base, head }) => `${(head / base).toFixed(2)}×`,
  layouts: ({ base, head }) => (base === head ? `${head}` : `${base} → ${head}`),
  peakMemory: ({ base, head }) => `${(head / base).toFixed(2)}×`,
};

/** The comparison as text: one line per row, then the verdict. */
export function table({ verdict, rows, mac }) {
  const line = (cells) => cells.map((cell, index) => (index ? cell.padStart(14) : cell.padEnd(18))).join("").trimEnd();
  const lines = rows.map((row) => {
    const notes = Object.keys(limits).filter((metric) => row[metric].verdict !== "same")
      .map((metric) => `${names[metric]} ${row[metric].verdict}`);
    return line([row.name, ...Object.keys(limits).map((metric) => shown[metric](row[metric]))]) + (notes.length ? `   ${notes.join(", ")}` : "");
  });
  const verdicts = {
    worse: "Worse: this branch costs more than its base in the rows marked above.",
    better: "Better: this branch costs less than its base in the rows marked above, and nowhere more.",
    same: "Same: no difference beyond the noise.",
  };
  return [line(["", ...Object.values(names)]), ...lines, "", verdicts[verdict], ...(mac ? [`Measured on ${mac}.`] : [])].join("\n");
}

const run = promisify(execFile);

async function measure(app, workload) {
  const { stdout } = await run(join(app, "Contents/MacOS/StableBar"), ["--measure", workload], { timeout: 120_000 });
  return JSON.parse(stdout);
}

/** Each workload's reports from both apps. Both do a workload at the same moment, so what else the Mac does hits both alike. */
async function measureBoth(apps, workloads) {
  const reports = apps.map(() => Object.fromEntries(workloads.map(({ name }) => [name, []])));
  for (let round = 0; round < rounds; round++) {
    await Promise.all(workloads.flatMap(({ name, file }) => apps.map(async (app, index) => {
      reports[index][name].push(await measure(app, file));
    })));
  }
  return reports;
}

async function main([base, head, folder, ...options]) {
  const workloads = readdirSync(folder).filter((file) => file.endsWith(".json")).sort()
    .map((file) => ({ name: basename(file, ".json"), file: resolve(folder, file) }));
  if (!workloads.length) throw new Error(`${folder} has no workloads.`);
  const apps = [base, head];
  const reports = await measureBoth(apps, workloads);
  if (reports.some((app) => Object.values(app).flat().some((report) => report.work.instructions === 0))) {
    throw new Error("This Mac doesn't count instructions, as a virtual one doesn't. Run it on a real Mac.");
  }
  let comparison = compare(...reports);
  if (comparison.verdict !== "same") comparison = confirmed(comparison, compare(...await measureBoth(apps, workloads)));
  comparison = { ...comparison, mac: mac() };
  console.log(options.includes("--json") ? JSON.stringify(comparison, null, 2) : table(comparison));
  return comparison.verdict === "worse" ? 1 : 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    process.exitCode = await main(process.argv.slice(2));
  } catch (error) {
    console.error(`Couldn't measure: ${error.stderr?.trim() || error.message}`);
    process.exitCode = 2;
  }
}
