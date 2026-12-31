/* The last parcel, at Download: a carton with your bar in it, in the page's theme. When it comes into view something in it
   knocks, its flaps fly open, and two sheep hold the bar up out of it, with a lamb between them. They cheer when the pointer
   is on Download, and shaken, it comes back with the next theme's bar. Everything moves on the page's springs (springs.js);
   main.js wraps the bar in it (see setTheme). */
(() => {
"use strict";
const { Spring, Ticker, reduced } = window.StableSprings;
const el = document.getElementById("parcel"), front = el.querySelector(".front"), flock = el.querySelector(".flock"), yours = el.querySelector(".yours"), cta = el.querySelector(".cta"), [behind, before] = el.querySelectorAll(".carton");
const hash = n => { const s = Math.sin(n * 127.1 + 311.7) * 43758.5453; return s - Math.floor(s); };
const lerp = (a, b, t) => a + (b - a) * t;
const svg = (name, at = {}, into) => { const q = document.createElementNS("http://www.w3.org/2000/svg", name); for (const k in at) q.setAttribute(k, at[k]); into?.append(q); return q; };

/* Who's in it: where each stands (0 to 1 across the box), how large, and whether they hold the bar */
const WHO = [{ at: 0.2, size: 0.94, holds: true }, { at: 0.5, size: 0.7 }, { at: 0.8, size: 0.94, holds: true }];
const SHEEP = `<path class="arms" d="M44 92C36 66 32 40 31 8M156 92c8-26 12-52 13-84"/>
  <path class="wool" d="M24 190c-16-14-20-34-8-46-6-18 8-34 26-32 6-16 26-20 38-10 10-8 30-8 40 0 12-10 32-6 38 10 18-2 32 14 26 32 12 12 8 32-8 46Z"/>
  <path class="face" d="M74 66c-14-10-34-7-40 4 11 11 30 11 40 4M126 66c14-10 34-7 40 4-11 11-30 11-40 4"/>
  <path class="face" d="M100 40c21 0 33 17 33 42s-13 43-33 43-33-18-33-43 12-42 33-42Z"/>
  <path class="wool" d="M71 54c-8-13 5-26 17-20 4-10 22-10 26 0 12-5 23 8 15 20-8 8-19 3-23-1-5 6-13 5-16 0-5 5-15 8-19 1Z"/>
  <g class="eyes"><circle cx="86" cy="82" r="9"/><circle cx="114" cy="82" r="9"/><g class="pupils"><circle cx="86" cy="82" r="4.2"/><circle cx="114" cy="82" r="4.2"/></g></g>`;
/* How much of a sheep is above the box's edge, in its drawing: down to just under the eyes */
const PEEK = 97;
const TUFT = "M-11 3c-6-3-4-11 3-10 1-7 12-7 13-1 7-2 10 7 5 10 0 6-9 7-11 3-3 4-10 3-10-2Z";

/* A flap `long` hinged on a and b, turned by `deg`: at 0 it lies over the opening, towards `over`; at 90 it stands up */
const flap = (a, b, over, long, deg) => {
  const t = deg * Math.PI / 180, x = Math.cos(t) * over[0], y = Math.cos(t) * over[1] - Math.sin(t) * long, k = 5 / Math.hypot(b[0] - a[0], b[1] - a[1]), dx = (b[0] - a[0]) * k, dy = (b[1] - a[1]) * k;
  return [a, b, [b[0] + x - dx, b[1] + y - dy], [a[0] + x + dx, a[1] + y + dy]];
};
/* A pen's line around `pts`: it isn't quite straight, and each time as crooked */
const line = (pts, seed) => {
  let d = "";
  pts.forEach((a, i) => {
    const b = pts[(i + 1) % pts.length], long = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1, n = Math.max(1, Math.round(long / 46));
    for (let q = 0; q < n; q++) {
      const off = q ? (hash(seed * 9 + i * 5 + q) - 0.5) * 2.6 : 0, k = q / n;
      d += `${d ? "L" : "M"}${(lerp(a[0], b[0], k) - (b[1] - a[1]) / long * off).toFixed(1)} ${(lerp(a[1], b[1], k) + (b[0] - a[0]) / long * off).toFixed(1)}`;
    }
  });
  return `${d}Z`;
};
/* A side of the box in one of the drawings: its print, a little off its line */
const side = (into, name, seed) => { const g = svg("g", { class: name }, into), fill = svg("path", { transform: "translate(3 2)" }, g), pen = svg("path", { class: "line" }, g); return { g, draw(pts) { const d = line(pts, seed); fill.setAttribute("d", d); pen.setAttribute("d", d); } }; };

const box = {
  W: 0, H: 0, puffs: [], out: false, shaking: false,
  sides: { side: side(behind, "side", 1), tape: side(behind, "round", 2), hole: side(behind, "hole", 3), back: side(behind, "lid", 4), left: side(before, "lid", 5), right: side(before, "lid", 6), front: side(before, "lid", 7) },
  render() {
    const { W, H, sides } = this, deep = [Math.min(66, W * 0.13), -44], [a, b] = [[0, 0], [W, 0]], [c, d] = [a, b].map(p => [p[0] + deep[0], p[1] + deep[1]]), [half, back] = [1, -1].map(k => deep.map(v => v * k / 2));
    const long = 212 * this.long.value, short = 200 * this.short.value, up = 62;
    // (a little under the front, whose own line closes it)
    sides.side.draw([[W - 6, 4], d, [d[0], d[1] + H], [W - 6, H]]);
    const t = cta.offsetTop, h = cta.offsetHeight;
    sides.tape.draw([[W - 6, t + 4], [d[0], t + deep[1]], [d[0], t + h + deep[1]], [W - 6, t + h + 4]]);
    sides.hole.draw([a, b, d, c]);
    for (const [name, pts, deg] of [["back", flap(c, d, back, up, Math.min(long, 126)), long], ["left", flap(a, c, [up, 0], up, short), short], ["right", flap(b, d, [-up, 0], up, short), short], ["front", flap(a, b, half, up, long), long]]) {
      sides[name].draw(pts);
      sides[name].g.classList.toggle("inner", deg > 90);
    }
    // (shut, the long flaps lie over the short ones)
    for (const { g } of [sides.left, sides.right]) { const into = short > 90 ? before : behind; if (g.parentNode !== into) into === before ? into.prepend(g) : sides.back.g.before(g); }
    const under = (1 - this.rise.value) * 250, held = [];
    WHO.forEach(({ at, size, holds }, i) => {
      const x = W * at + deep[0] / 2, y = under * (holds ? 1 : 1.3) - this.hops[i].value;
      this.flock[i].setAttribute("transform", `translate(${x - 100 * size * this.k} ${y - PEEK * size * this.k}) scale(${size * this.k})`);
      if (holds) held.push([x, y - PEEK * size * this.k]);
    });
    const [l, r] = held;
    yours.style.transform = `translate(${(l[0] + r[0]) / 2}px, ${(l[1] + r[1]) / 2 + 10 * this.k}px) translate(-50%, -100%) rotate(${Math.atan2(r[1] - l[1], r[0] - l[0])}rad)`;
    el.style.rotate = `${this.rock.value}deg`;
  },
  // knocks from inside, then they're out
  open(on) {
    clearTimeout(this.timer);
    this.out = on;
    if (!on || reduced()) return this.lift(on ? 1 : 0);
    this.knock();
    this.timer = setTimeout(() => { this.lift(1); this.burst(9); }, 620);
  },
  lift(to) { for (const s of [this.long, this.short, this.rise]) s.to(to); },
  knock() { this.rock.kick(26); setTimeout(() => this.rock.kick(-34), 210); },
  // one after the other, so the bar rocks
  cheer() { this.turn = this.turn === 0 ? 2 : 0; this.hops[this.turn].kick(430); this.hops[1].kick(300); },
  async shake(change) {
    if (reduced()) return change();
    if (this.shaking) return;
    this.shaking = true;
    const wait = ms => new Promise(done => setTimeout(done, ms));
    this.lift(0);
    await wait(320);
    for (const v of [60, -90, 90, -90]) { this.rock.kick(v); await wait(120); }
    change();
    await wait(260);
    this.lift(1); this.burst(12);
    this.shaking = false;
  },
  // wool in the air
  burst(n) {
    if (reduced()) return;
    for (let i = 0; i < n; i++) {
      const g = svg("path", { class: "tuft", d: TUFT }, room), a = -Math.PI / 2 + (i / (n - 1) - 0.5) * 2.1;
      this.puffs.push({ g, x: this.W * (0.2 + 0.6 * i / (n - 1)), y: 30 - 50 * Math.random(), vx: Math.cos(a) * 260, vy: Math.sin(a) * (460 + 260 * Math.random()), size: 0.7 + 0.8 * Math.random(), turn: 200 * (Math.random() - 0.5), age: 0 });
    }
    Ticker.task(this.fly);
  },
  fly(dt) {
    box.puffs = box.puffs.filter(q => {
      q.age += dt;
      if (q.age > 1.6) { q.g.remove(); return false; }
      // (it's light: the air stops it, and it floats down)
      const drag = Math.exp(-2 * dt);
      q.vx *= drag; q.vy = q.vy * drag + 520 * dt; q.x += q.vx * dt + Math.sin(q.age * 5 + q.size * 9) * 26 * dt; q.y += q.vy * dt;
      q.g.setAttribute("transform", `translate(${q.x} ${q.y}) rotate(${q.turn * q.age}) scale(${q.size})`);
      q.g.style.opacity = Math.min(1, (1.6 - q.age) * 2);
      return true;
    });
    return box.puffs.length > 0;
  },
};
Object.assign(box, { long: new Spring(box, 0, "snap"), short: new Spring(box, 0, "trail"), rise: new Spring(box, 0, "trail"), rock: new Spring(box, 0, "snap", 0.01), hops: WHO.map(() => new Spring(box, 0, "snap", 0.05)) });
const room = svg("svg", { class: "sheep" }, flock);
box.flock = WHO.map(({ holds }) => { const g = svg("g", { class: holds ? "holds" : "" }, room); g.innerHTML = SHEEP; return g; });
flock.append(yours);

new ResizeObserver(() => {
  box.W = front.offsetWidth; box.H = front.offsetHeight; box.k = Math.min(1, box.W / 560);
  box.render();
}).observe(front);
new IntersectionObserver(([e]) => box.open(e.isIntersecting), { rootMargin: "0px 0px -34% 0px" }).observe(front.querySelector("h2"));

// their eyes follow the pointer
addEventListener("pointermove", e => {
  if (!box.out) return;
  const at = box.flock.map(g => g.querySelector(".eyes").getBoundingClientRect());
  box.flock.forEach((g, i) => {
    const dx = e.clientX - at[i].x - at[i].width / 2, dy = e.clientY - at[i].y - at[i].height / 2, far = Math.max(60, Math.hypot(dx, dy));
    g.querySelector(".pupils").setAttribute("transform", `translate(${dx / far * 4.4} ${dy / far * 4.4})`);
  });
}, { passive: true });

let cheering = 0;
cta.addEventListener("focus", () => box.cheer());
cta.addEventListener("pointerenter", () => { box.cheer(); cheering = setInterval(() => box.cheer(), 330); });
cta.addEventListener("pointerleave", () => clearInterval(cheering));
cta.addEventListener("click", () => {
  el.querySelector(".cap").textContent = "On its way. Open it from Applications.";
  for (const s of box.hops) s.kick(900);
  box.burst(16);
});
// shaken, it's the next of the themes on the line further up the page
el.querySelector(".shake").addEventListener("click", () => {
  const tags = [...document.querySelectorAll(".tag[data-theme-pick]")], next = tags[(tags.findIndex(t => t.classList.contains("on")) + 1) % tags.length];
  window.Hill?.loadStyle(next.dataset.themePick);
  box.shake(() => next.click());
});

window.StableParcel = {
  wrap(id) { yours.replaceChildren(document.querySelector(`.tag[data-theme-pick="${id}"] .shot`).cloneNode(true)); },
};
})();
