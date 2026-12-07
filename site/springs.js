/* The springs behind the bar demo's motion: the app's Lively feel (response 0.34, damping 0.64) on a requestAnimationFrame
   clock that sleeps while nothing moves. A classic script: it defines window.StableSprings and nothing else. */
(() => {
"use strict";
const RESPONSE = 0.34, DAMPING = 0.64;
const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
/* Resistance past an edge: grows ever slower toward `d`, like stretching rubber. */
const rubber = (x, d, c = 0.55) => Math.sign(x) * (1 - 1 / (Math.abs(x) * c / d + 1)) * d;
const smooth = x => { const t = clamp(x, 0, 1); return t * t * (3 - 2 * t); };
/* Read each time, so the page follows a change of the setting mid-session. */
const reduced = () => { try { return matchMedia("(prefers-reduced-motion: reduce)").matches; } catch { return false; } };

// Each role scales the response, adds to the damping (z) or fixes it (fz).
const ROLES = {
  snap: { r: 1, z: 0 }, press: { r: 0.55, z: 0.12 }, morph: { r: 1.1, z: 0.06 },
  lead: { r: 0.72, z: 0.1 }, trail: { r: 1.3, z: 0 }, draw: { r: 0.9, z: 0.18 },
  roll: { r: 0.55, fz: 0.86 }, quick: { r: 0.3, fz: 1 },
};
function params(role) {
  let response, zeta;
  if (role === "follow") { response = 0.05 + RESPONSE * 0.1; zeta = 1; }
  else { const R = ROLES[role]; response = RESPONSE * R.r; zeta = R.fz ?? Math.min(1, DAMPING + R.z); }
  const w = 2 * Math.PI / response;
  return { k: w * w, c: 2 * zeta * w };
}

const Ticker = {
  springs: new Set(), dirty: new Set(), tasks: new Set(), raf: 0, last: 0, depth: 0, busy: false,
  wake() { if (!this.raf) { this.last = performance.now(); this.raf = requestAnimationFrame(t => this.tick(t)); } },
  add(s) { this.springs.add(s); this.wake(); },
  mark(owner) { this.dirty.add(owner); this.wake(); },
  task(fn) { this.tasks.add(fn); this.wake(); },
  /* An owner whose spring jumped draws at once, or with the rest of the batch or frame it jumped in. */
  touch(owner) {
    if (this.busy || this.depth) this.dirty.add(owner);
    else owner.render?.();
  },
  /* Draws each owner once after `fn`, however many of its springs jumped. */
  batch(fn) {
    this.depth++;
    try { fn(); } finally { this.depth--; }
    if (this.depth) return;
    const owners = [...this.dirty];
    this.dirty.clear();
    for (const o of owners) o.render?.();
  },
  tick(now) {
    this.raf = 0;
    const dt = Math.min(Math.max(now - this.last, 0) / 1000, 1 / 24);
    this.last = now;
    this.busy = true;
    try {
      for (const t of this.tasks) if (t(dt) === false) this.tasks.delete(t);
      const isReduced = reduced(), cache = new Map(), n = Math.max(1, Math.ceil(dt * 600)), h = dt / n;
      for (const s of [...this.springs]) {
        // the preference turned on mid-flight: land at once, as `to` would have
        if (isReduced) { s.value = s.target; s.v = 0; } else {
          let p = cache.get(s.role); if (!p) cache.set(s.role, p = params(s.role));
          for (let i = 0; i < n; i++) { const a = -p.k * (s.value - s.target) - p.c * s.v; s.v += a * h; s.value += s.v * h; }
        }
        if (Math.abs(s.value - s.target) < s.eps && Math.abs(s.v) < s.eps * 10) {
          s.value = s.target; s.v = 0; this.springs.delete(s); s.owner.settled?.(s);
        }
        this.dirty.add(s.owner);
      }
      const owners = [...this.dirty]; this.dirty.clear();
      for (const o of owners) o.render?.();
    } finally { this.busy = false; }
    if (this.springs.size || this.tasks.size || this.dirty.size) this.wake();
  },
};

/* A value that moves toward its target like a mass on a spring, keeping its speed when the target changes.
   The owner's render() draws it; settled(spring) runs when it arrives. When motion is reduced it jumps instead. */
class Spring {
  constructor(owner, value = 0, role = "snap", eps = 0.001) { Object.assign(this, { owner, value, target: value, v: 0, role, eps }); }
  to(target, v) {
    if (reduced()) { this.jump(target); this.owner.settled?.(this); return this; }
    this.target = target;
    if (v !== undefined) this.v = v;
    Ticker.add(this);
    return this;
  }
  jump(value) { this.value = this.target = value; this.v = 0; Ticker.springs.delete(this); Ticker.touch(this.owner); return this; }
  kick(v) { if (!reduced()) { this.v += v; Ticker.add(this); } return this; }
  get moving() { return Ticker.springs.has(this); }
}

/* Pointer speed in units per second, from the last 80 ms of samples, as the app measures it. */
class Velocity {
  reset(x) { this.s = [[performance.now(), x]]; }
  push(x) { const t = performance.now(); (this.s ||= []).push([t, x]); while (this.s.length > 2 && t - this.s[0][0] > 80) this.s.shift(); }
  get() {
    const a = this.s?.[0], b = this.s?.[this.s.length - 1];
    if (!a || performance.now() - b[0] > 60) return 0;
    // a sample older than the window is the last one before a pause: the pointer stayed there until the window began
    const dt = (b[0] - Math.max(a[0], b[0] - 80)) / 1000;
    return dt > 0.008 ? (b[1] - a[1]) / dt : 0;
  }
}

/* Four springs for the four edges of a frame that grows from one rectangle into another. An edge that travels far
   trails, so the frame stretches on its way. onUpdate runs once after all four have moved; onSettle once after `to`. */
class EdgeFrame {
  constructor() {
    this.onUpdate = null; this.onSettle = null; this.pending = false; this.changing = false;
    const owner = { render: () => this.onUpdate?.(this), settled: () => { if (!this.changing) this.settleIfIdle(); } };
    this.edges = [0, 1, 2, 3].map(() => new Spring(owner, 0, "morph", 0.1));
  }
  get rect() {
    const [left, top, right, bottom] = this.edges.map(e => e.value);
    return { left, top, right, bottom, width: Math.max(0, right - left), height: Math.max(0, bottom - top) };
  }
  get moving() { return this.edges.some(e => e.moving); }
  static sides(r) { return [r.left, r.top, r.right, r.bottom]; }
  jump(rect) {
    this.pending = false;
    const to = EdgeFrame.sides(rect);
    Ticker.batch(() => this.edges.forEach((e, i) => e.jump(to[i])));
  }
  to(rect, { role, from } = {}) {
    const to = EdgeFrame.sides(rect), origin = from && EdgeFrame.sides(from);
    this.pending = true; this.changing = true;
    try {
      Ticker.batch(() => this.edges.forEach((e, i) => {
        if (role) e.role = role; else if (origin) e.role = Math.abs(to[i] - origin[i]) > 40 ? "trail" : "morph";
        e.to(to[i]);
      }));
    } finally { this.changing = false; }
    this.settleIfIdle();
  }
  settleIfIdle() {
    if (!this.pending || this.moving) return;
    this.pending = false;
    this.onSettle?.(this);
  }
}

window.StableSprings = { Spring, Ticker, Velocity, EdgeFrame, rubber, smooth, reduced };
})();
