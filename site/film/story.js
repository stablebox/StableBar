/* "Stably Ever After", the bedtime story on the bed sheet: what happens when, in seconds of the film, and where
   everyone sits. Only numbers and words: stage.js draws them and cinema.js plays them, and a test reads them all
   (.github/scripts/site-film.test.mjs). */
(() => {
'use strict';
const clamp = (v, a = 0, b = 1) => (v < a ? a : v > b ? b : v);
const smooth = (a, b, x) => { const t = clamp((x - a) / (b - a)); return t * t * (3 - 2 * t); };

const LENGTH = 116.1;
// where each of its twelve parts begins
const PARTS = [0, 4.08, 11.87, 17.51, 30.33, 40.59, 51.74, 59.48, 68.76, 80.93, 97.99, 105.18];

/* ---------- playing ---------- */
/* What the sheet is doing: `rest` (blank), `load` (waiting for the film, or for more of it), `play`, `pause`, `done`
   (it has ended) and `fail` (it couldn't be loaded), and where each event leads from there. An event that isn't
   listed changes nothing. */
const NEXT = {
  rest: { press: 'load' },
  load: { press: 'pause', ready: 'play', end: 'done', error: 'fail', leave: 'rest' },
  play: { press: 'pause', wait: 'load', end: 'done', error: 'fail', leave: 'rest' },
  pause: { press: 'load', leave: 'rest' },
  done: { press: 'load', leave: 'rest' },
  fail: { press: 'load', leave: 'rest' },
};
const next = (mode, event) => NEXT[mode]?.[event] ?? mode;
// it's night while the story is being read, paused too
const dark = mode => mode === 'load' || mode === 'play' || mode === 'pause' || mode === 'done';

const time = t => `${Math.floor(clamp(t, 0, LENGTH) / 60)}:${String(Math.floor(clamp(t, 0, LENGTH)) % 60).padStart(2, '0')}`;
// the part a time is in, from 0
const part = t => Math.max(0, PARTS.findLastIndex(p => t >= p - 0.02));
// where Previous (-1) and Next (1) go: back to the start of this part first, as a player does
function skip(t, by) {
  const k = part(t);
  if (by > 0) return PARTS[k + 1] ?? LENGTH;
  return t - PARTS[k] > 2 ? PARTS[k] : PARTS[Math.max(0, k - 1)];
}

/* What the clock on the film's bar says, and whether it's past midnight */
const HOURS = [[0, '21:40'], [9.78, '21:41'], [51.74, '21:42'], [68.76, '22:57'], [73.5, '22:58'], [80.93, '02:14'], [97.9, '02:15']];
const clock = t => { const hm = HOURS.findLast(([at]) => t >= at)?.[1] ?? HOURS[0][1]; return { hm, late: hm < '12' }; };

/* ---------- the words on the hem ----------
   [from, to, words, how]: how is 'small' or 'big' (as loud as he says it), 'sound' (a noise, not a word) or 'notes'
   (the lullaby: as many notes as the number) */
const CAPTIONS = [
  [0.74, 2.7, '“Everybody comfy?”'], [3, 4, '“Good.”'],
  [4.1, 5.2, '“Once upon a time,'], [5.2, 6.95, 'at the very top of a screen,'], [6.95, 8.5, 'there was a menu bar.”'],
  [8.6, 10.1, '“It told the time.”'], [10.35, 11.8, '“The end.”'],
  [13.75, 15.4, '“…Fine.”'], [15.55, 17.3, '“The long version.”'],
  [17.45, 19.3, '“This one did as it was told.”'], [19.4, 21.1, '“Budge up, menus.”'], [21.35, 22.5, '“Clock on the left?”'],
  [22.65, 24.7, '“You picked it up…'], [24.85, 27.2, '…and put it on the left.”'], [27.45, 28.6, '“No spells.”'], [28.7, 30.1, '“No scripts.”'],
  [30.33, 33.1, '“It had nine pairs of pyjamas.”'],
  [33.21, 33.56, 1, 'notes'], [33.56, 33.91, 2, 'notes'], [33.91, 34.96, 3, 'notes'], [34.96, 35.31, 4, 'notes'], [35.31, 35.46, 5, 'notes'],
  [35.46, 38.2, '“It looked splendid in every one.”'], [38.8, 40.4, '“And it knew.”'],
  [40.6, 42.3, '“Every voice in the land'], [42.3, 44.4, 'had its own volume.”'], [44.7, 45.85, '“Even mine.”'],
  [45.9, 46.9, '“Even mine.”', 'small'], [46.95, 48.2, '“EVEN MINE!”', 'big'], [48.6, 49.75, 'ahem', 'sound'], [50.45, 51.6, '“Thank you.”'],
  [51.65, 53.4, '“It kept a shelf up its sleeve,'], [53.4, 54.5, 'for when your hands were full.”'], [54.6, 55.5, '“A letter.”'], [55.6, 57, '“The moon.”'],
  [59.35, 60.15, '“Lost something?”'], [60.2, 62.1, '“You asked for it by name.”'], [62.35, 63.8, '“…Lamb?”'], [64.2, 65.6, '“Ah!”'], [65.9, 67.2, '“There you are.”'],
  [68.7, 70.3, '“Whatever it didn’t have,'], [70.3, 71.9, 'you wished for.”*'], [72, 73.8, '“In plain words.”'],
  [74.45, 76.25, '“One…'], [76.25, 78.5, '“One… two…'], [78.5, 80.8, '“One… two… three…”'],
  [83.18, 84.1, 'knock, knock', 'sound'], [84.15, 85.85, '“Hm? Oh.”'], [85.9, 87.5, '“Yes. Go on.”'], [87.75, 89.1, '“Little helpers.”'],
  [89.15, 90.35, '“They work all night,'], [90.35, 91.85, 'and only knock'], [91.85, 93.5, 'when they need a yes.”'],
  [93.85, 95.4, '“Six percent left.”'], [95.85, 97.7, '“I know the feeling.”'],
  [98.95, 99.95, '“And they all lived…'], [99.95, 102, 'stably…'], [102.9, 104.4, 'ever after.”'],
  [105.05, 106.3, '“StableBar.”'], [106.4, 107.95, '“Free for your Mac,'], [108, 109.3, 'it says here.”'], [110.45, 111.6, '“No.”'], [112.35, 113.8, '“Bed.”'],
];
/* “again!”: he's asleep by then, and the lamb reads it, as he does but in its own words, a “baa” a syllable (again.m4a).
   Only what he answers the lamb he still says himself, in his sleep. */
const ASLEEP = [[12.6, 17.42], [58.9, 67.24], [110.3, 114]], PUNS = { ahem: 'baahem', 'stably…': 'stabaaly…', '“StableBar.”': '“StableBaa.”' };
const speaker = (t, reader) => (ASLEEP.some(([from, to]) => t >= from && t < to) ? 'keeper' : reader);
const syllables = word => Math.max(1, (word.toLowerCase().replace(/ever(?=y)/, 'evr').replace(/ed?$/, '').match(/[aeiouy]+/g) || []).length);
const baa = words => PUNS[words] || words.replace(/[a-z’]+/gi, word => { const said = Array(syllables(word)).fill('baa').join('-'); return word === word.toUpperCase() && word.length > 1 ? said.toUpperCase() : /^[A-Z]/.test(word) ? `B${said.slice(1)}` : said; });
function caption(t, reader = 'keeper') {
  const [from, , words, how = ''] = CAPTIONS.find(([from, to]) => t >= from && t < to) || [];
  return words ? { words: speaker(from, reader) === 'lamb' && how !== 'notes' && words !== 'knock, knock' ? baa(words) : words, how } : null;
}

/* What the flock says, beside who says it: [from, to, who, words]. While the lamb reads, another one asks. */
const SAID = [
  [11.1, 13.2, 'b0', '?'], [11.35, 13.2, 'f0', '?'], [11.2, 13.2, 'f3', '?'],
  [11.87, 13.4, 'lamb', 'Baa?'], [67.27, 69, 'lamb', 'Baa.'], [109.6, 111, 'lamb', 'Baa?'],
];
const said = (t, reader = 'keeper') => SAID.filter(([from, to]) => t >= from && t < to).map(([from, , who, words]) => ({ who: who === reader && words === 'Baa?' ? 'f3' : who, words, age: t - from }));

/* ---------- the light and his mouth ----------
   Both measured from the film. The colour its picture throws on the flock, five times a second (three hex digits, and
   how many times in a row), and how wide the keeper's mouth is open, twelve times a second (0 to 9). */
const LIGHT = ('65b 86b2 87c 97c20 97b aac bbc bbd8 eef17 ccd3 a8c6 b9c2 a8c15 c9c d9d8 97e20 87e16 d9f5 97e15 87e60 a8f5 a8e a9e45 ' +
  'b9e a8f4 97f 98f8 98e a8e3 98e6 77e4 99d2 98e3 97f2 77e9 b8d14 c9d8 d9f c9f ddf22 88c21 aac bbc5 87e25 d9d4 c9d17 d9d7 ' +
  'a8f3 a8e12 77e17 d9d12 a8f2 98e9 c9d6 c8d c9d4 97e21 c8c3 c8d3 b8d b8c 97c 86c 87c4 76c2 88c 98c6 99c16 a9c10 99c7 ' +
  '98c14').split(' ').flatMap(run => Array(Number(run.slice(3)) || 1).fill([...run.slice(0, 3)].map(d => parseInt(d, 16) * 17)));
const MOUTH = '000000000009857368953000000000000000009460000000019756791410003551064303250336393000004469999530444000000145942881000000' +
  '000000983200000000000000000000000013310000000037699994000000000011000985511003225000000000643354007547950984200004375522' +
  '000399942000000000282997700000043220000402999900010000000006877665531014221998976000000000048894187310000006992449000000' +
  '000044146348999735853457660819795622000000000000000000000000000000545118950445569510230089189530000000000001994540057543' +
  '000000089225650951220547298510006453099622220974242000000099889451000039699744100007957966320000000000740980000009950000' +
  '200000096641320000000240043299414233431002957995354000000079623000000037794000000000000000000000000000000000000000951823' +
  '000029884305608997401000000000798760000000000000000019968996100000000110000749855400000000000000000000000478528442944562' +
  '000000001125995124000000016943289966420410000000000000134186420100100000000896200000001007996560000000099600000009998642' +
  '000000000000000000000000000000000000000000000000000095000000009642000000009821400112974000000046563829795000003106201035' +
  '896520000000015099999930302073302011022000000039534256955008942330000003996312076354110000000000000000000000065599999920' +
  '100000000020840201000000000040000210015766500100000000000000007998332220000000079339866786000000790002682630000000000000' +
  '0000000399732100000000000000000098402000000000000000000000000000000000000';
// the same for waiting.m4a, which is heard while he's kept waiting (see ASIDES)
const MUTTER = '000899975553454500000000009114421320023000000000000000000000000000003810255000000000090000054396895400000000999910000000' +
  '000000000000000079745256902545733650000000000000000000000000000000000000000000000059300000005955100000000971340021597300' +
  '000000000';
const light = t => LIGHT[clamp(Math.floor(t * 5), 0, LIGHT.length - 1)];
const wide = track => t => Number(track[Math.floor(t * 12)] || 0) / 9, mouth = wide(MOUTH), mutter = wide(MUTTER);

/* ---------- the outfits ----------
   The nine notes of the lullaby, one a pair of pyjamas: the page tries on its six other themes, and is back in its own
   (`own`) on the first, the fifth and the last. Null while it isn't trying anything on. */
const NOTES = [33.21, 33.56, 33.91, 34.96, 35.31, 36.01, 37.41, 37.76, 38.11];
const WARDROBE = ['nord', 'leman', 'gruvbox', 'catppuccin', 'notch', 'phosphor', 'built-in'];
const note = t => (t < NOTES[0] || t >= NOTES[8] + 0.5 ? -1 : NOTES.findLastIndex(n => t >= n));
function outfit(t, own) {
  const k = note(t);
  if (k < 0 || k % 4 === 0) return null;
  return WARDROBE.filter(id => id !== own)[k - 1 - Math.floor(k / 4)];
}

/* ---------- the flock ----------
   Six in the back row (b0 to b5) and five in the front one (f0 to f4), from the left, seen from behind. How each sits:
     turn  looks to the left (-1) or the right (1)      ears  up (1 is all the way)
     tilt  the head, lean the whole of it, in turns      up    on its feet
     dx    how far it has moved over                     nap   asleep, its head down on its `side`
     hoof  in the air, this side, `reach` high           blow  blown at
     wide  its eye wide open, gaze where it looks        nod   its head dips */
const BACK = 6, FRONT = 5;
const IDS = [...Array.from({ length: BACK }, (_, i) => `b${i}`), ...Array.from({ length: FRONT }, (_, i) => `f${i}`)];
// when nothing happens, a few lean towards a neighbour
const CALM = { b1: { tilt: 0.22 }, b2: { tilt: -0.18 }, b4: { tilt: 0.12 }, b5: { tilt: -0.25 }, f0: { tilt: -0.1 }, f1: { tilt: 0.3 }, f2: { tilt: -0.3 }, f4: { tilt: 0.16 } };
const EVER = 1e9;
// [from, to, who, how]: who is a list of them, b* or f* for a row, or * for all; a later one goes over an earlier one
const ACTS = [
  // “Everybody comfy?” One isn't yet
  [0, 2.75, 'f3', { up: 1, turn: 1, dx: 12 }], [0.3, 2.6, 'f2', { turn: 1 }], [0.5, 2.7, 'f4', { turn: -1 }],
  // “The end.” They look at each other, and one gets up to leave
  [10.95, 12, 'b0 b2 f0 f3', { turn: 1, wide: 1 }], [11.1, 12, 'b1 b3 f1', { turn: -1, wide: 1 }], [11.25, 13.1, 'f4', { up: 1, turn: 1, dx: 26 }],
  // “Baa?” All eyes on the lamb. He sighs, and the one on its feet comes back
  [12, 14.2, 'b* f0 f1 f2 f3', { turn: 1, ears: 0.2, wide: 0 }], [13.1, 21.2, 'f4', { up: 1, turn: -1, dx: 20 }],
  // “Budge up”: the front row makes room, and it sits down again
  [19.5, 30.4, 'f0', { dx: -8 }], [19.5, 30.4, 'f1', { dx: -20 }], [19.5, 30.4, 'f2', { dx: -34 }], [19.5, 30.4, 'f3', { dx: -50 }], [19.9, 30.4, 'f4', { dx: -24 }],
  [19.5, 21.4, 'f0', { lean: -0.05, tilt: -0.2 }], [19.5, 21.4, 'f1', { lean: -0.08, tilt: -0.25 }], [19.5, 21.4, 'f2', { lean: -0.1, tilt: -0.3, ears: 0.2 }], [19.5, 21.4, 'f3', { lean: -0.12, turn: 1, wide: 1 }],
  // turned down to 10%, they strain to hear him; at 300% it blows them over (see pose)
  [45.75, 46.95, '*', { ears: 0.95, tilt: 0 }], [48.25, 49.6, '*', { ears: 0.35 }], [50.6, 51.05, '*', { nod: 1 }],
  // someone sees the lamb go
  [56.35, 62.5, 'f4', { turn: 1, wide: 1, ears: 0.4 }], [57.1, 59.6, 'b5', { turn: 1, wide: 1, ears: 0.4 }],
  // “…Lamb?” Every head turns to the empty box
  [62.6, 66.3, '*', { turn: 1, wide: 1, ears: 0.4 }], [66.3, 68.5, '*', { turn: 1, ears: 0.2 }],
  // each raises a hoof when it's counted; one is asleep before he gets to it
  [75.4, 83.2, 'b0', { nap: 1, side: 1 }], [74.62, 81, 'b1', { hoof: 1, reach: 37, tilt: 0 }], [76.29, 81.1, 'b2', { hoof: 1, reach: 37, tilt: 0 }], [78.58, 81.2, 'b3', { hoof: 1, reach: 37, tilt: 0 }],
  // a knock at the door: not at the film's, at the cottage's
  [83.3, 85.9, '*', { turn: 1, wide: 1, ears: 0.4 }],
  // the front row leans over to hear about the helpers, and it's getting late
  [87.95, 89.8, 'f*', { turn: 1, lean: 0.05, dx: 9, ears: 0.3 }], [87.95, EVER, 'b2', { nap: 1, side: 1 }], [87.95, 99.1, 'b0', { tilt: 0.25 }], [87.95, 99.1, 'b3', { tilt: 0.3 }],
  [93.9, 99.1, 'f0', { tilt: 0.2 }], [93.9, 99.1, 'f3', { tilt: 0.3 }], [93.9, 99.1, 'f4', { tilt: -0.3 }],
  [94.4, 98, 'b1', { nap: 1, side: 1 }], [95.2, 98.1, 'f2', { nap: 1, side: 1 }], [96, EVER, 'b5', { nap: 1, side: -1 }],
  // “And they all lived…” leaning on each other
  [99.1, EVER, 'b0', { tilt: 0.55, dx: 30, lean: 0.05 }], [99.3, EVER, 'b1', { tilt: -0.55, dx: -32, lean: -0.05 }], [99.6, EVER, 'b3', { tilt: 0.55, dx: 31, lean: 0.05 }], [99.8, EVER, 'b4', { tilt: -0.5, dx: -31, lean: -0.05 }],
  [100.1, EVER, 'f1', { tilt: 0.55, dx: 32, lean: 0.05 }], [100.3, EVER, 'f2', { tilt: -0.55, dx: -34, lean: -0.05 }], [99.4, EVER, 'f0', { tilt: 0.3 }], [99.4, EVER, 'f4', { tilt: -0.2 }], [100.9, EVER, 'f3', { nap: 1, side: 1 }],
  // “Baa?” Not again, and then to bed, one after another
  [109.75, 110.7, 'b0 b3 f0 f4', { turn: 1, ears: 0.4 }],
  ...[['f0', 1], ['b4', -1], ['b0', 1], ['f2', -1], ['b3', 1], ['f1', 1], ['b1', -1], ['f4', -1]].map(([id, side], k) => [112.9 + k * 0.2, EVER, id, { nap: 1, side, turn: 0, ears: 0 }]),
];
// the lamb with a book: they can't believe it, and then they look at whoever talks in his sleep
const AGAIN = [
  [0, 2.9, '*', { turn: 1, wide: 1, ears: 0.6, tilt: 0, up: 0, dx: 0 }], [4.1, 6.9, 'b1 b4 f2', { turn: 1, ears: 0.3 }], [13.6, 17.3, 'b* f0 f1 f2 f3', { turn: 1, wide: 1, ears: 0.5 }],
  [48.6, 49.7, '*', { turn: 1, wide: 1, ears: 0.4 }], [105.1, 106.6, '*', { hoof: 1, reach: 33, ears: 0.5, nap: 0 }], [110.4, 112.6, 'b0 b3 b4 f0 f1 f4', { turn: 1, wide: 1, ears: 0.4 }],
];
const whose = id => ([, , who]) => who.split(' ').some(w => w === '*' || w === id || w === `${id[0]}*`);
const own = acts => Object.fromEntries(IDS.map(id => [id, acts.filter(whose(id))]));
const OWN = { keeper: own(ACTS), lamb: own([...ACTS, ...AGAIN]) };

/* Across the picture (0 to 1), where the clock is while he picks it up and puts it on the left: heads follow it */
const CARRY = [[22.6, 0.9], [22.9, 0.9], [23.8, 0.75], [24.5, 0.94], [25.2, 0.58], [26.6, 0.52], [28.7, 0.52], [28.8, 0.15], [29.2, 0.9], [30, 0.9]];
function carried(t) {
  const k = CARRY.findIndex(([at]) => t < at);
  if (k <= 0) return null;
  const [[a, x], [b, y]] = [CARRY[k - 1], CARRY[k]];
  return x + (y - x) * smooth(a, b, t);
}
// where each is across the picture, to tell which side of it the clock is
const ACROSS = { b0: 0.06, b1: 0.21, b2: 0.37, b3: 0.53, b4: 0.68, b5: 0.84, f0: 0, f1: 0.17, f2: 0.35, f3: 0.54, f4: 0.73, lamb: 1.1 };
function follow(id, t) {
  const x = carried(t), d = x === null ? 0 : x - ACROSS[id];
  return x === null ? null : { turn: Math.abs(d) < 0.08 ? 0 : Math.sign(d), wide: 1, gaze: 'up', ears: 0.2, tilt: 0 };
}
const LOUD = [46.95, 48.25];
const loud = t => t >= LOUD[0] && t < LOUD[1];

function pose(id, t, reader = 'keeper') {
  const how = { ...CALM[id] };
  for (const [from, to, , act] of OWN[reader][id]) if (t >= from && t < to) Object.assign(how, act);
  Object.assign(how, follow(id, t));
  // the lullaby: ears up, and they sway to it
  const n = note(t);
  if (n >= 0) Object.assign(how, { ears: 0.3, tilt: n % 2 ? 0.2 : -0.2 });
  if (loud(t)) { const k = Number(id[1]) - 2.2; Object.assign(how, { blow: 1, lean: k * 0.062, dx: k * 5 }); }
  return how;
}
/* A phone has room for three: they do as f1, f2 and f4 do, but the one that isn't comfy yet is among them, and so are
   the three that are counted (their hooves stay under the words) */
function phonePose(i, t, reader) {
  const how = pose((t < 3 ? ['f2', 'f3', 'f4'] : t > 74 && t < 82 ? ['b1', 'b2', 'b3'] : ['f1', 'f2', 'f4'])[i], t, reader);
  return how.reach ? { ...how, reach: 33 } : how;
}

/* The lamb, on its box. It slips into the film while he looks at the moon, and is back when he has asked for it by
   name: `trip` is where it is on the way, { leg, k }, over LEGS (it's `gone` in between). */
const LEGS = [
  { from: 56.25, to: 56.75, hop: 'down' }, { from: 57.25, to: 57.95, hop: 'in' },
  { from: 65.4, to: 66, hop: 'out' }, { from: 66.1, to: 66.55, hop: 'up' },
];
const trip = t => {
  if (t < LEGS[0].from || t >= LEGS[3].to) return null;
  const leg = LEGS.findLast(l => t >= l.from);
  return { hop: leg.hop, k: clamp((t - leg.from) / (leg.to - leg.from)), gone: t >= LEGS[1].to && t < LEGS[2].from };
};
const LAMB = [
  [0, 4, { ears: 0.3 }], [11.85, 12.35, { up: 0.5, ears: 0.6 }], [12.35, 17.5, { ears: 0.4 }], [45.75, 46.95, { ears: 0.95 }], [46.95, 48.25, { blow: 1, lean: 0.24 }],
  [66.55, 68.6, { turn: -1, ears: 0.5, up: 1 }], [83.3, 85.9, { turn: 1, wide: 1 }], [87.95, 90, { turn: 1, ears: 0.3 }], [93.9, 98, { tilt: 0.3 }],
  [109.55, 110.65, { up: 0.6, ears: 0.6 }], [110.65, 114.4, { ears: -0.3, tilt: 0.25 }], [114.4, EVER, { hoof: -1, reach: 33, ears: 0.6 }],
];
const lamb = t => Object.assign({}, ...LAMB.filter(([from, to]) => t >= from && t < to).map(l => l[2]), follow('lamb', t));

/* The keeper: looks `up` from his book, sighs (`slump`), holds the book `low` to look for the lamb, and naps. The lamb does
   as he does when it reads. */
const KEEPER = [
  [0, 3.8, { up: 1 }], [10.4, 12.7, { up: 1 }], [12.85, 14, { slump: 1 }], [46.95, 48.25, { up: 1 }], [62.3, 67.2, { low: 1 }],
  [79.9, 84.1, { nap: 1 }], [84.1, 87.6, { up: 1 }], [95.9, 97.7, { slump: 0.6 }], [110.4, 113.2, { up: 1 }], [114.2, EVER, { nap: 1 }],
];
const keeper = t => Object.assign({}, ...KEEPER.filter(([from, to]) => t >= from && t < to).map(k => k[2]));

/* Kept waiting: paused, he asks if he shall go on. Every so often there's an aside, in a few steps: how he sits, what's on
   the hem instead of his question, if anything, and from the second on, how many seconds `after` the one before. `flock`
   is how those sit who are awake, instead of looking round at you, and `asks` what the lamb says. `aloud` is what's heard:
   where it is in waiting.m4a, and how long it lasts. */
const LISTEN = { turn: 1, wide: 0, ears: 0.35 }, GRAZE = { turn: 0, ears: 0.45, nod: 3 };
const ASIDES = [
  // he explains it to the flock
  [
    { how: { up: 1, low: 1 }, flock: LISTEN, words: '“No worries, sheep.”', aloud: [0.25, 1.4] },
    { after: 2.5, how: { up: 1, low: 1 }, flock: LISTEN, words: '“It’s just an entr’acte.”', aloud: [2, 1.6] },
    { after: 3.4, how: { up: 1 } },
  ],
  // the lamb has a question
  [
    { how: { up: 1 }, words: '', asks: 'Baa?', aloud: [4.1, 0.95] },
    { after: 1.9, how: { up: 1, low: 1 }, flock: LISTEN, words: '“Refreshments?”', aloud: [5.65, 0.85] },
    { after: 2.3, how: { up: 1, low: 1 }, flock: LISTEN, words: '“You’re sitting on them.”', aloud: [6.8, 1.7] },
    { after: 2.5, how: {}, flock: GRAZE, words: 'munch, munch', sound: true },
    { after: 6, how: { up: 1 } },
  ],
  // he turns to whoever stopped him
  [
    { how: { face: 1, low: 1 }, words: '“No hurry.”', aloud: [8.95, 0.7] },
    { after: 2.9, how: { face: 1, low: 1 }, words: '“I need that sheet by bedtime.”', aloud: [11.15, 2] },
    { after: 3.8, how: { up: 1 } },
  ],
  // he nods off, and wakes as if they had answered
  [
    { how: { nap: 1 }, words: '' },
    { after: 3.5, how: { nap: 1 }, words: 'snore', sound: true, aloud: [13.76, 2.34] },
    { after: 5, how: { up: 1 }, words: '“Hm? Oh.”', aloud: [16.7, 1.65] },
    { after: 2.6, how: { face: 1, low: 1 }, words: '“Yes. Go on.”', aloud: [18.6, 1.5] },
    { after: 3, how: { up: 1 } },
  ],
];
/* The steps from the pause on: the asides in any order, with a long quiet before each, in which he goes back to his book,
   and then he's asleep. The first step of an aside says which one `begins`. Those in `heard`, in the order they were, come
   last; once that's all of them, only the last one does, so he never says the same thing twice in a row. */
const FIRST = 8, QUIET = [8, 13];
const waiting = (heard = [], random = Math.random) => {
  const late = heard.length < ASIDES.length ? heard : heard.slice(-1);
  const order = ASIDES.map((_, n) => [n, (late.includes(n) ? 1 : 0) + random()]).sort((a, b) => a[1] - b[1]).map(([n]) => n);
  return [
    ...order.flatMap((n, i) => {
      const [first, ...rest] = ASIDES[n];
      return [{ ...first, begins: n, after: i ? QUIET[0] + (QUIET[1] - QUIET[0]) * random() : FIRST }, ...rest, { after: 4.5, how: {} }];
    }),
    { after: 25, how: { nap: 1 }, words: '' },
  ];
};

/* The lamb, kept waiting: it only has the one question */
const ASKS = [{ after: 3, how: { up: 1 }, words: '', asks: 'Baa?', aloud: [4.1, 0.95] }, { after: 2.2, how: { up: 1 } }, { after: 40, how: { nap: 1 }, words: '' }];

/* How hard the sheet blows (0 to about 1): at 300%, and a ripple where the lamb goes in and comes out */
const gust = t => 1.15 * smooth(LOUD[0], LOUD[0] + 0.14, t) * (1 - smooth(LOUD[1] - 0.1, LOUD[1] + 1.3, t))
  + [57.9, 65.4].reduce((sum, at) => sum + 0.3 * smooth(at, at + 0.1, t) * (1 - smooth(at + 0.1, at + 1.1, t)), 0);
// the two knocks at the cottage's door
const KNOCKS = [83.2, 83.55];

/* ---------- where everything stands ----------
   The sheet, the ground in front of it and everyone's place on it, in a window W by H with the bar `top` high. `lamp`
   is the lighthouse's, { x, y, r }: the sheet hangs to its left, or under it when the drawing stands upright
   (`portrait`: see layout in scene.js). In the `sky`, once the sheet is down, are the film's last words, each [size,
   baseline], and the button under them. `fit` is the height that's always in view: a phone's toolbars hide the rest.
   Lengths go in `k`, the storyboard's pixel. */
function layout({ W, H, top, lamp, portrait, fit = H }) {
  if (portrait) {
    const under = lamp.y + lamp.r * 1.3, k = Math.min(W / 390, (fit - under) / 538), w = 354 * k, h = w * 9 / 16;
    const x = (W - w) / 2, y = Math.min(top + H * 0.235, fit - 515 * k), floor = y + h + 70 * k, at = f => W / 2 + (f - 0.5) * 390 * k;
    return {
      portrait, k, x, y, w, h, m: 10 * k, hem: 46 * k, floor, pegs: 5, text: Math.max(17 * k, 13),
      seats: [0.2, 0.5, 0.8].map((f, i) => ({ id: `p${i}`, x: at(f), y: floor + (i % 2 ? 84 : 92) * k, u: 2.3 * k, over: 0.7 })),
      box: { x: at(0.27), y: floor + 232 * k, k: 1.35 * k }, keeper: { x: at(0.77), y: floor + 226 * k, u: 2.55 * k },
      tufts: [[0.06, 40], [0.36, 60], [0.93, 70], [0.52, 128], [0.06, 150], [0.5, 212], [0.95, 160]].map(([f, d]) => [at(f), floor + d * k]),
      sky: { x: x + 4 * k, big: [40 * k, y + 68 * k], small: [19 * k, y + 98 * k], get: y + 142 * k },
    };
  }
  const k = Math.min(W / 1440, (fit - top) / 860), w = 881.3 * k, h = w * 9 / 16, spare = fit - top - 860 * k;
  const x = Math.max(28 * k, lamp.x - 154 * k - w), y = top + 52 * k + spare * 0.3, floor = y + h + 92 * k;
  const row = (id, n, from, step, depth, dip, u) => Array.from({ length: n }, (_, i) => ({ id: `${id}${i}`, x: x + w * (from + i * step), y: floor + depth + (i % 2 ? dip[1] : dip[0]) * k, u: u * k, over: 1 }));
  return {
    portrait, k, x, y, w, h, m: 14 * k, hem: 60 * k, floor, pegs: 8, text: Math.max(25 * k, 13),
    seats: [...row('b', BACK, 0.0589, 0.1565, 74 * k + spare * 0.15, [0, 5], 2.2), ...row('f', FRONT, -0.0179, 0.1858, 177 * k + spare * 0.35, [7, 0], 2.75)],
    box: { x: x + w * 0.9739, y: floor + 171 * k + spare * 0.3, k: 1.62 * k }, keeper: { x: x + w * 1.0948, y: floor + 82 * k + spare * 0.15, u: 3.25 * k },
    tufts: [[-0.075, 58], [0.29, 52], [0.71, 56], [1.04, 34], [0.078, 128], [0.45, 124], [0.815, 131], [-0.1, 168], [1.19, 104], [0.05, 208], [0.34, 214], [0.62, 210], [1.09, 196], [1.3, 176]].map(([f, d]) => [x + w * f, floor + d * k + spare * d / 500]),
    sky: { x: x + w * 0.115, big: [98 * k, y + 178 * k], small: [38 * k, y + 236 * k], get: y + 311 * k },
  };
}

/* Under the blanket, `since` seconds after it came down: they lie down (`hid` is how far they still sit up), and one after
   another those in the row in `front` put their heads out from under its hem, look round, and go back to sleep there. The
   others stay under it. */
function tuck(i, front, since) {
  const out = since - 0.7 - i * 7 % 5 * 0.24;
  if (since < 0.15) return { hid: 1 };
  if (!front || out < 0) return {};
  return out < 2 ? { out: 1, nap: 0, tilt: 0, wide: 1, ears: 0.5, turn: out < 1 ? -1 : 1 } : { out: 1 };
}

window.StableStory = {
  LENGTH, PARTS, CAPTIONS, NOTES, WARDROBE, IDS, KNOCKS, ASIDES, ASKS, waiting, next, dark, time, part, skip, clock, speaker, caption, said, light, mouth, mutter, outfit,
  pose, phonePose, tuck, trip, lamb, keeper, gust, carried, layout,
};
})();
