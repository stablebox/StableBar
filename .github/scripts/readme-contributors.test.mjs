import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { END, START, pickContributors, renderAvatars, replaceAvatars, updateReadme } from "./readme-contributors.mjs";

const user = (login, contributions) => ({ login, type: "User", contributions });

test("orders people by contributions and keeps GitHub's order for ties", () => {
  const logins = pickContributors([user("a", 5), user("b", 1), user("c", 9), user("d", 1)]);
  assert.deepEqual(logins, ["c", "a", "b", "d"]);
});

test("leaves out bots, release automation and malformed logins", () => {
  const logins = pickContributors([
    user("M4n0x", 10),
    { login: "dependabot[bot]", type: "Bot", contributions: 4 },
    user("semantic-release-bot", 20),
    user('x"><script>', 3),
    { type: "Anonymous", contributions: 2 },
  ]);
  assert.deepEqual(logins, ["M4n0x"]);
});

test("counts a second account under the first one", () => {
  const logins = pickContributors([user("albucci", 4), user("MaHofseth", 3), user("alexandrebucci", 1)]);
  assert.deepEqual(logins, ["albucci", "MaHofseth"]);
});

test("shows the main account even when only the second one is listed", () => {
  assert.deepEqual(pickContributors([user("alexandrebucci", 1)]), ["albucci"]);
});

test("replaces only what is between the markers", () => {
  const readme = `# Title\n\n${START}\n<p>\n  old\n</p>\n${END}\n\nAfter.\n`;
  const updated = replaceAvatars(readme, ["a", "b"]);
  assert.equal(updated, `# Title\n\n${START}\n${renderAvatars(["a", "b"])}\n${END}\n\nAfter.\n`);
  assert.equal(replaceAvatars(updated, ["a", "b"]), updated);
});

test("refuses a README without markers or an empty list", () => {
  assert.throws(() => replaceAvatars("# Title\n", ["a"]), /needs/);
  assert.throws(() => replaceAvatars(`${END}\n${START}\n`, ["a"]), /needs/);
  assert.throws(() => replaceAvatars(`${START}\n${END}\n`, []), /no contributors/);
});

test("draws each avatar as a linked 48-point image", () => {
  assert.equal(
    renderAvatars(["Seb-GRAF"]),
    '<p>\n  <a href="https://github.com/Seb-GRAF"><img src="https://github.com/Seb-GRAF.png?size=96" width="48" height="48" alt="Seb-GRAF"></a>\n</p>',
  );
});

test("the README in the repository matches what the workflow writes for its own list", () => {
  const readme = readFileSync(new URL("../../README.md", import.meta.url), "utf8");
  const block = readme.slice(readme.indexOf(START) + START.length, readme.indexOf(END));
  const logins = [...block.matchAll(/alt="([^"]+)"/g)].map((match) => match[1]);
  assert.ok(logins.length > 0);
  assert.equal(replaceAvatars(readme, logins), readme);
});

test("updateReadme writes the file only when the list changed", async () => {
  const path = join(mkdtempSync(join(tmpdir(), "readme-contributors-")), "README.md");
  writeFileSync(path, `${START}\n${END}\n`);
  const listed = [user("a", 2), user("b", 1)];
  const github = {
    rest: { repos: { listContributors: "listContributors" } },
    paginate: async (method, params) => {
      assert.equal(method, "listContributors");
      assert.deepEqual(params, { owner: "stablebox", repo: "StableBar", per_page: 100 });
      return listed;
    },
  };
  const context = { repo: { owner: "stablebox", repo: "StableBar" } };
  const core = { info() {} };

  assert.equal(await updateReadme({ github, context, core, path }), true);
  assert.equal(readFileSync(path, "utf8"), `${START}\n${renderAvatars(["a", "b"])}\n${END}\n`);
  assert.equal(await updateReadme({ github, context, core, path }), false);
});
