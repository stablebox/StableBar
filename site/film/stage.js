/* The open-air cinema of "Stably Ever After": a bed sheet on a washing line, the flock in front of it, a lamb on its
   box, and the keeper reading. It draws with the page's pen, so each theme draws it in its own style (see STYLES in
   scene.js). Only drawing: where things stand comes from story.js, how they are right now from cinema.js, in K:
     night, power  how dark it is, and how brightly the sheet is lit (0 to 1); light, the colour the picture throws
     t, still      the time, and whether nothing may move
     sway, gust    how far the wind has moved along the cloth, and how hard it blows
     given         how far the keeper's book and cap have gone over to the lamb, who reads with them (0 to 1)
     flap, tuck    the sheet off its line (a Blanket, see blanket.js), and how far it's their blanket (0 to 1)
     stays         how much of it is there still, once the page moves on (1 to 0) */
(() => {
'use strict';
const H = window.Hill;
if (!H) return;
const { TAU, clamp, lerp, smooth, hash, hex, mix, mul, rgba, curve, dens, ellipse, poly, loop, edges, dot, label, quaver, pop, SIL, DET, TEX } = H;
const WHITE = hex('#FFFFFF');
const fill = (c, col) => { c.fillStyle = typeof col === 'string' ? col : col ? rgba(col) : H.INK; c.fill(); };
const outline = (c, pts, w, sd, o) => { c.beginPath(); loop(c, pts, w, sd, o); fill(c); };
// Phosphor draws in lines alone, on its screen: faces are drawn round, shade is hatched, and there's no soft light
const bare = s => s.style.id === 'phosphor';
const rounded = (c, x0, y0, x1, y1, r) => poly(c, [[x1 - r, y0 + r], [x1 - r, y1 - r], [x0 + r, y1 - r], [x0 + r, y0 + r]].flatMap(([x, y], i) => ellipse(x, y, r, r, 8, (i - 1) * TAU / 4, i * TAU / 4)));
const black = (s, c, pts) => { if (bare(s)) { H.print(c, pts); outline(c, pts, DET, 5); } else { poly(c, pts); fill(c); } };

/* a woolly outline: a round with bumps, a little wider at the bottom */
function wool(x, y, rx, ry, bumps, seed, amp = 0.1, wide = 0.12, n = 56) {
  const out = [];
  for (let i = 0; i < n; i++) {
    const a = i / n * TAU, r = 1 + amp * Math.abs(Math.sin(a * bumps / 2 + seed));
    out.push([x + Math.cos(a) * rx * r * (1 + wide * Math.sin(a)), y + Math.sin(a) * ry * r]);
  }
  return out;
}
/* two flat prints: the side towards the picture takes its colour, the rest stays in the dark */
function lit(s, c, pts, shade, light, dx, dy) {
  H.print(c, pts, light);
  c.save(); poly(c, pts, true, H.REGX, H.REGY); c.clip();
  poly(c, pts, true, H.REGX + dx, H.REGY + dy);
  if (bare(s)) hatched(s, c, pts, dy); else fill(c, shade);
  c.restore();
}
// shade in Phosphor: the path, in lines across `pts`
function hatched(s, c, pts, dy = 0) {
  c.clip(); c.beginPath();
  const xs = pts.map(p => p[0]), ys = pts.map(p => p[1]), x0 = Math.min(...xs), x1 = Math.max(...xs), y1 = Math.max(...ys) + dy;
  for (let y = Math.min(...ys); y < y1 + (x1 - x0); y += 6.5 * H.PW) { c.moveTo(x0, y); c.lineTo(x1, y - (x1 - x0)); }
  c.strokeStyle = rgba(s.P.ink, 0.42); c.lineWidth = 0.8 * H.PW; c.stroke();
}

/* ---------- the sheet ---------- */
/* its edges, moving: the line it hangs from, how it sags between its pegs, and how its hem waves */
function cloth(R, K) {
  const u = R.portrait ? 0.62 * R.k : R.k, { x, y, w, h, m, hem } = R, x0 = x - m, x1 = x + w + m, y0 = y - m, y1 = y + h + hem, blow = 1 + (K.gust || 0) * 3.4;
  return {
    u, x0, x1, y0, y1,
    wave: X => (Math.sin(X / (74 * u) + K.sway) * 2.6 + Math.sin(X / (31 * u) + 1 + K.sway * 1.6) * 1.1) * u * blow,
    sag: X => Math.abs(Math.sin((X - x0) / (x1 - x0) * (R.pegs - 1) * Math.PI)) * 4.4 * u,
    line: X => y0 - 7 * u + Math.sin(clamp((X - (x0 - 26 * u)) / (x1 - x0 + 52 * u)) * Math.PI) * 6 * u,
  };
}
/* where each point of it hangs (see blanket.js) */
function hung(R, K) {
  const { x0, x1, y0, y1, wave, sag } = cloth(R, K);
  return (i, j) => { const X = lerp(x0, x1, i); return [X, lerp(y0 + sag(X), y1 + wave(X), j)]; };
}
// what the sheet's drawing covers, and the picture's
const sheetRect = R => { const u = R.portrait ? 0.62 * R.k : R.k; return { x: R.x - R.m - 52 * u, y: R.y - R.m - 38 * u, w: R.w + 2 * R.m + 104 * u, h: R.floor + 60 * u - (R.y - R.m - 38 * u) }; };
const pictureRect = R => ({ x: R.x - 2, y: R.y - 2, w: R.w + 4, h: R.h + 26 * R.k });

/* the film's frame in `c`, as the lamp throws it: its edges are no sharper than light's */
function castOn(c, R, K) {
  const { width: w, height: h } = c.canvas, e = 3 * w / R.w * cloth(R, K).u;
  c.globalCompositeOperation = 'destination-out';
  for (const [x, y, X, Y] of [[0, 0, e, 0], [w, 0, w - e, 0], [0, 0, 0, e], [0, h, 0, h - e]]) {
    const g = c.createLinearGradient(x, y, X, Y); g.addColorStop(0, '#000'); g.addColorStop(1, '#0000');
    c.fillStyle = g; c.fillRect(Math.min(x, X), Math.min(y, Y), y === Y ? e : w, x === X ? e : h);
  }
  c.globalCompositeOperation = 'source-over';
}

// lit, it takes a little of the film's colour
const linen = (s, K) => { const P = s.P, paper = mul(WHITE, P.paper); return mix(paper, mix(mix(paper, P.sky, 0.26), mix(mix(paper, hex('#FFF9EA'), 0.55), K.light, 0.14 * (K.shown || 0)), K.power), K.night); };
/* the sheet on its line between two posts, or on its way (with `im`, the film's picture, still on it), and what it
   leaves in the sky */
function drawSheet(s, c, R, K, im) {
  c.save();
  if (K.sunk) { const { u, x0, x1, y0 } = cloth(R, K), top = y0 - 40 * u, foot = R.floor + 58 * u; c.beginPath(); c.rect(x0 - 60 * u, top, x1 - x0 + 120 * u, foot - top); c.clip(); c.translate(0, K.sunk * (foot - top)); }
  drawPosts(s, c, R, K);
  if (K.title !== null) drawTitle(s, c, R, K);
  if (K.rolled) drawRolled(s, c, R, K);
  else if (K.tuck < 1) {
    c.save(); c.globalAlpha = (1 - K.tuck) * K.stays;
    if (K.flap && !K.still) { drawGlow(s, c, R, K, held(R, K)); drawFlap(s, c, R, K, im); } else drawHung(s, c, R, K);
    c.restore();
  }
  drawLine(s, c, R, K);
  if (K.words) drawWords(s, c, R, K);
  c.restore();
}
/* rolled up from its hem to its line, like a projector's screen (K.rolled, 0 to 1): `rollAt` is where the roll is, and how thick */
const rollAt = (R, K) => { const { u, y0, y1 } = cloth(R, K); return { y: lerp(y1, y0 + 14 * u, K.rolled), r: (6 + 9 * K.rolled) * u }; };
function drawRolled(s, c, R, K) {
  const { u, x0, x1, y0 } = cloth(R, K), { y, r } = rollAt(R, K), a = x0 - 5 * u + r, b = x1 + 5 * u - r, roll = [...ellipse(b, y, r, r, 10, -TAU / 4, TAU / 4), ...ellipse(a, y, r, r, 10, TAU / 4, TAU * 3 / 4)];
  c.save(); c.beginPath(); c.rect(x0 - 9 * u, y0 - 9 * u, x1 - x0 + 18 * u, y - y0 + 9 * u); c.clip(); drawHung(s, c, R, K); c.restore();
  lit(s, c, roll, mix(linen(s, K), s.P.sky, 0.3), linen(s, K), 0, 0.9 * r);
  outline(c, dens(roll, 7, true), SIL * 0.92, 5, { over: 0.02 }); outline(c, ellipse(b, y, r * 0.45, r * 0.45, 10), TEX, 6);
}
function drawPosts(s, c, R, K) {
  const { u, x0, x1, line } = cloth(R, K), P = s.P, dusky = mix(mul(H.C.wood, P.paper), P.sky, 0.45);
  for (const [px, k] of [[x0 - 26 * u, 0], [x1 + 26 * u, 1]]) {
    const top = line(px), foot = R.floor + 58 * u, q = [[px - 4 * u, top - 26 * u], [px + 4 * u, top - 26 * u], [px + 5 * u, foot], [px - 5 * u, foot]];
    H.print(c, q, k ? mix(dusky, P.beam, 0.35) : dusky); c.beginPath(); edges(c, q, DET * 1.05, 61 + k, true, { ov: 1 });
    H.ribbon(c, [[px - 15 * u, top - 9 * u], [px + 15 * u, top - 10 * u]], DET * 1.8, 65 + k, { tin: 1, tout: 1 }); fill(c);
  }
}
// how much of it is on its pegs still, or again (0 to 1)
const held = (R, K) => 1 - K.flap.loose(R.pegs - 1);
/* pegged, its hem with the words on it */
function drawHung(s, c, R, K) {
  const { u, x0, x1, y0, y1, wave, sag } = cloth(R, K);
  drawGlow(s, c, R, K, 1);
  const top = [], hem = [];
  for (let X = x0; X <= x1 + 0.1; X += 8) { top.push([X, y0 + sag(X)]); hem.push([X, y1 + wave(X)]); }
  const edge = [...top, [x1 + 2 * u, lerp(y0, y1, 0.35)], [x1 - 1.5 * u, lerp(y0, y1, 0.7)], ...hem.reverse(), [x0 + 2 * u, lerp(y0, y1, 0.7)], [x0 - 2 * u, lerp(y0, y1, 0.35)]];
  H.print(c, edge, linen(s, K));
  outline(c, dens(edge, 7, true), SIL * 0.92, 5, { over: 0.02 });
  drawSeam(s, c, R, K, 1, X => [X, y1 - 8 * u + wave(X)]);
}
// the light the cloth gives off while its pegs hold it (`on`, 0 to 1): one flat, larger print, no blur
function drawGlow(s, c, R, K, on) {
  const { u, x0, x1, y0, y1 } = cloth(R, K), a = 0.13 * K.power * K.night * on;
  if (a > 0.002 && !bare(s)) { rounded(c, x0 - 24 * u, y0 - 18 * u, x1 + 24 * u, y1 + 26 * u, 34 * u); fill(c, rgba(mix(K.light, s.P.beam, 0.3), a)); }
}
/* The seam along the hem: stitched in red as far as the story has got (K.at, 0 to 1), the needle where it is (K.seam is how
   much of it shows). `at` says where a point of it is now, if it isn't turned under; the needle and the stitches to come are
   only there while its pegs hold it (`on`) */
function drawSeam(s, c, R, K, on, at) {
  const { u, x0, x1 } = cloth(R, K), P = s.P, from = x0 + 12 * u, to = x1 - 12 * u, seam = K.seam || 0, size = u * (R.portrait ? 1.5 : 1), now = lerp(from, to - 32 * size, K.at || 0);
  for (const red of seam > 0.02 ? [false, true] : [false]) {
    c.beginPath();
    for (let X = from; X < to; X += 15 * u) if (!red || X < now) { const a = at(X), b = at(red ? Math.min(X + 7.5 * u, now) : X + 7.5 * u); if (a && b) { c.moveTo(...a); c.lineTo(...b); } }
    c.strokeStyle = red ? rgba(mul(H.C.chimney, P.paper), seam) : rgba(P.sky, 0.55 * on); c.lineWidth = (red ? 2.7 : 1.5) * H.PW; c.stroke();
  }
  const eye = at(now);
  if (seam * on > 0.02 && eye) drawNeedle(c, ...eye, size * (1 + 0.25 * (K.grab || 0)), seam * on, P);
}
/* the line and its pegs: once they've let go they're left on it any way up, and it twangs as the last of them does */
const LEFT = [0.12, 2.9, -0.2, 0.3, 3.3, -0.1, 2.8, 0.2];
function drawLine(s, c, R, K) {
  const { u, x0, x1, line } = cloth(R, K), b = K.peg, since = b && !b.up ? Math.max(0, b.t - b.last) : 0, twang = Math.sin(since * 38) * Math.exp(-5 * since) * 10 * u;
  const y = X => line(X) - twang * Math.sin(clamp((X - x0) / (x1 - x0)) * Math.PI);
  const L = []; for (let X = x0 - 26 * u; X <= x1 + 26 * u; X += 9) L.push([X, y(X)]);
  c.beginPath(); H.ribbon(c, L, DET, 77, { tin: 2, tout: 2, w0: 1, w1: 1 }); fill(c);
  for (let i = 0; i < R.pegs; i++) {
    const off = b ? b.loose(i) : 0, px = lerp(x0 + 9 * u, x1 - 9 * u, i / (R.pegs - 1)) + (hash(i * 7) - 0.5) * 26 * u * off;
    const q = [[-3.4 * u, -7 * u], [3.4 * u, -7 * u], [2.8 * u, 13 * u], [-2.8 * u, 13 * u]];
    c.save(); c.translate(px, y(px) - Math.sin(off * Math.PI) * 22 * u); c.rotate(LEFT[i] * off);
    H.print(c, q, mul(i % 3 === 1 ? H.C.chimney : H.C.yolk, s.P.paper)); c.beginPath(); edges(c, q, TEX * 1.15, 80 + i, true, { ov: 0.4 }); fill(c); c.restore();
  }
}
/* The film's last words, where they were on the sheet, each [size, x, baseline] in its 1920 pixels, and on their way from
   there to the sky (K.title, 0 to 1): the letters are the page's own */
const CLOSING = { big: [157.5, 220, 359.5], small: [56, 221, 466] };
function drawTitle(s, c, R, K) {
  const k = R.w / 1920, cream = rgba(mix(hex('#FEF5DE'), mix(s.P.beam, WHITE, 0.6), clamp(K.title)));
  c.save(); c.globalAlpha = K.night * (1 - smooth(0, 0.3, K.away)) * (K.still ? K.tuck : 1 - smooth(0, 1, K.shown)); c.textAlign = 'left'; c.textBaseline = 'alphabetic'; c.fillStyle = cream;
  // (the lamb has the last word)
  for (const [words, font, part] of [[K.given === 1 && K.title > 0.5 ? 'StableBaa' : 'StableBar', '800 1px "Shantell Sans"', 'big'], ['Free for your Mac', '600 1px "Shantell Sans Hand"', 'small']]) {
    const [size, x, y] = CLOSING[part], [bigger, low] = R.sky[part], px = lerp(size * k, bigger, K.title);
    c.font = font.replace('1px', `${px}px`); c.fillText(words, lerp(R.x + x * k, R.sky.x, K.title), lerp(R.y + y * k, low, K.title));
  }
  c.restore();
}
/* The sheet off its line: in the air, over the flock, and on its way back up. What's nearer hides what's behind it: from
   its lowest point up, no point of a column is lower on the screen than the one before, and what's past that point is
   turned under (its far edge, on the grass behind the hem, doesn't count). Its folds are two flat prints, on the film's
   picture too while it's lit, and ink where they go over an edge. */
function drawFlap(s, c, R, K, im) {
  const { y, z } = K.flap.mesh, x = K.flap.mesh.x.slice(), { WIDE, DEEP, TILT } = window.StableBlanket, P = s.P, { u, x0, x1, y0, y1 } = cloth(R, K), N = WIDE * DEEP;
  const Y = new Float64Array(N), hid = new Float64Array(N), lum = new Float64Array(N);
  for (let col = 0; col < WIDE; col++) {
    let foot = N - WIDE + col, low = -Infinity;
    for (let n = col; n < N; n += WIDE) { Y[n] = y[n] + z[n] * TILT; if (Y[n] >= low && z[n] > z[N - WIDE + col] - 30 * K.flap.k) { low = Y[n]; foot = n; } }
    for (let n = N - WIDE + col; n > foot; n -= WIDE) { hid[n] = low - Y[n]; Y[n] = low; x[n] = x[foot]; }
    for (let n = foot; n >= 0; n -= WIDE) { low = Math.min(low, Y[n]); hid[n] = Y[n] - low; Y[n] = low; }
  }
  for (let n = 0; n < N; n++) {
    const col = n % WIDE, row = n / WIDE | 0, a = col ? n - 1 : n, b = col < WIDE - 1 ? n + 1 : n, d = row ? n - WIDE : n, e = row < DEEP - 1 ? n + WIDE : n;
    const ax = x[b] - x[a], ay = y[b] - y[a], az = z[b] - z[a], bx = x[e] - x[d], by = y[e] - y[d], bz = z[e] - z[d];
    const nx = ay * bz - az * by, ny = az * bx - ax * bz, nz = ax * by - ay * bx;
    lum[n] = (nx * SUN[0] + ny * SUN[1] + nz * SUN[2]) / Math.hypot(nx, ny, nz);
  }
  // (soft shapes, as a brush would make them)
  for (const step of [1, WIDE, WIDE, WIDE, 1, WIDE, WIDE]) for (let n = step; n < N - step; n++) if (step > 1 || (n % WIDE && (n + 1) % WIDE)) lum[n] = (lum[n - step] + 2 * lum[n] + lum[n + step]) / 4;
  const at = n => [x[n], Y[n]], row = r => Array.from({ length: WIDE }, (_, i) => at(r * WIDE + i)), side = i => Array.from({ length: DEEP - 2 }, (_, j) => at((j + 1) * WIDE + i));
  const hem = row(DEEP - 1), edge = curve([...hem, ...side(WIDE - 1).reverse(), ...row(0).reverse(), ...side(0)], 6, true), base = linen(s, K), shown = smooth(0, 1, K.shown);
  H.print(c, edge, base);
  c.save(); poly(c, edge, true, H.REGX, H.REGY); c.clip();
  // (it goes out as one, not piece by piece)
  if (shown) {
    drawCast(c, R, im, cloth(R, K), x, Y);
    c.save(); c.globalAlpha = 1 - shown; H.print(c, edge, base); c.restore();
  }
  if (!bare(s)) { tone(c, x, Y, lum, 0.76, 1); fill(c, rgba(mix(base, mul(WHITE, P.paper), 0.85), 1 - shown)); }
  tone(c, x, Y, lum, 0.3, -1);
  if (bare(s)) hatched(s, c, edge); else fill(c, rgba(P.sky, 0.24));
  c.restore();
  // its folds: along the bottom of each, as far as it's deep, and where it goes over an edge
  c.beginPath(); for (const [line, w] of folds(K.flap.mesh, x, Y, hid, u)) H.ribbon(c, curve(line, 7), TEX * 1.3 * w, 9, { tin: 26, tout: 30, w0: 0.1, w1: 0.1 });
  // (thin where a theme draws no outlines)
  for (const [line, w] of creases(x, Y, hid)) for (const [wide, outline] of [[TEX * 1.3, false], [SIL * 0.86, true]]) H.ribbon(c, curve(line, 6), wide * w, 3, { tin: 14, tout: 22, w0: 0.1, w1: 0.1, outline });
  fill(c);
  outline(c, edge, SIL * 0.92, 0, { over: 0.02 });
  drawSeam(s, c, R, K, held(R, K), X => {
    const q = clamp((X - x0) / (x1 - x0)) * (WIDE - 1), i = Math.min(WIDE - 2, q | 0), n = (DEEP - 1) * WIDE + i, up = 8 * u / (y1 - y0) * (DEEP - 1);
    return hid[n] + hid[n + 1] > 2 * u ? null : [x, Y].map(a => lerp(lerp(a[n], a[n + 1], q - i), lerp(a[n - WIDE], a[n + 1 - WIDE], q - i), up));
  });
}
/* what it keeps the moon from, on the grass: darker the lower it is */
function drawShade(s, c, R, K) {
  if (bare(s)) return;
  const { x, y, z } = K.flap.mesh, { WIDE, DEEP, TILT } = window.StableBlanket, g = ground(R), at = n => [x[n], g + z[n] * TILT + 5 * R.k], edge = [];
  for (let i = 0; i < WIDE; i++) edge.push(at((DEEP - 1) * WIDE + i));
  for (let j = DEEP - 2; j > 0; j--) edge.push(at(j * WIDE + WIDE - 1));
  for (let i = WIDE - 1; i >= 0; i--) edge.push(at(i));
  for (let j = 1; j < DEEP - 1; j++) edge.push(at(j * WIDE));
  poly(c, edge); fill(c, rgba(mix(s.P.hill2, s.P.ink, 0.35), 0.62 * (1 - smooth(20 * R.k, 420 * R.k, g - y[(DEEP >> 1) * WIDE + (WIDE >> 1)]))));
}
// where the light on it comes from: above, a little to the left and in front
const SUN = [-0.62, -0.58, 0.53];
/* The parts of the cloth lighter (`side` 1) or darker (-1) than `edge`, as a path: only their outlines, end to end, as the
   canvas is slow to take one with every small piece in it */
function tone(c, x, y, lum, edge, side) {
  const { WIDE, DEEP } = window.StableBlanket, N = WIDE * DEEP, next = new Map(), cuts = new Map();
  for (let row = 0; row < DEEP - 1; row++) for (let col = 0; col < WIDE - 1; col++) {
    const n = row * WIDE + col;
    let a = n, out = null, into = null;
    for (let i = 0; i < 4; i++) {
      const b = [n + 1, n + 1 + WIDE, n + WIDE, n][i], rim = [!row, col === WIDE - 2, row === DEEP - 2, !col][i], va = (lum[a] - edge) * side, vb = (lum[b] - edge) * side;
      if (va > 0 && vb > 0) { if (rim) next.set(a, b); }
      else if (va > 0 || vb > 0) {
        const cut = Math.min(a, b) + N * (1 + i % 2), f = va / (va - vb);
        cuts.set(cut, [lerp(x[a], x[b], f), lerp(y[a], y[b], f)]);
        if (rim) va > 0 ? next.set(a, cut) : next.set(cut, b);
        if (va > 0) out = cut; else if (out) { next.set(out, cut); out = null; } else into = cut;
      }
      a = b;
    }
    if (into) next.set(out, into);
  }
  const at = n => cuts.get(n) || [x[n], y[n]];
  c.beginPath();
  for (const from of next.keys()) {
    let n = from, to;
    c.moveTo(...at(n));
    while ((to = next.get(n)) !== undefined) { next.delete(n); n = to; c.lineTo(...at(n)); }
    c.closePath();
  }
}
/* The bottoms of the folds it's gathered into: [line, how deep] */
function folds({ turn, deep }, x, Y, hid, u) {
  const { WIDE, DEEP } = window.StableBlanket, lines = {}, out = [];
  for (let n = 0; n < WIDE * DEEP; n++) {
    if (n % WIDE === WIDE - 1 || hid[n] || deep[n] < 6 * u) continue;
    const a = turn[n] / TAU + 0.18, b = turn[n + 1] / TAU + 0.18, fold = Math.floor(b);
    if (Math.floor(a) === fold) continue;
    const l = lines[fold] ??= { line: [], deep: 0 }, f = (fold - a) / (b - a);
    l.line.push([lerp(x[n], x[n + 1], f), lerp(Y[n], Y[n + 1], f)]); l.deep = Math.max(l.deep, deep[n]);
  }
  for (const { line, deep: d } of Object.values(lines)) if (line.length > 2) out.push([line, clamp((d / u - 6) / 9)]);
  return out;
}
/* Where it goes over an edge and hides what's behind: [line, how much] */
function creases(x, Y, hid) {
  const { WIDE, DEEP } = window.StableBlanket, open = [], out = [];
  for (let col = 0; col < WIDE; col++) {
    const found = [];
    for (let row = DEEP - 2; row > 0; row--) {
      const n = row * WIDE + col;
      if (!hid[n] || hid[n + WIDE]) continue;
      let deep = 0, r = row; while (r >= 0 && hid[r * WIDE + col]) { deep = Math.max(deep, hid[r * WIDE + col]); r--; }
      if (r >= 0 && deep > 0.8) found.push({ row, deep, p: [x[n + WIDE], Y[n + WIDE]] });
    }
    for (const f of found) {
      const l = open.find(l => l.col === col - 1 && Math.abs(l.row - f.row) < 5);
      if (l) { l.line.push(f.p); l.col = col; l.row = f.row; l.deep = Math.max(l.deep, f.deep); } else open.push({ col, row: f.row, deep: f.deep, line: [f.p] });
    }
  }
  for (const { line, deep } of open) out.push([line, clamp(deep / 9, 0.25, 1) * clamp((line.length - 2) / 5)]);
  return out;
}
/* the film's picture on it, in small pieces that move with it */
function drawCast(c, R, im, { x0, x1, y0, y1 }, x, y) {
  const { WIDE, DEEP } = window.StableBlanket, k = im.width / R.w;
  for (let row = 0; row < DEEP - 1; row += 2) for (let col = 0; col < WIDE - 1; col += 2) {
    const u0 = lerp(x0, x1, col / (WIDE - 1)), u1 = lerp(x0, x1, (col + 2) / (WIDE - 1)), v0 = lerp(y0, y1, row / (DEEP - 1)), v1 = lerp(y0, y1, (row + 2) / (DEEP - 1));
    const sx = Math.max(u0, R.x), sX = Math.min(u1 + 2, R.x + R.w), sy = Math.max(v0, R.y), sY = Math.min(v1 + 2, R.y + R.h);
    if (sX <= sx || sY <= sy) continue;
    const a = row * WIDE + col, b = a + 2, d = a + 2 * WIDE, e = d + 2, m = 2 * (u1 - u0), n = 2 * (v1 - v0);
    const ux = (x[b] + x[e] - x[a] - x[d]) / m, uy = (y[b] + y[e] - y[a] - y[d]) / m, vx = (x[d] + x[e] - x[a] - x[b]) / n, vy = (y[d] + y[e] - y[a] - y[b]) / n;
    c.save(); c.transform(ux, uy, vx, vy, (x[a] + x[b] + x[d] + x[e]) / 4 - ux * (u0 + u1) / 2 - vx * (v0 + v1) / 2, (y[a] + y[b] + y[d] + y[e]) / 4 - uy * (u0 + u1) / 2 - vy * (v0 + v1) / 2);
    c.drawImage(im, (sx - R.x) * k, (sy - R.y) * k, (sX - sx) * k, (sY - sy) * k, sx, sy, sX - sx, sY - sy);
    c.restore();
  }
}
/* From here on, only what the sheet leaves to see of whoever sits in this row of seats: where it's nearer than them, what's
   below it */
function clipFlap(s, c, R, K, row) {
  const { x, y, z } = K.flap.mesh, { WIDE, DEEP, TILT } = window.StableBlanket, far = rank(R, row), top = [], sky = [], low = [], { W, H: tall } = s.g;
  for (let col = 0; col < WIDE; col++) {
    const hem = (DEEP - 1) * WIDE + col;
    let n = hem, X = x[n], Y = y[n] + z[n] * TILT, high = Y, was = Y;
    for (; n >= WIDE && z[n] > far; n -= WIDE) {
      const m = n - WIDE, f = z[m] > far ? 1 : (z[n] - far) / (z[n] - z[m]), at = lerp(was, y[m] + z[m] * TILT, f);
      was = y[m] + z[m] * TILT; X = lerp(x[n], x[m], f); high = Math.min(high, at); Y = Math.max(Y, at);
    }
    // (its line is as wide as this on the outside)
    low.push([x[hem], n < hem ? Y + 1.2 * H.PW : Y]); top.push([X, high]); sky.push([X, n < hem ? -tall : high]);
  }
  poly(c, [top[0], ...sky, top.at(-1), ...low.reverse()]); c.rect(-W, -tall, W * 3, tall * 3); c.clip('evenodd');
}
/* a needle on its way along the seam, a loop of red thread through its eye */
function drawNeedle(c, x, y, k, a, P) {
  const red = rgba(mul(H.C.chimney, P.paper));
  c.save(); c.globalAlpha = a; c.translate(x, y); c.scale(k, k); c.rotate(-0.16);
  c.beginPath(); c.moveTo(-1, 0); c.bezierCurveTo(3, 7, 9, 5, 8, 0); c.strokeStyle = red; c.lineWidth = 2; c.stroke();
  const q = curve([[2, -1.6], [12, -2.1], [34, 0], [12, 2.1], [2, 1.6], [0.6, 0]], 2, true);
  H.print(c, q, mix(mul(H.C.steel, P.paper), WHITE, 0.4)); outline(c, q, TEX * 1.1 / k, 3, { over: 0.02 });
  c.beginPath(); c.ellipse(6.4, 0, 2.5, 0.75, 0, 0, TAU); fill(c);
  c.restore();
}
/* the words, lettered on the hem, no wider than the sheet; or as many notes as the lullaby has played */
function drawWords(s, c, R, K) {
  const { words, how } = K.words, x = R.x + R.w / 2, y = R.y + R.h + R.hem * (R.portrait ? 0.44 : 0.42);
  if (how === 'notes') {
    c.save();
    for (let i = 0; i < words; i++) quaver(c, x + (i - (words - 1) / 2) * 34 * R.k, y + 7 * R.k, 7.5 * R.k, H.INK, 1);
    c.restore(); return;
  }
  let size = R.text * (how === 'big' ? 1.35 : how === 'small' ? 0.62 : 1);
  const w = H.textW(s, words, size), room = R.w - 16 * R.k;
  if (w > room) size *= room / w;
  // what he booms rides the waves it makes, word by word
  if (how === 'big' && !K.still) {
    const { wave } = cloth(R, K), all = words.split(' '), wide = text => H.textW(s, text, size), from = x - wide(words) / 2;
    all.forEach((word, i) => { const q = wide(word) / 2, at = from + wide(all.slice(0, i + 1).join(' ')) - q; label(c, word, at, y + 3 * R.k + wave(at) * 0.8, size, H.INK, 'center', (wave(at + q) - wave(at - q)) / q * 0.4 - 0.02); });
    return;
  }
  label(c, words, x, y, size, how === 'sound' ? rgba(mix(s.P.ink, s.P.sky, 0.35)) : H.INK, 'center', how === 'big' ? -0.02 : 0);
}

/* What's on the cloth: the film (`im`, from castOn; K.shown is how much of it shows), in thin upright strips that move with
   it, or the invitation to play it */
function drawPicture(s, c, R, K, im) {
  const { u, wave, sag } = cloth(R, K), { x, y, w, h } = R, shown = im ? K.shown : 0;
  if (shown > 0.01) {
    // (it gives way to the pegs too, but without their corners: straight lines in it stay smooth)
    const above = X => y + sag(X) ** 2 / (8 * u), below = X => y + h + wave(X) * 0.6;
    c.save(); c.globalAlpha = shown;
    if (K.still) c.drawImage(im, x, y, w, h);
    else {
      // (each ends on a whole pixel of the screen: while the film fades in, a gap or an overlap would be a line)
      const n = Math.round(Math.min(220, w / 4)), left = pictureRect(R).x, at = i => left + Math.round((x + w * i / n - left) * s.dpr) / s.dpr, k = im.width / w;
      for (let i = 0; i < n; i++) { const a = at(i), b = at(i + 1), top = above((a + b) / 2); c.drawImage(im, (a - x) * k, 0, (b - a) * k, im.height, a, top, b - a, below((a + b) / 2) - top); }
    }
    c.restore();
  }
  if (K.disc > 0.01) drawInvite(s, c, R, K, shown);
}
/* the play button in the middle of the sheet, and under it what it says: [large, small], for a sheet the film isn't on */
function drawInvite(s, c, R, K, shown) {
  const P = s.P, C = H.C, x = R.x + R.w / 2, y = R.y + R.h * 0.43, k = R.portrait ? R.k * 0.6 : R.k, r = 58 * k * K.disc * (1 + 0.14 * (K.near || 0)) * (1 - 0.12 * (K.press || 0));
  // over the film the disc has a rim of paper, so it reads on any picture
  if (shown > 0.3) { c.beginPath(); c.arc(x, y, r + 6 * k, 0, TAU); c.fillStyle = rgba(mul(WHITE, P.paper), 0.9 * K.disc); c.fill(); }
  const q = ellipse(x, y, r, r, 46);
  H.print(c, q, H.hex('#FFE04A')); outline(c, q, SIL, 5, { over: 0.05 });
  const g = r / 58;
  c.save(); c.lineJoin = 'round'; c.lineWidth = 7 * g; c.strokeStyle = c.fillStyle = bare(s) ? H.INK : '#111';
  c.beginPath(); c.moveTo(x - 16 * g, y - 25 * g); c.lineTo(x + 29 * g, y); c.lineTo(x - 16 * g, y + 25 * g); c.closePath(); c.fill(); c.stroke(); c.restore();
  const [big, small] = K.invite || [];
  if (!big || shown > 0.3) return;
  const a = clamp(K.disc), fit = (text, size) => { const w = H.textW(s, text, size), room = R.w * 0.88; return w > room ? size * room / w : size; };
  c.save(); c.globalAlpha = a;
  label(c, big, x, y + 105 * k, fit(big, (R.portrait ? 56 : 46) * k), H.INK, 'center', -0.02);
  label(c, small, x, y + 153 * k, fit(small, Math.max((R.portrait ? 30 : 23) * k, 13)), rgba(mix(P.ink, P.sky, 0.3)), 'center', -0.02);
  c.restore();
}

/* ---------- in front of it ---------- */
// (as high as the lamb leaps, on its way into the picture)
const frontTop = R => R.floor - 270 * R.k;

/* the light that falls on the hill in front of it, and the grass they sit in, like the hill's */
function drawGround(s, c, R, K) {
  const P = s.P, u = R.k, f = R.floor, pw = K.power * K.night;
  if (pw > 0.02 && !bare(s)) {
    const cx = R.x + R.w / 2;
    for (const [col, a, rx, ry, n] of [['#8CCB86', 0.2, 0.63, R.portrait ? 60 : 96, 9], ['#A5DB98', 0.38, 0.52, R.portrait ? 26 : 40, 7]]) {
      c.fillStyle = rgba(mix(P.hill, mix(hex(col), K.light, 0.42), a * pw)); poly(c, wool(cx, f + (ry + 8) * u, R.w * rx, ry * u, n, 1.4, 0.03, 0)); c.fill();
    }
  }
  // (put away, the hill draws it)
  if (K.away < 1) for (const { x, y, k, pen, tuft } of R.grass) {
    c.save(); c.translate(x, y); c.scale(k, k); c.translate(-tuft.x, -tuft.y); s.pen(pen);
    s.style.draw.meadow(s, c, tuft);
    s.pen(1 / pen); c.restore();
  }
}
const shadow = (s, c, x, y, rx, ry) => { if (bare(s)) return; c.beginPath(); c.ellipse(x, y, rx, ry, 0, 0, TAU); c.fillStyle = rgba(mix(s.P.hill2, s.P.ink, 0.35), 0.62); c.fill(); };
/* the wool's colours: in the shade, and where the picture lights it */
function woolly(s, K) {
  const P = s.P, base = mul(H.C.wool, P.paper), own = s.style.id === 'built-in';
  const dark = own ? mix(base, P.sky, 0.36) : mix(base, mix(P.sky, K.light, 0.55), 0.46), glow = mix(mix(base, WHITE, 0.75), K.light, own ? 0.4 : 0.72);
  return { shade: mix(mix(base, P.sky, 0.24), dark, K.night), light: mix(base, mix(mix(dark, WHITE, 0.12), glow, K.power), K.night) };
}

/* A sheep's head from the side: a face, an ear, an eye. `shut`: its eye is */
function drawSide(s, c, u, o, K, shade, light) {
  const sd = o.seed || 1, line = DET * clamp(u / 1.75, 0.8, 1.4);
  black(s, c, ellipse(2.4 * u, 1.2 * u, 5.7 * u, 7.3 * u, 22, 0, TAU, -0.62));
  black(s, c, ellipse(-4.4 * u, -2.6 * u, 5.2 * u, 2.3 * u, 14, 0, TAU, 0.62 - (o.ears || 0) * 0.9));
  const top = wool(-0.8 * u, -5.4 * u, 5.6 * u, 3.6 * u, 8, sd, 0.14, 0, 30);
  lit(s, c, top, shade, light, 0, 2 * u); outline(c, top, line * 0.8, sd);
  const blink = !K.still && hash(Math.floor(K.t * 1.1) + sd * 9) > 0.86 && (K.t * 1.1) % 1 < 0.14;
  if (blink || o.shut) { c.beginPath(); H.ribbon(c, ellipse(4.3 * u, -0.6 * u, 1.9 * u, 1.3 * u, 8, 0.3, Math.PI - 0.3), TEX * 1.2, 4, { tin: 1, tout: 1, w0: 0.9, w1: 0.9, amp: 0.1 }); fill(c, '#FFFFFF'); }
  else { if (!bare(s)) dot(c, 4.2 * u, -0.9 * u, (o.wide ? 2.35 : 1.9) * u, '#FFFFFF'); dot(c, (o.gaze === 'up' ? 4.5 : 4.9) * u, (o.gaze === 'up' ? -1.6 : -0.7) * u, 0.95 * u, H.INK); }
}
/* A sheep seen from behind, sitting up to watch (see the flock in story.js). `o` is how it is right now, each of its
   numbers anywhere between; `turn` is where it faces, `flip` how far it has come round (0 to 1), `hop` how high it is */
function drawSeat(s, c, x, y, u, o, K) {
  const P = s.P, { shade, light } = woolly(s, K), pw = K.power * K.night, line = DET * clamp(u / 1.75, 0.8, 1.4), sd = o.seed || 1;
  const blow = o.blow || 0, nap = o.nap || 0, side = o.side || 1, ears = o.ears || 0, up = clamp(o.up || 0, 0, 1.2) * 9 * u, by = -13.6 * u - up;
  c.save(); c.translate(x, y);
  shadow(s, c, 0, 1.2 * u, 17.5 * u, 4.4 * u);
  c.translate(0, -(o.hop || 0) * u); c.rotate(o.lean || 0);
  // asleep, it breathes
  if (nap > 0.5 && !K.still) c.scale(1, 1 + 0.018 * Math.sin(K.t * 1.7 + sd));
  if (up > 0.6 * u) { c.beginPath(); for (const lx of [-7, -2.6, 3, 7.4]) H.ribbon(c, [[lx * u, by + 9 * u], [lx * u, 0]], line * 1.6, lx, { tin: 1, tout: 1, w0: 1, w1: 1 }); fill(c); }
  const head = () => {
    const tilt = o.tilt || 0, turn = o.turn || 0;
    c.save();
    c.translate((tilt * 7 + turn * 1.5 + nap * side * 6) * u, by + (-19.6 + nap * 9.5 + blow * 1.5 + (o.nod || 0) * 2.6) * u);
    c.rotate(tilt * 0.34 + nap * side * 0.5);
    c.scale(lerp(0.6, 1, o.flip ?? 1), 1);
    if (turn) {
      c.scale(turn > 0 ? 1 : -1, 1);
      drawSide(s, c, u, o, K, shade, light);
    } else {
      // from behind: ears out to both sides, wool on top
      for (const q of [-1, 1]) {
        const a = 0.34 - ears * 0.95 - blow * 0.75 + nap * 0.45, ex = q * (5.2 + Math.cos(a) * 4.5) * u, ey = (-0.6 + Math.sin(a) * 4.5) * u;
        black(s, c, ellipse(ex, ey, 5.4 * u, 2.35 * u, 16, 0, TAU, q * a));
        if (pw > 0.02) { c.beginPath(); H.ribbon(c, ellipse(ex, ey, 5 * u, 1.9 * u, 12, Math.PI * 1.15, Math.PI * 1.85, q * a), TEX * 0.95, 7 + q, { tin: 3, tout: 3, amp: 0.1 }); c.fillStyle = rgba(light, 0.75 * pw); c.fill(); }
      }
      black(s, c, ellipse(0, 0.6 * u, 6.3 * u, 7.6 * u, 22));
      const cap = wool(0, (-5.6 - blow * 0.6) * u, 5.7 * u, (3.5 + blow * 1.7) * u, blow > 0.5 ? 14 : 8, sd, 0.14 + blow * 0.2, 0, 44);
      lit(s, c, cap, shade, light, 0, 2.2 * u); outline(c, cap, line * 0.9, sd);
    }
    c.restore();
  };
  // its head behind the body, or down on it when it's asleep
  if (nap < 0.5) head();
  const hoof = o.hoof || 0;
  if (Math.abs(hoof) > 0.05) {
    const q = Math.sign(hoof), k = Math.abs(hoof), ex = q * lerp(12.5, 15.5, k), ey = lerp(2, -(o.reach || 27), k), rim = rgba(mix(shade, light, 0.9));
    const arm = curve([[q * 11 * u, by - 4 * u], [((q * 11 + ex) / 2 + q * 1.8) * u, by + (ey * 0.45 - 3) * u], [ex * u, by + ey * u]], 3);
    for (const [w, col] of [[line * 2.2 + 3.4, rim], [line * 2.2, H.INK]]) { c.beginPath(); H.ribbon(c, arm, w / H.PW, 12, { tin: 1, tout: 1, w0: 1, w1: 1, amp: 0.3 }); fill(c, col); }
    dot(c, ex * u, by + (ey - 1.2) * u, 2.5 * u + 1.7, rim); dot(c, ex * u, by + (ey - 1.2) * u, 2.5 * u, H.INK);
  }
  const body = wool(0, by, 14.6 * u, 13.2 * u, blow > 0.5 ? 17 : 11, sd, 0.11 + blow * 0.09, lerp(0.15, 0.02, clamp(o.up || 0)), 72);
  lit(s, c, body, shade, light, 0, (5.2 - blow * 1.6) * u); outline(c, body, line * 1.15, sd * 3);
  // a few curls in the wool, and the tail
  c.beginPath(); for (const [qx, qy, a] of [[-6, -3, 0.2], [5.2, 1, 0.7], [-1.5, 4.2, 0.1]]) H.ribbon(c, ellipse(qx * u, by + qy * u, 2.5 * u, 1.9 * u, 9, Math.PI * (0.1 + a), Math.PI * (1.05 + a)), TEX, qx + sd, { tin: 2, tout: 3, amp: 0.2 });
  c.fillStyle = rgba(P.ink, 0.75); c.fill();
  const tail = wool(0, by + 9.4 * u, 3.3 * u, 3.7 * u, 6, sd + 2, 0.1, 0, 22);
  H.print(c, tail, mix(shade, light, 0.22)); outline(c, tail, line * 0.8, sd + 4);
  if (up <= 0.6 * u) for (const q of [-1, 1]) dot(c, q * 9.5 * u, -0.8 * u, 2 * u, H.INK);
  if (nap >= 0.5) head();
  c.restore();
}
/* ---------- the sheet as their blanket ---------- */
// the ground's y under the line, and how much nearer a row of them is: its cloth comes down in front of them
const ground = R => R.floor + 58 * (R.portrait ? 0.62 : 1) * R.k;
const rank = (R, row) => (Math.min(...R.seats.filter(q => q.id[0] === row).map(q => q.y)) - ground(R)) / window.StableBlanket.TILT - 34 * R.k;
/* Where each point of it lies, how high the backs under it are, and how high they go sitting up (see blanket.js): it goes
   over each back and, at its hem, over the heads that are out (`tucked`, see cinema.js), and sinks to the grass between them */
function lying(R, tucked) {
  const k = R.k, xs = tucked.map(q => q.x), left = Math.min(...xs) - 43 * k, right = Math.max(...xs) + (R.portrait ? 43 : 55) * k;
  const rows = [...new Set(tucked.map(q => q.id[0]))].map(row => rank(R, row)), z0 = rows[0] - 45 * k, z1 = rows.at(-1) + 75 * k;
  // (its points are as far apart going up and down over them as on the flat)
  const long = [0]; for (let q = 1; q <= 60; q++) { const z = lerp(z0, z1, q / 60); long.push(long[q - 1] + 1 + 3.2 * rows.reduce((sum, r) => sum + Math.exp(-(((z - r - 10 * k) / (34 * k)) ** 2)), 0)); }
  const deep = j => { const l = j * long[60], q = Math.max(1, long.findIndex(v => v >= l)); return lerp(z0, z1, (q - 1 + (l - long[q - 1]) / (long[q] - long[q - 1])) / 60); };
  const depths = Array.from({ length: 61 }, (_, q) => deep(q / 60));
  const lumps = tucked.flatMap(({ id, x, u, back, out }) => [{ x, z: rank(R, id[0]), wide: 17 * u, deep: 15 * u, high: back * u }, { x, z: z1 - 4 * u, wide: 12.5 * u, deep: 10 * u, high: 13 * out * u }]);
  return {
    high: 36 * Math.max(...tucked.map(q => q.u)),
    // (its edges aren't drawn with a ruler)
    at: (i, j) => { const q = j * 60, a = q | 0; return [lerp(left, right, i) + Math.sin(4 * j * j + 2 * i) * 8 * k, lerp(depths[a], depths[Math.min(60, a + 1)], q - a) + (Math.sin(i * 17) + 0.6 * Math.sin(i * 29 + 2)) * 19 * k * (1 - j) ** 3]; },
    over: (x, z) => {
      // (about the highest of them, with no crease where two meet)
      let sum = 0;
      for (const q of lumps) {
        const dx = (x - q.x) / q.wide, dz = (z - q.z) / q.deep, a = dx * dx + dz * dz;
        if (a < 9) sum += (q.high * (Math.exp(-0.9 * a * a) + 0.35 * Math.exp(-0.5 * a)) / 1.35) ** 4;
      }
      return sum ** 0.25;
    },
  };
}
/* A head out from under its hem, chin on the grass between two hooves, looking at us: `o.out` is how far (0 to 1) */
function drawPeek(s, c, x, y, u, o, K) {
  const { shade, light } = woolly(s, K), { seed, side, nap, turn } = o, line = DET * clamp(u / 1.75, 0.8, 1.4), a = 0.34 - o.ears * 0.95 + nap * 0.5;
  c.save(); c.translate(x, y + (4.4 - 11 * (1 - o.out) - o.hop * 0.3) * u);
  for (const q of [-1, 1]) black(s, c, ellipse(q * 9 * u, -0.4 * u, 2.7 * u, 2.1 * u, 14));
  c.translate(turn * 1.4 * u, (-6.8 + nap * 0.8) * u); c.rotate(turn * 0.07 + nap * side * 0.13); c.scale(lerp(0.6, 1, o.flip), 1);
  for (const q of [-1, 1]) black(s, c, ellipse(q * (5.2 + Math.cos(a) * 4.5) * u, (-0.6 + Math.sin(a) * 4.5) * u, 5.4 * u, 2.35 * u, 16, 0, TAU, q * a));
  black(s, c, ellipse(0, 0.6 * u, 6.3 * u, 7.6 * u, 22));
  const top = wool(0, -5.6 * u, 5.9 * u, 3.6 * u, 8, seed, 0.14, 0, 44);
  lit(s, c, top, shade, light, 0, 2 * u); outline(c, top, line * 0.9, seed);
  const blink = !K.still && hash(Math.floor(K.t * 1.1) + seed * 9) > 0.86 && (K.t * 1.1) % 1 < 0.14;
  for (const q of [-1, 1]) {
    if (blink || nap > 0.5) { c.beginPath(); H.ribbon(c, ellipse(q * 2.7 * u, 0.2 * u, 1.8 * u, 1.2 * u, 8, 0.3, Math.PI - 0.3), TEX * 1.2, 4, { tin: 1, tout: 1, w0: 0.9, w1: 0.9, amp: 0.1 }); fill(c, '#FFFFFF'); }
    else { if (!bare(s)) dot(c, q * 2.7 * u, 0, 2.2 * u, '#FFFFFF'); dot(c, (q * 2.7 + turn * 0.9) * u, 0.1 * u, u, H.INK); }
    dot(c, q * 1.1 * u, 5 * u, 0.5 * u, rgba(light, 0.55));
  }
  c.restore();
}
/* a tuft of wool in the air */
function drawTuft(s, c, x, y, r, K, sd) {
  const p = wool(x, y, r, r * 0.72, 6, sd, 0.18, 0, 20);
  H.print(c, p, mix(mul(H.C.wool, s.P.paper), K.light, 0.4 * K.power * K.night)); outline(c, p, TEX * 1.1, sd);
}
/* the wool that flies when he's turned up to 300%, `age` seconds after it: off everyone, out and up, then floating down */
function drawFlying(s, c, R, K, age) {
  if (age < 0 || age > 3 || K.still) return;
  c.save(); c.globalAlpha = 1 - smooth(2.2, 3, age);
  R.seats.forEach((q, i) => {
    const out = (1 - Math.exp(-2.6 * age)) / 2.6, a = -Math.PI / 2 + (hash(i * 3.3) - 0.5) * 2, v = (120 + hash(i * 7.1) * 130) * R.k;
    drawTuft(s, c, q.x + Math.cos(a) * v * out * 1.6 + Math.sin(age * 2.4 + i) * 7 * R.k, q.y - 24 * q.u + Math.sin(a) * v * out + 13 * R.k * age * age, (7 + hash(i) * 5) * R.k, K, i + 1);
  });
  c.restore();
}

/* the lamb's box, and the lamb: on it, on its way (`trip`, see story.js), or in the film, leaving only a little wool */
const BOX = { gx: 0, gy: 0, hop: -9, wob: -9, burst: 0, out: null, hopK: 1, lid: 0, open: false, openAt: -9, blinkAt: -9 };
function drawLamb(s, c, R, K) {
  const { x, y, k } = R.box, was = s.box, o = K.lamb, size = 1.19 * k;
  s.box = BOX; BOX.wob = K.jolt ?? -9;
  const own = s.boxAt(true).k, pen = 1 / s.back.close.life;
  shadow(s, c, x + 2 * size, y, 25 * size, 3.6 * size);
  c.save(); c.translate(x, y); c.scale(size / own, size / own); s.pen(pen); s.style.draw.box(s, c); s.pen(1 / pen); c.restore();
  s.box = was;
  const seat = [x + 3 * size, y - 29.5 * size];
  if (!K.trip) return K.given === 1 ? drawReader(s, c, ...seat, k, R.keeper.u, K.reader, K) : drawSeat(s, c, ...seat, k, { seed: 9.2, ...o }, K);
  // (away, it leaves them on the box)
  if (K.given === 1) { c.save(); c.translate(x + 9 * size, y - 31 * size); c.scale(-1, 1); drawBook(s, c, R.keeper.u, 1, [0, 0, 1.35, 1.2], s.P.beam); c.translate(9 * size, -9 * size); drawCap(c, R.keeper.u * CAP, 1, mul(H.C.navy, s.P.paper)); c.restore(); }
  for (const [dx, dy, r, sd] of [[-5, -30, 3.1, 4], [6.5, -29.2, 2.1, 7]]) drawTuft(s, c, x + dx * size, y + dy * size, r * size, K, sd);
}
/* The lamb with his cap on and his book open, sitting on its box and facing the flock. `o`: up and nap as the keeper's, how
   far it has come round (`flip`), and its `mouth`; `v` is the keeper's scale, which the book and the cap are drawn in */
function drawReader(s, c, x, y, u, v, o, K) {
  const { shade, light } = woolly(s, K), line = DET * clamp(u / 1.75, 0.8, 1.4), up = o.up || 0, nap = o.nap || 0, asleep = nap > 0.5, mouth = asleep ? 0 : o.mouth, breath = asleep && !K.still ? Math.sin(K.t * 1.7) : 0;
  c.save(); c.translate(x, y);
  shadow(s, c, 0, 1.2 * u, 17.5 * u, 4.4 * u);
  c.translate(0, -(o.hop || 0) * u); c.scale(-lerp(0.6, 1, o.flip), 1);
  const tail = wool(-14.5 * u, -6 * u, 3.4 * u, 3.2 * u, 6, 4, 0.12, 0, 20); H.print(c, tail, mix(shade, light, 0.4)); outline(c, tail, line * 0.8, 3);
  c.rotate(nap * 0.12);
  const body = wool(-1 * u, -13.2 * u, 14 * u, 13.2 * (1 + breath * 0.018) * u, 11, 9.2, 0.11, 0.12, 72);
  lit(s, c, body, shade, light, 0, 5.2 * u); outline(c, body, line * 1.15, 27.6);
  c.beginPath(); for (const [qx, qy, a] of [[-7, -15, 0.2], [-2, -8, 0.7], [-9, -7, 0.1]]) H.ribbon(c, ellipse(qx * u, qy * u, 2.5 * u, 1.9 * u, 9, Math.PI * (0.1 + a), Math.PI * (1.05 + a)), TEX, qx, { tin: 2, tout: 3, amp: 0.2 });
  c.fillStyle = rgba(s.P.ink, 0.75); c.fill();
  // its hind legs over the edge of the box, one of them swinging to the story
  const swing = K.still || asleep ? 0 : Math.sin(K.t * 2.4) * 1.3;
  for (const [a, b] of [[6, swing], [10, 0]]) { c.beginPath(); H.ribbon(c, curve([[a * u, -3.4 * u], [(a + 5) * u, -2 * u], [(a + 5.6 + b) * u, 5 * u]], 3), line * 2, a, { tin: 1, tout: 1, w0: 1, w1: 1, amp: 0.2 }); fill(c); dot(c, (a + 5.6 + b) * u, 5.4 * u, 1.9 * u, H.INK); }
  // the head: it follows the lines, and looks over the book; nodding off, it goes down on it
  c.save(); c.translate((4.5 + nap * 5) * u, (-29.5 + nap * 7.5) * u); c.rotate(lerp(0.16 + (K.still ? 0 : 0.05 * Math.sin(K.t * 1.3)), -0.16, up) + nap * 0.42 - mouth * 0.09);
  drawSide(s, c, u * 1.12, { ...o, seed: 9.2, shut: asleep, wide: up > 0.5, gaze: '', ears: -0.35 + 0.4 * up }, K, shade, light);
  if (mouth > 0.12) { const lips = ellipse(7 * u, 7 * u, 1.5 * u, (0.6 + 2.3 * mouth) * u, 14, 0, TAU, -0.95); H.print(c, lips, mix(hex('#E0786A'), s.P.ink, 0.12)); outline(c, lips, TEX, 3); }
  c.translate(-2.2 * u, -7.4 * u); c.rotate(-0.2); drawCap(c, v * CAP, 1, mul(H.C.navy, s.P.paper));
  c.restore();
  // the book, and a hoof on it
  const at = [[20, -3.4, 0.72, 0.66], [15, -4.6, 1.35, 1.2]], book = at[0].map((q, i) => lerp(q, at[1][i], nap)), pw = K.power * K.night;
  book[0] *= u / v; book[1] = book[1] * u / v + (asleep ? 0 : 0.25 * up);
  const [hx, hy] = drawBook(s, c, v, 1, book, mix(s.P.beam, K.light, pw))(1, WIDE * 0.55, HIGH * 0.3);
  c.beginPath(); H.ribbon(c, curve([[5.5 * u, -15 * u], [10 * u, -10 * u], [hx, hy]], 3), line * 2.1, 12, { tin: 1, tout: 1, w0: 1, w1: 1, amp: 0.3 }); fill(c); dot(c, hx, hy, 2.2 * u, H.INK);
  c.restore();
}
/* His cap and his book, on their way from one to the other: a gust has them */
function drawGiven(s, c, R, K) {
  const k = K.given, { x, y, u } = R.keeper, { x: bx, y: by, k: b } = R.box, high = Math.sin(k * Math.PI);
  for (const [from, to, rise, spin, draw] of [
    [[x - 1.2 * u, y - 37.5 * u], [bx + b, by - 67 * b], 62, -TAU, () => drawCap(c, u * lerp(1, CAP, k), 1, mul(H.C.navy, s.P.paper))],
    [[x - 2 * u, y - 16 * u], [bx - 21 * b, by - 43 * b], 30, TAU, () => drawBook(s, c, u, 1, [0, HIGH / 2, 0.5, 0.5 + 0.4 * high], s.P.beam)],
  ]) { c.save(); c.translate(lerp(from[0], to[0], k), lerp(from[1], to[1], k) - high * rise * R.k); c.rotate(spin * smooth(0, 1, k)); c.scale(-1, 1); draw(); c.restore(); }
}
function drawTrip(s, c, R, K) {
  const T = K.trip;
  if (!T || T.gone || K.still) return;
  const { x, y, k } = R.box, box = [x + 3.6 * k, y - 35 * k, 1], ground = R.portrait ? [x - 8 * k, y - 78 * k, 1] : [x - 44 * k, y - 62 * k, 0.95], sheet = R.portrait ? [R.x + R.w * 0.42, R.y + R.h * 0.95, 0.5] : [R.x + R.w * 0.925, R.y + R.h * 0.97, 0.62];
  const [a, b, high] = { down: [box, ground, 26], in: [ground, sheet, 46], out: [sheet, ground, 40], up: [ground, box, 34] }[T.hop], f = T.k, sc = lerp(a[2], b[2], f);
  const X = lerp(a[0], b[0], f), Y = lerp(a[1], b[1], f) - Math.sin(f * Math.PI) * high * k, left = b[0] < a[0];
  // into the picture, and out of it, it fades with the light on it
  const seen = T.hop === 'in' ? 1 - smooth(0.82, 1, f) : T.hop === 'out' ? smooth(0, 0.18, f) : 1;
  c.save(); c.globalAlpha = seen; c.translate(X, Y); c.scale((left ? -1 : 1) * sc, sc); c.rotate(lerp(-0.34, 0.3, f) * (T.hop === 'in' ? 0.7 : 1));
  s.style.draw.sheep(c, 1.12 * k, woolly(s, K).light, { state: f > 0 && f < 1 ? 'leap' : 'land', vx: 0, vd: 0, seed: 3, joy: -99 }, 0);
  c.restore();
}

/* His book, `HIGH` by `WIDE`, open: a lighthouse on its cover, its pages to him. `x`, `y` is the foot of its spine, `lean`
   how far its top leans away from him, and `open` how far each cover is from closed. Every corner is placed in space,
   and seen from a little above and behind him. Returns where a point on the near cover is, for his hand. */
const HIGH = 11.4, WIDE = 7.8, ACROSS = 0.2, DOWN = 0.3;
function drawBook(s, c, u, wd, [x, y, lean, open], light) {
  const P = s.P, C = H.C, up = [Math.sin(lean), -Math.cos(lean)], to = [-Math.cos(lean), -Math.sin(lean)], a = Math.cos(open), b = Math.sin(open);
  // on the near cover (1) or the far one (-1): how far out from the spine, up it, and off the cover, towards the other
  const at = (side, out, high, off = 0) => { const k = out * a + off * b, z = side * (out * b - off * a); return [(x + up[0] * high + to[0] * k + z * ACROSS) * u, (y + up[1] * high + to[1] * k + z * DOWN) * u]; };
  const quad = (side, w, h0, h1, off) => [at(side, 0, h0, off), at(side, w, h0, off), at(side, w, h1, off), at(side, 0, h1, off)];
  const red = mul(C.chimney, P.paper), paper = mix(mix(mul(hex('#FFFBEF'), P.paper), P.beam, 0.2), light, 0.12), line = DET * 0.78 * wd;
  const print = (q, col, w, sd) => { H.print(c, q, col); c.beginPath(); edges(c, q, w, sd, true, { ov: 0.3 }); fill(c); };
  // whether the near cover is seen from inside: open flat in his lap
  const inside = b * (Math.cos(lean) * ACROSS + Math.sin(lean) * DOWN) > a;
  for (const side of [-1, 1]) {
    const cover = quad(side, WIDE, 0, HIGH, 0), leaves = quad(side, WIDE - 0.7, 0.5, HIGH - 0.5, 1.2), shut = side > 0 && !inside;
    if (shut) print(leaves, mix(paper, P.ink, 0.16), TEX * wd, 57);
    print(cover, shut ? red : mix(red, P.ink, 0.3), line, 52 + side);
    if (shut) {
      const on = q => q.map(([o, h]) => at(1, o * WIDE, h * HIGH));
      for (const q of [[[0.2, 0.15], [0.8, 0.15], [0.74, 0.31], [0.26, 0.31]], [[0.28, 0.38], [0.72, 0.38], [0.66, 0.55], [0.34, 0.55]], [[0.24, 0.58], [0.76, 0.58], [0.76, 0.63], [0.24, 0.63]], [[0.36, 0.66], [0.64, 0.66], [0.64, 0.75], [0.5, 0.86], [0.36, 0.75]]]) { poly(c, on(q)); fill(c, mul(C.yolk, P.paper)); }
    } else {
      print(leaves, paper, TEX * 1.1 * wd, 55 + side);
      c.beginPath();
      for (let i = 0; i < 5; i++) { const h = HIGH * (0.8 - i * 0.14), q = [at(side, 1.5, h, 1.2), at(side, i === 4 ? 4 : WIDE - 1.9, h, 1.2)]; c.moveTo(...q[0]); c.lineTo(...q[1]); }
      c.strokeStyle = rgba(P.ink, 0.42); c.lineWidth = 0.75 * wd * H.PW; c.stroke();
    }
  }
  return at;
}
/* His head, from where his neck is: beard, nose and cap, from the side as he reads, and from the front once he has
   turned to whoever's watching. `shut`: his eyes are */
const lid = (c, u, x, y, r) => { c.beginPath(); H.ribbon(c, ellipse(x * u, y * u, r * u, r * 0.72 * u, 8, 0.2, Math.PI - 0.2), TEX * 1.2, 4, { tin: 1, tout: 1, w0: 0.9, w1: 0.9, amp: 0.1 }); fill(c); };
const says = (c, u, x, y, wide, mouth) => { if (mouth > 0.12) { c.beginPath(); c.ellipse(x * u, y * u, (0.7 + wide * mouth) * u, (0.3 + 1.15 * mouth) * u, 0, 0, TAU); fill(c); } };
/* His cap, about its middle; on the lamb it's `CAP` times its size on him */
const CAP = 0.78;
function drawCap(c, u, wd, navy) {
  const U = q => q.map(([a, b]) => [a * u, b * u]), cap = curve(U([[-5, 2.7], [-5.2, -1.1], [-1, -2.9], [4, -2.1], [6, 2.1], [1, 2.3]]), 2, true);
  H.print(c, cap, navy); c.beginPath(); loop(c, cap, DET * 0.9 * wd, 8); H.ribbon(c, U([[3.4, 2.2], [10, 3.3]]), DET * 1.7 * wd, 9, { tin: 1, tout: 2 }); fill(c);
}
function drawProfile(c, u, wd, { mouth, shut, bald, face, hair, navy }) {
  const U = q => q.map(([a, b]) => [a * u, b * u]);
  const head = ellipse(0.7 * u, -5 * u, 5.4 * u, 5.8 * u, 26); H.print(c, head, face);
  const beard = curve(U([[-4.5, -5], [-3.8, 0.4], [0.6, 3], [5, 1], [6.4, -3.4], [3.4, -3.2], [0, -3.4]]), 2, true); H.print(c, beard, hair);
  outline(c, head, DET * wd, 6, { over: 0.04 }); outline(c, beard, TEX * 1.2 * wd, 7);
  says(c, u, 3.6, -0.9, 0.55, mouth);
  const nose = ellipse(6.6 * u, -5.2 * u, 1.75 * u, 1.45 * u, 14); H.print(c, nose, mix(face, hex('#E0786A'), 0.5)); outline(c, nose, TEX * wd, 8);
  if (shut) lid(c, u, 3.3, -6.6, 1.5); else dot(c, 3.4 * u, -6.7 * u, 0.95 * u, H.INK);
  if (!bald) { c.translate(0, -10.5 * u); return drawCap(c, u, wd, navy); }
  // without his cap: what hair he has left, and one that stands up
  const tuft = curve(U([[-4.6, -3.6], [-5.8, -6.4], [-4.6, -8.8], [-2.6, -8.6], [-2.6, -5.6]]), 2, true); H.print(c, tuft, hair); outline(c, tuft, TEX * 1.2 * wd, 9);
  c.beginPath(); H.ribbon(c, curve(U([[0.4, -10.8], [-0.6, -13], [1.6, -14.2], [2.2, -12.8]]), 2), TEX * 1.1 * wd, 6, { tin: 1, tout: 3 }); fill(c);
}
function drawFace(c, u, wd, { mouth, shut, face, hair, navy }) {
  const U = q => q.map(([a, b]) => [a * u, b * u]);
  const head = ellipse(0, -5 * u, 5.7 * u, 5.8 * u, 26); H.print(c, head, face);
  const beard = curve(U([[-5.7, -4.8], [-5.4, -0.4], [-3, 2.7], [0, 3.6], [3, 2.7], [5.4, -0.4], [5.7, -4.8], [3.6, -3], [0, -2.4], [-3.6, -3]]), 2, true); H.print(c, beard, hair);
  outline(c, head, DET * wd, 6, { over: 0.04 }); outline(c, beard, TEX * 1.2 * wd, 7);
  says(c, u, 0, -0.4, 0.7, mouth);
  const nose = ellipse(0, -3.9 * u, 1.75 * u, 1.5 * u, 14); H.print(c, nose, mix(face, hex('#E0786A'), 0.5)); outline(c, nose, TEX * wd, 8);
  for (const q of [-1, 1]) if (shut) lid(c, u, q * 2.6, -6, 1.3); else dot(c, q * 2.6 * u, -5.9 * u, 0.95 * u, H.INK);
  const cap = curve(U([[-5.6, -8.2], [-6.4, -11.2], [-3.4, -13.6], [0, -14], [3.4, -13.6], [6.4, -11.2], [5.6, -8.2], [0, -8.9]]), 2, true); H.print(c, cap, navy); outline(c, cap, DET * 0.9 * wd, 8);
  const peak = curve(U([[-5.2, -8.5], [0, -9.4], [5.2, -8.5], [3.4, -7.8], [0, -7.5], [-3.4, -7.8]]), 2, true); poly(c, peak); fill(c);
}

/* The keeper on his chair, reading to them: he faces the sheet. `o`: up, low, slump, nap and face (see story.js), each
   anywhere between 0 and 1, and `mouth`, how wide it's open */
function drawKeeper(s, c, x, y, u, o, K) {
  const P = s.P, C = H.C, navy = mul(C.navy, P.paper), skin = mul(C.skin, P.paper), white = mul(WHITE, P.paper), pw = K.power * K.night, shirt = mix(white, K.light, 0.35 * pw), wd = clamp(u / 2.2, 0.9, 1.35);
  const far = v => mix(v, P.sky, 0.24), wood = far(mul(C.wood, P.paper)), up = o.up || 0, low = o.low || 0, nap = o.nap || 0, asleep = nap > 0.5, snore = asleep && !K.still ? Math.sin(K.t * 2.1) : 0;
  // between his three ways of holding the book: reading, lowered, and in his lap
  const at = (a, b, z) => a.map((v, i) => (Array.isArray(v) ? at(v, b[i], z[i]) : v + low * (b[i] - v) + nap * (z[i] - v)));
  const plank = (q, w, sd, ov = 0.3, col = wood) => { H.print(c, q, col); c.beginPath(); edges(c, q, w, sd, true, { ov }); fill(c); };
  const limb = (pts, w, col, sd) => {
    const a = [], b = [];
    pts.forEach((p, i) => { const f = pts[Math.max(0, i - 1)], t = pts[Math.min(pts.length - 1, i + 1)], l = Math.hypot(t[0] - f[0], t[1] - f[1]) || 1, nx = -(t[1] - f[1]) / l * w, ny = (t[0] - f[0]) / l * w; a.push([(p[0] + nx) * u, (p[1] + ny) * u]); b.push([(p[0] - nx) * u, (p[1] - ny) * u]); });
    const q = [...a, ...b.reverse()]; H.print(c, q, col); outline(c, dens(q, 3, true), DET * 0.85 * wd, sd, { over: 0.03 });
  };
  const boot = bx => { const q = curve([[bx - 2.2, -4.2], [bx + 1.6, -4.2], [bx + 2, -2.6], [bx + 5.6, -1.6], [bx + 5.4, 0], [bx - 2.2, 0]].map(([a, b]) => [a * u, b * u]), 2, true); H.print(c, q, mix(P.ink, navy, 0.25)); outline(c, q, DET * 0.8 * wd, 9); };
  const U = q => q.map(([a, b]) => [a * u, b * u]);
  c.save(); c.translate(x, y);
  shadow(s, c, 2 * u, 0.6 * u, 17 * u, 3.4 * u);
  c.scale(-1, 1);
  for (const [a, b] of [[[-7.4, -12], [-9.2, 0]], [[4.6, -12], [5.6, 0]], [[-9.2, -29], [-7.8, -12]]]) plank(U([[a[0] - 0.9, a[1]], [a[0] + 0.9, a[1]], [b[0] + 0.8, b[1]], [b[0] - 0.8, b[1]]]), TEX * 1.25, a[0]);
  for (const v of [-27, -23.4]) plank(U([[-9.8, v], [-5.8, v + 0.4], [-5.7, v + 2.3], [-9.5, v + 1.9]]), TEX * 1.2, v);
  plank(U([[-9, -13], [6.4, -13], [6.2, -11], [-8.8, -11]]), TEX * 1.4, 36, 0.5);
  // (up and about on the hill, he leaves his book on it)
  if (K.out) { drawBook(s, c, u, wd, [6, -13.6, -1.5, 0.12], P.beam); c.restore(); return; }
  boot(10.6); limb([[-3, -14.2], [7.6, -15], [9.4, -13.4], [10.6, -3.6]], 2.15, far(navy), 41);
  boot(6.6); limb([[-4, -14.6], [5.4, -15.2], [6.9, -13.4], [6.8, -3.6]], 2.35, navy, 42);
  // from the hips up he leans: into his nap, and with a sigh
  c.save(); c.translate(-4 * u, -14 * u); c.rotate(nap * 0.1 + (o.slump || 0) * 0.07 + snore * 0.008); c.translate(4 * u, 14 * u);
  const body = curve(U([[-6.6, -13], [-7.2, -20], [-5.6, -27.6], [0, -28.8], [4, -26.6], [4.6, -19], [4.4, -13]]), 2, true);
  H.print(c, body, shirt);
  c.save(); poly(c, body, true, H.REGX, H.REGY); c.clip(); for (let i = 0; i < 4; i++) { c.fillStyle = rgba(navy); c.fillRect(-10 * u, (-26.4 + i * 3.7) * u + H.REGY, 20 * u, 1.75 * u); } c.restore();
  outline(c, body, DET * wd, 43, { over: 0.03 });
  // the head: beard, cap; nodding off, his chin is on his chest
  // (turning to look at you, he's narrow for a moment, and then it's his face)
  const round = clamp(o.face || 0), front = round > 0.5, blinks = !K.still && K.t % 4.7 < 0.13;
  c.save(); c.translate((-0.4 + 1.6 * nap) * u, (-29 + 2.6 * nap + (o.slump || 0) * 1.1) * u); c.rotate((lerp(lerp(0.1, -0.12, up), 0.55, nap) + (o.slump || 0) * 0.12 + snore * 0.03) * (1 - round));
  c.scale(lerp(0.5, 1, Math.abs(round * 2 - 1)), 1);
  (front ? drawFace : drawProfile)(c, u, wd, { mouth: o.mouth, shut: asleep || blinks, bald: K.given > 0, face: mix(skin, K.light, 0.14 * pw), hair: shirt, navy });
  c.restore();
  // the book, and the arm that holds it
  const on = K.given ? () => [4.4 * u, -14.4 * u] : drawBook(s, c, u, wd, at([12.2, -16.6, 0.62, 0.62], [9.4, -15.6, 1.12, 0.8], [0.4, -16.2, 1.5, 1.4]), mix(P.beam, K.light, pw));
  const [hx, hy] = on(1, ...at([WIDE * 0.5, 0.9], [WIDE * 0.55, 1.2], [WIDE * 0.5, 4.4])).map(v => v / u);
  limb([[-1, -24.5], at([1.8, -17.6], [1, -17.4], [-1.2, -18.4]), [hx - 0.8, hy]], 1.75, shirt, 44);
  dot(c, hx * u, hy * u, 1.75 * u, skin); c.beginPath(); H.ribbon(c, ellipse(hx * u, hy * u, 1.75 * u, 1.75 * u, 12), TEX * wd, 5, { tin: 1, tout: 1, w0: 1, w1: 1 }); fill(c);
  c.restore(); c.restore();
}

/* ---------- lettering ---------- */
// light at night, ink by day
const chalk = (s, K, a = 1) => rgba(mix(s.P.ink, mix(s.P.beam, WHITE, 0.25), smooth(0.4, 0.7, K.night)), a);
/* three z's rising from someone asleep */
function drawZs(s, c, x, y, k, K, seed) {
  for (let i = 0; i < 3; i++) { const f = K.still ? (i + 0.6) / 3 : (K.t * 0.32 + seed + i / 3) % 1; label(c, 'z', x + f * 27 * k, y - f * 36 * k, (13 + f * 13) * k, chalk(s, K, K.still ? 0.9 : Math.sin(Math.min(1, f * 1.15) * Math.PI)), 'center', -0.12); }
}
/* a word beside someone's head, popping in */
function drawSaid(s, c, x, y, size, words, age, K, turn = -0.08) {
  const k = K.still ? 1 : pop(age / 0.24);
  if (k < 0.02) return;
  c.save(); c.translate(x, y); c.scale(k, k); label(c, words, 0, 0, size, chalk(s, K), 'center', turn); c.restore();
}
/* short strokes under the sheet as he booms */
function drawBoom(s, c, R, K, a) {
  if (a < 0.02) return;
  const cx = R.x + R.w / 2, y = R.y + R.h + R.hem + 14 * R.k;
  c.beginPath(); for (let i = -5; i <= 5; i++) if (i) { const X = cx + i * R.w * 0.091; H.ribbon(c, [[X, y], [X + i * 5 * R.k, y + 36 * R.k * a]], DET * 2.1, i + 8, { tin: 2, tout: 8, w0: 0.9, w1: 0.25 }); }
  fill(c, chalk(s, K));
}

window.StableStage = { sheetRect, pictureRect, frontTop, hung, ground, lying, castOn, rollAt, drawSheet, drawShade, drawFlap, clipFlap, drawPicture, drawGround, drawSeat, drawPeek, drawFlying, drawLamb, drawTrip, drawGiven, drawKeeper, drawZs, drawSaid, drawBoom };
})();
