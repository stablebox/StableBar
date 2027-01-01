/* stablebar.app: the bar demos, the paper notes, and the drawing behind them (scene.js).
   Everything here works without the drawing; the drawing only adds to it. */
(() => {
"use strict";
const root = document.documentElement;
const THEMES = [
  ["built-in", "Classic", "ws-fill"],
  ["catppuccin", "Catppuccin", "ws-fill"],
  ["gruvbox", "Gruvbox", "ws-fill"],
  ["leman", "Léman", "ws-fill"],
  ["nord", "Nord", "ws-under"],
  ["notch", "Notch", "ws-text"],
  ["phosphor", "Phosphor", "ws-fill"],
];
const dock = document.getElementById("dock");
const bar = document.getElementById("bar");
const gl = document.getElementById("gl");
const gc = document.getElementById("gc");
const gr = document.getElementById("gr");
const more = bar.querySelector(".more");
const pop = document.getElementById("pop");
const panes = [...pop.querySelectorAll(".pane")];
const menu = pop.querySelector('[data-id="more"]');
const heroNote = document.querySelector(".hero-note");
const reduce = matchMedia("(prefers-reduced-motion: reduce)");
/* The springs (springs.js). Without them every change below is instant, or eased by the stylesheet as before. */
const SP = window.StableSprings;
if (SP) root.classList.add("springs");
const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
let openId = null;
let editing = false;

/* The drawing, if scene.js is there. Every call goes through S, so a scene that fails never takes the page with it. */
let scene = null;
let sceneFailed = false;
function S(method, ...args) {
  if (!scene || typeof scene[method] !== "function") return undefined;
  try { return scene[method](...args); } catch (err) {
    if (!sceneFailed) { sceneFailed = true; console.warn("The drawing failed:", err); }
    return undefined;
  }
}
/* The film on the bed sheet (film/cinema.js), its calls through F for the same reason, and what it says is on while
   it's played: { playing, at, clock } */
let film = null, filmFailed = false, story = null;
function F(method, ...args) {
  try { return film?.[method](...args); } catch (err) {
    if (!filmFailed) { filmFailed = true; console.warn("The film failed:", err); }
    return undefined;
  }
}
/* The bar's height when it isn't being edited; Nord is shorter */
const restHeight = () => parseFloat(getComputedStyle(dock).getPropertyValue("--rest-h")) || 40;

/* Now playing: the track moves on while it plays. While the film's on, it's what's playing. */
const track = { at: 87, length: 243, playing: true };
const trackAt = document.getElementById("np-at");
const mmss = s => `${Math.floor(s / 60)}:${String(Math.floor(s) % 60).padStart(2, "0")}`;
const trackBar = document.getElementById("np-bar");
/* Now playing's popup and Sound's both play and pause it */
const playButtons = [...pop.querySelectorAll(".play")];
/* The popups' artwork sinks back on a spring when the track pauses and springs forward when it plays; reduced, it dims */
const arts = [...pop.querySelectorAll(".np-pop .now .art, .snd-pop .music .art")];
const paintArt = () => {
  const v = artLift.value, reduced = SP.reduced();
  for (const a of arts) {
    a.style.scale = reduced || v === 1 ? "" : String(0.8 + 0.2 * v);
    a.style.opacity = !reduced || v === 1 ? "" : String(0.7 + 0.3 * v);
  }
};
const artLift = SP && new SP.Spring({ render: paintArt }, 1, "snap", 0.002);
/* paused artwork at rest swaps sinking for dimming as Reduce Motion changes */
if (artLift) reduce.addEventListener("change", paintArt);
function paintPlaying() {
  const on = story ? story.playing : track.playing;
  dock.classList.toggle("paused", !on);
  for (const p of playButtons) p.setAttribute("aria-label", on ? "Pause" : "Play");
  artLift?.to(on ? 1 : 0);
}
for (const b of playButtons) b.addEventListener("click", () => {
  if (story) return F("toggle");
  track.playing = !track.playing;
  paintPlaying();
});
for (const [name, by] of [["Previous", -1], ["Next", 1]]) for (const b of pop.querySelectorAll(`[aria-label="${name}"]`)) b.addEventListener("click", () => { if (story) F("skip", by); });
const reader = () => story.reads === "lamb" ? "The lamb" : "The lighthouse keeper";
/* The places that name the track, and what each says: the track, as the page has it, or the film */
const NOW = [
  [bar.querySelector(".np .track"), () => `Stably Ever After · ${mmss(story.at)}`],
  [menu.querySelector('[data-for="np"]').lastChild, () => "Stably Ever After"],
  ...[() => "Stably Ever After", reader, () => "A bedtime story"].map((text, i) => [pop.querySelectorAll(".np-pop .now div > *")[i], text]),
  [pop.querySelector(".np-pop .src svg").nextSibling, () => "The bed sheet"],
  [document.getElementById("np-at").nextElementSibling, () => mmss(window.StableStory.LENGTH)],
  [pop.querySelector(".snd-pop .music b").firstChild, () => "Stably Ever After"],
  [pop.querySelector(".snd-pop .music span:not(.eq)"), reader],
].map(([node, text]) => ({ node, text, was: node.textContent }));
const npWidget = bar.querySelector(".np"), npLabel = npWidget.getAttribute("aria-label");
function paintNow() {
  for (const n of NOW) { const text = story ? n.text() : n.was; if (n.node.textContent !== text) n.node.textContent = text; }
  npWidget.setAttribute("aria-label", story ? "Now playing: Stably Ever After" : npLabel);
}
function paintTrack() {
  const { at, length } = story ? { at: story.at, length: window.StableStory.LENGTH } : track;
  trackAt.textContent = mmss(at);
  trackBar.style.width = `${at / length * 100}%`;
}

/* A clock's changed digits roll over like an odometer's; the clock is plain text again once they've landed */
const clockState = new WeakMap();
function paintClock(c, lead, text) {
  const st = clockState.get(c) || {};
  clockState.set(c, st);
  const before = st.text;
  if (before === text && st.lead === lead) return;
  st.text = text;
  st.lead = lead;
  st.rolling = false;
  st.roll?.jump(1);
  if (!SP || SP.reduced() || before === undefined || before.length !== text.length || !c.isConnected) {
    c.innerHTML = lead + text;
    return;
  }
  const spans = [...text].map((ch, i) => ch === before[i] ? ch
    : `<span class="dg"><span aria-hidden="true">${before[i]}</span><span>${ch}</span></span>`).join("");
  // (kept together: on their own, each would take the widget's gap beside it)
  c.innerHTML = `${lead}<span>${spans}</span>`;
  const digits = [...c.querySelectorAll(".dg")];
  const owner = {
    render() {
      const t = st.roll.value, k = clamp(t, 0, 1);
      for (const d of digits) {
        d.firstElementChild.style.cssText = `opacity: ${1 - k}; transform: translateY(${-t * 0.75}em)`;
        d.lastElementChild.style.cssText = `opacity: ${k}; transform: translateY(${(1 - t) * 0.75}em)`;
      }
    },
    settled() { st.rolling = false; c.innerHTML = lead + text; },
  };
  st.roll = new SP.Spring(owner, 0, "roll", 0.002);
  st.rolling = true;
  owner.render();
  st.roll.to(1);
}
let fmtOff = NaN, fmt = null;
function clockFormats(off) {
  fmtOff = off;
  const timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  return {
    hm: new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", timeZone }),
    hms: new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", second: "2-digit", timeZone }),
    day: new Intl.DateTimeFormat("en-GB", { day: "numeric", timeZone }),
    wd: new Intl.DateTimeFormat("en-GB", { weekday: "short", timeZone }),
    mo: new Intl.DateTimeFormat("en-GB", { month: "short", timeZone }),
  };
}
function tick() {
  const d = new Date(), off = d.getTimezoneOffset();
  if (off !== fmtOff) fmt = clockFormats(off);
  const hm = fmt.hm.format(d);
  const date = d => `${fmt.wd.format(d)} ${fmt.day.format(d)} ${fmt.mo.format(d)}`, day = date(d);
  for (const c of document.querySelectorAll(".clock")) {
    // while the film's on, the bar's clock keeps the story's time, past midnight too
    if (story && bar.contains(c)) paintClock(c, `<span class="day">${story.clock.late ? date(new Date(d.getTime() + 864e5)) : day}&nbsp;&nbsp;</span>`, story.clock.hm);
    else if (c.dataset.format === "full") paintClock(c, `<span class="day">${day}&nbsp;&nbsp;</span>`, hm);
    else if (c.dataset.format === "seconds") paintClock(c, "", fmt.hms.format(d));
    else paintClock(c, "", hm);
  }
  if (story) return;
  if (track.playing) track.at = (track.at + 1) % track.length;
  paintTrack();
}
tick();
setInterval(tick, 1000);

/* Themes: the tags on the washing line restyle the bar, and the drawing: each theme draws the scene in its own style
   (styles/), which the lighthouse's light brings in as it turns once round, the lighthouse in the theme's pyjamas */
let theme = "built-in";
function setTheme(id, init = false) {
  theme = id;
  barTheme(id);
  for (const b of document.querySelectorAll("[data-theme-pick]")) {
    b.classList.toggle("on", b.dataset.themePick === id);
    b.setAttribute("aria-pressed", b.dataset.themePick === id);
  }
  window.StableParcel?.wrap(id);
  S("setTheme", id);
  if (init) return;
  requestAnimationFrame(() => {
    fit();
    S("setTopInset", restHeight());
  });
}
// the bar alone; out at sea it takes the theme of the island ahead (see onBar)
function barTheme(id) {
  dock.dataset.theme = id;
  // (the rest of what it wears stays, such as the editor's gray)
  bar.classList.remove(...THEMES.map(t => t[2]));
  bar.classList.add(THEMES.find(t => t[0] === id)[2]);
}
for (const b of document.querySelectorAll("[data-theme-pick]")) {
  const preload = () => window.Hill?.loadStyle?.(b.dataset.themePick);
  b.addEventListener("pointerenter", preload, { passive: true });
  b.addEventListener("focus", preload, { passive: true });
  b.addEventListener("click", () => setTheme(b.dataset.themePick));
}

/* Overflow, as the real bar does it: lower priority first, equal priorities from the end */
const needed = () => gl.scrollWidth + gc.scrollWidth + gr.scrollWidth + 36 + (gc.offsetWidth ? 12 : 0);
function fit() {
  const widgets = [...bar.querySelectorAll("[data-pri]")].filter(w => w.dataset.pri !== "never");
  let hadOver = false;
  for (const w of widgets) if (w.classList.contains("over")) { w.classList.remove("over"); hadOver = true; }
  if (!more.hidden) more.hidden = true;
  if (editing) { fades(); sendBar(); return; }
  const barW = bar.clientWidth;
  let need = needed();
  if (need > barW) {
    const order = widgets.map((w, i) => ({ w, p: Number(w.dataset.pri), i })).sort((a, b) => a.p - b.p || b.i - a.i).map(o => o.w);
    const widths = order.map(w => w.offsetWidth);
    const shown = [];
    for (let i = 0; i < order.length; i++) if (widths[i] > 0) shown.push({ w: order[i], sw: widths[i] + 6 });
    more.hidden = false;
    need += (more.offsetWidth || 34) + 6;
    const hidden = new Set();
    for (const item of shown) {
      if (need <= barW) break;
      hidden.add(item.w);
      need -= item.sw;
    }
    for (let i = shown.length - 1; i >= 0; i--) {
      const item = shown[i];
      if (!hidden.has(item.w)) continue;
      if (need + item.sw <= barW) { hidden.delete(item.w); need += item.sw; }
    }
    for (const w of hidden) w.classList.add("over");
    // exact pass against actual layout so rounding, theme fonts or an emptied #gc never over- or under-hide
    for (const item of shown) {
      if (hidden.has(item.w)) continue;
      if (needed() <= barW) break;
      item.w.classList.add("over");
      hidden.add(item.w);
    }
    for (let i = shown.length - 1; i >= 0; i--) {
      const w = shown[i].w;
      if (!hidden.has(w)) continue;
      w.classList.remove("over");
      if (needed() > barW) w.classList.add("over");
      else hidden.delete(w);
    }
    more.hidden = !hidden.size;
    hadOver = true;
  }
  if (hadOver || menu.querySelector(".over-off")) {
    for (const b of menu.querySelectorAll("[data-for]")) {
      b.classList.toggle("over-off", !bar.querySelector(`[data-key="${b.dataset.for}"]`)?.classList.contains("over"));
    }
  }
  place();
  slide();
  sendBar();
}

/* The bar's visible widgets, for the lighthouse's ball game (scene.setBar): each workspace number is
   its own target, and the ball bounces on the line under them: the widgets' bottom edge, the bar's
   when it has a strip, or the strip's pen line once the page has scrolled. Measured when the bar
   changes (fit, the header swap, resizing, themes, scrolling past the top), never every frame. */
function barTargets() {
  if (editing) return [];
  // from the theme's tokens rather than the bar's box, which may still be easing into a new theme
  const cs = getComputedStyle(bar), strip = cs.getPropertyValue("--strip-bg").trim() !== "transparent";
  const line = dock.classList.contains("scrolled") ? restHeight() + 3.5 : strip ? restHeight() - (parseFloat(cs.getPropertyValue("--strip-m")) || 0) : null;
  const out = [];
  const add = (key, el) => {
    const r = el.getBoundingClientRect();
    if (r.width > 3 && r.right > 0 && r.left < innerWidth) out.push({ key, x0: r.left, x1: r.right, y: line ?? r.bottom });
  };
  for (const w of bar.querySelectorAll(":scope > .g > .w[data-key]")) {
    if (w.hidden || w.classList.contains("over") || getComputedStyle(w).visibility === "hidden") continue;
    if (w.dataset.key === "ws") for (const b of w.querySelectorAll(".wsi")) add(`ws:${b.dataset.ws}`, b);
    else add(w.dataset.key, w);
  }
  return out;
}
function sendBar() { if (scene) S("setBar", barTargets()); }

/* Popups open below their widget, or from More widgets when the widget is hidden */
function anchorFor(id) {
  if (id === "more") return more;
  const w = bar.querySelector(`[data-pop="${id}"]`);
  return w.classList.contains("over") ? more : w;
}
/* Where the popup goes for a widget, in the dock's coordinates */
function popRect(id) {
  const pane = panes.find(p => p.dataset.id === id);
  const dr = dock.getBoundingClientRect();
  const a = anchorFor(id).getBoundingClientRect();
  let left = a.left - dr.left + a.width / 2 - pane.offsetWidth / 2;
  if (id !== "more" && anchorFor(id) === more) left = a.right - dr.left - pane.offsetWidth;
  left = clamp(left, 8, dr.width - pane.offsetWidth - 8);
  const top = bar.getBoundingClientRect().bottom - dr.top + 6;
  return { left, top, right: left + pane.offsetWidth, bottom: top + pane.offsetHeight };
}
function place(animate = false) {
  if (!openId) return;
  const r = popRect(openId);
  pop.classList.toggle("morph", animate && !springy());
  if (!popFrame) {
    pop.style.left = `${r.left}px`;
    pop.style.top = `${r.top}px`;
    pop.style.width = `${r.right - r.left}px`;
    pop.style.height = `${r.bottom - r.top}px`;
  } else if (springy() && (morph || animate || popFrame.moving)) {
    if (morph) morph.to = r;
    popFrame.to(r, animate && !popFrame.moving && !morph ? { role: "morph" } : {});
  } else {
    endMorph();
    popFrame.jump(r);
  }
}

/* The popup is one frame on four edge springs. A widget's popup grows out of the widget, and another widget's popup out
   of the one that is open, the far edge trailing. The old contents fade as the frame leaves, and the new ones once it
   mostly covers them (the app's MorphFade). On a phone, a popup takes up most of the screen: it fades in at its place
   instead, and the stylesheet eases its frame. */
const popFrame = SP && new SP.EdgeFrame(), springy = () => popFrame && innerWidth >= 720;
let morph = null;
if (popFrame) {
  popFrame.onUpdate = f => {
    const r = f.rect;
    pop.style.left = `${r.left}px`;
    pop.style.top = `${r.top}px`;
    pop.style.width = `${r.width}px`;
    pop.style.height = `${r.height}px`;
    if (morph) fadePanes(r);
  };
  popFrame.onSettle = () => endMorph();
}
// the mean progress of the edges that move more than 1px, clamped to 0…1; 1 when none move
function coverage(r, from, to) {
  const done = ["left", "top", "right", "bottom"].filter(k => Math.abs(to[k] - from[k]) > 1)
    .map(k => clamp((r[k] - from[k]) / (to[k] - from[k]), 0, 1));
  return done.length ? done.reduce((a, b) => a + b, 0) / done.length : 1;
}
function fadePanes(r) {
  const c = coverage(r, morph.from, morph.to);
  const into = SP.smooth((c - 0.35) / 0.5), out = 1 - SP.smooth(c / 0.6);
  for (const [p, alpha] of morph.panes) {
    // a pane that comes back before it faded out holds what it showed instead of dropping to nothing
    p.style.opacity = p === morph.into ? Math.max(into, alpha) : alpha * out;
    p.style.translate = `${(r.width - morph.widths.get(p)) / 2}px 0`;
  }
}
function beginMorph(from, to, into, alphas) {
  endMorph();
  const panes = new Map(), widths = new Map();
  for (const [p, a] of alphas) if (a > 0.01 || p === into) { panes.set(p, a); widths.set(p, p.offsetWidth); }
  for (const p of panes.keys()) { p.style.transition = "none"; p.style.visibility = "visible"; }
  morph = { from, to, into, panes, widths };
}
function endMorph() {
  if (!morph) return;
  for (const p of morph.panes.keys()) for (const k of ["transition", "visibility", "opacity", "translate"]) p.style.removeProperty(k);
  morph = null;
}
/* The control that opens a widget's popup: the widget itself, or the app name in StableBar's menus */
const popButton = w => w.matches("button") ? w : w.querySelector(":scope > button");
/* Opening another widget's popup morphs the open one into it, as the app does */
function open(id) {
  if (id !== openId && anchorFor(id).hidden) return;
  hideTour();
  closeMenu();
  const from = openId;
  const alphas = springy() && !SP.reduced() && panes.map(p => [p, Number(getComputedStyle(p).opacity)]);
  openId = openId === id ? null : id;
  pop.classList.toggle("open", Boolean(openId));
  for (const p of panes) p.classList.toggle("on", p.dataset.id === openId);
  for (const w of bar.querySelectorAll("[data-pop]")) {
    w.classList.toggle("open", w.dataset.pop === openId || Boolean(openId && anchorFor(openId) === w));
    popButton(w)?.setAttribute("aria-expanded", w.classList.contains("open"));
  }
  endMorph();
  if (!openId) return;
  if (!alphas) return place(Boolean(from));
  const to = popRect(openId);
  let start = popFrame.rect;
  if (!from) {
    const dr = dock.getBoundingClientRect(), a = anchorFor(openId).getBoundingClientRect();
    start = { left: a.left - dr.left, top: a.top - dr.top, right: a.right - dr.left, bottom: a.bottom - dr.top };
    popFrame.jump(start);
  }
  beginMorph(start, to, panes.find(p => p.dataset.id === openId), alphas);
  popFrame.to(to, { from: start });
}
function popUp(e) {
  if (e.target.closest("a")) return;
  e.stopPropagation();
  open(e.currentTarget.dataset.pop);
}
for (const w of bar.querySelectorAll("[data-pop]")) w.addEventListener("click", popUp);
menu.addEventListener("click", e => { const b = e.target.closest("[data-open]"); if (b) { e.stopPropagation(); open(b.dataset.open); } });
document.addEventListener("click", e => { if (openId && !e.target.closest(".pop, .win, .tag, .w")) open(openId); });
/* Escape closes the popup and returns focus to its widget */
document.addEventListener("keydown", e => {
  if (e.key !== "Escape" || !openId || !ctx.hidden) return;
  const from = pop.contains(document.activeElement) && anchorFor(openId);
  open(openId);
  if (from) (popButton(from) || from).focus();
});

/* Workspaces: the focus highlight slides to the one you click, as on the real bar.
   The postcard's large widget is the same four workspaces, and the drawing's beach huts follow. */
/* A highlight whose edges are two springs: the one heading toward the new workspace leads, the other trails, so it stretches */
function wsHighlight(scope, ind) {
  const draw = (x, w) => { ind.style.setProperty("--x", `${x}px`); ind.style.setProperty("--w", `${Math.max(0, w)}px`); };
  if (!SP) return () => { const on = scope.querySelector(".wsi.on"); draw(on.offsetLeft, on.offsetWidth); };
  const owner = { render() { draw(left.value, right.value - left.value); } };
  const left = new SP.Spring(owner, 0, "snap", 0.05), right = new SP.Spring(owner, 0, "snap", 0.05);
  let placed = false;
  return animate => {
    const on = scope.querySelector(".wsi.on"), l = on.offsetLeft, r = l + on.offsetWidth;
    if (!placed || !(animate || left.moving || right.moving)) {
      placed = true;
      left.jump(l);
      right.jump(r);
      return;
    }
    if (l !== left.target) {
      left.role = l > left.target ? "trail" : "lead";
      right.role = l > left.target ? "lead" : "trail";
    }
    left.to(l);
    right.to(r);
  };
}
const slideBar = wsHighlight(bar, bar.querySelector(".ind"));
/* The postcard's widget fills its focused workspace from CSS; with the springs it gets a sliding highlight too */
const card = document.querySelector(".ws-big");
let slideCard = () => {};
if (SP && card) {
  const ind = document.createElement("span");
  ind.className = "ind";
  ind.setAttribute("aria-hidden", "true");
  card.prepend(ind);
  slideCard = wsHighlight(card, ind);
  // its workspaces change width when the icons hide on a narrow screen and when the font loads
  new ResizeObserver(() => slideCard()).observe(card);
}
function slide(animate = false) {
  slideBar(animate);
  slideCard(animate);
}
function focusWorkspace(n) {
  for (const e of document.querySelectorAll(".wsi[data-ws]")) {
    const on = e.dataset.ws === String(n);
    e.classList.toggle("on", on);
    e.setAttribute("aria-pressed", on);
  }
  slide(true);
  S("setWorkspace", n);
}
for (const el of document.querySelectorAll(".wsi[data-ws]")) el.addEventListener("click", () => focusWorkspace(Number(el.dataset.ws)));

/* The app's menus open on hover when the bar has room for them */
const finder = bar.querySelector(".finder");
finder.addEventListener("mouseenter", () => {
  if (needed() + finder.querySelector(".menus > span").scrollWidth <= bar.clientWidth) finder.classList.add("expand");
  setTimeout(place, 320);
});
finder.addEventListener("mouseleave", () => { finder.classList.remove("expand"); setTimeout(place, 320); });

/* Sound's popup: its filled sliders, devices, mute buttons and each app's output */
const soundPane = pop.querySelector('[data-id="sound"]');
/* A filled slider on its range input, which stays the real control for the keyboard and screen readers. A pointer drag
   follows exactly and stretches the slider like rubber past either end; a flick lands where its speed carries it and
   bumps at the wall. A keyboard change, or the other linked volume, moves the fill on a spring. */
class Fill {
  constructor(input) {
    this.input = input;
    this.lvl = input.closest(".lvl");
    this.pos = new SP.Spring(this, input.value / 100, "snap", 0.0005);
    this.vel = new SP.Velocity();
    this.render();
    input.addEventListener("pointerdown", e => this.down(e));
    input.addEventListener("pointermove", e => this.move(e));
    for (const t of ["pointerup", "pointercancel", "lostpointercapture"]) input.addEventListener(t, () => this.up());
  }
  // the pointer's place along the track, 0 at the thumb's centre at the left end and 1 at the right end
  at(x) { const h = this.rect.height; return (x - this.rect.left - h / 2) / (this.rect.width - h); }
  down(e) {
    if (e.button) return;
    try { this.input.setPointerCapture(e.pointerId); } catch {}
    this.rect = this.input.getBoundingClientRect();
    this.dragging = true;
    // a press takes over from a flick still settling, whose values render() would otherwise go on sending
    this.driving = false;
    const x = this.last = this.at(e.clientX);
    this.moved = false;
    this.vel.reset(x);
    this.pos.role = "snap";
    this.pos.to(clamp(x, 0, 1));
  }
  move(e) {
    if (!this.dragging) return;
    this.moved = true;
    const x = this.last = this.at(e.clientX);
    this.vel.push(x);
    this.pos.jump(x);
  }
  up() {
    if (!this.dragging) return;
    this.dragging = false;
    this.pos.role = "snap";
    // A tap sends the pressed value once, which desktop browsers' range input already did on the press, and the fill
    // lands on it. Committing the spring's way there would send the old value back first.
    if (!this.moved) {
      this.commit(this.last);
      return void this.pos.to(this.input.value / 100);
    }
    const v = SP.reduced() ? 0 : this.vel.get();
    this.driving = true;
    this.pos.to(clamp(this.last + v * 0.16, 0, 1), Math.abs(v) > 0.4 ? v : undefined);
  }
  // the input's value changed from outside the drag: the keyboard, or the other linked volume
  sync() {
    if (this.dragging || this.committing) return;
    this.driving = false;
    this.pos.role = pointerIsDown ? "follow" : "snap";
    this.pos.to(this.input.value / 100);
  }
  commit(v) {
    const value = String(Math.round(clamp(v, 0, 1) * 100));
    if (value === this.input.value) return;
    this.input.value = value;
    this.committing = true;
    this.input.dispatchEvent(new Event("input", { bubbles: true }));
    this.committing = false;
  }
  settled() {
    if (this.dragging || !this.driving) return;
    this.driving = false;
    this.commit(this.pos.value);
  }
  render() {
    const raw = this.pos.value, v = clamp(raw, 0, 1);
    this.lvl.style.setProperty("--f", v);
    // past an end the whole slider stretches, by little enough to stay clear of the mute button beside it
    const overs = raw - v, w = overs ? (this.lvl.offsetWidth || 1) : 1, st = !overs || SP.reduced() ? 0 : SP.rubber(overs * w, 6);
    const sx = 1 + Math.abs(st) / w;
    this.lvl.style.transformOrigin = st < 0 ? "100% 50%" : "0% 50%";
    this.lvl.style.transform = Math.abs(st) > 0.01 ? `scale(${sx}, ${1 / Math.sqrt(sx)})` : "";
    const inside = x => x >= -0.002 && x <= 1.002;
    if (!this.dragging && this.wall !== undefined && inside(raw)) {
      // back from the bump: stop at the wall instead of ringing on
      const wall = this.wall;
      this.wall = undefined;
      if (this.pos.target === wall && Math.sign(this.pos.v) === (wall ? -1 : 1)) {
        this.pos.jump(wall);
        this.driving = false;
        return this.commit(wall);
      }
    }
    if (!this.dragging && !inside(raw)) this.wall = raw > 1 ? 1 : 0;
    if (this.driving) this.commit(v);
  }
}
let pointerIsDown = false;
document.addEventListener("pointerdown", () => { pointerIsDown = true; }, true);
for (const t of ["pointerup", "pointercancel"]) document.addEventListener(t, () => { pointerIsDown = false; }, true);
const fills = new Map();
const fill = input => {
  if (!SP) return input.closest(".lvl").style.setProperty("--f", input.value / 100);
  if (!fills.has(input)) fills.set(input, new Fill(input));
  else fills.get(input).sync();
};
for (const i of soundPane.querySelectorAll(".lvl input")) { fill(i); i.addEventListener("input", () => fill(i)); }
/* Now playing's slider and the Sound card's are one volume, and the button beside that one mutes it */
const volumes = [pop.querySelector(".np-pop .vol input"), soundPane.querySelector(".lvl input")];
const muteButton = soundPane.querySelector('[aria-label="Mute sound"]');
function setVolume(value, from) {
  for (const o of volumes) if (o !== from) o.value = value;
  fill(volumes[1]);
  F("volume", value / 100);
}
for (const v of volumes) v.addEventListener("input", () => setVolume(Number(v.value), v));
for (const b of soundPane.querySelectorAll(".rb[aria-pressed]")) b.addEventListener("click", () => {
  const on = b.getAttribute("aria-pressed") !== "true";
  b.setAttribute("aria-pressed", on);
  b.closest(".app")?.classList.toggle("muted", on);
  if (b === muteButton && story) F("mute", on);
});
/* A device list grows open and shut on a spring, the popup following its height. One lens follows the pointer from row to
   row, stretching with its speed, and a newly chosen device's check pops in. */
const devLists = new WeakMap();
function devList(list) {
  if (!SP) return null;
  if (devLists.has(list)) return devLists.get(list);
  const lens = document.createElement("i");
  lens.className = "lens";
  lens.setAttribute("aria-hidden", "true");
  list.prepend(lens);
  const st = { full: 0, checks: new WeakMap() };
  st.grow = new SP.Spring({ render() {
    const p = st.grow.value;
    if (st.grow.moving) {
      list.hidden = false;
      list.style.overflow = "hidden";
      list.style.height = `${Math.max(0, p) * st.full}px`;
      // the card's 10px gap opens with the list
      list.style.marginTop = `${-10 + 8 * clamp(p, 0, 1)}px`;
      list.style.opacity = String(clamp(p * 1.5 - 0.25, 0, 1));
    } else {
      list.hidden = p === 0;
      for (const k of ["height", "margin-top", "opacity", "overflow"]) list.style.removeProperty(k);
    }
    place();
  } }, 0, "morph", 0.002);
  const look = { render() {
    // the faster it travels, the taller and narrower it gets
    const stretch = Math.min(Math.abs(st.y.v) * 0.0005, 0.3);
    lens.style.transform = `translateY(${st.y.value}px) scale(${1 - stretch * 0.1}, ${1 + stretch})`;
    lens.style.opacity = String(clamp(st.shown.value, 0, 1));
  } };
  st.y = new SP.Spring(look, 0, "snap", 0.05);
  st.shown = new SP.Spring(look, 0, "press", 0.005);
  const rows = [...list.querySelectorAll("button")];
  const hover = row => {
    lens.style.height = `${row.offsetHeight}px`;
    // it appears where the pointer comes in, and only travels once it's showing
    if (st.shown.value < 0.05) st.y.jump(row.offsetTop); else st.y.to(row.offsetTop);
    st.shown.to(1);
  };
  for (const row of rows) {
    row.addEventListener("pointerenter", () => hover(row));
    row.addEventListener("focus", () => { if (row.matches(":focus-visible")) hover(row); });
  }
  // a click focuses its row too, so only a keyboard's focus keeps the lens, on its row, once the pointer leaves
  list.addEventListener("pointerleave", () => {
    const focused = list.querySelector(":focus-visible");
    if (focused) hover(focused); else st.shown.to(0);
  });
  list.addEventListener("focusout", e => { if (!list.contains(e.relatedTarget)) st.shown.to(0); });
  devLists.set(list, st);
  return st;
}
function popCheck(list, button) {
  const st = devList(list), check = button.querySelector(".y");
  if (!st || !check) return;
  if (!st.checks.has(check)) st.checks.set(check, new SP.Spring({ render() {
    const s = st.checks.get(check).value;
    check.style.scale = s === 1 ? "" : String(s);
  } }, 1, "snap", 0.002));
  st.checks.get(check).jump(0.4).to(1);
}
for (const list of soundPane.querySelectorAll(".devs")) devList(list);
for (const c of soundPane.querySelectorAll(".chev")) c.addEventListener("click", () => {
  const list = c.closest(".card").querySelector(".devs"), st = devList(list);
  const open = st ? st.grow.target !== 1 : list.hidden;
  c.setAttribute("aria-expanded", open);
  if (!st) {
    list.hidden = !open;
    return place(true);
  }
  if (!st.grow.moving) {
    list.hidden = false;
    st.full = list.scrollHeight;
  }
  st.grow.to(open ? 1 : 0);
  // draws the first step now, so an opening list doesn't flash at full height before the next frame
  st.grow.owner.render();
});
for (const d of soundPane.querySelectorAll(".devs button")) d.addEventListener("click", () => {
  const list = d.parentElement, was = list.querySelector('[aria-pressed="true"]');
  for (const o of list.querySelectorAll("button")) o.setAttribute("aria-pressed", o === d);
  d.closest(".card").querySelector(".dn").textContent = d.textContent;
  if (was !== d) popCheck(list, d);
});
/* Each app's output button opens a menu of the outputs, with Default Output first */
const OUTPUTS = ["", "MacBook Pro Speakers", "AirPods Pro", "Studio Display"];
for (const b of soundPane.querySelectorAll(".rb.to")) b.addEventListener("click", e => {
  e.stopPropagation();
  if (!ctx.hidden && menuFrom === b) return closeMenu();
  const app = b.closest(".app"), r = b.getBoundingClientRect();
  showMenu(r.left, r.bottom, OUTPUTS.map(out => [out || "Default Output", () => {
    app.dataset.out = out;
    app.querySelector(".out").textContent = out;
    b.classList.toggle("on", Boolean(out));
    b.ariaLabel = `Output for ${app.dataset.app}: ${out || "Default Output"}`;
  }, out === (app.dataset.out || "")]), b);
});
/* Presses: a pressed control sinks and springs back on release, on cancel and when the pointer leaves; with reduced
   motion it dims instead. A keyboard activation is a plain click and doesn't sink. The depth is how far the control's
   scale drops. */
const PRESSES = [
  [".rb, .chev, .play", 0.14],
  ["#bar .w[data-pop], #bar .more, #bar .wsi", 0.06],
  [".devs button", 0.02],
];
if (SP) {
  const sinks = new WeakMap();
  const sinkOf = (el, depth) => {
    if (!sinks.has(el)) {
      const owner = { render() {
        const down = sink.value > 0.0005 ? sink.value : 0, reduced = SP.reduced();
        el.style.scale = down && !reduced ? String(1 - depth * down) : "";
        el.style.opacity = down && reduced ? String(1 - 0.3 * down) : "";
      } };
      const sink = new SP.Spring(owner, 0, "press", 0.002);
      sinks.set(el, sink);
    }
    return sinks.get(el);
  };
  document.addEventListener("pointerdown", e => {
    if (e.button || !(e.target instanceof Element)) return;
    for (const [selector, depth] of PRESSES) {
      const el = e.target.closest(selector);
      if (!el || el.disabled) continue;
      const sink = sinkOf(el, depth), release = () => {
        for (const t of ["pointerup", "pointercancel", "pointerleave"]) el.removeEventListener(t, release);
        sink.to(0);
      };
      sink.to(1);
      for (const t of ["pointerup", "pointercancel", "pointerleave"]) el.addEventListener(t, release);
      return;
    }
  });
}
/* The app's menus change its width, and a new theme the bar's height: the ball game measures the bar again once they settle */
bar.addEventListener("transitionend", e => { if ((e.propertyName === "grid-template-columns" || e.target === bar && e.propertyName === "height") && !editing) sendBar(); });

/* Once the page scrolls, a strip of sky slides in behind the bar. Once the headline has gone
   under it, the bar becomes the page's header. While the bar is being edited it stays the demo. */
let swapAt = 0;
function wantHeader() {
  // (the bar takes part in the film, so it waits for the film's section too)
  const line = restHeight() + 56, bottom = (film ? film.section : heroNote).getBoundingClientRect().bottom;
  // once it's the header it stays so until the headline is well back in view, so small scrolls don't flip it
  return !editing && bottom < (dock.classList.contains("header") ? line + 120 : line);
}
function setHeader(header) {
  hideTour();
  dock.classList.add("measure");
  dock.classList.toggle("header", header);
  fit();
  dock.offsetWidth;
  dock.classList.remove("measure");
  if (openId) open(openId);
}
/* Scrolling swaps the bar's contents in one step behind a short fade, as macOS swaps an app's menus,
   instead of letting widgets slide over one another. Editing, resizing and loading swap at once. */
function dockState(fade = false) {
  // (nothing passes under it while the camera is close to the sheet)
  const scrolled = scrollY > 2 && !film?.settled;
  if (dock.classList.contains("scrolled") !== scrolled) {
    dock.classList.toggle("scrolled", scrolled);
    sendBar();
  }
  if (swapAt && fade) return;
  swapAt = 0;
  bar.classList.remove("swap");
  const header = wantHeader();
  if (header === dock.classList.contains("header")) return;
  if (!fade || reduce.matches) return setHeader(header);
  // fade out, then swap on the first frame after the fade (frames, not a timer, so a busy page can't hold it)
  bar.classList.add("swap");
  const at = swapAt = performance.now() + 130;
  const step = now => {
    if (swapAt !== at) return;
    if (now < at) return requestAnimationFrame(step);
    swapAt = 0;
    setHeader(wantHeader());
    bar.classList.remove("swap");
  };
  requestAnimationFrame(step);
}

/* Edit Bar in Place: the bar becomes its own editor, as in the app. Each position gets a tray,
   widgets keep their look, − takes one off, + adds one where it sits, and Undo and Done wait below. */
const trays = [gl, gc, gr];
const TRAYS = ["Left", "Center", "Right"];
const NAMES = { apple: "Apple menu", ws: "Workspaces", app: "App menus", np: "Now playing", meeting: "Calendar", system: "System monitor", sound: "Sound", battery: "Battery", clock: "Clock & date" };
const ease = "cubic-bezier(.22, 1, .36, 1)";
const editCtl = document.getElementById("edit-ctl");
const undoButton = document.getElementById("edit-undo");
const tryEdit = document.getElementById("try-edit");
const addPop = document.getElementById("addpop");
const ctx = document.getElementById("ctx");
const live = document.getElementById("edit-live");
let past = [], future = [], drag = null, adding = null, made = 0, opener = null;

const lane = i => trays[i].querySelector(".lane");
const tilesIn = (i, except) => [...lane(i).querySelectorAll(":scope > .tile:not([hidden])")].filter(t => t !== except);
const trayOf = t => trays.indexOf(t.closest(".g"));
const nameOf = t => t.dataset.name;
const snap = () => trays.map((g, i) => tilesIn(i));
const same = (a, b) => a.every((tiles, i) => tiles.length === b[i].length && tiles.every((t, k) => t === b[i][k]));
const say = text => { live.textContent = text; };

function tile(w) {
  const t = document.createElement("div");
  t.className = "tile";
  t.tabIndex = 0;
  t.hidden = w.hidden;
  t.dataset.name = w.dataset.name || NAMES[w.dataset.key];
  t.setAttribute("role", "button");
  t.setAttribute("aria-label", t.dataset.name);
  t.setAttribute("aria-describedby", "edit-help");
  w.hidden = false;
  w.inert = true;
  const minus = document.createElement("button");
  minus.className = "minus";
  minus.tabIndex = -1;
  minus.title = minus.ariaLabel = `Remove ${t.dataset.name}`;
  t.append(w, minus);
  return t;
}

function beginEditing(from) {
  if (editing) return;
  wear("sheep");
  if (job !== "sheep") hire("sheep");
  if (openId) open(openId);
  closeMenu();
  opener = from || (bar.contains(document.activeElement) ? document.activeElement : null);
  hideTour();
  editing = true;
  dockState();
  past = [];
  future = [];
  finder.classList.remove("expand");
  for (const [i, g] of trays.entries()) {
    const l = document.createElement("div");
    l.className = "lane";
    for (const w of [...g.children].filter(w => w.dataset.key && !w.matches(".more, .dl, .site, .moon"))) l.append(tile(w));
    const add = document.createElement("button");
    add.className = "add";
    add.title = add.ariaLabel = `Add a widget to ${TRAYS[i]}`;
    add.innerHTML = '<svg aria-hidden="true"><use href="#i-plus"/></svg>';
    add.addEventListener("click", e => { e.stopPropagation(); adding?.i === i ? closeAdd() : openAdd(i, add); });
    i === 2 ? l.prepend(add) : l.append(add);
    l.addEventListener("scroll", fades, { passive: true });
    l.addEventListener("wheel", e => {
      if (l.scrollWidth <= l.clientWidth || Math.abs(e.deltaX) > Math.abs(e.deltaY)) return;
      l.scrollLeft += e.deltaY;
      e.preventDefault();
    }, { passive: false });
    const chip = document.createElement("span");
    chip.className = "chip";
    chip.textContent = TRAYS[i];
    chip.ariaHidden = "true";
    g.append(chip, l);
    g.setAttribute("role", "group");
    g.ariaLabel = TRAYS[i];
  }
  dock.classList.add("editing");
  updateControls();
  fit();
  say("Editing the bar. Done or Escape finishes.");
}

function endEditing() {
  if (!editing) return;
  if (drag?.started) {
    settle(false);
    drag.ghost.remove();
  }
  drag = null;
  closeAdd();
  closeMenu();
  for (const g of trays) {
    const end = g.querySelector(":scope > .dl, :scope > .site");
    for (const t of g.querySelectorAll(".lane > .tile")) {
      const w = t.firstElementChild;
      w.inert = false;
      w.hidden = t.hidden;
      g.insertBefore(w, end);
    }
    g.querySelector(".lane").remove();
    g.querySelector(".chip").remove();
    g.removeAttribute("role");
    g.removeAttribute("aria-label");
  }
  editing = false;
  dock.classList.remove("editing", "dragging");
  updateControls();
  // (and a job picked meanwhile)
  requestAnimationFrame(() => { fit(); slide(); dockState(); wear(job); mute(); });
  say("Finished editing the bar.");
}
/* Done and Escape hand focus back to whatever started editing */
function finishEditing() {
  const back = opener;
  opener = null;
  endEditing();
  if (back?.isConnected && !back.closest("[inert]")) back.focus({ preventScroll: true });
}

function updateControls() {
  undoButton.disabled = !past.length;
}

/* Lanes too crowded for their tray scroll sideways, with faded edges */
function fades() {
  for (const l of bar.querySelectorAll(".lane")) {
    l.classList.toggle("fl", l.scrollLeft > 1);
    l.classList.toggle("fr", l.scrollLeft + l.clientWidth < l.scrollWidth - 1);
  }
}

/* Widgets slide aside to make room: each one glides from where it was to where it lands */
function rearrange(change) {
  const items = [...bar.querySelectorAll(".lane > *")];
  const first = new Map(items.map(e => [e, e.getBoundingClientRect()]));
  change();
  fades();
  if (reduce.matches) return;
  for (const e of items) {
    e.getAnimations().forEach(a => a.cancel());
    const a = first.get(e), b = e.getBoundingClientRect();
    if (e.hidden || !a.width || !b.width) continue;
    const dx = a.left - b.left, dy = a.top - b.top;
    if (Math.abs(dx) + Math.abs(dy) > .5) e.animate([{ transform: `translate(${dx}px, ${dy}px)` }, { transform: "none" }], { duration: 300, easing: ease });
  }
}

/* Put a widget at a place among the shown widgets of a position; the + keeps its end */
function putAt(i, t, index) {
  const tiles = tilesIn(i, t);
  if (tiles[index]) tiles[index].before(t);
  else if (tiles.length) tiles.at(-1).after(t);
  else i === 2 ? lane(i).append(t) : lane(i).prepend(t);
}

function record(before, message) {
  if (same(before, snap())) return;
  past.push(before);
  future = [];
  updateControls();
  say(message);
}

function restore(state) {
  rearrange(() => {
    const kept = new Set(state.flat());
    for (const t of bar.querySelectorAll(".lane > .tile")) t.hidden = !kept.has(t);
    state.forEach((tiles, i) => tiles.forEach((t, k) => putAt(i, t, k)));
  });
}
function undo() {
  if (!past.length) return;
  future.push(snap());
  restore(past.pop());
  updateControls();
  say("Undone.");
}
function redo() {
  if (!future.length) return;
  past.push(snap());
  restore(future.pop());
  updateControls();
  say("Redone.");
}

function step(t, by) {
  const before = snap(), i = trayOf(t), tiles = tilesIn(i), k = tiles.indexOf(t);
  if (!tiles[k + by] && !trays[i + by]) return;
  rearrange(() => {
    if (tiles[k + by]) putAt(i, t, k + by);
    else putAt(i + by, t, by < 0 ? Infinity : 0);
  });
  t.focus();
  t.scrollIntoView({ block: "nearest", inline: "nearest" });
  record(before, `Moved ${nameOf(t)} to ${TRAYS[trayOf(t)]}, position ${tilesIn(trayOf(t)).indexOf(t) + 1}.`);
}

function remove(t) {
  const before = snap();
  const next = t.nextElementSibling?.matches(".tile:not([hidden])") ? t.nextElementSibling : t.previousElementSibling;
  rearrange(() => { t.hidden = true; });
  (next?.matches(".tile, .add") ? next : editCtl.querySelector(".done")).focus();
  record(before, `Removed ${nameOf(t)}.`);
}

/* Dragging: the widget lifts off the bar, the others make room, and it settles into the gap */
function trayAt(x, y) {
  const b = bar.getBoundingClientRect();
  if (y < b.top - 40 || y > b.bottom + 70) return -1;
  let best = -1, gap = Infinity;
  trays.forEach((g, i) => {
    const r = g.getBoundingClientRect();
    const d = x < r.left ? r.left - x : x > r.right ? x - r.right : 0;
    if (r.width && d < gap) { best = i; gap = d; }
  });
  return best;
}
function indexAt(i, x, t) {
  const tiles = tilesIn(i, t);
  const k = tiles.findIndex(o => { const r = o.getBoundingClientRect(); return x < r.left + r.width / 2; });
  return k < 0 ? tiles.length : k;
}
function lift(e) {
  const t = drag.t, r = t.getBoundingClientRect();
  drag.started = true;
  drag.before = snap();
  drag.home = [trayOf(t), tilesIn(trayOf(t)).indexOf(t)];
  drag.dx = e.clientX - r.left;
  drag.dy = e.clientY - r.top;
  const ghost = document.createElement("div");
  ghost.className = `ghost ${[...bar.classList].filter(c => c.startsWith("ws-")).join(" ")}`;
  const copy = t.firstElementChild.cloneNode(true);
  copy.querySelector(".ind")?.remove();
  ghost.append(copy);
  dock.append(ghost);
  drag.ghost = ghost;
  t.classList.add("lifted");
  dock.classList.add("dragging");
  closeAdd();
  closeMenu();
}
function follow(e) {
  const { t, ghost } = drag;
  ghost.style.left = `${e.clientX - drag.dx}px`;
  ghost.style.top = `${e.clientY - drag.dy}px`;
  const i = trayAt(e.clientX, e.clientY);
  drag.target = i;
  trays.forEach((g, k) => g.classList.toggle("target", k === i));
  if (i < 0) return;
  const l = lane(i), r = l.getBoundingClientRect();
  if (e.clientX < r.left + 24) l.scrollLeft -= 8;
  else if (e.clientX > r.right - 24) l.scrollLeft += 8;
  const index = indexAt(i, e.clientX, t);
  if (trayOf(t) !== i || tilesIn(i).indexOf(t) !== index) rearrange(() => putAt(i, t, index));
}
function settle(dropped) {
  const { t, ghost, before, home } = drag;
  if (!dropped) rearrange(() => putAt(home[0], t, home[1]));
  trays.forEach(g => g.classList.remove("target"));
  dock.classList.remove("dragging");
  const r = t.getBoundingClientRect(), from = ghost.getBoundingClientRect();
  const done = () => { ghost.remove(); t.classList.remove("lifted"); };
  if (reduce.matches) done();
  else ghost.animate([{ left: `${from.left}px`, top: `${from.top}px`, scale: 1.04 }, { left: `${r.left}px`, top: `${r.top}px`, scale: 1 }], { duration: 260, easing: ease, fill: "forwards" }).finished.then(done);
  if (dropped) record(before, `Moved ${nameOf(t)} to ${TRAYS[trayOf(t)]}.`);
}
bar.addEventListener("pointerdown", e => {
  const t = editing && e.button === 0 && e.target.closest(".tile");
  if (!t || e.target.closest(".minus")) return;
  e.preventDefault();
  t.focus({ preventScroll: true });
  t.setPointerCapture(e.pointerId);
  drag = { t, x: e.clientX, y: e.clientY, started: false };
});
bar.addEventListener("pointermove", e => {
  if (!drag) return;
  if (!drag.started) {
    if (Math.hypot(e.clientX - drag.x, e.clientY - drag.y) < 4) return;
    lift(e);
  }
  follow(e);
});
bar.addEventListener("pointerup", () => {
  if (drag?.started) settle(drag.target >= 0);
  drag = null;
});
bar.addEventListener("pointercancel", () => {
  if (drag?.started) settle(false);
  drag = null;
});
bar.addEventListener("click", e => {
  const minus = editing && e.target.closest(".minus");
  if (minus) { e.stopPropagation(); remove(minus.closest(".tile")); }
});
bar.addEventListener("keydown", e => {
  const t = editing && e.target.closest?.(".tile");
  if (!t) return;
  if (e.key === "ArrowLeft" || e.key === "ArrowRight") { e.preventDefault(); step(t, e.key === "ArrowLeft" ? -1 : 1); }
  else if (e.key === "Delete" || e.key === "Backspace") { e.preventDefault(); remove(t); }
});

/* AI usage as its package draws it: for each service what's left of its session over what's left of its week, which has a
   mark where it would be on pace */
const USAGE = [["claude", 62, 54, 45.8], ["codex", 78, 42, 32.7]].map(([who, session, week, at]) => `<span class="${who}"><i class="logo"></i><span class="ms"><i style="--p:${session}%"></i><i style="--p:${week}%;--at:${at}%"></i></span><span class="ps">${session}%<br>${week}%</span></span>`).join("");

/* Add here: the app's list of widgets, then a review for a Store package before it's added */
const CHOICES = [
  { id: "clock", name: "Clock & date", icon: "i-clock", key: "clock", html: '<div class="w num clock" data-format="time"></div>' },
  { id: "activeApp", name: "Active app", icon: "i-window", html: '<div class="w app"><img class="ai" src="images/apps/finder.svg" alt="" width="16" height="16" style="width:16px;height:16px"><span class="name">Finder</span></div>' },
  { id: "appleMenu", name: "Apple menu", icon: "i-apple", key: "apple", html: '<div class="w apple"><svg style="width:13px;height:15px;fill:currentColor"><use href="#i-apple"/></svg></div>' },
  { id: "appMenu", name: "App menus", icon: "i-menubar", key: "app", html: '<div class="w app"><span class="name">Finder</span></div>' },
  { id: "controlCenter", name: "Control Center", icon: "i-switch", html: '<div class="w"><svg><use href="#i-switch"/></svg></div>' },
  { id: "menuBarItems", name: "Menu bar items", icon: "i-grid", html: '<div class="w"><svg><use href="#i-grid"/></svg></div>' },
  { id: "battery", name: "Battery", icon: "i-bat", key: "battery", html: '<div class="w"><svg style="width:19px"><use href="#i-bat"/></svg>82%</div>' },
  { id: "audio", name: "Sound", icon: "i-snd", key: "sound", html: '<div class="w"><svg><use href="#i-snd"/></svg></div>' },
  { id: "system", name: "System monitor", icon: "i-cpu", key: "system", html: '<div class="w met"><span class="mc" style="--p:18%"><b>CPU</b><span class="num">18%</span><i></i></span><span class="mc" style="--p:42%"><b>MEM</b><span class="num">42%</span><i></i></span></div>' },
  { id: "network", name: "Network", icon: "i-globe", html: '<div class="w num net"><span><i>↑</i><b>180</b><u>K</u></span><span><i class="dn">↓</i><b>2.4</b><u>M</u></span></div>' },
  { id: "calendar", name: "Calendar", icon: "i-cal", key: "meeting", html: '<div class="w"><svg><use href="#i-cal"/></svg>Design review · in 49m</div>' },
  { id: "workspaces", name: "Workspaces", icon: "i-group", key: "ws", html: '<div class="w ws copy"><span class="wsi on">1</span><span class="wsi">2</span><span class="wsi">3</span></div>' },
  { id: "text", name: "Text", icon: "i-text", html: '<div class="w">New widget</div>' },
  { id: "spacer", name: "Spacer", icon: "i-spacer", html: '<div class="w spacer"></div>' },
  { id: "ai-usage", name: "AI usage", version: "1.2.5", commands: 1, hosts: ["api.anthropic.com", "chatgpt.com"], description: "Shows your Claude Code and Codex limits in one widget, with reset countdowns and weekly pace, using the sign-ins those tools already keep.", html: `<div class="w usage">${USAGE}</div>` },
  { id: "agent-status", name: "Agent status", version: "1.0.4", commands: 1, requires: ["jq"], description: "Shows Claude Code waiting or finishing and Codex finishing.", html: '<div class="w"><svg><use href="#i-term"/></svg>1</div>' },
  { id: "amphetamine", name: "Amphetamine", version: "1.1.1", commands: 5, permissions: ["Automation"], description: "Toggle Amphetamine from the bar, adjust its timer with an inline hover slider, and see the time remaining.", html: '<div class="w"><svg><use href="#i-pill"/></svg>Off</div>' },
  { id: "dev-servers", name: "Development servers", version: "1.0.2", commands: 2, requires: ["jq"], description: "Lists your listening TCP ports and their processes, with actions to open localhost or stop a process.", html: '<div class="w"><svg><use href="#i-server"/></svg>3</div>' },
  { id: "dock-badges", name: "Dock badges", version: "1.0.2", commands: 1, requires: ["jq"], description: "Shows the total unread count from running apps' Dock badges, with a popup that opens each app.", html: '<div class="w"><svg><use href="#i-badge"/></svg>2</div>' },
  { id: "github-notifications", name: "GitHub notifications", version: "1.0.2", commands: 1, hosts: ["api.github.com"], description: "Shows your unread GitHub notification count and lists the latest ones, each opening on GitHub.", html: '<div class="w"><svg><use href="#i-bell"/></svg>3</div>' },
  { id: "homebrew-outdated", name: "Homebrew outdated", version: "1.0.3", commands: 1, requires: ["brew"], description: "Shows how many Homebrew formulae and casks are outdated, and lists them.", html: '<div class="w"><svg><use href="#i-box"/></svg>4</div>' },
  { id: "now-playing", name: "Now playing", version: "1.2.2", commands: 11, hosts: ["i.scdn.co"], permissions: ["Automation"], key: "np", description: "Shows the playing or paused track from Music or Spotify with its artwork and bouncing bars while it plays, and a popup with seeking, volume, shuffle, repeat and favorites.", html: '<div class="w"><i class="art"></i>Midnight City · M83</div>' },
  { id: "openvpn-connect", name: "OpenVPN Connect", version: "1.0.5", commands: 3, requires: ["jq"], description: "Shows whether OpenVPN Connect is connected with its own icon, or the VPN’s speeds, and connects or disconnects each profile.", html: '<div class="w"><svg><use href="#i-keyhole"/></svg></div>' },
  { id: "proton-vpn", name: "Proton VPN", version: "1.0.1", commands: 1, permissions: ["Accessibility"], description: "Shows whether Proton VPN is connected, connecting or disconnected. Click it to open Proton VPN’s menu and connect or disconnect.", html: '<div class="w"><svg><use href="#i-shield"/></svg></div>' },
  { id: "quick-ask", name: "Quick ask", version: "1.0.0", commands: 12, hosts: ["api.anthropic.com", "chatgpt.com", "api.openai.com"], requires: ["jq"], description: "Ask Claude Code or Codex from the bar. Choose the model and effort, follow up, retry, and drag the chat anywhere to keep it on screen.", html: '<div class="w"><svg><use href="#i-sparkles"/></svg></div>' },
  { id: "status-ring", name: "Status ring", version: "1.0.2", commands: 0, permissions: ["Location"], description: "Shows the battery, network and volume in one ring, with a card for each in its popup.", html: '<div class="w"><svg><use href="#i-ring"/></svg></div>' },
  { id: "tailscale", name: "Tailscale", version: "1.1.2", commands: 7, permissions: ["Accessibility"], description: "Shows whether your Tailscale VPN is connected. Click it to connect or disconnect, pick an exit node or copy a device’s IP.", html: '<div class="w"><svg><use href="#i-dots"/></svg></div>' },
  { id: "tunnelblick", name: "Tunnelblick", version: "1.0.1", commands: 1, permissions: ["Automation", "Accessibility"], description: "Shows whether Tunnelblick is connected, connecting or disconnected, and connects or disconnects each VPN.", html: '<div class="w"><svg><use href="#i-tunnel"/></svg></div>' },
  { id: "weather", name: "Weather", version: "1.0.3", commands: 1, hosts: ["wttr.in"], description: "Shows the current temperature and conditions from wttr.in, with feels-like, humidity, wind and today's high and low.", html: '<div class="w"><svg><use href="#i-weather"/></svg>14°</div>' },
  { id: "script", name: "Script", icon: "i-term", html: '<div class="w num clock" data-format="time"></div>' },
];
const list = (items, last) => items.length > 1 ? `${items.slice(0, -1).join(", ")} ${last} ${items.at(-1)}` : items[0];

addPop.addEventListener("click", e => e.stopPropagation());
function openAdd(i, button) {
  closeMenu();
  adding = { i, button };
  bar.querySelectorAll(".add").forEach(b => b.classList.toggle("on", b === button));
  dock.classList.add("adding");
  showChoices("");
}
function closeAdd() {
  if (!adding) return;
  const { button } = adding;
  adding = null;
  addPop.hidden = true;
  addPop.classList.remove("review");
  dock.classList.remove("adding");
  bar.querySelectorAll(".add").forEach(b => b.classList.remove("on"));
  if (addPop.contains(document.activeElement)) button.focus();
}
function placeAdd() {
  const dr = dock.getBoundingClientRect(), a = adding.button.getBoundingClientRect();
  const left = clamp(a.left - dr.left + a.width / 2 - 30, 8, dr.width - addPop.offsetWidth - 8);
  addPop.style.left = `${left}px`;
  addPop.style.top = `${a.bottom - dr.top + 13}px`;
  addPop.style.setProperty("--ax", `${a.left - dr.left + a.width / 2 - left - 6}px`);
}
function showChoices(query) {
  addPop.classList.remove("review");
  addPop.innerHTML = '<p class="t">ADD HERE</p><input class="find" type="search" placeholder="Search widgets" aria-label="Search widgets"><div class="list"></div>';
  const find = addPop.querySelector(".find"), grid = addPop.querySelector(".list");
  find.value = query;
  const fill = () => {
    const q = find.value.trim().toLowerCase();
    const shown = CHOICES.filter(c => c.name.toLowerCase().includes(q));
    grid.innerHTML = shown.map(c => `<button class="ch" data-id="${c.id}" title="${c.description || ""}"><svg class="ic" aria-hidden="true"><use href="#${c.version ? "i-box" : c.icon}"/></svg><span><b>${c.name}</b><small>${c.version ? "Store" : "Built-in"}</small></span>${c.version ? '<svg class="from-store" role="img" aria-label="Downloads from Store"><use href="#i-get"/></svg>' : ""}</button>`).join("") || '<p class="none">No widgets found.</p>';
    placeAdd();
  };
  find.addEventListener("input", fill);
  find.addEventListener("keydown", e => { if (e.key === "Enter") grid.querySelector(".ch")?.click(); });
  grid.addEventListener("click", e => {
    const c = CHOICES.find(c => c.id === e.target.closest(".ch")?.dataset.id);
    if (c) c.version ? review(c, find.value) : add(c);
  });
  addPop.hidden = false;
  fill();
  find.focus({ preventScroll: true });
}
/* A Store package's review: what it can do, before it's added */
function reviewHTML(c, back, go) {
  const can = [
    ["i-term", c.commands ? `Runs ${c.commands} command${c.commands === 1 ? "" : "s"} while it’s on your bar` : "Runs no commands"],
    ["i-lock", c.permissions ? `Uses ${list(c.permissions, "and")} access` : "Needs no macOS permissions"],
    ["i-globe", c.hosts ? `Connects to ${list(c.hosts, "and")}` : "Doesn’t go online"],
    ...(c.requires || []).map(tool => ["i-tool", `Needs ${tool}`]),
  ];
  return `<button class="back">${back}</button><h4>${c.name}</h4><p class="d">${c.description}</p><p class="m">${c.id} · Version ${c.version} · StableBar Store</p>
    <ul class="can">${can.map(([icon, text]) => `<li><svg aria-hidden="true"><use href="#${icon}"/></svg>${text}</li>`).join("")}</ul>
    <div class="actions"><span>A maintainer read this package before the Store published it.</span><button class="go">${go}</button></div>`;
}
function review(c, query) {
  addPop.classList.add("review");
  addPop.innerHTML = reviewHTML(c, "Back", "Add widget");
  addPop.querySelector(".back").addEventListener("click", () => showChoices(query));
  addPop.querySelector(".go").addEventListener("click", () => add(c));
  placeAdd();
  addPop.querySelector(".go").focus({ preventScroll: true });
}
/* A new widget from a choice, listed in More widgets in case the bar runs out of room */
function make(c) {
  const holder = document.createElement("div");
  holder.innerHTML = c.html;
  const w = holder.firstElementChild;
  w.dataset.key = `added-${++made}`;
  w.dataset.pri = "2";
  w.dataset.name = c.name;
  menu.insertAdjacentHTML("beforeend", `<button data-for="${w.dataset.key}">${c.name}</button>`);
  if (c.version) installed(c.id);
  return w;
}
function add(c) {
  const { i } = adding, before = snap();
  let t = c.key && [...bar.querySelectorAll(".lane > .tile[hidden]")].find(o => o.firstElementChild.dataset.key === c.key);
  if (!t) {
    t = tile(make(c));
    t.hidden = true;
    lane(i).append(t);
    tick();
  }
  rearrange(() => {
    t.hidden = false;
    putAt(i, t, i === 2 ? 0 : Infinity);
  });
  if (!reduce.matches) t.animate([{ opacity: 0, scale: .85 }, { opacity: 1, scale: 1 }], { duration: 220, easing: ease });
  closeAdd();
  t.focus({ preventScroll: true });
  t.scrollIntoView({ block: "nearest", inline: "nearest" });
  record(before, `Added ${c.name} to ${TRAYS[i]}.`);
}

/* The Store: a parcel for each of its widgets. A click reviews one, and Add to bar puts it on the bar at the top of the page */
const pkgReview = document.getElementById("pkg-review");
const pkgs = document.querySelector(".pkgs");
let reviewing = null;
pkgs.innerHTML = CHOICES.filter(c => c.version).map(c => `<button class="pkg" data-id="${c.id}" aria-label="${c.name}"><span class="pv" aria-hidden="true">${c.html}</span><b>${c.name}</b></button>`).join("");
installed("now-playing");
function installed(id) {
  const p = pkgs.querySelector(`[data-id="${id}"]`);
  p.setAttribute("aria-disabled", "true");
  p.setAttribute("aria-label", `${p.querySelector("b").textContent}, on your bar`);
}
function closeReview() {
  if (!reviewing) return;
  const get = reviewing;
  reviewing = null;
  pkgReview.hidden = true;
  pkgs.classList.remove("sheet");
  pkgs.inert = false;
  if (pkgReview.contains(document.activeElement)) get.focus({ preventScroll: true });
}
pkgs.addEventListener("click", e => {
  const get = e.target.closest(".pkg:not([aria-disabled])");
  if (!get) return;
  e.stopPropagation();
  const c = CHOICES.find(c => c.id === get.dataset.id);
  reviewing = get;
  pkgReview.innerHTML = reviewHTML(c, "Cancel", "Add to bar");
  pkgReview.hidden = false;
  pkgs.classList.add("sheet");
  // the review covers the parcels: what's under it can't take focus until it closes
  pkgs.inert = true;
  pkgReview.querySelector(".back").addEventListener("click", closeReview);
  pkgReview.querySelector(".go").addEventListener("click", () => {
    closeReview();
    const w = make(c);
    if (editing) {
      const t = tile(w);
      t.hidden = true;
      lane(2).append(t);
      const before = snap();
      rearrange(() => { t.hidden = false; putAt(2, t, 0); });
      record(before, `Added ${c.name} to Right.`);
    } else {
      gr.insertBefore(w, more.nextElementSibling);
      fit();
      if (!reduce.matches) w.animate([{ opacity: 0, scale: .85 }, { opacity: 1, scale: 1 }], { duration: 260, easing: ease });
    }
    say(`Added ${c.name} to the bar.`);
    S("hail");
  });
  pkgReview.querySelector(".go").focus({ preventScroll: true });
});
pkgReview.addEventListener("click", e => e.stopPropagation());

/* Right-click the bar, as in the app: Edit Bar in Place, or a widget's moves while editing.
   An item with a third value is a choice, checked when it's true; `from` gets focus back when the menu closes. */
let menuFrom = null;
function showMenu(x, y, items, from = null) {
  closeAdd();
  closeMenu();
  const choices = items.some(item => item?.length > 2);
  ctx.classList.toggle("choices", choices);
  ctx.innerHTML = items.map(item => !item ? "<hr>" : choices ? `<button role="menuitemradio" aria-checked="${Boolean(item[2])}">${item[0]}</button>` : `<button role="menuitem">${item[0]}</button>`).join("");
  const actions = items.filter(Boolean).map(item => item[1]);
  ctx.querySelectorAll("button").forEach((b, k) => b.addEventListener("click", e => { e.stopPropagation(); closeMenu(); actions[k](); }));
  ctx.hidden = false;
  menuFrom = from;
  from?.setAttribute("aria-expanded", "true");
  const dr = dock.getBoundingClientRect();
  ctx.style.left = `${clamp(x - dr.left, 4, dr.width - ctx.offsetWidth - 4)}px`;
  ctx.style.top = `${y - dr.top + 2}px`;
  (ctx.querySelector('[aria-checked="true"]') || ctx.querySelector("button")).focus({ preventScroll: true });
}
function closeMenu() {
  if (menuFrom && !ctx.hidden && ctx.contains(document.activeElement)) menuFrom.focus({ preventScroll: true });
  menuFrom?.setAttribute("aria-expanded", "false");
  menuFrom = null;
  ctx.hidden = true;
}
bar.addEventListener("contextmenu", e => {
  if (innerWidth < 720 || e.target.closest(".menus a")) return;
  e.preventDefault();
  const t = editing && e.target.closest(".tile");
  if (!editing) showMenu(e.clientX, e.clientY, [["Edit Bar in Place", () => beginEditing(opener)]]);
  else if (t) showMenu(e.clientX, e.clientY, [["Move Left", () => step(t, -1)], ["Move Right", () => step(t, 1)], ["Remove Widget", () => remove(t)], null, ["Finish Editing Bar", finishEditing]]);
  else showMenu(e.clientX, e.clientY, [["Finish Editing Bar", finishEditing]]);
});
bar.addEventListener("contextmenu", () => { if (!editing && bar.contains(document.activeElement)) opener = document.activeElement; }, true);
ctx.addEventListener("keydown", e => {
  const items = [...ctx.querySelectorAll("button")], k = items.indexOf(document.activeElement);
  if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); items[(k + (e.key === "ArrowDown" ? 1 : -1) + items.length) % items.length].focus(); }
});

/* From the Edit section: the bar above turns into its own editor, right where you are */
tryEdit.addEventListener("click", e => {
  e.stopPropagation();
  beginEditing(tryEdit);
  bar.querySelector(".tile")?.focus({ preventScroll: true });
});
undoButton.addEventListener("click", e => { e.stopPropagation(); undo(); });
document.getElementById("edit-done").addEventListener("click", e => {
  e.stopPropagation();
  finishEditing();
});
document.addEventListener("click", e => {
  if (!ctx.hidden && !e.target.closest(".ctx")) closeMenu();
  if (adding && !e.target.closest(".addpop, .add")) closeAdd();
  if (reviewing) closeReview();
});
document.addEventListener("keydown", e => {
  if (e.key === "Escape") {
    if (reviewing) { closeReview(); return; }
    if (!ctx.hidden) { closeMenu(); return; }
    if (adding) { closeAdd(); return; }
    if (drag?.started) { settle(false); drag = null; return; }
    if (editing) finishEditing();
  } else if (editing && (e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z" && !e.target.closest("input")) {
    e.preventDefault();
    e.shiftKey ? redo() : undo();
  }
});
addEventListener("scroll", closeMenu, { passive: true });

/* ---------- Dressed for the job ----------
   In its section, the sheep at its computer dresses for the job that's picked (hire in scene.js), and the bar at the top
   changes as it does on a Mac with that job's file from examples/jobs: as the sheep sits down again, what the job brings
   flies out of its computer up into the bar, and the rest makes way. Nobody has to click: the first time the section is
   there, it goes through the jobs once. */
const work = document.getElementById("work");
const jobLines = [...work.querySelectorAll("[data-for]")], jobButtons = [...work.querySelectorAll("button[data-job]")];
const siteName = bar.querySelector(".site .name"), siteEntry = menu.querySelector('[data-for="site"]');
const glyph = id => `<svg aria-hidden="true"><use href="#${id}"/></svg>`;
const MIC = ["mic", `${glyph("i-mic")}72%`, "Microphone 72%"], IN_USE = ["privacy", glyph("i-mic-o") + glyph("i-video"), "Microphone and camera in use"];
/* A graph as the app draws one: 60 samples from 0 to 1, the newest at the right edge. The share wanders about the day it was
   having, between that day's lowest and highest, and one more sheep on the hill is good for it (see onBar). The upload takes
   off as the stream starts, on the app's scale: 17 doublings from 1 KiB/s. */
const PLOT = '<svg class="plot" viewBox="0 0 59 1" preserveAspectRatio="none" aria-hidden="true"><polyline/></svg>';
const DAY = [.3, .8, 1.2, .8, 1, 1.5, 1.7, 1.2, 1.1, 1.8, 2, 2.6, 2.4];
const plots = {
  market: {
    now: Array.from({ length: 60 }, (_, i) => { const a = i / 5 | 0, f = i / 5 - a; return DAY[a] * (1 - f) + DAY[a + 1] * f + .09 * Math.sin(i * 2.3) + .05 * Math.sin(i * 5.1); }),
    next: v => clamp(v + (Math.random() - .5) * .22 + (2.4 - v) * .04, .1, 9.9),
    scale(all) { const low = Math.min(...all), high = Math.max(...all); return v => high > low ? (v - low) / (high - low) : .5; },
    text: v => `+${v.toFixed(1)}%`,
    name: text => `WOOL, up ${text.slice(1)} today`,
  },
  up: {
    start: () => Array.from({ length: 60 }, (_, i) => i < 34 ? .05 + .02 * Math.sin(i * i) : i < 36 ? 2.5 : 6.2 + .5 * Math.sin((59 - i) * 1.9)),
    next: () => 6.2 + Math.random() - .5,
    scale: () => v => Math.log2(v * 1e6 / 8 / 1024) / 17,
    text: v => `${v.toFixed(1)} Mbit/s`,
    name: text => `Uploading ${text}`,
  },
};
function plot(key, next) {
  const here = dock.querySelectorAll(`.came.${key}`), p = plots[key];
  if (!here.length) return;
  if (next != null) p.now = [...p.now.slice(1), next];
  const y = p.scale(p.now), points = p.now.map((v, i) => `${i},${(1 - y(v)).toFixed(3)}`).join(" "), text = p.text(p.now.at(-1));
  for (const w of here) {
    w.querySelector("polyline").setAttribute("points", points);
    w.querySelector("b").textContent = text;
    w.setAttribute("aria-label", p.name(text));
  }
}
/* A new sample, as long as the job has a graph (see wear) */
let sampling = 0;
const sample = () => { if (!document.hidden && !reduce.matches) for (const key in plots) plot(key, plots[key].next(plots[key].now.at(-1))); };
function rally() {
  if (worn !== "manager") return;
  plot("market", Math.min(9.9, plots.market.now.at(-1) + .7));
  onBar("bump", "job-market");
}
/* The app in front, the widgets that go, those that come and the one they come before; `live` goes beside the app's name.
   A widget that comes is its key, what it shows, its name and the popup it has. A graph's own name comes with its number
   (see plot). */
const JOBS = {
  sheep: {},
  streamer: {
    app: "OBS Studio", off: ["ws", "meeting", "system", "sound"], live: ["live", `${glyph("i-live")}Live`, "Live"],
    on: [["up", `${glyph("i-up")}${PLOT}<b></b>`], IN_USE, MIC], before: "battery",
  },
  editor: { app: "Final Cut Pro", off: ["ws", "np", "meeting"], gray: true, on: [["disk", `${glyph("i-disk")}412 GB free`, "412 GB free"]], before: "system" },
  developer: {
    app: "VSCodium", ws: 3, off: ["np", "meeting"],
    on: [
      ["usage", USAGE, "AI usage: 62% left of Claude’s session and 54% of its week, 78% of Codex’s session and 42% of its week", "usage"],
      ["agents", `<i class="mark"></i>shop<i class="mark api">${glyph("i-check-c")}</i>api`, "", "agents"],
    ], before: "sound",
  },
  manager: {
    app: "Microsoft Teams", off: ["ws", "np", "system", "sound"], left: "· 12m left",
    on: [["market", `WOOL${PLOT}<b></b>`], IN_USE, MIC], before: "battery",
  },
};
let job = "sheep", worn = "sheep", hiredAt = 0, shift = 0, shown = false;
/* The covers are printed once the section is a screen away, and again at another size or, with `again`, in another theme */
const covers = jobButtons.map(b => b.querySelector("canvas"));
let atStand = false;
function printCovers(again) {
  if (again) for (const cv of covers) delete cv.dataset.w;
  if (!scene || !atStand) return;
  for (const cv of covers) {
    // (sharp at the size it has once it's picked)
    const w = Math.round(cv.offsetWidth * 1.22);
    if (!w || cv.dataset.w === String(w)) continue;
    cv.dataset.w = w;
    S("cover", cv, cv.parentElement.dataset.job, w, Math.round(w * 4 / 3));
  }
}
if (typeof IntersectionObserver === "function") new IntersectionObserver(([e]) => { atStand = e.isIntersecting; printCovers(); }, { rootMargin: "100% 0px" }).observe(work);
function hire(name) {
  job = name;
  hiredAt = performance.now();
  for (const p of jobLines) p.classList.toggle("on", p.dataset.for === name);
  for (const b of jobButtons) b.setAttribute("aria-pressed", b.dataset.job === name);
  // (with the drawing, the bar changes once the sheep has: see onBar)
  if (scene) S("hire", name); else wear(name);
}
/* What the bar has on. The widgets that left keep their place in it, so a bar rearranged by hand comes back as it was */
function wear(name, from) {
  if (name === worn || editing) return;
  const was = JOBS[worn], m = JOBS[name], of = key => bar.querySelector(`:scope > .g > [data-key="${key}"]`);
  worn = name;
  if (openId) open(openId);
  hideTour();
  clearTimeout(asking);
  refit(() => {
    for (const w of [...bar.querySelectorAll(".came"), ...menu.querySelectorAll(".came")]) w.remove();
    for (const w of bar.querySelectorAll(".gone")) w.classList.remove("gone");
    for (const key of m.off ?? []) of(key)?.classList.add("gone");
    bar.classList.toggle("at-work", Boolean(m.app));
    bar.classList.toggle("coding", Boolean(m.ws));
    bar.classList.toggle("counting", Boolean(m.left));
    siteName.textContent = siteEntry.textContent = m.app ?? "StableBar";
    // (on a narrow bar, what the job is about stays longer than the rest)
    bar.querySelector(".site").dataset.pri = m.app ? "5" : "8";
    const meeting = of("meeting"), live = Boolean(m.left);
    if (meeting && live !== Boolean(was.left)) {
      const when = m.left ?? "· in 49m", pop = document.querySelector(".cal-pop .next");
      for (const e of [meeting, menu.querySelector('[data-for="meeting"]')]) e.lastChild.data = e.lastChild.data.replace(/·.*/, when);
      meeting.querySelector(".vh").textContent = live ? "Meeting now: " : "Next meeting: ";
      meeting.dataset.pri = live ? "7" : "1";
      pop.classList.toggle("live", live);
      pop.querySelector(".ph b").textContent = live ? "HAPPENING NOW" : "UP NEXT";
      pop.querySelector(".ph span").textContent = when;
    }
    const come = ([key, html, label = "", id]) => {
      const w = document.createElement(id ? "button" : "div");
      w.className = `w came ${key}`;
      w.dataset.key = `job-${key}`;
      w.dataset.pri = key === "usage" ? "4" : "6";
      w.setAttribute("aria-label", label);
      w.innerHTML = html;
      if (id) { w.dataset.pop = id; w.setAttribute("aria-expanded", "false"); w.addEventListener("click", popUp); } else w.setAttribute("role", "img");
      return w;
    };
    if (m.live) bar.querySelector(".site").after(come(m.live));
    // (on the right, even on a bar whose widgets were moved by hand)
    const next = [m.before, "battery", "clock", "dl"].map(key => gr.querySelector(`:scope > [data-key="${key}"]`)).find(Boolean);
    for (const w of m.on ?? []) next.before(come(w));
    // (and in More widgets, for a bar without the room)
    for (const [key, html, label = "", id] of [m.live, ...m.on ?? []].filter(Boolean)) menu.querySelector('[data-for="battery"]').insertAdjacentHTML("beforebegin", `<button class="came ${key}" data-for="job-${key}"${id ? ` data-open="${id}"` : ""} aria-label="${label}">${html}</button>`);
    if (name === "developer") { agent("working", "4m"); request.hidden = true; asking = setTimeout(ask, 1800); }
    plots.up.now = plots.up.start();
    for (const key in plots) plot(key);
    clearInterval(sampling);
    if (m.on?.some(([key]) => plots[key])) sampling = setInterval(sample, 1500);
    fit();
  }, from);
  bar.classList.toggle("gray", Boolean(m.gray));
  // (the editor in front is on another workspace)
  const at = bar.querySelector(".wsi.on[data-ws]").dataset.ws;
  if (m.ws) { wasAt = at; focusWorkspace(m.ws); }
  else if (was.ws && at === String(was.ws)) focusWorkspace(wasAt);
}
let wasAt = 2;
/* The developer's coding agents. A little after they come, one waits for an answer, which its mark in the bar says. The
   buttons of their popup do what the app's do: an answer sends the agent back to work, and then it's done. */
const agents = document.querySelector(".ag-pop"), request = agents.querySelector(".wants"), instead = agents.querySelector("input"), deny = agents.querySelector(".no");
const STATUS = { working: "Working", waiting: "Waiting for you", done: "Done" };
let asking = 0;
function agent(status, since = "now", said = "") {
  bar.dataset.api = status;
  for (const m of dock.querySelectorAll(".came.agents .api, .ses.api > .mark")) m.className = `mark api ${status}`;
  for (const w of dock.querySelectorAll(".came.agents")) w.setAttribute("aria-label", `Coding agents: shop, working; api, ${STATUS[status].toLowerCase()}`);
  agents.querySelector(".st").textContent = `${STATUS[status]} · ${since}`;
  const reply = agents.querySelector(".reply");
  reply.textContent = said;
  reply.hidden = !said;
}
/* Changes the popup as the app does: a part that comes, the card or its field, opens up and pushes down what's under it,
   and one that goes closes up */
function restack(change) {
  const parts = [request, instead], was = parts.map(e => e.offsetHeight && e.cloneNode(true));
  change();
  if (openId !== "agents") return;
  place(true);
  const i = parts.findIndex((e, i) => !was[i] !== !e.offsetHeight);
  if (i < 0 || reduce.matches) return;
  const came = !was[i], e = came ? parts[i] : was[i];
  if (!came) {
    e.inert = true;
    parts[i].before(e);
  }
  const frames = [{ height: "0px", marginTop: "0px", marginBottom: "0px", paddingTop: "0px", paddingBottom: "0px", opacity: 0 }, { height: `${e.offsetHeight}px` }];
  const done = () => { if (!came) e.remove(); place(true); };
  e.animate(came ? frames : frames.reverse(), { ...springy() ? { duration: 600, easing: SPRING } : { duration: 280, easing: ease }, fill: came ? "none" : "forwards" }).finished.then(done, done);
}
function ask() {
  restack(() => {
    agent("waiting");
    request.hidden = false;
    instead.hidden = true;
    instead.value = "";
    deny.textContent = "Deny…";
  });
}
function answer(said, word) {
  const held = request.contains(document.activeElement);
  restack(() => { agent("working"); request.hidden = true; });
  if (held) anchorFor("agents").focus({ preventScroll: true });
  say("api is working");
  S("remark", word);
  clearTimeout(asking);
  asking = setTimeout(() => { restack(() => agent("done", "now", said)); say(`api is done. ${said}`); }, 3200);
}
agents.querySelector(".yes").addEventListener("click", () => answer("All 24 tests pass, and the totals are right again.", "sheep it!"));
function denied() { answer("I left the tests alone. The totals are fixed.", "baaad robot"); }
deny.addEventListener("click", () => {
  if (!instead.hidden) return denied();
  restack(() => { instead.hidden = false; deny.textContent = "Deny"; });
  instead.focus({ preventScroll: true });
});
instead.addEventListener("keydown", e => {
  // (kept from the widget that takes the focus, which Safari would press with it)
  if (e.key === "Enter") { e.preventDefault(); denied(); }
  else if (e.key === "Escape") { e.stopPropagation(); restack(() => { instead.hidden = true; deny.textContent = "Deny…"; }); deny.focus({ preventScroll: true }); }
});
/* The microphone in the bar follows the call's mute button, here a click on the sheep */
let muted = false;
function mute() {
  for (const w of dock.querySelectorAll(".came:is(.privacy, .mic)")) {
    const mic = w.matches(".mic");
    w.querySelector("use").setAttribute("href", muted ? "#i-mic-o-off" : mic ? "#i-mic" : "#i-mic-o");
    w.setAttribute("aria-label", mic ? muted ? "Microphone muted" : MIC[2] : muted ? "Microphone muted, camera in use" : IN_USE[2]);
  }
}

/* A spring as an easing, for what glides to a place the stylesheet gives it. Without linear() it eases. */
const SPRING = (() => {
  const w = 2 * Math.PI / .4, z = .74, wd = w * Math.sqrt(1 - z * z), at = t => 1 - Math.exp(-z * w * t) * (Math.cos(wd * t) + z * w / wd * Math.sin(wd * t));
  const text = `linear(${Array.from({ length: 31 }, (_, i) => i < 30 ? at(i / 30 * .6).toFixed(3) : 1).join(", ")})`;
  return globalThis.CSS?.supports?.("transition-timing-function", text) ? text : ease;
})();
const middle = r => [r.left + r.width / 2, r.top + r.height / 2];
/* Changes the bar's widgets, each from where it is on screen, even mid-way: those that stay glide, those that go shrink
   away, and those that come fly in from `from` on the page, or grow in place */
function refit(change, from) {
  const all = () => [...bar.querySelectorAll(":scope > .g > .w")], front = siteName.textContent, still = reduce.matches;
  const was = new Map(all().map(w => [w, { r: w.getBoundingClientRect(), copy: still || !w.offsetWidth ? null : w.cloneNode(true), seen: getComputedStyle(w).opacity, wide: w.offsetWidth, gray: bar.classList.contains("gray") }]));
  // (the folding menus and the theme's easing would move the places measured here)
  dock.classList.add("measure");
  change();
  const now = new Map(all().map(w => { for (const a of w.getAnimations()) if (a.id === "glide") a.cancel(); return [w, w.getBoundingClientRect()]; }));
  dock.classList.remove("measure");
  const play = (w, frames, duration, easing, delay = 0) => w.animate(frames, { id: "glide", duration, easing, delay, fill: "backwards" });
  let n = 0;
  for (const [w, r] of now) {
    const old = was.get(w);
    if (!r.width) continue;
    const renamed = w.matches(".site") && siteName.textContent !== front;
    if (still) { if (!old?.r.width || renamed) play(w, [{ opacity: 0 }, { opacity: 1 }], 200, "ease-out"); continue; }
    if (!old?.r.width && from && w.matches(".came")) { fly(w, r, from, 70 * n++); continue; }
    if (!old?.r.width || renamed) { play(w, [{ opacity: 0, transform: "scale(.7)" }, { opacity: 1, transform: "none" }], 420, SPRING, 60); continue; }
    const [x0, y0] = middle(old.r), [x1, y1] = middle(r);
    if (Math.abs(x0 - x1) + Math.abs(y0 - y1) > .5) play(w, [{ transform: `translate(${x0 - x1}px, ${y0 - y1}px)` }, { transform: "none" }], 600, SPRING);
  }
  if (still) return;
  const d = dock.getBoundingClientRect();
  for (const [w, { r, copy, seen, wide, gray }] of was) {
    // (one still waiting to fly in was never there)
    if (!copy || seen < .05 || w.isConnected && now.get(w)?.width && !(w.matches(".site") && siteName.textContent !== front)) continue;
    // a copy of it, over the bar where it was
    const [x, y] = middle(r), k = r.width / wide;
    for (const a of ["data-key", "data-pop", "data-pri", "id"]) copy.removeAttribute(a);
    // (its pictures in its very first frame)
    for (const i of copy.querySelectorAll("img")) i.decoding = "sync";
    copy.inert = true;
    copy.ariaHidden = "true";
    copy.classList.add("going");
    copy.classList.toggle("gray", gray);
    Object.assign(copy.style, { left: `${x - wide / 2 - d.left}px`, top: `${y - d.top}px`, width: `${wide}px` });
    dock.append(copy);
    copy.animate([{ opacity: seen, transform: `translateY(-50%) scale(${k})` }, { opacity: 0, transform: `translateY(-50%) scale(${k * .6})` }], { duration: 190, easing: "ease-in", fill: "forwards" }).finished.then(() => copy.remove(), () => copy.remove());
  }
}
/* Thrown up from a place on the page, slower and slower, so it's still as it reaches the bar and never goes past the
   window's edge */
function fly(w, r, from, delay) {
  const [x, y] = middle(r), dx = from.x - x, dy = from.y - y, turn = (dx > 0 ? -1 : 1) * 26;
  const frames = Array.from({ length: 25 }, (_, i) => {
    const t = i / 24, left = 1 - t, size = t < .55 ? .15 + .95 * (t / .55) : 1.1 - .1 * (t - .55) / .45;
    return { transform: `translate(${dx * left ** 1.7}px, ${dy * left ** 2}px) rotate(${turn * left ** 1.5}deg) scale(${size})`, opacity: Math.min(1, t * 9) };
  });
  w.style.zIndex = "2";
  w.animate(frames, { id: "glide", duration: 720, delay, fill: "backwards" }).finished.then(() => { w.style.zIndex = ""; }, () => {});
}
/* It changes jobs by itself until somebody picks one or turns on Reduce Motion, and waits while somebody is at the
   bar: a menu would go from under their pointer */
function workThrough(names, wait) {
  shift = setTimeout(() => {
    if (reduce.matches) return;
    if (document.hidden || editing || openId || dock.matches(":hover") || dock.contains(document.activeElement)) return workThrough(names, 1200);
    hire(names[0]);
    // (the time to read a job's line)
    if (names.length > 1) workThrough(names.slice(1), 5200);
    else shown = true;
  }, wait);
}
function atWork(here) {
  clearTimeout(shift);
  if (!here) {
    // (the next section has the bar as it was)
    wear("sheep");
    if (job !== "sheep") hire("sheep");
  } else if (reduce.matches) { if (job === "sheep") hire("streamer"); }
  else if (!shown) workThrough([...jobButtons.map(b => b.dataset.job), "sheep"], 3000);
}
/* The shelf can still be used from beside its section: that job is over once the shelf is out of sight. So is the focus on
   a magazine, as the space bar scrolls on then */
const stand = work.querySelector(".stand");
let standSeen = true;
if (typeof IntersectionObserver === "function") new IntersectionObserver(([e]) => {
  standSeen = e.isIntersecting;
  if (standSeen) return;
  if (lastState !== "work" && job !== "sheep") atWork(false);
  if (stand.contains(document.activeElement)) document.activeElement.blur();
}).observe(stand);
for (const b of jobButtons) b.addEventListener("click", () => {
  // (a screen reader can still press one from further on)
  if (!standSeen) stand.scrollIntoView({ block: "center" });
  clearTimeout(shift);
  shown = true;
  // the job it has already: back to being a sheep, unless it only just got it, by itself or from the first of two quick clicks
  if (b.dataset.job !== job) hire(b.dataset.job);
  else if (performance.now() - hiredAt > 1000) hire("sheep");
  say(jobLines.find(p => p.classList.contains("on")).textContent);
});
/* It types when you do, and the flock knows one word */
let word = "";
document.addEventListener("keydown", e => {
  if (e.key.length !== 1 || e.metaKey || e.ctrlKey || e.target.closest?.("input, textarea")) return;
  S("typed");
  word = (word + e.key.toLowerCase()).slice(-3);
  if (word === "baa") { S("chorus"); rally(); }
});

/* ---------- The drawing ---------- */

/* Scrolling brings the evening: each section holds its own hour, and the hours blend in between.
   The night switch brings the night at once and keeps it. */
const sections = [...document.querySelectorAll("main > section[data-state]")];
let marks = [];
function measureMarks() {
  // (without the drawing, the film's isn't there)
  marks = sections.filter(s => s.offsetHeight).map(s => {
    const r = s.getBoundingClientRect(), top = r.top + scrollY, h = r.height, pad = Math.min(h * .25, innerHeight * .4);
    return { name: s.dataset.state, d: Number(s.dataset.dusk), top, bottom: top + h, a: top + pad, b: top + h - pad };
  });
}
const smooth = t => t * t * (3 - 2 * t);
// past the last note, the dive (see below), in laps of one island each: there is room for twelve
const dive = document.getElementById("dive"), lap = () => dive.offsetHeight / 12, laps = () => (scrollY - dive.offsetTop) / lap();
function hour() {
  // out at sea: from the night the page ends on, round to day and back to night once a round of islands
  if (!dive.hidden && laps() > 0) return { d: (1 + Math.cos(2 * Math.PI * laps() / window.Hill.islands)) / 2, name: "hero" };
  const y = scrollY + innerHeight / 2;
  let d = marks[0].d, name = marks[0].name;
  for (let i = 0; i < marks.length; i++) {
    const m = marks[i], n = marks[i + 1];
    if (y >= m.top) name = m.name;
    if (y >= m.a) d = m.d;
    if (n && y > m.b && y < n.a) d = m.d + (n.d - m.d) * smooth((y - m.b) / (n.a - m.b));
  }
  return { d, name };
}
let lastDusk = -1, lastState = "";
function updateDusk(dur) {
  if (!marks.length) return;
  const { d, name } = hour();
  const dusk = root.dataset.mode === "dark" ? 1 : d;
  if (Math.abs(dusk - lastDusk) > .001) { lastDusk = dusk; S("setDusk", dusk, dur); }
  if (name !== lastState) { const was = lastState; lastState = name; S("setState", name); if (was === "work" || name === "work") atWork(name === "work"); }
}

/* Words in the headline light up when the beam crosses them */
const lumens = [...document.querySelectorAll(".lumen")];
let lumRects = null;
function measureLumens() {
  lumRects = lumens.map(el => {
    const r = el.getBoundingClientRect();
    return { el, x: r.left + r.width / 2, y: r.top + r.height / 2, on: el.classList.contains("lit"), seen: r.bottom > 0 && r.top < innerHeight };
  });
}
function lightWords(s) {
  if (!lumRects) measureLumens();
  // (while the lighthouse reads the headline after the opening, the words it has lit stay lit; its weak light as it
  // wakes lights none)
  const I = s.beamI(), keep = s.readingWords(), lamp = s.lampOn() > .6 && s.lampPower() > .8;
  for (const r of lumRects) {
    const on = lamp && r.seen && s.inBeam(r.x, r.y) * (.45 + .55 * I) > .35;
    if (on !== r.on && (on || !keep)) { r.on = on; r.el.classList.toggle("lit", on); }
  }
}

/* The night switch: the moon tile on the bar and the key's Night. Starts from the system setting,
   remembers the visitor's choice, shared with the privacy and terms pages. */
const themeColor = document.querySelector('meta[name="theme-color"]');
const nightSwitches = [document.getElementById("night"), document.querySelector(".key .night")];
// (over a few seconds for the opening's sunrise: the drawing follows, and the browser's colour changes halfway)
let colorChange;
function setMode(mode, dur) {
  root.dataset.mode = mode;
  const color = mode === "light" ? "#86cbf2" : "#232662";
  clearTimeout(colorChange);
  if (dur) colorChange = setTimeout(() => { themeColor.content = color; }, dur * 500);
  else themeColor.content = color;
  for (const b of nightSwitches) b.setAttribute("aria-pressed", mode === "dark");
  updateDusk(dur);
}
// the visitor's own mode, while the film has it night
let ownMode = null;
for (const b of nightSwitches) b.addEventListener("click", e => {
  e.stopPropagation();
  const mode = root.dataset.mode === "light" ? "dark" : "light";
  localStorage.setItem("mode", mode);
  // (the lights go on, and the story's over)
  if (ownMode) { ownMode = mode; F("leave"); } else setMode(mode);
});

measureMarks();
try {
  if (window.Hill?.Scene) scene = new window.Hill.Scene(document.getElementById("scene"), { topInset: restHeight(), dusk: root.dataset.mode === "dark" ? 1 : hour().d });
} catch (err) {
  console.warn("The drawing didn't start:", err);
  scene = null;
}
root.classList.toggle("has-scene", Boolean(scene));

/* The film on the bed sheet (film/): what it may ask of the page. It brings the night with it and gives the day back,
   tries themes on the page and the bar, and is what Now playing plays, with the clock on the story's time. */
if (scene && window.StableCinema) {
  let demoSound = null, filmSound = { volume: 100, muted: false };
  const sound = () => ({ volume: volumes[0].value, muted: muteButton.getAttribute("aria-pressed") === "true" });
  const setSound = ({ volume, muted }) => { setVolume(volume); muteButton.setAttribute("aria-pressed", muted); };
  const page = {
    theme: () => theme,
    volume: () => volumes[0].value / 100,
    night(on) {
      if (on) { ownMode ??= root.dataset.mode; setMode("dark", 1.7); }
      else if (ownMode) { setMode(ownMode, 1.2); ownMode = null; }
    },
    wear(id) {
      barTheme(id || theme);
      S("setTheme", id || theme, true);
      fit();
    },
    now(state) {
      const was = story;
      story = state;
      // the demo's sound isn't the film's: that starts all the way up, and is kept for when he goes on
      if (story && !was) { demoSound = sound(); setSound(filmSound); }
      else if (!story && was) { filmSound = sound(); setSound(demoSound); }
      paintNow();
      paintTrack();
      if (story?.playing !== was?.playing) paintPlaying();
      if (story?.clock.hm !== was?.clock.hm) tick();
      if (!story !== !was) fit();
    },
  };
  try {
    film = new window.StableCinema(document.getElementById("film"), scene, page);
    root.classList.add("has-film");
  } catch (err) {
    console.warn("The film didn't start:", err);
  }
  measureMarks();
}

if (scene) {
  /* The strip behind the bar takes the colour of the sky it covers, so the bar reads over it as it does over the drawing */
  let lastSky = "";
  const lum = h => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16) / 255).map(c => c <= .03928 ? c / 12.92 : ((c + .055) / 1.055) ** 2.4).reduce((a, c, i) => a + c * [.2126, .7152, .0722][i], 0);
  const skyStrip = s => {
    const sky = s.sky?.();
    if (!sky || sky === lastSky) return;
    lastSky = sky;
    dock.style.setProperty("--strip", sky);
    dock.dataset.sky = lum(sky) < .18 ? "dark" : "light";
  };
  scene.onFrame = s => {
    F("follow");
    try { if (woken) lightWords(s); else placeSnore(s); if (woken && !rose) glowBar(s); sweepGlow(s); skyStrip(s); if (lit && s.playing) hideTour(); } catch (err) {
      if (!sceneFailed) { sceneFailed = true; console.warn("The drawing failed:", err); }
    }
  };

  /* The pointer and a finger steer the light and stir the grass, clouds and water, once the opening is over.
     On touch only a sideways drag steers; the page keeps its vertical scrolling (touch-action: pan-y).
     Over a signpost's board out at sea, the pointer shows it's a link (see the footer below), and over the sheep at its
     computer that it answers a click. */
  const onPage = el => Boolean(el.closest?.("a, button, input, label, pre, .note, .dock, [role='dialog']"));
  addEventListener("pointermove", e => {
    if (!landed) return;
    const hot = S("pointer", e.clientX, e.clientY, e.pointerType);
    F("point", e.clientX, e.clientY);
    root.classList.toggle("on-board", (Boolean(hot?.href) || Boolean(S("overDesk", e.clientX, e.clientY))) && !onPage(e.target));
  }, { passive: true });
  addEventListener("pointerdown", e => { if (landed) S("pointer", e.clientX, e.clientY, e.pointerType); }, { passive: true });
  addEventListener("pointerup", e => { if (e.pointerType !== "mouse") { S("release"); F("unpoint"); } }, { passive: true });
  addEventListener("pointercancel", () => { S("release"); F("unpoint"); }, { passive: true });
  let swipe = null;
  addEventListener("touchstart", e => { const t = e.touches[0]; swipe = t && { x: t.clientX, y: t.clientY, side: null }; }, { passive: true });
  addEventListener("touchmove", e => {
    const t = e.touches[0];
    if (!t || !swipe) return;
    if (swipe.side === null && Math.hypot(t.clientX - swipe.x, t.clientY - swipe.y) > 8) swipe.side = Math.abs(t.clientX - swipe.x) > Math.abs(t.clientY - swipe.y);
    if (swipe.side && landed) S("pointer", t.clientX, t.clientY, "touch");
  }, { passive: true });
  addEventListener("touchend", () => { swipe = null; S("release"); }, { passive: true });
  addEventListener("touchcancel", () => { swipe = null; S("release"); }, { passive: true });
  root.addEventListener("mouseleave", () => { root.classList.remove("on-board"); S("release"); F("unpoint"); });
  addEventListener("keydown", e => { if (!openId && !editing && !reviewing && F("key", e)) e.preventDefault(); });
  addEventListener("blur", () => { root.classList.remove("on-board"); S("release"); });

  /* The footer's links, on signposts out at sea: one on each island, in the footer's order (see setSigns in scene.js) */
  S("setSigns", [...document.querySelectorAll("#foot [data-sign]")].map(el => ({
    title: el.dataset.sign,
    boards: [...el.querySelectorAll("a")].map(a => ({ text: a.dataset.board || a.textContent.trim(), href: a.getAttribute("href") })),
  })));
  // a board goes where its link does: in a new tab with ⌘ or Ctrl, and back to the top for "#"
  const follow = (href, e) => {
    if (href === "#") scrollTo({ top: 0, behavior: "instant" });
    else if (e.metaKey || e.ctrlKey || e.shiftKey) window.open(href, "_blank", "noopener");
    else location.href = href;
  };

  /* A click or tap on the landscape, not on the page, drops something there, or out at sea follows the signpost's
     board it's on. A click that only closes a popup or a menu doesn't, nor one that ends the opening. */
  let overlay = false, pressedInOpening = false;
  addEventListener("pointerdown", () => { pressedInOpening = !landed; }, true);
  document.addEventListener("click", () => { overlay = Boolean(openId || adding || !ctx.hidden || reviewing); }, true);
  document.addEventListener("click", e => {
    if (overlay || editing || e.detail === 0 || !landed || pressedInOpening) return;
    if (onPage(e.target)) return;
    if (String(getSelection?.() || "")) return;
    if (F("tap", e.clientX, e.clientY)) return;
    const hit = S("atSea", e.clientX, e.clientY);
    if (hit?.href) return follow(hit.href, e);
    S("tap", e.clientX, e.clientY);
  });

  /* The key's buttons drop the same surprises, for keyboards and screen readers too; Play ball starts the game */
  for (const b of document.querySelectorAll("[data-drop]")) b.addEventListener("click", () => S("surprise", b.dataset.drop));
  for (const b of document.querySelectorAll("[data-play]")) b.addEventListener("click", () => { hideTour(); S("play"); });
  scene.onBar = onBar;
  printCovers();

  /* Past the last note the page goes on: once it has gone, scrolling takes you on over the sea, past the far island
     and the ones beyond it (see ISLANDS in scene.js), through day and night (see hour). Well into the second round
     of islands the page steps back a round, which looks the same, so it never ends; and as soon as you turn back, it
     steps back to have its own hill just behind you, so the page is never more than an island away. The drawing and
     the bar take the theme of the island you're heading to (onBar), and the visitor's again back on the page. */
  if (!reduce.matches) {
    const round = window.Hill.islands;
    let was = scrollY;
    const diving = () => {
      const n = laps(), back = n >= round + 2 ? round : scrollY < was ? S("behind") : 0;
      if (back) scrollTo(0, scrollY - back * lap());
      was = scrollY;
      S("setDive", Math.max(0, n - back), back);
    };
    dive.hidden = false;
    root.classList.add("has-dive");
    addEventListener("scroll", diving, { passive: true });
    diving();
  }
}

/* ---------- The lighthouse plays with the bar ----------
   The ball hits a widget and it hops; a workspace number also takes the focus, as a click would, which lights
   its beach hut. The bored lighthouse shoves one widget aside and puts it back. Nothing else changes:
   Download never navigates, the night switch never toggles, and every hop is gone in half a second. */
const widgetFor = key => key.startsWith("ws:") ? bar.querySelector(`#gl .wsi[data-ws="${key.slice(3)}"]`) : bar.querySelector(`:scope > .g > .w[data-key="${CSS.escape(key)}"]`);
let shove = null;
function unshove(quick) {
  const s = shove;
  if (!s) return;
  shove = null;
  if (!reduce.matches && s.el.isConnected) s.el.animate([{ transform: s.to }, { transform: "none" }], { duration: quick ? 240 : 760, easing: quick ? "cubic-bezier(.3, 0, .2, 1)" : "cubic-bezier(.45, 0, .25, 1)" }).finished.then(() => { if (shove?.el !== s.el) s.el.style.zIndex = ""; }, () => {});
  else s.el.style.zIndex = "";
  s.a.cancel();
}
function onBar(event, key, info = {}) {
  if (event === "release") return unshove(info.caught);
  // the sheep has dressed for its job (see wear), or was muted
  if (event === "hired" || event === "mute") {
    muted = info.muted;
    if (event === "hired") wear(key, info.from);
    mute();
    if (event === "mute") for (const k of ["job-privacy", "job-mic"]) onBar("bump", k);
    return;
  }
  if (event === "joined") return rally();
  if (event === "themed") return printCovers(true);
  // out at sea, the bar goes over to the next island's theme as the drawing's does, the visitor's pick left alone
  if (event === "theme") { barTheme(key); return fit(); }
  const el = !editing && widgetFor(key);
  if (!el) return;
  if (event === "bump") {
    if (key.startsWith("ws:")) focusWorkspace(Number(key.slice(3)));
    if (!reduce.matches) el.animate([
      { transform: "none" },
      { transform: "translateY(-6px) rotate(-3deg)", offset: .26, easing: "ease-in" },
      { transform: "translateY(1px) scale(1.04, .94)", offset: .52 },
      { transform: "translateY(-1.5px) rotate(.6deg)", offset: .74 },
      { transform: "none" },
    ], { duration: 520, easing: "ease-out" });
  } else if (event === "nudge" && !reduce.matches) {
    unshove(true);
    const dx = info.dx || 14, to = `translateX(${dx}px) rotate(${Math.sign(dx) * 3}deg)`;
    el.style.zIndex = "3";
    shove = { el, to, a: el.animate([{ transform: "none" }, { transform: to }], { duration: 620, easing: "cubic-bezier(.3, 1.5, .5, 1)", fill: "forwards" }) };
  }
}

/* The opening: a title card over the whole drawing with the bar big in the middle of it, at night, the lighthouse
   asleep and the drawing still. After a while it wakes up and strains to light its lamp, and its light finds the
   card's bar, weak and unsteady, and crosses it. Then the day comes, and with it the page: the card's bar stretches up
   into its place at the top, the card drifts away and the notes come in, while the lighthouse blinks its light out
   and strains again.
   Its light comes on for good as the headline comes in: it reads it, sweeps along the bar and looks at you (WAKE in
   scene.js). On every load at the top, with motion allowed (the class and the night come from the page's head); until
   the page has come in, a scroll, a key, a click or a tap hurries it in, the lighthouse awake. */
let landed = !root.classList.contains("intro"), woken = landed, rose = landed, runTimer = 0, landTimer = 0, barIn = null;
const swept = new Map();
const opening = document.getElementById("opening"), snore = document.getElementById("snore");
const LAND_SKIP = ["wheel", "keydown", "pointerdown", "touchstart", "scroll"];
const DAWN = 1.6; // seconds from night to day
const HURRY = 2; // times as fast as the show plays once hurried
const WAKE_AT = 1100, RISE_AFTER = 3600; // ms: asleep for a while, then awake at night, until the day comes
// it wakes into the day, or into the night when that's the visitor's choice on the night switch
const dayMode = () => localStorage.getItem("mode") === "dark" ? "dark" : "light";
// the page has come in: at the end of the sunrise, or at once with the lighthouse awake
function land(skip) {
  if (landed) return;
  landed = true;
  clearTimeout(runTimer);
  clearTimeout(landTimer);
  for (const type of LAND_SKIP) removeEventListener(type, hurry, true);
  removeEventListener("visibilitychange", skipHidden);
  if (skip) { root.classList.add("intro-skip"); setMode(dayMode()); }
  root.classList.remove("intro", "op-bar-in", "op-page-in");
  opening.remove();
  measureMarks();
  lumRects = null;
  sendBar(); // the bar's widgets where they stand, for the sweep and the ball game
  S("labels", true);
  if (skip) { wakeUp(true); requestAnimationFrame(() => requestAnimationFrame(() => root.classList.remove("intro-skip"))); }
  setTimeout(quietSpell); // the bored lighthouse's quiet spell starts now (not before the page's script has run)
}
// hurried: the lighthouse is awake at once and the rest of the show plays HURRY times as fast, the bar easing out at
// once if it hasn't left yet; once it's at the top, only its fade into the real bar is left, which keeps its pace
// (a click or a tap that hurries it doesn't also drop something on the landscape: see pressedInOpening)
function hurry() {
  for (const type of LAND_SKIP) removeEventListener(type, hurry, true);
  clearTimeout(runTimer);
  wakeUp(true);
  if (!rose) rise(true);
  clearTimeout(landTimer);
  if (!root.classList.contains("op-bar-in")) for (const a of opening.getAnimations({ subtree: true })) a.updatePlaybackRate(HURRY);
  root.classList.add("op-page-in");
  barIn.then(() => land(false));
}
// nobody watching: it comes in rather than play on unseen
function skipHidden() { if (document.hidden) land(true); }
// it wakes up: the z's go, the drawing comes to life, the eye opens and it strains to light its lamp on the card's
// bar, until the day comes (WAKE in scene.js); brought in at once (now), it's simply awake, even halfway through the
// show
function wakeUp(now) {
  if (woken) { if (now === true) S("doze", false, true); return; }
  woken = true;
  snore.classList.add("gone");
  setTimeout(() => { root.classList.remove("asleep"); snore.remove(); }, 400);
  S("freeze", false);
  S("doze", false, now === true);
  if (now === true) return;
  const tiles = [...opening.querySelectorAll(".op-bar .w")].map(el => el.getBoundingClientRect()).filter(r => r.width), a = tiles[0], b = tiles.at(-1);
  if (a) S("lightBar", a.left + a.width / 2, a.top + a.height / 2, b.left + b.width / 2, b.top + b.height / 2);
  runTimer = setTimeout(rise, RISE_AFTER);
}
// then the day comes, and with it the page: the bar rises into place while the sky, the sun and the moon turn and the
// card changes with them; the lighthouse puts its weak light out, and its light comes on for good on the headline
function rise(fast) {
  if (landed) return;
  if (document.hidden) return land(true);
  const ends = headlineEnds();
  rose = true;
  for (const t of glowTiles || []) t.el.style.removeProperty("--glow"); // (its weak light goes out: see glowBar)
  expandOpening(fast);
  setMode(dayMode(), fast ? DAWN / HURRY : DAWN);
  S("rising", ...(ends || []));
  landTimer = setTimeout(() => land(false), DAWN * 1000 + 100);
}
// the headline's first and last words in view, where they'll stand once the notes are in (they come in from a
// little lower: .intro .hero in style.css)
function headlineEnds() {
  const note = lumens[0]?.closest(".hero > *"), dy = note ? parseFloat(getComputedStyle(note).translate.split(" ")[1]) || 0 : 0;
  const seen = lumens.map(el => el.getBoundingClientRect()).filter(r => r.bottom - dy > 0 && r.top - dy < innerHeight);
  if (!seen.length) return null;
  const a = seen[0], b = seen.at(-1);
  return [a.left + a.width / 2 - 10, a.top + a.height / 2 - dy, b.left + b.width / 2 + 10, b.top + b.height / 2 - dy];
}
/* The card's bar at night: each of its widgets glows as brightly as the lighthouse's weak light on it, fading just
   after the light has passed (--glow, in style.css) */
let glowTiles = null;
function glowBar(s) {
  const p = s.lampOn() * s.lampPower();
  if (!glowTiles) {
    if (p <= 0) return;
    glowTiles = [...opening.querySelectorAll(".op-bar .w")].map(el => { const r = el.getBoundingClientRect(); return { el, x: r.left + r.width / 2, y: r.top + r.height / 2, trail: 0, k: 0 }; });
  }
  for (const t of glowTiles) {
    t.trail = Math.max(s.inBeam(t.x, t.y), t.trail * .9);
    const k = Math.round(Math.min(1, t.trail * p * 1.6) * 50) / 50;
    if (k !== t.k) { t.k = k; t.el.style.setProperty("--glow", k); }
  }
}
// the sleeper's z's, by its lamp wherever the drawing has put it
let snoreAt = "";
function placeSnore(s) {
  const p = s.lampAt(), size = Math.max(12, p.r * 1.1), key = `${Math.round(p.x)} ${Math.round(p.y)} ${Math.round(size)}`;
  if (key === snoreAt) return;
  snoreAt = key;
  snore.style.cssText = `left: ${p.x + p.r * 2}px; top: ${p.y - p.r * 0.4 - size / 2}px; --zs: ${size}px`;
}
/* The card's bar stretches into the real one, as the day comes: a copy of it leaves the card and grows to the
   window's width as it rises to the top, shrinking to the real bar's height, its widgets sliding apart as it widens.
   The card's words drift away, the notes come in while it rises, and at the top the real bar fades in under it and
   the copy fades away. The copy is made before the day comes, so its colours change with the sky's */
function expandOpening(fast) {
  const pill = opening.querySelector(".op-bar"), a = pill.getBoundingClientRect(), b = bar.getBoundingClientRect(), k = b.height / a.height;
  const fly = pill.cloneNode(true);
  fly.classList.add("op-fly");
  opening.append(fly);
  getComputedStyle(fly).backgroundColor;
  pill.style.visibility = "hidden";
  const grow = fly.animate([
    { left: `${a.left}px`, top: `${a.top}px`, width: `${a.width}px`, transform: "scale(1)", borderRadius: "22px" },
    { left: `${b.left}px`, top: `${b.top}px`, width: `${b.width / k}px`, transform: `scale(${k})`, borderRadius: "0px" },
  ], { duration: 1100, easing: fast ? ease : "cubic-bezier(.45, 0, .25, 1)", fill: "forwards" });
  for (const el of opening.querySelectorAll(".op-mark, .op-line")) el.animate([{ opacity: 1, transform: "none" }, { opacity: 0, transform: "translateY(-28px)" }], { duration: 600, easing: "ease-in", fill: "forwards" });
  setTimeout(() => { if (!landed) root.classList.add("op-page-in"); }, 650);
  barIn = grow.finished.then(() => {
    if (landed) return;
    root.classList.add("op-bar-in");
    return fly.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 340, fill: "forwards" }).finished;
  }, () => {});
}
/* While the light sweeps the bar, each widget it passes glows for a moment */
function sweepGlow(s) {
  const now = performance.now();
  if (s.sweepingBar()) for (const w of bar.querySelectorAll(".w[data-key]")) {
    if (w.hidden || w.classList.contains("over") || !w.offsetWidth) continue;
    const r = w.getBoundingClientRect();
    if (s.inBeam(r.left + r.width / 2, r.top + r.height / 2) > .45) { w.classList.add("swept"); swept.set(w, now + 420); }
  }
  for (const [w, until] of swept) if (now > until) { w.classList.remove("swept"); swept.delete(w); }
}
if (!landed) {
  if (scrollY > 0 || document.hidden) land(true);
  else {
    for (const type of LAND_SKIP) addEventListener(type, hurry, { capture: true, passive: true });
    addEventListener("visibilitychange", skipHidden);
    S("labels", false);
    S("doze", true); // asleep, its eye shut and its lamp out,
    S("freeze", true); // and the whole drawing still,
    runTimer = setTimeout(wakeUp, WAKE_AT); // for a moment
  }
} else { opening.remove(); snore.remove(); }

/* The lamp-lit tour, for pointers that hover: the widget under the pointer takes the lamp's glow (the beam
   already follows the pointer) and a paper tag hangs under it on a string. Keyboard focus shows it too.
   It waits while the ball is in play, and never shows while editing, dragging or a popup is open. A popup hangs in the
   same place, so a widget that was clicked has no tag until the pointer has left it, and the developer's two, which
   only their popup explains, just glow. */
const tag = document.getElementById("lamp-tag");
const tagPaper = tag.querySelector(".lt-p"), tagText = tag.querySelector(".lt-t"), tagString = [...tag.querySelectorAll(".lt-s path")];
const TAGS = {
  ws: "four little rooms", apple: "still there", app: "Finder’s, for now", site: "this website, dressed as an app",
  np: "the lighthouse hums along", meeting: "the keeper is late", system: "all calm", sound: "shh, the sheep are asleep",
  battery: "the lamp runs on oil", clock: "always on time, unlike the keeper", dl: "the only serious button",
  moon: "the lamp’s favourite", more: "the ones that didn’t fit",
  "job-live": "hi mum", "job-up": "mostly baa", "job-market": "shear profit", "job-privacy": "it sees you too", "job-mic": "baa, one two, baa",
  "job-disk": "room for final_final_2", "job-usage": "", "job-agents": "",
};
const canHover = matchMedia("(hover: hover)");
let lit = null, clicked = null, tourShow = 0, tourHide = 0;
const tourWidget = el => { const w = el?.closest?.(".w[data-key]"); return w && bar.contains(w) && !w.closest(".lane") && w.dataset.key in TAGS ? w : null; };
const tourOK = () => scene && !editing && !openId && !drag && !adding && ctx.hidden && !scene.playing && !bar.classList.contains("swap");
function showTour(w) {
  clearTimeout(tourShow);
  clearTimeout(tourHide);
  if (!tourOK()) return;
  const again = !tag.hidden, text = w.dataset.key === "site" && worn !== "sheep" ? "this website, dressed for work" : TAGS[w.dataset.key];
  lit?.classList.remove("lamp");
  lit = w;
  w.classList.add("lamp");
  tag.hidden = !text;
  if (!text) return;
  tagText.textContent = text;
  tagPaper.style.setProperty("--r", `${(w.dataset.key.length * 7 % 5 - 2) * .7}deg`);
  placeTag();
  if (!reduce.matches) tag.animate(again
    ? [{ transform: "rotate(7deg)" }, { transform: "rotate(-3deg)", offset: .45 }, { transform: "none" }]
    : [{ transform: "rotate(-16deg)", opacity: 0 }, { transform: "rotate(10deg)", opacity: 1, offset: .28 }, { transform: "rotate(-5deg)", offset: .52 }, { transform: "rotate(2deg)", offset: .76 }, { transform: "none" }],
  { duration: again ? 420 : 850, easing: "ease-out" });
}
/* The tag hangs from the middle of the widget's bottom edge; the paper keeps inside the window and the
   string goes through a hole above the widget, wherever the paper ends up */
function placeTag() {
  const r = lit.getBoundingClientRect(), cx = r.left + r.width / 2, len = 13, pw = tagPaper.offsetWidth;
  const left = clamp(cx - pw / 2, 8, innerWidth - pw - 8) - cx, hole = clamp(-left, 14, pw - 14);
  tag.style.left = `${cx}px`;
  tag.style.top = `${r.bottom - 1}px`;
  tagPaper.style.left = `${left}px`;
  tagPaper.style.top = `${len}px`;
  tagPaper.style.setProperty("--hole", `${hole}px`);
  const hx = left + hole, hy = len + 7.5;
  for (const p of tagString) p.setAttribute("d", `M0 -1C${hx * .2 + 1.8} ${hy * .4} ${hx * .75 - 1.4} ${hy * .62} ${hx} ${hy}`);
}
function hideTour() {
  clearTimeout(tourShow);
  clearTimeout(tourHide);
  if (!lit) return;
  lit.classList.remove("lamp");
  lit = null;
  tag.hidden = true;
}
bar.addEventListener("pointerover", e => {
  if (e.pointerType === "touch" || !canHover.matches) return;
  const w = tourWidget(e.target);
  if (!w) return;
  clearTimeout(tourHide);
  if (w === lit || w === clicked) return;
  clearTimeout(tourShow);
  if (lit) showTour(w);
  else tourShow = setTimeout(() => showTour(w), 240);
});
bar.addEventListener("pointerout", e => {
  const w = tourWidget(e.target);
  if (!w || w.contains(e.relatedTarget)) return;
  clicked = null;
  clearTimeout(tourShow);
  if (w === lit) tourHide = setTimeout(hideTour, 140);
});
bar.addEventListener("click", e => { clicked = tourWidget(e.target); }, true);
bar.addEventListener("focusin", e => { const w = tourWidget(e.target); if (w && e.target.matches(":focus-visible")) showTour(w); });
bar.addEventListener("focusout", e => { if (lit && !lit.contains(e.relatedTarget) && !lit.matches(":hover")) hideTour(); });

/* The bored lighthouse: once a visit, after a quiet spell with no pointer, scroll or key, and nothing open,
   counted from the end of the opening. The scene checks the rest (motion allowed, the lamp in view, no game on,
   its light not busy); any input catches it. */
let boredTimer = 0, boredDone = false;
function quietSpell() {
  clearTimeout(boredTimer);
  if (!scene || boredDone || !landed) return;
  boredTimer = setTimeout(function check() {
    const calm = !editing && !openId && !adding && ctx.hidden && !reviewing && !lit && !document.hidden && !reduce.matches;
    if (calm && S("bored")) boredDone = true;
    else boredTimer = setTimeout(check, 4000);
  }, 12000);
}

/* ---------- The pen: every note, Download button, tag and key button gets a felt-pen outline,
   drawn at its size in three slightly different states that the CSS steps through (the boil).
   Inline SVG paths rather than images, so an outline never counts as the page's largest paint. ---------- */
const INK = ".note, .cta, .tag, .keys > *, .w.dl, .lt-p";
const hash = n => { const s = Math.sin(n * 127.1 + 311.7) * 43758.5453; return s - Math.floor(s); };
const noise = x => { const i = Math.floor(x), f = x - i, u = f * f * (3 - 2 * f); return (hash(i) + (hash(i + 1) - hash(i)) * u) * 2 - 1; };
const r1 = v => Math.round(v * 10) / 10;
const PAD = 8;

/* The centre line of an outline, clockwise, starting a little way along the top */
function perimeter(W, H, shape, radii, seed) {
  const pts = [], step = 6;
  const seg = (ax, ay, bx, by) => {
    const n = Math.max(1, Math.round(Math.hypot(bx - ax, by - ay) / step));
    for (let i = 0; i < n; i++) pts.push([ax + (bx - ax) * i / n, ay + (by - ay) * i / n]);
  };
  const arc = (cx, cy, r, a0, a1) => {
    const n = Math.max(2, Math.round(r * Math.abs(a1 - a0) / step));
    for (let i = 0; i < n; i++) { const a = a0 + (a1 - a0) * i / n; pts.push([cx + Math.cos(a) * r, cy + Math.sin(a) * r]); }
  };
  const [tl, tr, br, bl] = radii.map(r => Math.min(r, W / 2, H / 2));
  const x0 = PAD, y0 = PAD, x1 = PAD + W, y1 = PAD + H, Q = Math.PI / 2;
  const sx = x0 + tl + (W - tl - tr) * (.12 + .2 * hash(seed));
  seg(sx, y0, x1 - tr, y0); arc(x1 - tr, y0 + tr, tr, -Q, 0);
  seg(x1, y0 + tr, x1, y1 - br); arc(x1 - br, y1 - br, br, 0, Q);
  seg(x1 - br, y1, x0 + bl, y1); arc(x0 + bl, y1 - bl, bl, Q, 2 * Q);
  seg(x0, y1 - bl, x0, y0 + tl); arc(x0 + tl, y0 + tl, tl, 2 * Q, 3 * Q);
  seg(x0 + tl, y0, Math.min(sx + 26, x1 - tr), y0);
  return pts;
}
/* A felt-pen stroke: a ribbon that wobbles a little, swells and thins, and tapers where the pen lifts.
   The three boil states share the perimeter, normals and base noise and differ only in the fine jitter. */
function outlines(W, H, shape, radii, seed, weight) {
  const c = perimeter(W, H, shape, radii, seed), n = c.length;
  const nx = new Float64Array(n), ny = new Float64Array(n), baseOff = new Float64Array(n), baseW = new Float64Array(n), endScale = new Float64Array(n);
  for (let i = 0; i < n; i++) {
    const [ax, ay] = c[Math.max(0, i - 1)], [bx, by] = c[Math.min(n - 1, i + 1)];
    const len = Math.hypot(bx - ax, by - ay) || 1;
    nx[i] = -(by - ay) / len; ny[i] = (bx - ax) / len;
    baseOff[i] = noise(i * .031 + seed * 7.7) * 1.4;
    baseW[i] = .8 + .22 * noise(i * .07 + seed * 5.3 + 40);
    endScale[i] = weight * (.3 + .7 * Math.min(1, (i + 1) / 7, (n - i) / 6)) / 2;
  }
  const m = n * 2, rx = new Float64Array(m), ry = new Float64Array(m);
  const paths = new Array(3);
  for (let boil = 0; boil < 3; boil++) {
    const j = seed + boil * 9.1;
    for (let i = 0; i < n; i++) {
      const off = baseOff[i] + noise(i * .21 + j * 3.1) * .55;
      const w = (baseW[i] + .1 * noise(i * .3 + j * 2.3)) * endScale[i];
      const x = c[i][0], y = c[i][1], vx = nx[i], vy = ny[i];
      rx[i] = x + vx * (off + w); ry[i] = y + vy * (off + w);
      const rev = m - 1 - i;
      rx[rev] = x + vx * (off - w); ry[rev] = y + vy * (off - w);
    }
    const parts = new Array(m + 1);
    parts[0] = `M${r1(rx[0])} ${r1(ry[0])}`;
    for (let i = 1; i < m; i++) {
      const ni = i + 1 < m ? i + 1 : 0;
      parts[i] = `Q${r1(rx[i])} ${r1(ry[i])} ${r1((rx[i] + rx[ni]) / 2)} ${r1((ry[i] + ry[ni]) / 2)}`;
    }
    parts[m] = "Z";
    paths[boil] = parts.join("");
  }
  return paths;
}
function readInk(el, seed, W = el.offsetWidth, H = el.offsetHeight) {
  if (!W || !H || el.dataset.inkSize === `${W}x${H}`) return null;
  const shape = el.matches(".cta, .keys > *, .w.dl") ? "pill" : "rect";
  let radii;
  if (shape === "pill") radii = [H / 2, H / 2, H / 2, H / 2];
  else {
    const cs = getComputedStyle(el);
    radii = [cs.borderTopLeftRadius, cs.borderTopRightRadius, cs.borderBottomRightRadius, cs.borderBottomLeftRadius].map(v => parseFloat(v) || 0);
  }
  const weight = el.matches(".note") ? 2.9 : el.matches(".w.dl, .lt-p") ? 2.1 : 2.5;
  return { el, seed, W, H, shape, radii, weight };
}
function applyInk(spec) {
  const { el, seed, W, H, shape, radii, weight } = spec;
  if (el.dataset.inkSize === `${W}x${H}`) return;
  el.dataset.inkSize = `${W}x${H}`;
  const paths = outlines(W, H, shape, radii, seed, weight);
  let svg = el.querySelector(":scope > .pen");
  if (!svg) {
    svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", "pen");
    svg.setAttribute("aria-hidden", "true");
    el.append(svg);
  }
  svg.setAttribute("viewBox", `0 0 ${W + PAD * 2} ${H + PAD * 2}`);
  svg.innerHTML = `<path class="p0" d="${paths[0]}"/><path class="p1" d="${paths[1]}"/><path class="p2" d="${paths[2]}"/>`;
  el.classList.add("inked");
}
const inked = [...document.querySelectorAll(INK)];
const seeds = new Map(inked.map((el, i) => [el, 1 + i * 2.3]));
const inkQueue = new Set();
let inkRaf = 0;
function flushInk() {
  inkRaf = 0;
  // read current sizes in one pass before mutating the DOM so queued elements never apply stale dimensions
  const batch = [];
  for (const el of inkQueue) {
    inkQueue.delete(el);
    const spec = readInk(el, seeds.get(el));
    if (spec) batch.push(spec);
    if (batch.length >= 3) break;
  }
  for (const spec of batch) applyInk(spec);
  if (inkQueue.size) inkRaf = requestAnimationFrame(flushInk);
}
const pen = new ResizeObserver(entries => {
  // batch all layout reads before any DOM writes so resizing doesn't thrash layout across elements
  const now = [];
  const intro = root.classList.contains("intro");
  for (const e of entries) {
    const el = e.target, W = el.offsetWidth, H = el.offsetHeight;
    if (!W || !H || el.dataset.inkSize === `${W}x${H}`) { inkQueue.delete(el); continue; }
    const r = intro ? null : el.getBoundingClientRect();
    if (r && r.bottom > -100 && r.top < innerHeight + 100) {
      inkQueue.delete(el);
      const spec = readInk(el, seeds.get(el), W, H);
      if (spec) now.push(spec);
    } else inkQueue.add(el);
  }
  for (const spec of now) applyInk(spec);
  if (inkQueue.size && !inkRaf) inkRaf = requestAnimationFrame(flushInk);
});
for (const el of inked) pen.observe(el);
// pause the felt-pen boil on elements scrolled out of view so offscreen SVGs don't repaint every tick
if (typeof IntersectionObserver === "function") {
  const boilVis = new IntersectionObserver(entries => {
    for (const e of entries) e.target.classList.toggle("pen-off", !e.isIntersecting);
  }, { rootMargin: "120px 0px" });
  for (const el of inked) boilVis.observe(el);
}

/* The boil rests after a few quiet seconds, like the drawing */
let idleTimer = 0, lastWake = -1e9;
function wake() {
  const now = performance.now();
  if (now - lastWake < 250) return;
  lastWake = now;
  root.classList.remove("idle");
  clearTimeout(idleTimer);
  idleTimer = setTimeout(() => root.classList.add("idle"), 6000);
  S("poke");
  quietSpell();
}
for (const type of ["pointermove", "pointerdown", "keydown", "scroll", "wheel", "touchstart"]) addEventListener(type, wake, { passive: true });
wake();

/* ---------- Start ---------- */
let queued = false;
addEventListener("scroll", () => {
  F("scroll"); // (at once: the camera is where the page is in this very frame)
  if (queued) return;
  queued = true;
  requestAnimationFrame(() => {
    queued = false;
    dockState(true);
    updateDusk();
    lumRects = null;
  });
}, { passive: true });
addEventListener("resize", () => {
  hideTour();
  fit();
  dockState();
  measureMarks();
  updateDusk();
  lumRects = null;
  S("setTopInset", restHeight());
  printCovers();
});
document.fonts.ready.then(() => {
  printCovers(true);
  fit();
  measureMarks();
  updateDusk();
  lumRects = null;
});
setMode(root.dataset.mode);
setTheme("built-in", true);
focusWorkspace(2);
fit();
F("scroll");
dockState();
updateDusk();
})();
