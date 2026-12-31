import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";

const site = new URL("../../site/", import.meta.url);
const read = path => readFileSync(new URL(path, site), "utf8");
const window = {};
for (const file of ["film/story.js", "film/blanket.js"]) runInNewContext(read(file), { window });
const Story = window.StableStory, { Blanket } = window.StableBlanket;
// (what the page's code makes comes from another realm, so it's compared as plain data)
const plain = value => JSON.parse(JSON.stringify(value));
const every = (step, run) => { for (let t = 0; t <= Story.LENGTH; t += step) run(Math.round(t * 1000) / 1000); };

test("captionsFollowOneAnother", () => {
  let end = 0;
  for (const [from, to, words, how = ""] of Story.CAPTIONS) {
    assert.ok(from >= end, `“${words}” starts at ${from}, before ${end}`);
    if (how !== "notes") assert.ok(to - from >= 0.6, `“${words}” is too short to read`);
    assert.ok(["", "small", "big", "sound", "notes"].includes(how), how);
    if (how !== "notes") assert.ok(words.length <= 34, `“${words}” is too long for the hem`);
    end = to;
  }
  assert.ok(end < Story.LENGTH);
  assert.equal(Story.caption(0), null);
  assert.deepEqual(plain(Story.caption(3.5)), { words: "“Good.”", how: "" });
});

test("theLambReadsInItsOwnWords", () => {
  const read = t => Story.caption(t, "lamb")?.words;
  for (const [from, , words, how] of Story.CAPTIONS) {
    const said = read(from);
    if (how === "notes" || words === "knock, knock") { assert.equal(said, words); continue; }
    assert.ok(said.length <= 34, `“${said}” is too long for the hem`);
    // he talks in his sleep; the lamb reads the rest
    if (Story.speaker(from, "lamb") === "keeper") assert.equal(said, words);
    else assert.match(said, /baa/i, words);
  }
  assert.equal(read(1.5), "“Baa-baa-baa-baa baa-baa?”");
  assert.equal(read(47), "“BAA-BAA BAA!”");
  assert.equal(read(3.5), "“Baa.”");
});

test("hisMouthMovesOnlyWhileHeSpeaks", () => {
  every(0.05, t => {
    const mouth = Story.mouth(t);
    assert.ok(mouth >= 0 && mouth <= 1);
    // (or sighs)
    if (mouth < 0.25 || Story.keeper(t).slump) return;
    assert.ok(Story.CAPTIONS.some(([from, to, , how]) => how !== "notes" && t > from - 0.12 && t < to + 0.45), `at ${t}`);
  });
});

test("theLightAndHisMouthLastAsLongAsTheFilm", () => {
  // (a digit lost from either moves everything after it)
  const [light, mouth] = ["LIGHT", "MOUTH"].map(name => [...read("film/story.js").match(new RegExp(`^const ${name} = ([^;]+);`, "m"))[1].matchAll(/'([\da-f ]+)'/g)].map(m => m[1]).join(""));
  assert.equal(light.trim().split(" ").reduce((sum, run) => sum + (Number(run.slice(3)) || 1), 0), Math.ceil(Story.LENGTH * 5));
  assert.equal(mouth.length, Math.floor(Story.LENGTH * 12));
  every(0.1, t => {
    const light = plain(Story.light(t));
    assert.equal(light.length, 3);
    assert.ok(light.every(v => Number.isInteger(v) && v >= 0 && v <= 255) && Math.max(...light) > 60, `at ${t}: ${light}`);
  });
});

test("theClockMovesOnAndPassesMidnightOnce", () => {
  const seen = [];
  every(0.05, t => { const { hm, late } = Story.clock(t); if (seen.at(-1)?.hm !== hm) seen.push({ hm, late }); });
  assert.deepEqual(seen.map(c => c.hm), ["21:40", "21:41", "21:42", "22:57", "22:58", "02:14", "02:15"]);
  assert.deepEqual(seen.map(c => c.late), [false, false, false, false, false, true, true]);
});

test("previousAndNextGoByItsParts", () => {
  const { PARTS, LENGTH, skip } = Story;
  assert.equal(skip(0, 1), PARTS[1]);
  assert.equal(skip(LENGTH - 1, 1), LENGTH);
  assert.equal(skip(PARTS[3] + 5, -1), PARTS[3]);
  assert.equal(skip(PARTS[3] + 1, -1), PARTS[2]);
  assert.equal(skip(0.5, -1), 0);
  assert.equal(Story.time(65.9), "1:05");
  assert.equal(Story.time(LENGTH), "1:56");
});

test("theSheetGoesFromOneStateToTheNext", () => {
  const go = (mode, ...events) => events.reduce((m, event) => Story.next(m, event), mode);
  assert.equal(go("rest", "press"), "load");
  assert.equal(go("rest", "press", "ready"), "play");
  assert.equal(go("play", "wait"), "load");
  assert.equal(go("play", "press"), "pause");
  assert.equal(go("load", "press"), "pause");
  assert.equal(go("play", "end"), "done");
  assert.equal(go("load", "end"), "done");
  assert.equal(go("done", "press"), "load");
  assert.equal(go("load", "error"), "fail");
  assert.equal(go("fail", "press"), "load");
  for (const mode of ["load", "play", "pause", "done", "fail"]) assert.equal(go(mode, "leave"), "rest");
  // late news from the film changes nothing once it's over
  for (const mode of ["rest", "pause", "done", "fail"]) for (const event of ["ready", "wait", "end", "error"]) assert.equal(go(mode, event), mode, `${mode} ${event}`);
  assert.deepEqual(["rest", "load", "play", "pause", "done", "fail"].filter(Story.dark), ["load", "play", "pause", "done"]);
});

test("thePageTriesOnTheSixOthersAndEndsInItsOwn", () => {
  const { NOTES, WARDROBE, outfit } = Story;
  assert.equal(NOTES.length, 9);
  for (const own of WARDROBE) {
    const worn = [...NOTES].map(t => outfit(t + 0.1, own));
    assert.deepEqual([worn[0], worn[4], worn[8]], [null, null, null]);
    const others = worn.filter(Boolean);
    assert.deepEqual([...others].sort(), [...WARDROBE].filter(id => id !== own).sort());
    assert.equal(outfit(NOTES[0] - 0.1, own), null);
    assert.equal(outfit(NOTES[8] + 1, own), null);
  }
});

test("everyoneFollowsTheStory", () => {
  const IDS = plain(Story.IDS), now = t => Object.fromEntries(IDS.map(id => [id, Story.pose(id, t)]));
  // “…Lamb?”: every head turns to the empty box
  assert.ok(IDS.every(id => Story.pose(id, 63.5).turn === 1));
  assert.ok(Story.trip(63.5).gone);
  // at 300% he blows them over
  assert.ok(IDS.every(id => Story.pose(id, 47.3).blow === 1) && Story.lamb(47.3).blow === 1 && Story.gust(47.3) > 0.9);
  // three are counted, and the first in the row has slept through it
  assert.deepEqual(IDS.filter(id => now(80)[id].hoof), ["b1", "b2", "b3"]);
  assert.equal(Story.pose("b0", 80).nap, 1);
  assert.deepEqual([0, 1, 2].map(i => Story.phonePose(i, 80).hoof), [1, 1, 1]);
  // in the end all of them are asleep, and he is; the lamb has its hoof up for another
  assert.ok(IDS.every(id => Story.pose(id, 115.5).nap === 1) && [0, 1, 2].every(i => Story.phonePose(i, 115.5).nap === 1));
  assert.equal(Story.keeper(115.5).nap, 1);
  assert.equal(Story.lamb(115.5).hoof, -1);
  every(0.1, t => {
    for (const how of [...Object.values(now(t)), ...IDS.map(id => Story.pose(id, t, "lamb")), Story.lamb(t), Story.keeper(t)]) for (const [what, v] of Object.entries(how)) {
      if (typeof v === "number") assert.ok(Number.isFinite(v) && Math.abs(v) <= (what === "dx" || what === "reach" ? 60 : 1), `${what} ${v} at ${t}`);
    }
  });
});

test("theSheetFallsOverThemAndIsHungUpAgain", () => {
  const ground = 753, hung = (i, j) => [40 + 909 * i, 80 + 583 * j], at = (i, j) => [20 + 850 * i, -30 + 440 * j];
  // (two of them, one behind the other)
  const over = (x, z) => 80 * Math.max(...[[250, 60], [600, 330]].map(([X, Z]) => Math.exp(-((x - X) ** 2 + (z - Z) ** 2) / 1200)));
  const far = (cloth, where) => { let most = 0; cloth.each((n, i, j) => { const [x, y, z] = where(i, j); most = Math.max(most, Math.hypot(cloth.x[n] - x, cloth.y[n] - y, cloth.z[n] - z)); }); return most; };
  const run = (cloth, done, dt) => { let time = 0; while (!done() && time < 6) { cloth.move(dt); time += dt; assert.ok(cloth.mesh.y.every(Number.isFinite)); } return time; };
  // on a screen that keeps up, and on one that doesn't
  for (const [pegs, dt] of [[8, 1 / 60], [5, 0.1]]) {
    const cloth = new Blanket({ hung, lying: { at, over, high: 99 }, pegs, k: 1, ground });
    assert.ok(run(cloth, () => cloth.lies, dt) < 3, "it comes down");
    run(cloth, () => cloth.since > 1, dt);
    const off = far(cloth, (i, j) => { const [x, z] = at(i, j); return [x, ground, z]; });
    assert.ok(off < 40, `it lies ${off} from where they are`);
    assert.ok(cloth.mesh.y.every((y, n) => ground - y > over(cloth.mesh.x[n], cloth.mesh.z[n]) - 12), "it lies over their backs");
    const still = cloth.mesh.y.slice();
    cloth.move(dt);
    assert.ok(still.every((y, n) => y === cloth.mesh.y[n]), "it doesn't stir once it's down");
    cloth.raise();
    assert.ok(run(cloth, () => cloth.hangs, dt) < 1.31, "it goes back up");
    assert.ok(far(cloth, (i, j) => [...hung(i, j), 0]) < 1, `it hangs ${far(cloth, (i, j) => [...hung(i, j), 0])} from its line`);
  }
});

test("theLambGoesInAndComesBack", () => {
  const { trip } = Story;
  assert.equal(trip(50), null);
  assert.equal(trip(68), null);
  const legs = [];
  every(0.02, t => { const at = trip(t); if (at && legs.at(-1) !== at.hop) legs.push(at.hop); if (at) assert.ok(at.k >= 0 && at.k <= 1); });
  assert.deepEqual(legs, ["down", "in", "out", "up"]);
});

test("whatHeSaysWhileKeptWaitingIsInTheRecording", () => {
  const voice = readFileSync(new URL("film/waiting.m4a", site));
  // (an MPEG-4 file's header has its length, in units of its own)
  const header = voice.indexOf("mvhd") + 4, length = voice.readUInt32BE(header + 16) / voice.readUInt32BE(header + 12);
  let cut = 0;
  for (const { how, flock = {}, words = "", asks = "", aloud } of plain(Story.ASIDES).flat()) {
    assert.ok(words.length <= 34, `“${words}” is too long for the hem`);
    assert.ok(Object.keys(how).every(part => ["up", "low", "nap", "face"].includes(part)), `${Object.keys(how)}`);
    assert.ok(Object.keys(flock).every(part => ["turn", "wide", "ears", "nod"].includes(part)), `${Object.keys(flock)}`);
    if (!aloud) continue;
    const [from, lasts] = aloud, said = asks || words;
    assert.ok(from >= cut && from + lasts <= length, `“${said}” is a piece of its own in the recording`);
    cut = from + lasts;
    // his mouth moves when he speaks, and only then
    const speaks = Array.from({ length: 10 }, (_, i) => Story.mutter(from + i * 0.08)).some(open => open > 0.5);
    if (!how.nap) assert.equal(speaks, !asks, `“${said}” moves his mouth`);
  }
});

test("keptWaitingHeSpeaksInAnyOrderAndNodsOff", () => {
  const asides = plain(Story.ASIDES), all = asides.map((_, n) => n), orders = new Set();
  for (let seed = 1; seed <= 300; seed++) {
    let n = seed;
    const random = () => (n = (n * 16807) % 2147483647) / 2147483647, plan = (...heard) => plain(Story.waiting(heard, random));
    const order = steps => steps.filter(step => "begins" in step).map(step => step.begins);
    random();
    const steps = plan();
    orders.add(order(steps).join());
    // each of them once and whole, with a long quiet before it, and nothing over something else
    assert.deepEqual([...order(steps)].sort(), all);
    let time = 0, quiet = 0;
    steps.forEach(({ after, begins, aloud, words, asks }, i) => {
      time += after;
      if (begins !== undefined) {
        assert.deepEqual(steps.slice(i, i + asides[begins].length).map(step => step.words), asides[begins].map(step => step.words));
        assert.ok(time - quiet >= (i ? 13 : 8), `only ${time - quiet} s of quiet before “${asks || words}”`);
      }
      if (aloud) { assert.ok(time >= quiet, `“${asks || words}” waits for what was said before`); quiet = time + aloud[1]; }
    });
    // in the end he's asleep and says nothing
    assert.deepEqual(steps.at(-1), { after: 25, how: { nap: 1 }, words: "" });
    // the next time, what wasn't heard comes first, and he never starts with what he said last
    assert.deepEqual(order(plan(2, 0)).slice(0, 2).sort(), [1, 3]);
    assert.equal(order(plan(2, 0, 3, 1)).at(-1), 1);
  }
  assert.equal(orders.size, 24);
});

// where the page's drawing puts its lighthouse: [window, height, bar, lamp x, y and radius, upright]
const WINDOWS = [
  [1280, 720, 40, 992, 141.2, 15, 0], [1280, 800, 40, 992, 153, 16.8, 0], [1440, 900, 40, 1116, 167.9, 19, 0], [1920, 1080, 40, 1488, 194.7, 23, 0], [2560, 1440, 40, 1984, 247.6, 30.9, 0],
  [3440, 1440, 40, 2666, 247.6, 30.9, 0], [1440, 600, 40, 1116, 123.6, 12.4, 0], [1024, 768, 40, 793.6, 148.1, 16.1, 0], [900, 700, 40, 697.5, 138, 14.6, 0], [720, 600, 40, 558, 123.1, 12.4, 0], [1100, 1100, 40, 852.5, 249.7, 20.5, 0],
  [320, 568, 40, 230.4, 96.8, 11.5, 1], [360, 640, 40, 259.2, 104, 13, 1], [390, 844, 40, 280.8, 124.4, 14, 1], [430, 932, 40, 309.6, 133.2, 15.5, 1], [820, 1180, 40, 590.4, 158, 22, 1],
];

test("theStageFitsEveryWindow", () => {
  for (const [W, H, top, x, y, r, upright] of WINDOWS) for (const fit of upright ? [H, H - 80] : [H]) {
    const lamp = { x, y, r }, R = plain(Story.layout({ W, H, top, lamp, portrait: Boolean(upright), fit })), name = `${W} × ${H} (${fit})`;
    const { box, keeper } = R, hem = R.y + R.h + R.hem;
    assert.ok(Math.abs(R.w / R.h - 16 / 9) < 1e-6);
    assert.ok(R.x - R.m >= 0 && R.x + R.w + R.m <= W, `${name}: the sheet is inside the window`);
    assert.ok(R.y - R.m > top, `${name}: and under the bar`);
    // the lamp shines past it
    if (upright) assert.ok(R.y - R.m > lamp.y + r * 0.8, `${name}: the lamp is above the sheet`);
    else assert.ok(R.x + R.w + R.m < lamp.x - 2 * r, `${name}: the lamp is beside the sheet`);
    assert.equal(R.seats.length, upright ? 3 : 11);
    for (const seat of R.seats) {
      assert.ok(seat.x > 0 && seat.x < W && seat.y <= fit, `${name}: ${seat.id} is in view`);
      assert.ok(seat.y > hem, `${name}: ${seat.id} sits in front of the sheet`);
    }
    for (const [who, at, half] of [["the lamb's box", box, 32 * box.k], ["the keeper", keeper, 14 * keeper.u]]) assert.ok(at.x - half > 0 && at.x + half < W && at.y <= fit, `${name}: ${who} is in view`);
    // the button and the words are big enough to hit and to read
    assert.ok(R.w >= 240 && R.text >= 13, name);
  }
});

test("everyThemeKnowsEverySection", () => {
  const states = JSON.parse(read("scene.js").match(/^const STATES = (\[.*\]);/m)[1].replaceAll("'", '"'));
  const sections = [...read("index.html").matchAll(/ data-state="(\w+)"/g)].map(m => m[1]);
  for (const state of sections) assert.ok(states.includes(state), state);
  // (Notch has a caption for each)
  const captions = read("styles/cartoon.js").match(/^const CAPTIONS = \{\n([\s\S]*?)^\};/m)[1];
  for (const state of states) assert.match(captions, new RegExp(`^  ${state}: `, "m"));
  const themes = read("scene.js").match(/^const THEMES = \{\n([\s\S]*?)^\};/m)[1];
  for (const id of Story.WARDROBE) assert.match(themes, new RegExp(`^  '?${id}'?: `, "m"));
});

test("theFilmLoadsOnlyWhenPlayed", () => {
  const html = read("index.html"), cinema = read("film/cinema.js");
  assert.doesNotMatch(html, /<video|<audio|preload[^>]*\.m(p4|4a)/);
  const place = file => { const at = html.indexOf(`src="${file}"`); assert.ok(at >= 0, file); return at; };
  for (const file of ["film/story.js", "film/blanket.js", "film/stage.js", "film/cinema.js"]) {
    assert.ok(existsSync(new URL(file, site)));
    assert.ok(place(file) < place("main.js"), file);
  }
  for (const [, file] of cinema.matchAll(/'(film\/[\w-]+\.m(?:p4|4a))'/g)) assert.ok(existsSync(new URL(file, site)), file);
  assert.match(cinema, /preload: 'none'/);
});

test("nothingInTheCinemaHidesOneOfItsMethods", () => {
  const body = read("film/cinema.js").match(/^class Cinema \{\n([\s\S]*?)^\}/m)[1];
  const methods = new Set([...body.matchAll(/^  (?:get )?(\w+)\(.*\{/gm)].map(m => m[1]));
  const values = [...body.matchAll(/this\.(\w+) (?:\|\|)?= /g), ...body.match(/Object\.assign\(this, \{(.*?)\}\)/)[1].matchAll(/(\w+)(?=[:,]| *$)/g)].map(m => m[1]);
  assert.ok(methods.has("key") && values.includes("mode"));
  for (const name of values) assert.ok(!methods.has(name), name);
});
