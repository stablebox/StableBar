import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { compare, confirmed, limits, median, table } from "./compare-performance.mjs";

const cost = (instructions, layouts) => ({ instructions, layouts, cpuSeconds: 0.1 });
const report = ({ launch = 5e9, work = 1e9, layouts = 10, memory = 100e6 } = {}) =>
  ({ launch: cost(launch, 4), work: cost(work, layouts), peakMemory: memory });
const reports = (values) => ({ "quiet-updates": [report(values)], popup: [report()] });

test("median ignores one odd run", () => {
  assert.equal(median([3, 90, 4]), 4);
});

test("a build compared with itself is the same", () => {
  const comparison = compare(reports(), reports());
  assert.equal(comparison.verdict, "same");
  assert.deepEqual(comparison.rows.map(({ name }) => name), ["launch", "quiet-updates", "popup"]);
});

test("more work, layouts or memory than its limit is worse, in its row and metric only", () => {
  for (const [metric, values] of [["instructions", { work: 1.05e9 }], ["layouts", { layouts: 14 }], ["peakMemory", { memory: 115e6 }]]) {
    const { verdict, rows } = compare(reports(), reports(values));
    assert.equal(verdict, "worse", metric);
    const row = rows.find(({ name }) => name === "quiet-updates");
    for (const other of Object.keys(limits)) assert.equal(row[other].verdict, other === metric ? "worse" : "same");
    assert.equal(rows.find(({ name }) => name === "popup")[metric].verdict, "same");
  }
});

test("small counts don't fail on a layout or two, and a count from zero does once it's large", () => {
  assert.equal(compare(reports({ layouts: 0 }), reports({ layouts: 2 })).verdict, "same");
  assert.equal(compare(reports({ layouts: 0 }), reports({ layouts: 600 })).verdict, "worse");
});

test("less is better, unless another row is worse", () => {
  assert.equal(compare(reports({ work: 2e9 }), reports()).verdict, "better");
  assert.equal(compare(reports({ work: 2e9 }), reports({ launch: 6e9 })).verdict, "worse");
});

test("only what both measurements found counts", () => {
  const worse = compare(reports(), reports({ work: 2e9 })), same = compare(reports(), reports());
  assert.equal(confirmed(worse, same).verdict, "same");
  assert.equal(confirmed(same, worse).verdict, "same");
  assert.equal(confirmed(worse, worse).verdict, "worse");
});

test("the table names what got worse", () => {
  const text = table({ ...compare(reports(), reports({ work: 1.5e9, layouts: 600 })), mac: "Apple M5, macOS 27.2" });
  assert.match(text, /^quiet-updates +1\.50× +10 → 600 +\d\.\d\d× +work worse, layouts worse$/m);
  assert.match(text, /^popup +1\.00× +10 +1\.00×$/m);
  assert.match(text, /\nWorse: .*\nMeasured on Apple M5, macOS 27\.2\.$/);
});

/** A stand-in for StableBar.app whose --measure FILE prints `values`, or fails with `error`. */
function app(folder, name, values, error) {
  const directory = join(folder, `${name}.app/Contents/MacOS`);
  mkdirSync(directory, { recursive: true });
  const file = join(directory, "StableBar");
  const answer = error ? `echo '${error}' >&2; exit 1` : `echo '${JSON.stringify(report(values))}'`;
  writeFileSync(file, `#!/bin/sh\n[ "$1" = --measure ] && [ -f "$2" ] || { echo "unexpected arguments: $*" >&2; exit 1; }\n${answer}\n`);
  chmodSync(file, 0o755);
  return join(folder, `${name}.app`);
}

test("the exit status says no worse, worse or not measured", () => {
  const folder = mkdtempSync(join(tmpdir(), "compare-performance-"));
  const workloads = join(folder, "performance");
  mkdirSync(workloads);
  writeFileSync(join(workloads, "quiet-updates.json"), "{}");
  const script = fileURLToPath(new URL("./compare-performance.mjs", import.meta.url));
  const base = app(folder, "base", {});
  const status = (head, ...options) => spawnSync(process.execPath, [script, base, head, workloads, ...options], { encoding: "utf8" });
  assert.equal(status(app(folder, "same", {})).status, 0);
  assert.equal(status(app(folder, "worse", { work: 3e9 })).status, 1);
  const virtual = status(app(folder, "virtual", { work: 0 }));
  assert.equal(virtual.status, 2);
  assert.match(virtual.stderr, /real Mac/);
  const broken = status(app(folder, "broken", {}, "quiet-updates.json: no provider"));
  assert.equal(broken.status, 2);
  assert.match(broken.stderr, /no provider/);
  mkdirSync(join(folder, "empty"));
  const empty = spawnSync(process.execPath, [script, base, base, join(folder, "empty")], { encoding: "utf8" });
  assert.equal(empty.status, 2);
  assert.match(empty.stderr, /no workloads/);
  const json = JSON.parse(execFileSync(process.execPath, [script, base, base, workloads, "--json"], { encoding: "utf8" }));
  assert.equal(json.verdict, "same");
});
