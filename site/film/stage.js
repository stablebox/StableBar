/* The open-air cinema of "Stably Ever After": a bed sheet on a washing line, the flock in front of it, a lamb on its
   box, and the keeper reading. It draws with the page's pen, so each theme draws it in its own style (see STYLES in
   scene.js). Only drawing: where things stand comes from story.js, how they are right now from cinema.js, in K:
     night, power  how dark it is, and how brightly the sheet is lit (0 to 1); light, the colour the picture throws
     t, still      the time, and whether nothing may move
     sway, gust    how far the wind has moved along the cloth, and how hard it blows */
(() => {
'use strict';
const H = window.Hill;
if (!H) return;
const { TAU, clamp, lerp, smooth, hash, rng, hex, mix, mul, rgba, curve, dens, ellipse, poly, loop, edges, dot, label, quaver, pop, SIL, DET, TEX } = H;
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
  if (bare(s)) {
    c.clip(); c.beginPath();
    const xs = pts.map(p => p[0]), ys = pts.map(p => p[1]), x0 = Math.min(...xs), x1 = Math.max(...xs), y1 = Math.max(...ys) + dy;
    for (let y = Math.min(...ys); y < y1 + (x1 - x0); y += 6.5 * H.PW) { c.moveTo(x0, y); c.lineTo(x1, y - (x1 - x0)); }
    c.strokeStyle = rgba(s.P.ink, 0.42); c.lineWidth = 0.8 * H.PW; c.stroke();
  } else fill(c, shade);
  c.restore();
}
// a fold that's still in the cloth: a line that comes and goes, softer than the pen's
const crease = (c, x0, y0, x1, y1, w) => { const mx = (x0 + x1) / 2, my = (y0 + y1) / 2, [nx, ny] = Math.abs(x1 - x0) > Math.abs(y1 - y0) ? [0, w] : [w, 0]; c.moveTo(x0, y0); c.quadraticCurveTo(mx + nx, my + ny, x1, y1); c.quadraticCurveTo(mx - nx, my - ny, x0, y0); };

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
// what the sheet's drawing covers, and the picture's
const sheetRect = R => { const u = R.portrait ? 0.62 * R.k : R.k; return { x: R.x - R.m - 52 * u, y: R.y - R.m - 38 * u, w: R.w + 2 * R.m + 104 * u, h: R.floor + 60 * u - (R.y - R.m - 38 * u) }; };
const pictureRect = R => ({ x: R.x - 2, y: R.y - 2, w: R.w + 4, h: R.h + 26 * R.k });

/* the sheet pegged to its line, its hem with the words on it, and the seam: stitched in red as far as the story has
   got (K.at, 0 to 1), the needle where it is (K.seam is how much of it shows) */
function drawSheet(s, c, R, K) {
  const { u, x0, x1, y0, y1, wave, sag, line } = cloth(R, K), P = s.P, C = H.C, pw = K.power * K.night;
  const dusky = mix(mul(C.wood, P.paper), P.sky, 0.45);
  for (const [px, k] of [[x0 - 26 * u, 0], [x1 + 26 * u, 1]]) {
    const top = line(px), foot = R.floor + 58 * u, q = [[px - 4 * u, top - 26 * u], [px + 4 * u, top - 26 * u], [px + 5 * u, foot], [px - 5 * u, foot]];
    H.print(c, q, k ? mix(dusky, P.beam, 0.35) : dusky); c.beginPath(); edges(c, q, DET * 1.05, 61 + k, true, { ov: 1 });
    H.ribbon(c, [[px - 15 * u, top - 9 * u], [px + 15 * u, top - 10 * u]], DET * 1.8, 65 + k, { tin: 1, tout: 1 }); fill(c);
  }
  // the light the cloth gives off: one flat, larger print, no blur
  if (pw > 0.02 && !bare(s)) { rounded(c, x0 - 24 * u, y0 - 18 * u, x1 + 24 * u, y1 + 26 * u, 34 * u); c.fillStyle = rgba(mix(K.light, P.beam, 0.3), 0.13 * pw); c.fill(); }
  const top = [], hem = [];
  for (let X = x0; X <= x1 + 0.1; X += 8) { top.push([X, y0 + sag(X)]); hem.push([X, y1 + wave(X)]); }
  const edge = [...top, [x1 + 2 * u, lerp(y0, y1, 0.35)], [x1 - 1.5 * u, lerp(y0, y1, 0.7)], ...hem.reverse(), [x0 + 2 * u, lerp(y0, y1, 0.7)], [x0 - 2 * u, lerp(y0, y1, 0.35)]];
  const paper = mul(WHITE, P.paper);
  H.print(c, edge, mix(paper, mix(mix(paper, P.sky, 0.26), mix(paper, hex('#FFF9EA'), 0.55), K.power), K.night));
  // creases, where it was folded
  const blank = 1 - (K.shown || 0);
  if (blank > 0.02) {
    c.beginPath();
    for (const f of [1 / 3, 2 / 3]) crease(c, lerp(x0, x1, f), y0 + 12 * u, lerp(x0, x1, f) + 2 * u, y1 - 10 * u, 1.3 * u);
    crease(c, x0 + 12 * u, (y0 + y1) / 2, x1 - 12 * u, (y0 + y1) / 2 + 3 * u, 1.3 * u);
    c.fillStyle = rgba(bare(s) ? P.ink : P.sky, 0.36 * blank); c.fill();
  }
  // the seam
  const from = x0 + 12 * u, to = x1 - 12 * u, seam = K.seam || 0, low = X => y1 - 8 * u + wave(X);
  const size = u * (R.portrait ? 1.5 : 1), now = lerp(from, to - 32 * size, K.at || 0);
  for (const red of seam > 0.02 ? [false, true] : [false]) {
    c.beginPath();
    for (let X = from; X < to; X += 15 * u) if (!red || X < now) { const end = red ? Math.min(X + 7.5 * u, now) : X + 7.5 * u; c.moveTo(X, low(X)); c.lineTo(end, low(end)); }
    c.strokeStyle = red ? rgba(mul(C.chimney, P.paper), seam) : rgba(P.sky, 0.55); c.lineWidth = (red ? 2.7 : 1.5) * H.PW; c.stroke();
  }
  outline(c, dens(edge, 7, true), SIL * 0.92, 5, { over: 0.02 });
  if (seam > 0.02) drawNeedle(c, now, low(now), size * (1 + 0.25 * (K.grab || 0)), seam, P);
  // the line and its pegs
  const L = []; for (let X = x0 - 26 * u; X <= x1 + 26 * u; X += 9) L.push([X, line(X)]);
  c.beginPath(); H.ribbon(c, L, DET, 77, { tin: 2, tout: 2, w0: 1, w1: 1 }); fill(c);
  for (let i = 0; i < R.pegs; i++) {
    const px = lerp(x0 + 9 * u, x1 - 9 * u, i / (R.pegs - 1)), py = line(px), q = [[px - 3.4 * u, py - 7 * u], [px + 3.4 * u, py - 7 * u], [px + 2.8 * u, py + 13 * u], [px - 2.8 * u, py + 13 * u]];
    H.print(c, q, mul(i % 3 === 1 ? C.chimney : C.yolk, P.paper)); c.beginPath(); edges(c, q, TEX * 1.15, 80 + i, true, { ov: 0.4 }); fill(c);
  }
  if (K.words) drawWords(s, c, R, K);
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

/* What's on the cloth: the film (`im`, K.shown is how much of it shows), in thin upright strips that move with it, or
   the invitation to play it */
function drawPicture(s, c, R, K, im) {
  const { u, wave, sag } = cloth(R, K), { x, y, w, h } = R, shown = im ? K.shown : 0;
  if (shown > 0.01) {
    // (it gives way to the pegs too, but without their corners: straight lines in it stay smooth)
    const above = X => y + sag(X) ** 2 / (8 * u), below = X => y + h + wave(X) * 0.6, still = K.still;
    c.save();
    if (still) c.drawImage(im, x, y, w, h);
    else {
      c.beginPath(); c.moveTo(x, above(x));
      for (let X = x; X <= x + w + 0.1; X += w / 120) c.lineTo(X, above(X));
      for (let X = x + w; X >= x - 0.1; X -= w / 120) c.lineTo(X, below(X));
      c.closePath(); c.clip();
      const st = Math.max(4, w / 220), iw = im.width, ih = im.height;
      for (let X = 0; X < w; X += st) {
        const ws = Math.min(st, w - X), mid = x + X + ws / 2, a = above(mid) - 1;
        c.drawImage(im, X / w * iw, 0, ws / w * iw, ih, x + X, a, ws + 0.6, below(mid) + 1 - a);
      }
    }
    c.restore();
    // (faded as a whole: the strips overlap)
    if (shown < 1) { c.save(); c.globalCompositeOperation = 'destination-in'; c.fillStyle = `rgba(0, 0, 0, ${shown})`; c.fillRect(x - 9, y - 9, w + 18, h + 60 * R.k); c.restore(); }
  }
  if (K.disc > 0.01) drawInvite(s, c, R, K, shown);
}
/* the play button in the middle of the sheet, and under it what it says: [large, small], for a sheet that's blank */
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
const frontTop = R => R.floor - 140 * R.k;

/* the meadow, and the light that falls on it */
function drawGround(s, c, R, K) {
  const g = s.g, { W, H: tall } = g, P = s.P, u = R.k, f = R.floor, pw = K.power * K.night;
  const pts = R.portrait
    ? [[-30, f + 6 * u], [W * 0.3, f - 8 * u], [W * 0.7, f - 2 * u], [W + 30, f + 14 * u]]
    : [[-30, f + 12 * u], [W * 0.14, f - 4 * u], [W * 0.36, f - 12 * u], [W * 0.58, f - 4 * u], [W * 0.76, f + 26 * u], [W * 0.9, f + 62 * u], [W + 40, f + 100 * u]];
  const ridge = curve(pts, 7), hill = [...ridge, [W + 60, tall + 60], [-60, tall + 60]];
  H.print(c, hill, mix(mix(P.hill, P.hill2, 0.45), mix(P.hill, P.sky, 0.16), K.night));
  if (pw > 0.02 && !bare(s)) {
    const cx = R.x + R.w / 2;
    c.save(); poly(c, hill, true, H.REGX, H.REGY); c.clip();
    for (const [col, a, dy, rx, ry, n] of [['#8CCB86', 0.2, 30, 0.63, R.portrait ? 60 : 96, 9], ['#A5DB98', 0.38, 8, 0.52, R.portrait ? 26 : 40, 7]]) {
      c.fillStyle = rgba(mix(P.hill, mix(hex(col), K.light, 0.42), a * pw)); poly(c, wool(cx, f + dy * u, R.w * rx, ry * u, n, 1.4, 0.03, 0)); c.fill();
    }
    c.restore();
  }
  // its grass in ink doesn't change with the light, so it's kept
  s.layer(c, 'meadow', { x: 0, y: frontTop(R), w: W, h: tall - frontTop(R) }, x => {
    const rand = rng(29);
    x.beginPath();
    for (let i = 0; i < (R.portrait ? 10 : 34); i++) {
      const X = rand() * W, y = (ridge.find(p => p[0] > X) || ridge.at(-1))[1] + 14 + rand() * (tall - f - 30), n = 3 + (rand() * 2 | 0);
      for (let k = 0; k < n; k++) { const l = (9 + rand() * 7) * u, a = -Math.PI / 2 + (k - (n - 1) / 2) * 0.34; H.ribbon(x, [[X + k * 3 * u, y], [X + k * 3 * u + Math.cos(a) * l * 0.7, y + Math.sin(a) * l]], TEX, i * 7 + k, { tin: 1, tout: 6, w0: 0.9, w1: 0.1, amp: 0.3 }); }
    }
    H.ribbon(x, ridge, SIL, 91, { tin: 4, tout: 4, w0: 0.8, w1: 0.8 });
    for (const [X, y] of ridge.filter((_, i) => i % 5 === 2)) H.ribbon(x, [[X, y + 1], [X + (hash(X) - 0.3) * 6 * u, y - (6 + hash(X + 3) * 7) * u]], TEX * 1.1, X, { tin: 1, tout: 5, w0: 1, w1: 0.1, amp: 0.3 });
    fill(x);
  });
}
const shadow = (s, c, x, y, rx, ry) => { if (bare(s)) return; c.beginPath(); c.ellipse(x, y, rx, ry, 0, 0, TAU); c.fillStyle = rgba(mix(s.P.hill2, s.P.ink, 0.35), 0.62); c.fill(); };
/* the wool's colours: in the shade, and where the picture lights it */
function woolly(s, K) {
  const P = s.P, base = mul(H.C.wool, P.paper), own = s.style.id === 'built-in';
  const dark = own ? mix(base, P.sky, 0.36) : mix(base, mix(P.sky, K.light, 0.55), 0.46), glow = mix(mix(base, WHITE, 0.75), K.light, own ? 0.4 : 0.72);
  return { shade: mix(mix(base, P.sky, 0.24), dark, K.night), light: mix(base, mix(mix(dark, WHITE, 0.12), glow, K.power), K.night) };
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
      // looking to the side: a face, an ear, an eye
      c.scale(turn > 0 ? 1 : -1, 1);
      black(s, c, ellipse(2.4 * u, 1.2 * u, 5.7 * u, 7.3 * u, 22, 0, TAU, -0.62));
      black(s, c, ellipse(-4.4 * u, -2.6 * u, 5.2 * u, 2.3 * u, 14, 0, TAU, 0.62 - ears * 0.9));
      const cap = wool(-0.8 * u, -5.4 * u, 5.6 * u, 3.6 * u, 8, sd, 0.14, 0, 30);
      lit(s, c, cap, shade, light, 0, 2 * u); outline(c, cap, line * 0.8, sd);
      const blink = !K.still && hash(Math.floor(K.t * 1.1) + sd * 9) > 0.86 && (K.t * 1.1) % 1 < 0.14;
      if (blink) { c.beginPath(); H.ribbon(c, ellipse(4.3 * u, -0.6 * u, 1.9 * u, 1.3 * u, 8, 0.3, Math.PI - 0.3), TEX * 1.2, 4, { tin: 1, tout: 1, w0: 0.9, w1: 0.9, amp: 0.1 }); fill(c, '#FFFFFF'); }
      else { if (!bare(s)) dot(c, 4.2 * u, -0.9 * u, (o.wide ? 2.35 : 1.9) * u, '#FFFFFF'); dot(c, (o.gaze === 'up' ? 4.5 : 4.9) * u, (o.gaze === 'up' ? -1.6 : -0.7) * u, 0.95 * u, H.INK); }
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
  const own = s.boxAt(true).k;
  shadow(s, c, x + 2 * size, y, 25 * size, 3.6 * size);
  c.save(); c.translate(x, y); c.scale(size / own, size / own); s.style.draw.box(s, c); c.restore();
  s.box = was;
  if (!K.trip) return drawSeat(s, c, x + 3 * size, y - 29.5 * size, k, { seed: 9.2, ...o }, K);
  for (const [dx, dy, r, sd] of [[-5, -30, 3.1, 4], [6.5, -29.2, 2.1, 7]]) drawTuft(s, c, x + dx * size, y + dy * size, r * size, K, sd);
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

/* The keeper on his chair, reading to them: he faces the sheet. `o`: up, low, slump and nap (see story.js), each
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
  boot(10.6); limb([[-3, -14.2], [7.6, -15], [9.4, -13.4], [10.6, -3.6]], 2.15, far(navy), 41);
  boot(6.6); limb([[-4, -14.6], [5.4, -15.2], [6.9, -13.4], [6.8, -3.6]], 2.35, navy, 42);
  // from the hips up he leans: into his nap, and with a sigh
  c.save(); c.translate(-4 * u, -14 * u); c.rotate(nap * 0.1 + (o.slump || 0) * 0.07 + snore * 0.008); c.translate(4 * u, 14 * u);
  const body = curve(U([[-6.6, -13], [-7.2, -20], [-5.6, -27.6], [0, -28.8], [4, -26.6], [4.6, -19], [4.4, -13]]), 2, true);
  H.print(c, body, shirt);
  c.save(); poly(c, body, true, H.REGX, H.REGY); c.clip(); for (let i = 0; i < 4; i++) { c.fillStyle = rgba(navy); c.fillRect(-10 * u, (-26.4 + i * 3.7) * u + H.REGY, 20 * u, 1.75 * u); } c.restore();
  outline(c, body, DET * wd, 43, { over: 0.03 });
  // the head: beard, cap; nodding off, his chin is on his chest
  c.save(); c.translate((-0.4 + 1.6 * nap) * u, (-29 + 2.6 * nap + (o.slump || 0) * 1.1) * u); c.rotate(lerp(lerp(0.1, -0.12, up), 0.55, nap) + (o.slump || 0) * 0.12 + snore * 0.03);
  const face = ellipse(0.7 * u, -5 * u, 5.4 * u, 5.8 * u, 26); H.print(c, face, mix(skin, K.light, 0.18 * pw));
  const beard = curve(U([[-4.5, -5], [-3.8, 0.4], [0.6, 3], [5, 1], [6.4, -3.4], [3.4, -3.2], [0, -3.4]]), 2, true); H.print(c, beard, shirt);
  outline(c, face, DET * wd, 6, { over: 0.04 }); outline(c, beard, TEX * 1.2 * wd, 7);
  if (!asleep && o.mouth > 0.12) { c.beginPath(); c.ellipse(3.6 * u, -0.9 * u, (0.7 + 0.55 * o.mouth) * u, (0.3 + 1.15 * o.mouth) * u, 0, 0, TAU); fill(c); }
  const nose = ellipse(6.6 * u, -5.2 * u, 1.75 * u, 1.45 * u, 14); H.print(c, nose, mix(skin, hex('#E0786A'), 0.5)); outline(c, nose, TEX * wd, 8);
  if (asleep || (!K.still && K.t % 4.7 < 0.13)) { c.beginPath(); H.ribbon(c, ellipse(3.3 * u, -6.6 * u, 1.5 * u, 1.1 * u, 8, 0.2, Math.PI - 0.2), TEX * 1.2, 4, { tin: 1, tout: 1, w0: 0.9, w1: 0.9, amp: 0.1 }); fill(c); } else dot(c, 3.4 * u, -6.7 * u, 0.95 * u, H.INK);
  const cap = curve(U([[-5, -7.8], [-5.2, -11.6], [-1, -13.4], [4, -12.6], [6, -8.4], [1, -8.2]]), 2, true); H.print(c, cap, navy);
  c.beginPath(); loop(c, cap, DET * 0.9 * wd, 8); H.ribbon(c, U([[3.4, -8.3], [10, -7.2]]), DET * 1.7 * wd, 9, { tin: 1, tout: 2 }); fill(c);
  c.restore();
  // the book, open, a lighthouse on its cover
  const [bx, bookY, turn] = at([11.2, -22.4, -0.05], [11.4, -16.4, 0.42], [6.2, -15.6, 0.36]);
  c.save(); c.translate(bx * u, bookY * u); c.rotate(turn);
  const red = mul(C.chimney, P.paper), pages = U([[-6.2, -6.5], [0, -5], [6.6, -6.7], [6.6, 2.9], [0, 4.5], [-6.2, 3.1]]), back = U([[-6.8, -5], [0, -3.4], [0, 6], [-6.8, 4.6]]), front = U([[0, -3.4], [7.2, -5.2], [7.2, 4.4], [0, 6]]);
  H.print(c, pages, mix(mul(hex('#FFFBEF'), P.paper), P.beam, 0.25)); outline(c, dens(pages, 3, true), TEX * 1.1, 51);
  H.print(c, back, mix(red, P.ink, 0.22)); H.print(c, front, red); c.beginPath(); edges(c, back, DET * 0.8 * wd, 52, true, { ov: 0.3 }); edges(c, front, DET * 0.8 * wd, 54, true, { ov: 0.3 }); fill(c);
  const gold = mul(C.yolk, P.paper); poly(c, U([[2.9, 3], [4.9, 2.5], [4.4, -1.4], [3.4, -1.2]])); fill(c, gold); dot(c, 3.9 * u, -2.2 * u, 0.85 * u, gold);
  c.restore();
  // the arm that holds it
  limb(at([[-1, -24.5], [2.6, -17.4], [9.6, -18.6]], [[-1, -24.5], [2.2, -17], [9.8, -13.2]], [[-1, -24.5], [1.5, -17.6], [6, -14.4]]), 1.75, shirt, 44);
  const [hx, hy] = at([10.4, -18.7], [10.6, -13.2], [6.8, -14.2]);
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

window.StableStage = { sheetRect, pictureRect, frontTop, drawSheet, drawPicture, drawGround, drawSeat, drawFlying, drawLamb, drawTrip, drawKeeper, drawZs, drawSaid, drawBoom };
})();
