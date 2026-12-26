// Dates each source file by its contents. A checkout dates every file now, so the build restored from
// the cache would compile them all again; this way only the files whose contents changed look changed.
import { execFileSync } from "node:child_process";
import { utimesSync } from "node:fs";

const files = execFileSync("git", ["ls-files", "--stage", "-z", "Sources", "Tests", "Package.swift", "Package.resolved"], { encoding: "utf8" });
for (const [, hash, path] of files.matchAll(/\d+ (\w+) \d\t([^\0]+)\0/g)) {
  const date = 1e9 + parseInt(hash.slice(0, 7), 16);
  utimesSync(path, date, date);
}
