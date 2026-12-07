import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";

const source = readFileSync(new URL("../../site/springs.js", import.meta.url), "utf8");

// A page with a clock that moves only when the test says so, and a motion preference it can flip.
function harness({ reduce = false } = {}) {
  let now = 0, frames = [];
  const state = { reduce };
  const window = {};
  const context = {
    window,
    performance: { now: () => now },
    requestAnimationFrame: callback => frames.push(callback),
    matchMedia: () => ({ matches: state.reduce }),
  };
  runInNewContext(source, context);
  const run = (milliseconds, step = 1000 / 60) => {
    for (let spent = 0; spent < milliseconds; spent += step) {
      now += step;
      const pending = frames;
      frames = [];
      for (const frame of pending) frame(now);
    }
  };
  return { springs: window.StableSprings, window, state, run, frames: () => frames.length };
}

test("springSettlesOnItsTarget", () => {
  const { springs, run, frames } = harness();
  const spring = new springs.Spring({ render() {} }, 0);
  spring.to(100);
  assert.equal(frames(), 1);
  run(2000);
  assert.equal(spring.value, 100);
  assert.equal(spring.v, 0);
  assert.equal(frames(), 0);
});

test("retargetKeepsVelocity", () => {
  const { springs, run } = harness();
  const spring = new springs.Spring({ render() {} }, 0);
  spring.to(100);
  run(50);
  const before = spring.v;
  assert.ok(before > 0);
  spring.to(-50);
  assert.equal(spring.v, before);
});

test("rubberStaysUnderItsLimit", () => {
  const { springs } = harness();
  assert.equal(springs.rubber(0, 16), 0);
  assert.ok(springs.rubber(1000, 16) < 16);
  assert.equal(springs.rubber(-40, 16), -springs.rubber(40, 16));
  let last = 0;
  for (let x = 0; x <= 200; x += 5) {
    const y = springs.rubber(x, 16);
    assert.ok(y >= last);
    last = y;
  }
});

test("edgeFrameTrailsItsFarEdge", () => {
  const { springs, run, frames } = harness();
  const start = { left: 0, top: 0, right: 40, bottom: 40 };
  const end = { left: 0, top: 0, right: 300, bottom: 40 };
  const frame = new springs.EdgeFrame();
  frame.jump(start);
  frame.to(end, { from: start });
  const reference = new springs.Spring({ render() {} }, 40, "morph");
  reference.to(300);
  run(50);
  assert.ok(frame.rect.right < reference.value);
  assert.ok(frame.moving);
  run(2000);
  assert.equal(frame.rect.right, 300);
  assert.equal(frame.rect.width, 300);
  assert.ok(!frame.moving);
  assert.equal(frames(), 0);
});

test("reducedMotionJumps", () => {
  const { springs, frames } = harness({ reduce: true });
  let rendered = 0, settled = 0;
  const spring = new springs.Spring({ render() { rendered += 1; }, settled() { settled += 1; } }, 0);
  spring.to(50);
  assert.equal(spring.value, 50);
  assert.equal(frames(), 0);
  assert.equal(rendered, 1);
  assert.equal(settled, 1);
});

test("reducedReadsThePreferenceLive", () => {
  const { springs, state } = harness();
  assert.equal(springs.reduced(), false);
  state.reduce = true;
  assert.equal(springs.reduced(), true);
});

test("aMovingSpringLandsWhenMotionBecomesReduced", () => {
  const { springs, state, run, frames } = harness();
  let settled = 0;
  const spring = new springs.Spring({ render() {}, settled() { settled += 1; } }, 0);
  spring.to(100);
  run(50);
  assert.ok(spring.value > 0 && spring.value < 100);
  state.reduce = true;
  run(1000 / 60);
  assert.equal(spring.value, 100);
  assert.equal(spring.v, 0);
  assert.equal(settled, 1);
  assert.equal(frames(), 0);
});

test("edgeFrameJumpsAndSettlesOnceWhenReduced", () => {
  const { springs, frames } = harness({ reduce: true });
  const frame = new springs.EdgeFrame();
  let updates = 0, settles = 0;
  frame.onUpdate = () => { updates += 1; };
  frame.onSettle = () => { settles += 1; };
  frame.to({ left: 0, top: 0, right: 300, bottom: 40 });
  assert.equal(frame.rect.right, 300);
  assert.equal(updates, 1);
  assert.equal(settles, 1);
  assert.equal(frames(), 0);
});

test("velocityReadsTheLastEightyMilliseconds", () => {
  const { springs, window } = harness();
  const velocity = new springs.Velocity();
  assert.equal(velocity.get(), 0);
  let t = 0;
  const performance = { now: () => t };
  // A pointer that moved 0.1 in 50 ms is going 2 per second.
  const { Velocity } = runInNewContext(`${source}; window.StableSprings`, { window: {}, performance, requestAnimationFrame() {}, matchMedia: () => ({ matches: false }) });
  const v = new Velocity();
  v.reset(0);
  t = 50;
  v.push(0.1);
  assert.ok(Math.abs(v.get() - 2) < 1e-9);
  t = 200;
  assert.equal(v.get(), 0);
  assert.ok(window);
});

test("velocityLeavesOutSamplesFromBeforeAPause", () => {
  let t = 0;
  const { Velocity } = runInNewContext(`${source}; window.StableSprings`, { window: {}, performance: { now: () => t }, requestAnimationFrame() {}, matchMedia: () => ({ matches: false }) });
  const v = new Velocity();
  v.reset(0);
  // a second's pause, then 0.1 in 20 ms: 5 per second, not 0.2 averaged over the pause
  t = 1000;
  v.push(0);
  t = 1020;
  v.push(0.1);
  assert.ok(Math.abs(v.get() - 5) < 1e-9);
  // the first move after a pause counts from where the pointer sat when the window began: 0.3 in 80 ms
  v.reset(0);
  t = 2000;
  v.push(0.3);
  assert.ok(Math.abs(v.get() - 3.75) < 1e-9);
});

test("onlyStableSpringsIsGlobal", () => {
  const { window } = harness();
  assert.deepEqual(Object.keys(window), ["StableSprings"]);
  assert.deepEqual(Object.keys(window.StableSprings).sort(),
    ["EdgeFrame", "Spring", "Ticker", "Velocity", "reduced", "rubber", "smooth"]);
});
