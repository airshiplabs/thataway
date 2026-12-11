import * as THREE from './vendor/three.module.js';

const VERTEX = `
  varying vec2 vUv;
  void main() {
    vUv = uv;
    gl_Position = vec4(position.xy, 0.0, 1.0);
  }
`;

const FRAGMENT = `
  precision highp float;
  varying vec2 vUv;
  uniform vec2 uRes;
  uniform float uTime;
  uniform float uMorph;
  uniform vec3 uBase;
  uniform vec3 uHigh;
  uniform vec3 uLow;

  const float PI = 3.14159265;

  mat2 rot(float a) { float c = cos(a), s = sin(a); return mat2(c, -s, s, c); }

  float smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
  }

  float capsule(vec3 p, vec3 a, vec3 b, float r) {
    vec3 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h) - r;
  }

  float roundBox2(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
  }

  float frame(vec3 p, vec2 centre, vec2 extent, float corner, float tube) {
    return length(vec2(roundBox2(p.xy - centre, extent, corner), p.z)) - tube;
  }

  float pointed(vec3 p) {
    float outline = frame(p, vec2(-0.12, 0.28), vec2(0.86, 0.46), 0.20, 0.085);
    vec3 tip = vec3(0.16, 0.16, 0.0);
    vec3 heel = vec3(0.16, -0.62, 0.0);
    vec3 notch = vec3(0.36, -0.44, 0.0);
    vec3 tail = vec3(0.52, -0.80, 0.0);
    vec3 wing = vec3(0.74, -0.40, 0.0);
    float arrow = capsule(p, tip, heel, 0.058);
    arrow = smin(arrow, capsule(p, heel, notch, 0.058), 0.04);
    arrow = smin(arrow, capsule(p, notch, tail, 0.066), 0.04);
    arrow = smin(arrow, capsule(p, notch, wing, 0.058), 0.04);
    arrow = smin(arrow, capsule(p, wing, tip, 0.058), 0.04);
    return smin(outline, arrow, 0.05);
  }

  float beside(vec3 p) {
    float thing = length(p - vec3(-0.92, -0.56, 0.0)) - 0.21;
    float panel = frame(p, vec2(0.20, 0.14), vec2(0.80, 0.56), 0.22, 0.085);
    float link = capsule(p, vec3(-0.80, -0.48, 0.0), vec3(-0.52, -0.34, 0.0), 0.06);
    float blink = 0.062 + 0.018 * sin(uTime * 2.6);
    float caret = capsule(p, vec3(-0.28, -0.10, 0.0), vec3(-0.28, 0.36, 0.0), blink);
    float d = smin(panel, link, 0.10);
    d = smin(d, thing, 0.10);
    return min(d, caret);
  }

  float forked(vec3 p) {
    vec3 source = vec3(-0.86, 0.0, 0.0);
    vec3 joint = vec3(-0.18, 0.0, 0.0);
    vec3 upper = vec3(0.70, 0.50, 0.0);
    vec3 lower = vec3(0.70, -0.50, 0.0);
    float d = length(p - source) - 0.25;
    d = smin(d, capsule(p, source, joint, 0.085), 0.08);
    d = smin(d, capsule(p, joint, upper, 0.07), 0.12);
    d = smin(d, capsule(p, joint, lower, 0.07), 0.12);
    vec3 q = p - upper;
    float ring = length(vec2(length(q.xy) - 0.19, q.z)) - 0.075;
    vec3 b = abs(p - lower) - vec3(0.15);
    float block = length(max(b, 0.0)) + min(max(b.x, max(b.y, b.z)), 0.0) - 0.07;
    d = smin(d, ring, 0.06);
    d = smin(d, block, 0.06);
    return d;
  }

  float blend(float from, float to, float f) {
    float e = f * f * (3.0 - 2.0 * f);
    return mix(from, to, e) - 0.07 * sin(PI * e);
  }

  float map(vec3 p) {
    float breath = 1.0 + 0.035 * sin(uTime * 0.9);
    p /= breath;
    p.xz *= rot(0.34 * sin(uTime * 0.35));
    p.yz *= rot(0.12 * sin(uTime * 0.27 + 1.0));
    p += 0.011 * sin(p.yzx * 5.0 + uTime * vec3(1.1, 0.9, 1.3));
    float m = clamp(uMorph, 0.0, 2.0);
    float d;
    if (m <= 0.001) d = pointed(p);
    else if (m < 0.999) d = blend(pointed(p), beside(p), m);
    else if (m <= 1.001) d = beside(p);
    else if (m < 1.999) d = blend(beside(p), forked(p), m - 1.0);
    else d = forked(p);
    return d * breath * 0.8;
  }

  vec3 normalAt(vec3 p) {
    const vec2 e = vec2(0.0015, -0.0015);
    return normalize(
      e.xyy * map(p + e.xyy) + e.yyx * map(p + e.yyx) +
      e.yxy * map(p + e.yxy) + e.xxx * map(p + e.xxx));
  }

  void main() {
    vec2 uv = (vUv * 2.0 - 1.0) * uRes / min(uRes.x, uRes.y);
    vec3 ro = vec3(0.0, 0.0, 4.0);
    vec3 rd = normalize(vec3(uv, -3.2));

    float t = 2.3;
    float nearest = 1e3;
    bool hit = false;
    for (int i = 0; i < 56; i++) {
      float d = map(ro + rd * t);
      nearest = min(nearest, d);
      if (d < 0.0015) { hit = true; break; }
      t += d;
      if (t > 6.0) break;
    }

    vec3 rim = mix(uBase, uHigh, 0.6);
    if (!hit) {
      gl_FragColor = vec4(rim, smoothstep(0.012, 0.0, nearest));
      return;
    }

    vec3 p = ro + rd * t;
    vec3 n = normalAt(p);
    vec3 v = -rd;
    vec3 key = normalize(vec3(0.45, 0.80, 0.60));
    float wrap = 0.5 + 0.5 * dot(n, key);
    float fresnel = pow(1.0 - max(dot(n, v), 0.0), 3.0);
    float spec = pow(max(dot(reflect(-key, n), v), 0.0), 42.0);
    float sky = 0.5 + 0.5 * n.y;

    vec3 col = mix(mix(uBase, uLow, 0.55), uBase, wrap);
    col = mix(col, uHigh, 0.10 * sky + 0.55 * fresnel);
    col += uHigh * spec * 0.55;
    gl_FragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
  }
`;

function luminance([r, g, b]) {
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

function readToken(element, name) {
  const hex = getComputedStyle(element).getPropertyValue(name).trim().replace('#', '');
  return [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
}

export function createShape(canvas, getMorph) {
  const renderer = new THREE.WebGLRenderer({ canvas, alpha: true, antialias: false, powerPreference: 'low-power' });
  const scene = new THREE.Scene();
  const camera = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
  const uniforms = {
    uRes: { value: new THREE.Vector2(1, 1) },
    uTime: { value: 0 },
    uMorph: { value: 0 },
    uBase: { value: new THREE.Vector3() },
    uHigh: { value: new THREE.Vector3() },
    uLow: { value: new THREE.Vector3() },
  };
  const material = new THREE.ShaderMaterial({
    uniforms,
    vertexShader: VERTEX,
    fragmentShader: FRAGMENT,
    transparent: true,
    depthTest: false,
  });
  scene.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), material));

  let raf = 0;
  let running = false;
  const started = performance.now();

  function readColours() {
    const ink = readToken(canvas, '--ink');
    const bg = readToken(canvas, '--bg');
    const [high, low] = luminance(ink) > luminance(bg) ? [ink, bg] : [bg, ink];
    uniforms.uBase.value.set(...readToken(canvas, '--accent'));
    uniforms.uHigh.value.set(...high);
    uniforms.uLow.value.set(...low);
  }

  function resize() {
    const width = canvas.clientWidth;
    const height = canvas.clientHeight;
    if (!width || !height) return;
    const small = Math.min(width, height) < 420;
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, small ? 1.5 : 2));
    renderer.setSize(width, height, false);
    uniforms.uRes.value.set(width, height);
  }

  function render() {
    uniforms.uTime.value = (performance.now() - started) / 1000;
    uniforms.uMorph.value = getMorph();
    renderer.render(scene, camera);
  }

  function loop() {
    render();
    raf = requestAnimationFrame(loop);
  }

  readColours();
  resize();
  render();

  return {
    start() {
      if (running) return;
      running = true;
      raf = requestAnimationFrame(loop);
    },
    stop() {
      running = false;
      cancelAnimationFrame(raf);
    },
    resize() {
      resize();
      render();
    },
    readColours() {
      readColours();
      render();
    },
    get running() { return running; },
  };
}
