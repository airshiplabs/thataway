import { createFlow } from './hero-flow.js';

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

mountHero();
