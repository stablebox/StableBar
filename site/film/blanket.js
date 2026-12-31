/* The bed sheet off its line. Once the story is over its pegs let go, from the ends to the middle, a breath of air
   carries it forward, and it comes down over the flock; for another showing it's pulled up and pegged back. A cloth in
   three dimensions: a few points that hang from each other, moved on in even steps, so it falls the same on every
   screen and a test can watch it fall (.github/scripts/site-film.test.mjs), and between them a finer one, gathered into
   folds and laid over whoever is under it. Only numbers: stage.js says where it hangs and lies and draws it, and
   cinema.js moves it on. */
(() => {
'use strict';
// (each peg holds a point of its own: eight of them, or five on a phone)
const COLS = 29, ROWS = 15, WIDE = COLS * 2 - 1, DEEP = ROWS * 2 - 1, STEP = 1 / 120;
// the hill is seen from a little above: how far down the screen something is that's this much nearer
const TILT = 0.3;
// when the first peg lets go, how long after each other they do, and how much longer the last one holds on, in seconds
const FIRST = 0.35, NEXT = 0.06, LAST = 0.14;
// how long it takes to be pulled up, and when each end of it is back on its peg
const UP = 1.2, PEGGED = [0.5, 0.72];
const lerp = (a, b, t) => a + (b - a) * t;
const clamp = x => Math.max(0, Math.min(1, x));
const smooth = (a, b, x) => { const t = clamp((x - a) / (b - a)); return t * t * (3 - 2 * t); };
// the larger of two heights, rounded where they meet
const over = (a, b, r) => { const e = Math.max(0, r - Math.abs(a - b)) / r; return Math.max(a, b) + e * e * r / 4; };

/* When each of `n` pegs lets go: the one that holds on is right of the middle */
function letGo(n) {
  const last = n >> 1, order = Array.from({ length: n }, (_, i) => i).sort((a, b) => Math.abs(b - last) - Math.abs(a - last) || a - b);
  return order.reduce((at, peg, k) => { at[peg] = FIRST + k * NEXT + (peg === last ? LAST : 0); return at; }, []);
}
/* The odd ones of `n` points, `step` apart in `a`: each on the curve through the four around it */
function between(a, at, step, n) {
  for (let q = 1; q < n; q += 2) {
    const b = a[at + (q - 1) * step], c = a[at + (q + 1) * step], before = q > 1 ? a[at + (q - 3) * step] : 2 * b - c, after = q < n - 2 ? a[at + (q + 3) * step] : 2 * c - b;
    a[at + q * step] = (9 * (b + c) - before - after) / 16;
  }
}

/* `hung` says where a point is on the line: [x, y] for a column and a row, each from 0 to 1. `lying` is where it lies:
   { at, over, high }, `at` the same but [x, z], z how much nearer than the line, `over` how high the backs under it are at an
   x and a z, and `high` the highest of them. `ground` is the ground's y under the line, and `k` how wide the sheet is, in
   the storyboard's 880 pixels. It's `flown` once the last peg has let go, it `lies` once it's down, and it's on its way
   `up` once it's raised, `t` seconds after each began. Its points are x, y and z; `mesh` has the finer ones, WIDE by
   DEEP, to draw. */
class Blanket {
  constructor({ hung, lying, pegs, k, ground }) {
    Object.assign(this, { hung, lying, k, ground, pegs: letGo(pegs), t: 0, flown: false, lies: false, up: false, drift: 0, stir: 0, laid: 0, head: 0.12 });
    this.last = Math.max(...this.pegs);
    for (const name of ['x', 'y', 'z', 'vx', 'vy', 'vz', 'px', 'py', 'pz', 'slack']) this[name] = new Float64Array(COLS * ROWS);
    this.mesh = Object.fromEntries(['x', 'y', 'z', 'slack', 'turn', 'deep'].map(name => [name, new Float64Array(WIDE * DEEP)]));
    this.each((n, i, j) => { [this.x[n], this.y[n]] = hung(i, j); });
    this.wide = this.x[1] - this.x[0]; this.tall = Array.from({ length: COLS }, (_, col) => this.y[col + COLS] - this.y[col]);
    this.drape();
  }
  each(act) { for (let row = 0, n = 0; row < ROWS; row++) for (let col = 0; col < COLS; col++, n++) act(n, col / (COLS - 1), row / (ROWS - 1), col, row); }
  // down for a minute already, without the fall
  lay() {
    this.each((n, i, j) => { [this.x[n], this.z[n]] = this.lying.at(i, j); this.y[n] = this.ground; });
    this.laid = 1; this.flown = this.lies = true; this.landed = 0; this.t = 60;
    this.drape();
  }
  raise() { this.up = true; this.lies = false; this.t = 0; }
  // how long it has been down
  get since() { return this.lies ? this.t - this.landed : 0; }
  get hangs() { return this.up && this.t >= UP; }
  // how far a peg has let go (0 to 1), across the line from 0 to 1
  loose(peg) { const at = lerp(PEGGED[0], PEGGED[1], peg / (this.pegs.length - 1)); return this.up ? 1 - smooth(at, at + 0.1, this.t) : this.lies ? 1 : smooth(0, 0.3, this.t - this.pegs[peg]); }

  move(dt) {
    const n = Math.ceil(dt / STEP - 1e-6), h = dt / n;
    for (let i = 0; i < n; i++) { this.t += h; if (this.up) this.pull(h); else if (this.since < 1) this.fall(h); }
    this.drape();
  }
  held(col, row) { if (this.up) return false; const peg = col * (this.pegs.length - 1) / (COLS - 1); return !row && Number.isInteger(peg) && this.t < this.pegs[peg]; }
  /* How high above the grass the air holds it, `t` seconds after it's caught: its middle domed, its sides lower, its hem
     thrown up in front, over their backs, and down last, the left a little before the right */
  sails(i, j, t) {
    const at = t - 0.14 * i, side = Math.abs(2 * i - 1), down = (from, to) => 1 - smooth(from, to, at);
    const back = 3.3 * down(0, 1), mid = 5.2 * down(0.05, 1.3), hem = (0.5 + 0.55 * smooth(0, 0.35, at)) * down(0.5, 1.4);
    return ((back * (1 - j) * (1 - j) + 2 * mid * j * (1 - j)) * (1 - 0.5 * side ** 3) + hem * j * j + 0.14 * Math.sin(i * 10 - at * 7) * down(0.3, 1.1)) * this.lying.high;
  }
  fall(h) {
    const { x, y, z, vx, vy, vz, px, py, pz, k, t, ground, last } = this;
    if (!this.flown && t >= last) this.flown = true;
    const air = this.flown ? t - last : -1, caught = smooth(0, 0.3, air);
    px.set(x); py.set(y); pz.set(z);
    let up = 0;
    this.each((n, i, j, col, row) => {
      if (this.held(col, row)) { vx[n] = vy[n] = vz[n] = 0; return; }
      // free of its pegs it swings a little, and fills with air
      let ax = -1.5 * vx[n], ay = 1900 * k - 2.2 * vy[n], az = ((Math.sin(i * 9 + t * 5) - 1.6) * 160 * j + 800 * Math.sin(Math.PI * j) * smooth(0.2, 0.7, t)) * k - 2.5 * vz[n] - 9 * z[n];
      if (caught) {
        const [X, Z] = this.lying.at(i, j);
        ax = lerp(ax, (X - x[n]) * 38 - vx[n] * 9, caught); az = lerp(az, (Z - z[n]) * 75 - vz[n] * 14, caught);
        ay = lerp(ay, (ground - this.sails(i, j, air) - y[n]) * 90 - vy[n] * 14, caught);
      }
      vx[n] += ax * h; vy[n] += ay * h; vz[n] += az * h;
      x[n] += vx[n] * h; y[n] += vy[n] * h; z[n] += vz[n] * h;
    });
    this.hold(air < 0 ? 10 : 4, air < 0 ? 0.25 : 0.5, 1 + 0.35 * caught);
    this.each((n, i, j, col, row) => {
      // it doesn't bend as sharply as its points could
      if (col && col < COLS - 1 && !this.held(col, row)) { y[n] += (y[n - 1] + y[n + 1] - 2 * y[n]) * 14 * h; z[n] += (z[n - 1] + z[n + 1] - 2 * z[n]) * 14 * h; }
      if (y[n] > ground) y[n] = ground;
      if (y[n] < ground - 3 * k) up++;
      vx[n] = (x[n] - px[n]) / h; vy[n] = (y[n] - py[n]) / h; vz[n] = (z[n] - pz[n]) / h;
    });
    this.stir = air < 0 ? 0.7 * smooth(0.1, 0.7, t) : 0.7 + 0.3 * smooth(0, 0.3, air) - smooth(0.6, 1.4, air);
    this.drift += h * this.stir;
    this.laid = caught;
    if (!this.lies && air > 0.3 && up < COLS) { this.lies = true; this.landed = t; }
  }
  /* No two neighbours further apart than the cloth between them, `give` times: of the two, the upper one takes `share` of
     what's too much, and one on its peg takes nothing */
  hold(passes, share, give) {
    const { x, y, z } = this;
    const tie = (a, b, long, part) => {
      const dx = x[b] - x[a], dy = y[b] - y[a], dz = z[b] - z[a], far = Math.sqrt(dx * dx + dy * dy + dz * dz);
      if (far <= long) return;
      const much = (far - long) / far, p = much * part, q = much - p;
      x[a] += dx * p; y[a] += dy * p; z[a] += dz * p; x[b] -= dx * q; y[b] -= dy * q; z[b] -= dz * q;
    };
    for (let pass = 0; pass < passes; pass++) this.each((n, i, j, col, row) => {
      if (col) tie(n - 1, n, this.wide * give, this.held(col - 1, row) ? 0 : this.held(col, row) ? 1 : 0.5);
      if (row) tie(n - COLS, n, this.tall[col] * give, this.held(col, row - 1) ? 0 : share);
    });
  }
  /* By its top edge, the left end first, and the rest after it, as far behind as the cloth is long. It snaps taut, and that
     runs down it in a few waves that die out */
  pull(h) {
    const { x, y, z, vx, vy, vz, px, py, pz, t, k, ground } = this, home = smooth(0.9, UP, t);
    px.set(x); py.set(y); pz.set(z);
    this.each((n, i, j, col, row) => {
      const [X, Y] = this.hung(i, j), pulled = smooth(0, 0.18, t - 0.14 * i - 0.2 * j), w = row ? 10 + 6 * smooth(0.55, 0.9, t) : 14, since = t - 0.45 - 0.2 * i;
      const Z = (40 * Math.sin(Math.PI * j) * smooth(0.1, 0.4, t) + 18 * j * Math.sin(7 * j - 16 * since)) * k * (1 - smooth(0.5, 1.15, t));
      const drag = 1 + (row ? 0.0012 / k * Math.hypot(vx[n], vy[n], vz[n]) * h : 0);
      vx[n] = (vx[n] + ((X - x[n]) * w - 1.7 * vx[n]) * w * pulled * h) / drag; vy[n] = (vy[n] + ((Y - y[n]) * w - 1.4 * vy[n]) * w * pulled * h) / drag; vz[n] = (vz[n] + ((Z - z[n]) * w - 1.2 * vz[n]) * w * pulled * h) / drag;
      x[n] = lerp(x[n] + vx[n] * h, X, home); y[n] = lerp(y[n] + vy[n] * h, Y, home); z[n] = lerp(z[n] + vz[n] * h, 0, home);
    });
    this.hold(4, 0.3, 1.12);
    this.each(n => { y[n] = Math.min(y[n], ground); vx[n] = (x[n] - px[n]) / h; vy[n] = (y[n] - py[n]) / h; vz[n] = (z[n] - pz[n]) / h; });
    this.stir = 1.9 * smooth(0, 0.3, t) * (1 - smooth(0.55, 1.15, t));
    this.drift += h * 1.4 * this.stir; this.head = lerp(0.12, 0.6, smooth(0, 0.3, t));
  }
  /* The finer cloth: gathered into folds where its points are closer than the cloth between them is long, and over the
     backs under it */
  drape() {
    const { x, y, z, slack, mesh, k, ground, drift, stir, laid, head } = this;
    this.each((n, i, j, col) => {
      const a = n - Math.min(3, col), b = n + Math.min(3, COLS - 1 - col);
      slack[n] = clamp(1 - Math.hypot(x[b] - x[a], y[b] - y[a], z[b] - z[a]) / ((b - a) * this.wide));
    });
    for (const name of ['x', 'y', 'z', 'slack']) {
      const from = this[name], a = mesh[name];
      for (let row = 0; row < ROWS; row++) for (let col = 0; col < COLS; col++) a[row * 2 * WIDE + col * 2] = from[row * COLS + col];
      for (let row = 0; row < ROWS; row++) between(a, row * 2 * WIDE, 1, WIDE);
      for (let col = 0; col < WIDE; col++) between(a, col, WIDE, DEEP);
    }
    const { x: X, y: Y, z: Z, slack: S, turn, deep } = mesh, ny = new Float64Array(DEEP * WIDE), nz = new Float64Array(DEEP * WIDE);
    for (let n = 0; n < X.length; n++) {
      const row = n / WIDE | 0, a = row ? n - WIDE : n, b = row < DEEP - 1 ? n + WIDE : n, dy = Y[b] - Y[a], dz = Z[b] - Z[a], l = Math.hypot(dy, dz);
      ny[n] = -dz / l; nz[n] = dy / l;
    }
    for (let n = 0; n < X.length; n++) {
      const i = (n % WIDE) / (WIDE - 1), j = (n / WIDE | 0) / (DEEP - 1), high = laid && laid * this.lying.over(X[n], Z[n]);
      const at = turn[n] = i * 40 + 1.8 * Math.sin(i * 9) + drift * 2.4 + 2.6 * j * (1 - 2 * i), fold = Math.sin(at) + 0.22 * Math.sin(2 * at + 0.6);
      // (shallow at its sides, where a deep one would be a spike)
      deep[n] = (50 * Math.sqrt(Math.max(0, S[n] - 0.01)) + 15 * stir) * lerp(head, 1, j) * k * (1 - 0.8 * smooth(20 * k, 70 * k, high)) * lerp(0.25, 1, smooth(0, 0.2, Math.min(i, 1 - i)));
      Y[n] += ny[n] * fold * deep[n]; Z[n] += nz[n] * fold * deep[n];
      Y[n] = ground - over(ground - Y[n], high, 16 * k);
    }
  }
}
window.StableBlanket = { Blanket, COLS, ROWS, WIDE, DEEP, TILT };
})();
