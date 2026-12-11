export const HERO_SEED = 3;
export const LINES_DESKTOP = 2600;
export const LINES_PHONE = 800;
export const COLOUR_TOKENS = ['--accent', '--ink', '--muted'];

const PHONE = '(max-width: 640px)';
const REDUCED_MOTION = '(prefers-reduced-motion: reduce)';
const DARK = '(prefers-color-scheme: dark)';

const FIELD_FEATURES_PER_HEIGHT = 1.9;
const MAX_BEND_RADIANS = 1.25;
const FOCUS_REACH_PER_WIDTH = 0.42;
const FOCUS_PULL = 1.35;
const POINTER_RADIUS_PX = 190;
const POINTER_PUSH_PX = 1.6;
const TRAIL_FADE_PER_FRAME = 0.022;
const LINE_OPACITY_BY_GROUP = [0.3, 0.38, 0.8];
const LINE_SHARE_BY_GROUP = [0.68, 0.24, 0.08];
const FRAME_MS = 1000 / 60;
const MAX_FRAMES_PER_TICK = 3;
const STILL_FRAME_STEPS = 80;
const STILL_FRAME_STEP_SCALE = 3;
const STILL_FRAME_OPACITY = 0.5;
const STILL_FRAME_STEPS_PER_TICK = 4;
const RESIZE_MS = 200;

function seededUnits(seed) {
  let state = seed | 0;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function makeNoise(rand) {
  const order = Array.from({ length: 256 }, (_, i) => i);
  for (let i = 255; i > 0; i--) {
    const j = Math.floor(rand() * (i + 1));
    [order[i], order[j]] = [order[j], order[i]];
  }
  const p = new Uint8Array(512);
  for (let i = 0; i < 512; i++) p[i] = order[i & 255];
  const grad = (h, x, y) => {
    switch (h & 7) {
      case 0: return x + y;
      case 1: return x - y;
      case 2: return -x + y;
      case 3: return -x - y;
      case 4: return x;
      case 5: return -x;
      case 6: return y;
      default: return -y;
    }
  };
  const fade = (t) => t * t * t * (t * (t * 6 - 15) + 10);
  const lerp = (a, b, t) => a + t * (b - a);
  return (x, y) => {
    const xi = Math.floor(x) & 255;
    const yi = Math.floor(y) & 255;
    x -= Math.floor(x);
    y -= Math.floor(y);
    const u = fade(x);
    const v = fade(y);
    const a = p[xi] + yi;
    const b = p[xi + 1] + yi;
    return lerp(
      lerp(grad(p[a], x, y), grad(p[b], x - 1, y), u),
      lerp(grad(p[a + 1], x, y - 1), grad(p[b + 1], x - 1, y - 1), u),
      v,
    );
  };
}

function groupColours(highlight) {
  const rest = COLOUR_TOKENS.filter((name) => name !== highlight);
  const quiet = rest.includes('--muted') ? '--muted' : rest[1];
  const middle = rest.find((name) => name !== quiet);
  return [quiet, middle, highlight];
}

export function createFlow(canvas, options = {}) {
  const settings = {
    seed: HERO_SEED,
    speed: 1,
    count: null,
    highlight: '--accent',
    focus: () => ({ x: 0.72, y: 0.5 }),
    ...options,
  };
  const visible = canvas.getContext('2d');
  let ctx = visible;
  let width = 0;
  let height = 0;
  let dpr = 1;
  let rand;
  let noise;
  let focus = { x: 0, y: 0 };
  let groups = [[], [], []];
  let palette = [];
  let pointer = null;
  let raf = 0;
  let running = false;
  let wanted = false;
  let still = false;
  let lastTick = 0;
  let owed = 0;
  let generation = 0;
  let lastWidth = 0;

  function spawn(line) {
    line.x = rand() * (width + 16) - 8;
    line.y = rand() * height;
    line.px = line.x;
    line.py = line.y;
    line.life = 90 + Math.floor(rand() * 220);
  }

  function advance(line, stepScale) {
    const nx = (line.x / height) * FIELD_FEATURES_PER_HEIGHT;
    const ny = (line.y / height) * FIELD_FEATURES_PER_HEIGHT;
    const angle = noise(nx, ny) * MAX_BEND_RADIANS + noise(nx * 2.3 + 40, ny * 2.3 + 40) * MAX_BEND_RADIANS * 0.35;
    let dx = Math.cos(angle);
    let dy = Math.sin(angle);

    const fx = focus.x - line.x;
    const fy = focus.y - line.y;
    const fd = Math.sqrt(fx * fx + fy * fy) || 1;
    const reach = width * FOCUS_REACH_PER_WIDTH;
    if (fd < reach) {
      const near = 1 - fd / reach;
      dx += (fx / fd) * near * FOCUS_PULL;
      dy += (fy / fd) * near * FOCUS_PULL;
    }

    if (pointer) {
      const ox = line.x - pointer.x;
      const oy = line.y - pointer.y;
      const d2 = ox * ox + oy * oy;
      if (d2 < POINTER_RADIUS_PX * POINTER_RADIUS_PX) {
        const d = Math.sqrt(d2) || 1;
        const f = 1 - d / POINTER_RADIUS_PX;
        dx += (ox / d) * f * f * POINTER_PUSH_PX;
        dy += (oy / d) * f * f * POINTER_PUSH_PX;
      }
    }

    const step = line.step * stepScale * settings.speed;
    line.px = line.x;
    line.py = line.y;
    line.x += dx * step;
    line.y += dy * step;
    line.life -= stepScale;
    if (line.life <= 0 || fd < 10 || line.x > width + 12 || line.x < -12 || line.y < -12 || line.y > height + 12) {
      spawn(line);
    }
  }

  function drawStep(opacity, stepScale) {
    for (let g = 0; g < groups.length; g++) {
      const group = groups[g];
      ctx.beginPath();
      for (let i = 0; i < group.length; i++) {
        const line = group[i];
        advance(line, stepScale);
        ctx.moveTo(line.px, line.py);
        ctx.lineTo(line.x, line.y);
      }
      ctx.strokeStyle = palette[g];
      ctx.globalAlpha = LINE_OPACITY_BY_GROUP[g] * opacity;
      ctx.stroke();
    }
    ctx.globalAlpha = 1;
  }

  function frame() {
    ctx.globalCompositeOperation = 'destination-out';
    ctx.fillStyle = `rgba(0,0,0,${TRAIL_FADE_PER_FRAME})`;
    ctx.fillRect(0, 0, width, height);
    ctx.globalCompositeOperation = 'source-over';
    drawStep(1, 1);
  }

  function loop(now) {
    owed = Math.min(owed + (now - lastTick) / FRAME_MS, MAX_FRAMES_PER_TICK);
    lastTick = now;
    while (owed >= 1) {
      frame();
      owed -= 1;
    }
    raf = requestAnimationFrame(loop);
  }

  function prepare(target) {
    target.setTransform(dpr, 0, 0, dpr, 0, 0);
    target.lineWidth = 0.8;
  }

  function drawStillFrame() {
    const mine = generation;
    const sheet = document.createElement('canvas');
    sheet.width = canvas.width;
    sheet.height = canvas.height;
    ctx = sheet.getContext('2d');
    prepare(ctx);
    let done = 0;
    const tick = () => {
      if (mine !== generation) return;
      for (let i = 0; i < STILL_FRAME_STEPS_PER_TICK && done < STILL_FRAME_STEPS; i++, done++) {
        drawStep(STILL_FRAME_OPACITY, STILL_FRAME_STEP_SCALE);
      }
      if (done < STILL_FRAME_STEPS) {
        setTimeout(tick, 0);
        return;
      }
      visible.setTransform(1, 0, 0, 1, 0, 0);
      visible.clearRect(0, 0, canvas.width, canvas.height);
      visible.drawImage(sheet, 0, 0);
      canvas.dataset.drawn = 'still';
    };
    tick();
  }

  function init() {
    generation += 1;
    still = window.matchMedia(REDUCED_MOTION).matches;
    const count = settings.count ?? (window.matchMedia(PHONE).matches ? LINES_PHONE : LINES_DESKTOP);
    dpr = Math.min(window.devicePixelRatio || 1, 2);
    width = canvas.clientWidth;
    height = canvas.clientHeight;
    canvas.width = Math.round(width * dpr);
    canvas.height = Math.round(height * dpr);
    delete canvas.dataset.drawn;
    canvas.dataset.seed = String(settings.seed);
    ctx = visible;
    prepare(ctx);

    const style = getComputedStyle(canvas);
    palette = groupColours(settings.highlight).map((name) => style.getPropertyValue(name).trim());

    const at = settings.focus();
    focus = { x: at.x * width, y: at.y * height };

    rand = seededUnits(settings.seed);
    noise = makeNoise(rand);
    groups = [[], [], []];
    for (let i = 0; i < count; i++) {
      const pick = rand();
      const g = pick < LINE_SHARE_BY_GROUP[0] ? 0 : pick < LINE_SHARE_BY_GROUP[0] + LINE_SHARE_BY_GROUP[1] ? 1 : 2;
      const line = { step: 0.9 + rand() * 1.5 };
      spawn(line);
      groups[g].push(line);
    }
    if (still) drawStillFrame();
  }

  function onPointerMove(event) {
    if (event.pointerType !== 'mouse') return;
    const rect = canvas.getBoundingClientRect();
    const x = event.clientX - rect.left;
    const y = event.clientY - rect.top;
    pointer = x >= 0 && y >= 0 && x <= rect.width && y <= rect.height ? { x, y } : null;
  }

  function arm() {
    if (running || still) return;
    running = true;
    lastTick = performance.now();
    owed = 0;
    window.addEventListener('pointermove', onPointerMove, { passive: true });
    raf = requestAnimationFrame(loop);
  }

  function disarm() {
    if (!running) return;
    running = false;
    window.removeEventListener('pointermove', onPointerMove);
    pointer = null;
    cancelAnimationFrame(raf);
  }

  function rebuild() {
    disarm();
    init();
    lastWidth = canvas.clientWidth;
    if (wanted) arm();
  }

  init();
  lastWidth = canvas.clientWidth;

  for (const query of [PHONE, REDUCED_MOTION, DARK]) {
    window.matchMedia(query).addEventListener('change', rebuild);
  }
  if (typeof ResizeObserver === 'function') {
    let timer = 0;
    new ResizeObserver(() => {
      clearTimeout(timer);
      timer = setTimeout(() => {
        if (canvas.clientWidth === lastWidth) return;
        rebuild();
      }, RESIZE_MS);
    }).observe(canvas);
  }

  return {
    start() {
      wanted = true;
      arm();
    },
    stop() {
      wanted = false;
      disarm();
    },
    update(changes) {
      Object.assign(settings, changes);
      rebuild();
    },
    get running() { return running; },
    get lineCount() { return groups.reduce((n, group) => n + group.length, 0); },
  };
}
