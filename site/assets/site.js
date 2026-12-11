import { createFlow } from './hero-flow.js';

const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const darkScheme = window.matchMedia('(prefers-color-scheme: dark)');

function runWhileVisible(element, animation) {
  let onScreen = false;
  const sync = () => {
    if (onScreen && !document.hidden) animation.start();
    else animation.stop();
  };
  new IntersectionObserver(([entry]) => {
    onScreen = entry.isIntersecting;
    sync();
  }).observe(element);
  document.addEventListener('visibilitychange', sync);
}

function debounce(fn, ms) {
  let timer = 0;
  return () => {
    clearTimeout(timer);
    timer = setTimeout(fn, ms);
  };
}

function mountHero() {
  const canvas = document.querySelector('.hero__canvas');
  const picked = document.querySelector('.demo__pick');
  const focus = () => {
    const area = canvas.getBoundingClientRect();
    const target = picked.getBoundingClientRect();
    return {
      x: (target.left + target.width / 2 - area.left) / area.width,
      y: (target.top + target.height / 2 - area.top) / area.height,
    };
  };
  const flow = createFlow(canvas, { focus });
  runWhileVisible(canvas, flow);
  window.thatawayHero = flow;
}

function webglAvailable() {
  try {
    const probe = document.createElement('canvas');
    return Boolean(probe.getContext('webgl2') || probe.getContext('webgl'));
  } catch {
    return false;
  }
}

function loadScript(src) {
  return new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = src;
    script.onload = resolve;
    script.onerror = () => reject(new Error(`Could not load ${src}`));
    document.head.append(script);
  });
}

async function mountFeatures() {
  const stage = document.querySelector('.features__stage');
  const canvas = stage.querySelector('.features__visual canvas');
  const features = [...stage.querySelectorAll('.feature')];
  const railSteps = [...stage.querySelectorAll('.features__rail span')];
  const vendor = new URL('./vendor/', import.meta.url);

  const [{ createShape }] = await Promise.all([
    import('./shape.js'),
    loadScript(new URL('gsap.min.js', vendor).href).then(() => loadScript(new URL('ScrollTrigger.min.js', vendor).href)),
  ]);
  const { gsap, ScrollTrigger } = window;
  gsap.registerPlugin(ScrollTrigger);

  document.documentElement.classList.add('has-3d');
  const morph = { position: 0 };
  const shape = createShape(canvas, () => morph.position);

  const markActiveStep = () => {
    const active = Math.round(morph.position);
    railSteps.forEach((step, i) => step.classList.toggle('is-active', i === active));
  };

  gsap.set(features.slice(1), { autoAlpha: 0, y: 28 });
  const timeline = gsap.timeline({
    defaults: { ease: 'power2.inOut' },
    onUpdate: markActiveStep,
    scrollTrigger: {
      trigger: stage,
      start: 'top top',
      end: '+=220%',
      pin: true,
      scrub: 0.5,
      invalidateOnRefresh: true,
    },
  });
  timeline
    .to({}, { duration: 0.5 })
    .addLabel('toPlace')
    .to(morph, { position: 1, duration: 1 }, 'toPlace')
    .to(features[0], { autoAlpha: 0, y: -28, duration: 0.45 }, 'toPlace')
    .to(features[1], { autoAlpha: 1, y: 0, duration: 0.45 }, 'toPlace+=0.55')
    .to({}, { duration: 0.7 })
    .addLabel('toModel')
    .to(morph, { position: 2, duration: 1 }, 'toModel')
    .to(features[1], { autoAlpha: 0, y: -28, duration: 0.45 }, 'toModel')
    .to(features[2], { autoAlpha: 1, y: 0, duration: 0.45 }, 'toModel+=0.55')
    .to({}, { duration: 0.5 });

  new ResizeObserver(debounce(() => shape.resize(), 100)).observe(canvas);
  darkScheme.addEventListener('change', () => shape.readColours());
  runWhileVisible(stage, shape);
  window.thatawayFeatures = { shape, morph, timeline };
}

mountHero();

if (!reducedMotion.matches && webglAvailable()) {
  const mount = () => mountFeatures().catch((error) => {
    document.documentElement.classList.remove('has-3d');
    console.warn('The 3D feature scene did not load, so the features stay a plain list.', error);
  });
  if (document.readyState === 'complete') mount();
  else window.addEventListener('load', mount, { once: true });
}
