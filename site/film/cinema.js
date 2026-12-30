/* Plays "Stably Ever After" on the bed sheet. By day the sheet is blank, with a play button. Press it and night falls,
   the lighthouse lights the sheet, and the film plays in the cloth while the flock, the lamb and the keeper follow
   along (story.js says when, stage.js draws them). Paused for a while, he turns to whoever stopped him. Scroll away and
   it's day again, the story waiting where it was.
   main.js creates it, tells it about scrolling, the pointer and clicks, and gives it `page`: what it may ask of the
   page around it (night, the bar, its outfit). The film loads when it's first played, not before. */
(() => {
'use strict';
const H = window.Hill, Story = window.StableStory, Stage = window.StableStage;
if (!H || !Story || !Stage) return;
const { clamp, lerp, smooth, hash } = H, { LENGTH } = Story;

const FILM = 'film/stably-ever-after.mp4', SMALL = 'film/stably-ever-after-small.mp4', VOICE = 'film/waiting.m4a';
// how long night falls before the film starts, how long it may keep people waiting before the keeper says so, and how
// long nothing of it may arrive before he gives up (ms)
const CURTAIN = 1250, PATIENCE = 900, GIVE_UP = 15000;
// at rest the drawing moves on as often as the pen's line does
const REST_FPS = 7, PLAY_FPS = 14;

/* Values on springs, each as quick as its first number and swinging less the nearer its second is to 1 */
const STEP = 1 / 120;
class Springs {
  constructor(kinds) { this.all = Object.entries(kinds).map(([name, [w, z, eps = 0.003]]) => ({ name, w, z, eps, x: 0, v: 0, to: 0 })); this.of = Object.fromEntries(this.all.map(q => [q.name, q])); }
  aim(to) { for (const q of this.all) q.to = to[q.name] || 0; }
  jump() { for (const q of this.all) { q.x = q.to; q.v = 0; } }
  step(dt) {
    let moving = false;
    for (const q of this.all) {
      if (q.x === q.to && !q.v) continue;
      for (let left = dt; left > 1e-6; left -= STEP) { const h = Math.min(STEP, left); q.v += (q.w * q.w * (q.to - q.x) - 2 * q.z * q.w * q.v) * h; q.x += q.v * h; }
      if (Math.abs(q.x - q.to) < q.eps && Math.abs(q.v) < q.eps * 8) { q.x = q.to; q.v = 0; } else moving = true;
    }
    return moving;
  }
  now() { const out = {}; for (const q of this.all) out[q.name] = q.x; return out; }
}
const SEAT = { tilt: [13, 0.6], lean: [12, 0.6], dx: [8, 0.85, 0.05], ears: [16, 0.5], up: [13, 0.65], nap: [6, 0.9], hoof: [14, 0.6], blow: [24, 0.5], nod: [16, 0.8], hop: [17, 0.3, 0.05], flip: [24, 0.6] };
const KEEPER = { up: [8, 0.8], low: [8, 0.85], nap: [7, 0.7], slump: [8, 0.8], face: [14, 0.8] };
const LOOK = { disc: [16, 0.6], near: [12, 0.8], press: [34, 0.9], seam: [8, 1], grab: [18, 0.7], again: [14, 0.5], puff: [5, 1] };

const make = (tag, props = {}, ...inside) => { const el = Object.assign(document.createElement(tag), props); el.append(...inside); return el; };

class Cinema {
  constructor(section, scene, page) {
    Object.assign(this, { section, scene, page, mode: 'rest', at: 0, power: 0, shown: 0, sway: 0, drawn: 0, laid: '', inView: 1, taps: [], pointer: null, tries: 0, refused: false, kept: false, steps: [], heard: [], aside: null, line: null });
    this.stage = section.querySelector('.film-stage');
    // the next section's note, which pushes the stage out as it comes in
    this.after = section.nextElementSibling.querySelector('.note');
    // how far below its place the stage is while it comes up with the page, and how far the sheet and the meadow have sunk
    this.come = this.sheetBy = this.frontBy = 0;
    const canvas = name => { const cv = make('canvas', { className: name }); cv.setAttribute('aria-hidden', 'true'); return { cv, c: cv.getContext('2d') }; };
    this.sheet = canvas('film-sheet'); this.picture = canvas('film-picture'); this.front = canvas('film-flock');
    this.still = document.createElement('canvas').getContext('2d');
    const v = this.video = make('video', { playsInline: true, preload: 'none', tabIndex: -1, disablePictureInPicture: true, disableRemotePlayback: true });
    v.setAttribute('aria-hidden', 'true');
    this.play = make('button', { type: 'button', className: 'film-play' });
    this.seam = make('input', { type: 'range', className: 'film-seam', min: 0, max: LENGTH, step: 0.1, value: 0, hidden: true });
    this.seam.setAttribute('aria-label', 'Where the story is');
    this.get = section.querySelector('.film-get');
    this.again = make('button', { type: 'button', className: 'film-again', hidden: true });
    this.again.setAttribute('aria-label', 'Again! Play the story from the start');
    this.live = make('p', { className: 'vh' });
    this.live.setAttribute('role', 'status');
    this.back = make('div', { className: 'film-back' }, v, this.sheet.cv, this.picture.cv, this.play, this.seam, this.get);
    this.fore = make('div', { className: 'film-fore' }, this.front.cv, this.again);
    this.fit = make('i', { className: 'film-fit' });
    this.stage.append(this.fit, this.back, this.fore, this.live);
    this.seats = new Map(); this.keeper = new Springs(KEEPER); this.look = new Springs(LOOK); this.lamb = this.seat(9.2);
    this.look.of.disc.x = this.look.of.disc.to = 1;

    this.play.addEventListener('click', () => this.toggle());
    this.again.addEventListener('click', () => this.toggle());
    this.play.addEventListener('pointerdown', () => { this.look.of.press.to = 1; this.wake(); });
    for (const type of ['pointerup', 'pointercancel', 'pointerleave']) this.play.addEventListener(type, () => { this.look.of.press.to = 0; this.wake(); });
    this.seam.addEventListener('input', () => this.seek(Number(this.seam.value)));
    for (const [type, on] of [['pointerdown', 1], ['pointerup', 0], ['pointercancel', 0], ['pointerenter', 0.5], ['pointerleave', 0]]) this.seam.addEventListener(type, () => { this.look.of.grab.to = on; this.wake(); });
    this.seam.addEventListener('keydown', e => { const by = { ArrowLeft: -5, ArrowDown: -5, ArrowRight: 5, ArrowUp: 5 }[e.key]; if (by) { e.preventDefault(); this.seek(this.at + by); } });
    // (news from the film comes late: someone may have pressed again since, so each looks at how the film is by now)
    v.addEventListener('playing', () => { if (v.paused) return; if (this.holding) { v.pause(); v.currentTime = this.at; } else this.go('ready'); });
    v.addEventListener('waiting', () => { if (!v.paused && v.readyState < 3) this.go('wait'); });
    v.addEventListener('progress', () => { if (this.mode === 'load') this.hope(); });
    v.addEventListener('ended', () => { if (v.ended) { this.at = LENGTH; this.go('end'); } });
    v.addEventListener('error', () => { if (v.error) this.fail(); });
    // paused from outside the page: a headset's button, a phone call
    v.addEventListener('pause', () => { if (this.reading && v.paused && !v.ended && !this.holding) this.pause(); });
    v.addEventListener('seeked', () => { this.fresh = this.dirty = true; this.wake(); });
    addEventListener('resize', () => { this.laid = ''; this.scroll(); });
    document.addEventListener('visibilitychange', () => {
      if (document.hidden && !this.showing) v.pause();
      if (this.kept) { if (document.hidden) this.hush(); else this.wait(); }
      this.wake();
    });
    this.label();
  }
  get reduced() { return this.scene.reduced; }
  get showing() { return Story.dark(this.mode); }
  // whether he reads, or is about to
  get reading() { return this.mode === 'play' || this.mode === 'load'; }
  // whether the stage is where it stays, with nothing coming or going
  get settled() { return this.near && this.come < 2 && this.out < 2; }

  /* ----- playing ----- */
  toggle() { if (this.reading) this.pause(true); else this.read(); }
  // `kept`: by someone at the page, who keeps him waiting
  pause(kept = false) {
    // (loaded by the click that pauses, his voice may speak later, without one)
    if (kept && !this.voice) { this.voice = new Audio(VOICE); this.voice.load(); }
    this.unhold(); this.tries++; this.video.pause();
    this.go('press');
    this.kept = kept;
    if (kept) this.wait();
  }
  read() {
    const v = this.video;
    // (it may be pressed before the drawing's first frame, which lays the stage out)
    this.layout();
    if (!v.src || v.error || (this.mode === 'fail' && !this.refused)) { const c = navigator.connection; v.src = c?.saveData || this.R.w * devicePixelRatio < 1300 ? SMALL : FILM; }
    const lit = this.showing;
    if (this.mode === 'done' || this.at > LENGTH - 0.5) this.at = 0;
    if (Math.abs(v.currentTime - this.at) > 0.3) v.currentTime = this.at;
    this.place();
    // a browser lets a film speak only when a click starts it: it starts now, and waits for the dark (see 'playing')
    if (!lit) { this.holding = true; this.timer = setTimeout(() => { this.holding = false; if (this.mode === 'load' && v.paused) this.start(); }, this.reduced ? 300 : CURTAIN); }
    this.go('press');
    for (const id of Story.WARDROBE) if (!this.reduced) H.loadStyle(id);
    this.start();
  }
  start() {
    const v = this.video, n = ++this.tries;
    // (one still on its way out wouldn't say that it plays)
    cancelAnimationFrame(this.fading); v.pause();
    v.volume = this.page.volume();
    // (a try that a pause or another one has taken the place of doesn't count)
    v.play()?.catch(err => { if (n === this.tries && err.name !== 'AbortError') this.fail(err.name === 'NotAllowedError'); });
  }
  unhold() { clearTimeout(this.timer); this.holding = false; }
  // `refused`: the browser has the film, but won't play it
  fail(refused = false) {
    if (!this.reading) return;
    this.refused = refused;
    this.tries++; this.go('error'); this.video.pause();
  }
  // he waits for the film as long as something of it arrives
  hope() { clearTimeout(this.lost); this.lost = setTimeout(() => this.fail(), GIVE_UP); }
  seek(t) {
    if (!this.showing) return;
    this.at = clamp(t, 0, LENGTH - 0.05); this.video.currentTime = this.at;
    if (this.mode === 'done') { this.go('press'); this.start(); }
    if (this.kept) this.wait();
    this.dirty = true; this.tell(); this.wake();
  }
  skip(by) { const t = Story.skip(this.at, by); if (t >= LENGTH) this.seek(LENGTH); else this.seek(t); }
  volume(v) { this.video.volume = v; }
  mute(on) { this.video.muted = on; }
  // a player's keys, while the sheet is lit: the space bar and the arrows, unless what has the focus needs them
  key(e) {
    if (!this.showing || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return false;
    const on = e.target === this.play, by = { ArrowLeft: -5, ArrowRight: 5 }[e.key];
    if (!on && e.target.closest?.('input, textarea, select, button, a, summary, [role="dialog"], [tabindex]')) return false;
    if (by) this.seek(this.at + by); else if (e.key === ' ' && !on) this.toggle(); else return false;
    return true;
  }

  go(event) {
    const was = this.mode, now = Story.next(was, event);
    if (now === was) return;
    this.mode = now; this.waiting = false;
    clearTimeout(this.slow); clearTimeout(this.lost);
    if (now === 'load') {
      this.slow = setTimeout(() => { this.waiting = this.dirty = true; this.live.textContent = 'Loading the story'; this.wake(); }, (this.holding || was !== 'play' ? CURTAIN : 0) + PATIENCE);
      this.hope();
    }
    if (was === 'pause') { this.kept = false; this.hush(); }
    if (now === 'fail' || now === 'rest') this.unhold();
    if (Story.dark(was) !== Story.dark(now)) this.page.night(Story.dark(now));
    if (now === 'play') this.watch();
    this.live.textContent = now === 'fail' ? (this.refused ? 'Your browser stopped the story.' : 'The story didn’t load.') : now === 'load' && was === 'fail' ? 'Loading the story' : '';
    this.awake(now === 'play');
    this.dirty = true;
    this.label(); this.aim(); this.tell(); this.wake();
  }
  // the screen stays on while he reads
  awake(on) {
    if (on && !this.lock) this.lock = navigator.wakeLock?.request('screen').catch(() => null);
    else if (!on && this.lock) { this.lock.then(lock => lock?.release()); this.lock = null; }
  }
  // the sheet is on its way out: it fades out, and it's day again
  leave() {
    if (this.mode === 'done') this.at = 0;
    this.unhold();
    const v = this.video, from = v.volume, t0 = performance.now();
    const fade = now => { const k = clamp((now - t0) / 350); if (k === 1 || v.paused) return v.pause(); v.volume = from * (1 - k); this.fading = requestAnimationFrame(fade); };
    this.go('leave');
    fade(t0);
  }
  // to where the whole stage is in view
  place() {
    const off = Math.max(0, this.section.getBoundingClientRect().top) || Math.min(0, this.after.getBoundingClientRect().top - innerHeight);
    if (Math.abs(off) <= 2) return;
    // (however little of it there is to see, it's coming)
    this.inView = -Infinity;
    scrollBy({ top: off, behavior: this.reduced ? 'instant' : 'smooth' });
  }

  /* ----- kept waiting ----- */
  // step by step (see `waiting` in story.js), and from the start again for someone who comes back from another tab
  wait(k = -1) {
    if (k < 0) { this.hush(); this.steps = Story.waiting(this.heard); }
    const step = this.steps[k], then = this.steps[k + 1];
    clearTimeout(this.patience);
    if (then) this.patience = setTimeout(() => this.wait(k + 1), then.after * 1000);
    this.aside = step ? { ...step, t0: performance.now() } : null;
    if (step?.begins >= 0) this.heard = [...(this.heard.length < Story.ASIDES.length ? this.heard : []), step.begins];
    if (step?.aloud) this.speak(...step.aloud);
    this.dirty = true; this.wake();
  }
  // out loud only to someone who's there to hear it: in this window, with the film's sound on
  speak(from, long) {
    const v = this.voice, t0 = performance.now(), { volume, muted } = this.video;
    this.line = { from, t0, end: t0 + long * 1000 };
    if (!volume || muted || !document.hasFocus()) return;
    clearTimeout(this.quiet); v.volume = volume; v.currentTime = from;
    v.play()?.then(() => { this.quiet = setTimeout(() => v.pause(), long * 1000 + 200); }, () => {});
  }
  hush() { clearTimeout(this.patience); clearTimeout(this.quiet); this.aside = this.line = null; this.voice?.pause(); }

  /* ----- what the page around it is told ----- */
  tell() {
    const on = this.showing, hm = on ? Story.clock(this.at) : null, key = `${this.mode}|${Math.floor(this.at)}|${hm?.hm}`;
    if (key === this.told) return;
    this.told = key;
    this.page.now(on ? { playing: this.reading, at: this.at, clock: hm } : null);
    this.seam.value = this.at;
    this.seam.setAttribute('aria-valuetext', `${Story.time(this.at)} of ${Story.time(LENGTH)}`);
    this.media(on);
  }
  // the keys and the headset's buttons, and the lock screen's card
  media(on) {
    const m = navigator.mediaSession;
    if (!m || this.listed === on) return;
    this.listed = on;
    m.metadata = on && window.MediaMetadata ? new MediaMetadata({ title: 'Stably Ever After', artist: 'StableBar', artwork: [{ src: 'images/apple-touch-icon.png', sizes: '180x180', type: 'image/png' }] }) : null;
    const keys = { play: () => { if (!this.reading) this.read(); }, pause: () => { if (this.reading) this.pause(); else this.hush(); }, seekbackward: () => this.seek(this.at - 5), seekforward: () => this.seek(this.at + 5), previoustrack: () => this.skip(-1), nexttrack: () => this.skip(1), seekto: e => this.seek(e.seekTime) };
    for (const [key, act] of Object.entries(keys)) try { m.setActionHandler(key, on ? act : null); } catch {}
  }
  label() {
    const { mode, at } = this, on = this.showing;
    this.play.setAttribute('aria-label', this.reading ? 'Pause the story' : mode === 'pause' ? 'Go on with the story' : mode === 'fail' ? `${this.refused ? 'Your browser stopped the story' : 'The story didn’t load'}. Try again`
      : at > 1 ? `Go on with the story, from ${Story.time(at)}` : `Read us a story: play Stably Ever After, ${Story.time(LENGTH)}, best with sound`);
    // (the two are never there together: the focus goes from one to the other)
    const had = document.activeElement, over = mode === 'done';
    this.play.hidden = over; this.again.hidden = this.get.hidden = !over; this.seam.hidden = !on;
    if (had === (over ? this.play : this.again)) (over ? this.again : this.play).focus({ preventScroll: true });
    this.stage.dataset.mode = mode;
  }

  /* ----- where it is on the page ----- */
  /* The stage comes up with the page and stays a while; then, as the next section's note comes in, it sinks away, faster
     and faster, the meadow ahead of the sheet, and is gone once that note can be read (without motion, it fades) */
  scroll() {
    const tall = innerHeight, rm = this.reduced, near = this.near, out = Math.max(0, tall - this.after.getBoundingClientRect().top);
    this.come = Math.max(0, this.section.getBoundingClientRect().top);
    this.out = out; this.sheetBy = rm ? 0 : out * (1.2 + 1.2 * out / tall); this.frontBy = rm ? 0 : out * (1.5 + 1.2 * out / tall);
    const gone = rm ? out >= tall * 0.6 : this.sheetBy >= tall;
    this.near = this.come < tall * 1.3 && out < tall;
    this.seen = this.come < tall && !gone;
    if (this.near || near) {
      this.back.style.transform = this.sheetBy ? `translateY(${this.sheetBy}px)` : '';
      this.fore.style.transform = this.frontBy ? `translateY(${this.frontBy}px)` : '';
      this.stage.style.opacity = rm && out ? String(clamp(1 - out / (tall * 0.6))) : '';
      // (gone, it can't be clicked or have the focus either)
      this.stage.style.visibility = this.near && !gone ? '' : 'hidden';
    }
    const R = this.R, was = this.inView;
    if (R) this.inView = Math.min((tall - R.y - this.come - this.sheetBy) / R.h, rm ? 1 - out / (tall * 0.6) : 1);
    // less than a third of the sheet is left, and it's going: it's over for now
    if (this.showing && this.inView < Math.min(0.34, was)) this.leave();
    this.aim();
    if (this.seen) this.wake();
  }
  // the lighthouse is the projector while most of the stage is there: its light is out while the sheet waits, and on it
  // while he reads
  aim() {
    const R = this.R, tall = innerHeight, here = R && this.come < tall * 0.6 && this.out < tall * 0.45;
    this.scene.project(here ? { x: R.x + R.w / 2, y: R.y + R.h / 2 + this.come + this.sheetBy, top: R.y - R.m, half: R.portrait ? 0.24 : 0.19, on: this.showing } : null);
  }
  layout() {
    const s = this.scene, g = s.back, fit = this.fit.offsetHeight || g.H, key = `${s.layoutV}|${s.dpr}|${fit}`;
    if (key === this.laid) return;
    this.laid = key;
    const R = this.R = Story.layout({ W: g.W, H: g.H, top: g.top, lamp: { x: g.lamp.x, y: g.lamp.y, r: g.lh.er }, portrait: g.portrait, fit });
    const size = ({ cv }, q) => { cv.width = Math.ceil(q.w * s.dpr); cv.height = Math.ceil(q.h * s.dpr); Object.assign(cv.style, { left: `${q.x}px`, top: `${q.y}px`, width: `${q.w}px`, height: `${q.h}px` }); };
    const at = (el, x, y, w, h) => Object.assign(el.style, { left: `${x}px`, top: `${y}px`, width: `${w}px`, height: `${h}px` });
    this.rects = { sheet: Stage.sheetRect(R), picture: Stage.pictureRect(R), front: { x: 0, y: Stage.frontTop(R), w: g.W, h: g.H - Stage.frontTop(R) } };
    for (const name of ['sheet', 'picture', 'front']) size(this[name], this.rects[name]);
    at(this.video, R.x, R.y, R.w, R.h); at(this.play, R.x, R.y, R.w, R.h);
    // (over the seam at the bottom of the hem)
    const low = R.y + R.h + R.hem - 8 * R.k; at(this.seam, R.x, low - 13, R.w, 26);
    Object.assign(this.get.style, { left: `${R.x + R.w / 2}px`, top: `${R.y + R.h + R.hem * 0.44}px` });
    this.stage.style.setProperty('--k', R.portrait ? R.k * 0.8 : R.k);
    const p = this.againAt(); at(this.again, p.x - p.size * 1.9, p.y - p.size, p.size * 3.8, p.size * 1.9);
    this.dirty = true;
    this.aim();
  }
  // "again!", by the lamb
  againAt() { const { x, y, k } = this.R.box, R = this.R; return R.portrait ? { x: x + 58 * k, y: y - 82 * k, size: 29 * R.k } : { x: x - 37.5 * R.k, y: y - 170 * R.k, size: 35 * R.k }; }

  /* ----- the pointer ----- */
  point(x, y) {
    if (!this.R || !this.seen) return;
    this.pointer = { x, y: y - this.come };
    this.stage.classList.remove('quiet');
    clearTimeout(this.calm);
    this.calm = setTimeout(() => this.stage.classList.add('quiet'), 2500);
    this.wake();
  }
  unpoint() { this.pointer = null; if (this.seen) this.wake(); }
  // a click on the flock, the keeper or the grass, in the window: they answer, and nothing drops there
  tap(x, y) {
    const R = this.R;
    if (!R || !this.seen) return false;
    const over = y - this.come - this.sheetBy;
    y -= this.come + this.frontBy;
    const { box, keeper: q } = R, hush = this.mode === 'play', say = (who, words, spring, up) => { this.taps = this.taps.filter(t => t.who !== who); this.taps.push({ who, words, t0: performance.now() }); if (!this.reduced && spring) spring.of.hop.v += up; this.wake(); return true; };
    for (const seat of [...R.seats].reverse()) if (Math.abs(x - seat.x) < 17 * seat.u && y < seat.y + 4 * seat.u && y > seat.y - 42 * seat.u) return say(seat.id, hush ? 'shh!' : 'baa!', this.seats.get(seat.id), hush ? 60 : 150);
    if (Math.abs(x - box.x - 3 * box.k) < 32 * box.k && y < box.y + 4 * box.k && y > box.y - 82 * box.k) return say('lamb', hush ? 'shh!' : 'baa!', this.lamb, hush ? 60 : 190);
    if (Math.abs(x - q.x) < 17 * q.u && y < q.y + 3 * q.u && y > q.y - 46 * q.u) return say('keeper', hush ? 'shh!' : this.mode === 'done' ? 'zzz' : 'hm?');
    if (x > R.x - R.m && x < R.x + R.w + R.m && over > R.y - R.m && over < R.y + R.h + R.hem) return true;
    return y > R.floor + (R.portrait ? 0 : Math.max(0, (x / this.scene.back.W - 0.66) * 300 * R.k));
  }

  /* ----- time ----- */
  wake() { if (!this.raf && this.R && this.near && !document.hidden) { this.last = performance.now(); this.raf = requestAnimationFrame(now => this.frame(now)); } }
  // the drawing behind the page has moved on: at rest the stage moves with it
  follow() {
    this.layout();
    if (!this.near || this.raf) return;
    // (the first time in a quiet moment, before it's scrolled to)
    if (!this.drawn && !this.seen) { this.idle ||= (window.requestIdleCallback || setTimeout)(() => { this.step(0); this.draw(true); }); return; }
    const s = this.scene, now = performance.now(), look = `${s.pstep}|${s.shows}|${s.fontsV}`;
    if (this.dirty || look !== this.looked || (this.seen && now - this.drawn > 1000 / REST_FPS - 8 && !this.reduced)) { this.last ??= now; this.step(Math.min(0.15, (now - this.last) / 1000)); this.last = now; this.draw(true); }
    if (s.d !== this.d) this.wake();
  }
  // each picture of the film as it comes
  watch() {
    if (this.watching) return;
    const v = this.video, on = () => { this.watching = false; this.fresh = true; this.wake(); if (this.mode === 'play') this.watch(); };
    this.watching = true;
    if (v.requestVideoFrameCallback) v.requestVideoFrameCallback(on); else requestAnimationFrame(on);
  }
  frame(now) {
    this.raf = 0;
    const dt = Math.min(0.1, Math.max(0, (now - this.last) / 1000));
    this.last = now;
    this.layout();
    const moving = this.step(dt);
    this.draw(moving || this.dirty || now - this.drawn > 1000 / PLAY_FPS - 4);
    if (moving || this.mode === 'play' || now < this.line?.end) this.raf = requestAnimationFrame(t => this.frame(t));
  }
  seat(seed) { const q = new Springs(SEAT); Object.assign(q, { seed, turn: 0 }); q.of.flip.x = q.of.flip.to = 1; return q; }
  /* Everything moves on by dt: what the story asks of everyone now, and the springs that take them there. True while
     something is still on its way. */
  step(dt) {
    const s = this.scene, R = this.R, v = this.video, on = this.showing, playing = this.mode === 'play', rm = this.reduced, before = this.at;
    if (playing && !v.seeking) this.at = v.currentTime;
    const t = this.at, paused = this.mode === 'pause', p = this.pointer, aside = this.aside;
    // (the lamp's light is on its way)
    let moving = on && s.projected() < 1;
    const run = (q, to, extra) => {
      const turn = to.turn || 0;
      if (turn !== q.turn) { q.turn = turn; q.of.flip.x = 0; }
      Object.assign(q, { side: to.side || q.side || 1, reach: to.reach || q.reach, wide: to.wide, gaze: to.gaze });
      q.aim({ ...to, flip: 1, ...extra });
      if (rm) q.jump(); else if (q.step(dt)) moving = true;
    };
    // where the pointer comes near, ears go up and a head turns to it
    const greet = (to, x, y, r) => {
      if (!p || to.nap) return to;
      const d = Math.hypot(p.x - x, p.y - y), k = 1 - smooth(r * 0.4, r, d);
      return k <= 0 ? to : { ...to, ears: Math.max(to.ears || 0, 0.55 * k), ...(on || Math.abs(p.x - x) < r * 0.16 ? {} : { turn: Math.sign(p.x - x) }) };
    };
    // paused, those awake look round at you, or do as he says; and grazing, they chew
    const idle = (pose, i) => {
      if (pose.nap || rm) return;
      Object.assign(pose, { turn: i % 2 ? -1 : 1, wide: 1, ears: 0.3 }, aside?.flock);
      if (pose.nod > 1) pose.nod += 0.5 * Math.sin(s.clock * 9 + i * 1.7);
    };
    R.seats.forEach((seat, i) => {
      let q = this.seats.get(seat.id);
      if (!q) this.seats.set(seat.id, q = this.seat(1.3 + i * 1.7));
      // (without motion, they watch it as they sat down to it)
      const late = t - hash(i * 5.1) * 0.14, id = seat.id, pose = !on || rm ? restPose(id) : R.portrait ? Story.phonePose(i, late) : Story.pose(id, late);
      if (paused) idle(pose, i);
      run(q, greet(pose, seat.x, seat.y - 30 * seat.u, 150 * R.k));
    });
    this.trip = on ? Story.trip(t) : null;
    const lamb = on && !rm ? { ...Story.lamb(t) } : {};
    if (paused) idle(lamb, 5);
    if (aside?.asks && !rm) Object.assign(lamb, { turn: 1, up: 0.5, ears: 0.6 });
    run(this.lamb, greet(lamb, R.box.x, R.box.y - 60 * R.box.k, 130 * R.k));
    if ((this.trip?.hop || '') !== this.hopping) { this.hopping = this.trip?.hop || ''; if (this.hopping === 'down' || (!this.hopping && before > 60 && before < 70)) this.jolt = s.clock; }
    const look = { ...(aside ? aside.how : !on ? {} : !rm ? Story.keeper(t) : { nap: this.mode === 'done' ? 1 : 0 }) }, q = R.keeper;
    if (paused && !aside && !look.nap) look.up = 1;
    if (!on && p && Math.hypot(p.x - q.x, p.y - q.y + 34 * q.u) < 190 * R.k) look.up = 1;
    this.keeper.aim(look);
    if (rm) this.keeper.jump(); else if (this.keeper.step(dt)) moving = true;

    const L = this.look.of, invite = this.mode === 'rest' || this.mode === 'fail', disc = [R.x + R.w / 2, R.y + R.h * 0.43];
    L.disc.to = invite ? 1 : paused ? 0.8 : 0;
    L.near.to = p && (invite || paused) ? 1 - smooth(50 * R.k, 330 * R.k, Math.hypot(p.x - disc[0], p.y - disc[1])) : 0;
    L.seam.to = on ? 1 : 0; L.again.to = this.mode === 'done' ? 1 : 0;
    if (rm) this.look.jump(); else if (this.look.step(dt)) moving = true;

    // the sheet lights up as the lighthouse's light arrives, and the film comes up on it
    const ease = (from, to, rate) => { const d = to - from; if (rm || Math.abs(d) < 0.004) return to; moving = true; return from + d * Math.min(1, dt * rate); };
    this.power = ease(this.power, on ? smooth(0.7, 1, s.projected()) * (paused ? 0.75 : this.mode === 'done' ? 0.7 : 1) : 0, 7);
    this.shown = ease(this.shown, on && this.still.canvas.width > 1 && !this.holding && (this.mode !== 'load' || this.ready) ? 1 : 0, on ? 5 : 9);
    if (this.shown === 0 && !on) this.ready = false;
    if (playing) this.ready = true;
    this.night = smooth(0.35, 0.9, s.d);
    this.gust = rm ? 0 : (on && playing ? Story.gust(t) : 0) + Math.min(0.5, Math.abs(s.wind) * 0.4) + L.puff.x;
    if (!rm) this.sway += dt * (0.8 + 1.4 * Math.abs(s.windTotal) + this.gust * 10);
    this.taps = this.taps.filter(w => performance.now() - w.t0 < 1300);
    if (this.taps.length || s.d !== this.d) moving = true;
    this.d = s.d;

    if (playing && t > before && t - before < 0.6) for (const at of Story.KNOCKS) if (before < at && t >= at) this.knock();
    const worn = on && playing && !rm ? Story.outfit(t, this.page.theme()) : null;
    if (worn !== (this.worn ?? null)) { this.worn = worn; this.page.wear(worn); }
    this.tell();
    return moving;
  }

  // at the cottage's door, unless the sheet hides it
  knock() { const { R, scene: s } = this; if (s.g.cot.door.x > R.x + R.w + R.m) s.knock(); }

  /* ----- drawing ----- */
  draw(all) {
    const s = this.scene, { R, rects } = this, k = s.dpr, now = performance.now();
    if (!R) return;
    s.dress(s.shows);
    try {
      const L = this.look.now(), t = this.at, on = this.showing, K = {
        night: this.night ?? 0, power: this.power, light: Story.light(t), t: s.clock, still: this.reduced, sway: this.sway, gust: this.gust || 0,
        shown: this.shown, at: t / LENGTH, seam: L.seam, grab: L.grab, disc: clamp(L.disc, 0, 1.2), near: L.near, press: L.press, trip: this.trip, jolt: this.jolt,
        words: this.words(), invite: this.invite(),
      };
      const begin = ({ cv, c }, q) => { c.setTransform(1, 0, 0, 1, 0, 0); c.clearRect(0, 0, cv.width, cv.height); c.setTransform(k, 0, 0, k, -q.x * k, -q.y * k); c.lineCap = c.lineJoin = 'round'; c.imageSmoothingQuality = 'high'; return c; };
      const v = this.video;
      if (this.fresh && v.readyState >= 2) {
        const x = this.still, w = Math.min(v.videoWidth, Math.round(R.w * k)), h = Math.round(w * 9 / 16);
        if (x.canvas.width !== w) { x.canvas.width = w; x.canvas.height = h; x.imageSmoothingQuality = 'high'; }
        x.drawImage(v, 0, 0, w, h);
        Stage.castOn(x, R, K);
        this.fresh = false; this.film = true;
      }
      if (this.film || all) Stage.drawPicture(s, begin(this.picture, rects.picture), R, K, this.shown > 0 ? this.still.canvas : null);
      this.film = false;
      if (all) {
        Stage.drawSheet(s, begin(this.sheet, rects.sheet), R, K);
        this.drawFront(s, begin(this.front, rects.front), R, K, t, on);
        this.drawn = now; this.dirty = false; this.looked = `${s.pstep}|${s.shows}|${s.fontsV}`;
      }
    } finally { s.t = s.clock; }
  }
  // how wide his mouth is open
  get mouth() {
    const { line } = this, now = performance.now();
    return this.reduced ? 0 : this.mode === 'play' ? Story.mouth(this.at) : now < line?.end ? Story.mutter(line.from + (now - line.t0) / 1000) : 0;
  }
  drawFront(s, c, R, K, t, on) {
    const now = q => Object.assign(q.now(), { seed: q.seed, turn: q.turn, side: q.side, reach: q.reach, wide: q.wide, gaze: q.gaze });
    const sit = seat => {
      const q = this.seats.get(seat.id), o = now(q), over = o.dx * seat.over * R.k;
      // it shuffles over rather than slides
      o.hop = Math.max(0, o.hop) + (this.reduced ? 0 : Math.abs(Math.sin(o.dx * 0.42)) * Math.min(1, Math.abs(q.of.dx.v) / 40) * 2.6);
      Stage.drawSeat(s, c, seat.x + over, seat.y, seat.u, o, K);
    };
    const q = R.keeper, back = R.seats.filter(seat => seat.id[0] === 'b'), front = R.seats.filter(seat => seat.id[0] !== 'b');
    Stage.drawGround(s, c, R, K);
    if (!R.portrait) Stage.drawKeeper(s, c, q.x, q.y, q.u, { ...this.keeper.now(), mouth: this.mouth }, K);
    back.forEach(sit);
    if (R.portrait) { front.forEach(sit); Stage.drawKeeper(s, c, q.x, q.y, q.u, { ...this.keeper.now(), mouth: this.mouth }, K); }
    K.lamb = Object.assign(now(this.lamb), { hop: Math.max(0, this.lamb.of.hop.x) });
    Stage.drawLamb(s, c, R, K);
    Stage.drawTrip(s, c, R, K);
    if (!R.portrait) front.forEach(sit);
    if (on && this.mode !== 'pause') { const boom = smooth(46.95, 47.1, t) * (1 - smooth(48, 48.3, t)); Stage.drawFlying(s, c, R, K, t - 46.95); Stage.drawBoom(s, c, R, K, K.still ? Math.round(boom) : boom); }
    this.letter(s, c, R, K, t, on);
  }
  // what's written beside them: what they say, their z's, and "again!"
  letter(s, c, R, K, t, on) {
    const by = (who, words) => {
      if (who === 'lamb') { const { x, y, k } = R.box, up = this.lamb.of.up.x; return { x: x + (R.portrait ? 45 : -26 - 6 * up) * k, y: y - (77 + 7 * up) * k, k: R.k }; }
      if (who === 'keeper') return { x: R.keeper.x + 17 * R.keeper.u, y: R.keeper.y - 46 * R.keeper.u, k: R.k };
      const seat = R.seats.find(q => q.id === who) || R.seats[{ b0: -1, f0: 0, f3: 2 }[who]];
      if (!seat || (R.portrait && who === 'b0')) return null;
      // (a word is wider than a question mark: further from the ear, and above it where the window ends)
      const row = seat.id[0], word = words.length > 1, x = seat.x + (row === 'b' ? 25 : row === 'p' && word ? 26 : 29) * seat.u + (word && row !== 'p' ? 9 * seat.u : 0), end = s.back.W - (word ? 26 : 16);
      return { x: Math.min(x, end), y: seat.y - (row === 'b' ? 34 : word && x > end ? 40 : 31) * seat.u, k: R.k };
    };
    const size = (words, k) => (words === '?' ? 40 : 26) * k * (R.portrait ? 0.85 : 1);
    if (on && this.mode !== 'done') for (const { who, words, age } of Story.said(t)) { const at = by(who, words); if (at) Stage.drawSaid(s, c, at.x, at.y, size(words, at.k), words, age, K); }
    // (the lamb may be in the film just then: another one asks)
    const { asks, t0: since } = this.aside || {}, asked = asks && by(this.trip ? 'f3' : 'lamb', asks);
    if (asked) Stage.drawSaid(s, c, asked.x, asked.y, size(asks, asked.k), asks, (performance.now() - since) / 1000, K);
    for (const { who, words, t0 } of this.taps) { const at = by(who, words); if (at) Stage.drawSaid(s, c, at.x, at.y, size(words, at.k), words, (performance.now() - t0) / 1000, K); }
    if (this.keeper.of.nap.x > 0.7) { const q = R.keeper; if (R.portrait) Stage.drawZs(s, c, q.x + 11 * q.u, q.y - 35 * q.u, 0.7 * R.k, K, 0); else Stage.drawZs(s, c, q.x - 2 * q.u, q.y - 47 * q.u, 1.1 * R.k, K, 0); }
    for (const [i, id] of (R.portrait ? ['p1'] : ['b0', 'b2', 'f3']).entries()) { const seat = R.seats.find(q => q.id === id), q = this.seats.get(id); if (q?.of.nap.x > 0.8) Stage.drawZs(s, c, seat.x + (q.of.dx.x + 27) * R.k, seat.y - 34 * seat.u, 0.75 * R.k, K, i * 0.21 + 0.4); }
    const again = this.look.of.again.x;
    if (again > 0.02) { const p = this.againAt(), swing = this.reduced ? 0 : Math.sin(s.clock * 2.2) * 0.03; c.save(); c.translate(p.x, p.y); c.scale(again, again); H.label(c, 'again!', 0, 0, p.size, H.rgba(H.hex('#FFE65C')), 'center', -0.12 + swing); c.restore(); }
  }
  words() {
    if (this.mode === 'play' || (this.mode === 'load' && !this.waiting && this.ready)) return Story.caption(this.at);
    if (this.mode === 'pause') { const { words = '“Shall I go on?”', sound } = this.aside || {}; return words && { words, how: sound ? 'sound' : '' }; }
    if (this.waiting) return { words: '“Now, where’s my page…”' };
    return null;
  }
  invite() {
    if (this.mode === 'fail') return this.refused ? ['He’s ready when you are', 'Your browser stopped the film. Try again?'] : ['He can’t find the page', 'The film didn’t load. Try again?'];
    if (this.mode !== 'rest') return null;
    return this.at > 1 ? ['Where were we?', `${Story.time(this.at)} of ${Story.time(LENGTH)}`] : ['Read us a story', `${Story.time(LENGTH)}, best with sound`];
  }
}
const restPose = id => ({ ...Story.pose(id[0] === 'p' ? ['f1', 'f2', 'f4'][id[1]] : id, -1) });

window.StableCinema = Cinema;
})();
