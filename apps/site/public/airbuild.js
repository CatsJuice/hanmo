// The "Built with AirBuild" badge above the headline. Its logo is a small piece of acrylic,
// ray-marched in a fragment shader (acrylic.js, which the honeycomb's stage draws large too).
//
// While the pointer is over the badge the logo spins about its upright axis. When the pointer
// leaves, it carries on to the end of the turn and settles face on, never stopping part way.
//
// Nothing is drawn while the logo is still. With reduced motion it stays face on, and without
// WebGL the flat SVG logo stays.

import { acrylicShader } from "./acrylic.js";

const badge = document.querySelector(".built-with");
const still = matchMedia("(prefers-reduced-motion: reduce)");
const dark = matchMedia("(prefers-color-scheme: dark)");

const vertex = `
attribute vec2 a;
void main() { gl_Position = vec4(a, 0.0, 1.0); }
`;

const fragment = `
precision highp float;
uniform vec2 uRes;
uniform float uAngle;   // the turn about the upright axis
uniform vec3 uBg;       // the badge's own colour, which the acrylic sits in front of
uniform float uDark;
${acrylicShader}
void main() {
  vec2 uv = (gl_FragCoord.xy - 0.5 * uRes) / uRes.y * 2.0;
  // The mark tipped back a little and turned about its upright axis; toView undoes it.
  mat3 pose = acrylicTurnY(uAngle) * acrylicTurnX(-0.16);
  mat3 toView = acrylicTurnX(0.16) * acrylicTurnY(-uAngle);
  // A long lens from far off, so the perspective is slight.
  vec3 ro = vec3(0.0, 0.0, 16.0);
  vec3 rd = normalize(vec3(uv * 1.32, -16.0));
  // Drawn larger than shown, so its hard edges come out smooth.
  gl_FragColor = acrylic(pose * ro, pose * rd, toView, 14.0, 18.0, 0.0);
}
`;

let gl, canvas, uniforms;
let angle = 0, speed = 0, hovered = false, frame = 0, last = 0;

const FULL = Math.PI * 2;
const TOP = 4.2;       // radians a second while spinning
const SPIN_UP = 7;     // how quickly it gets there
const BRAKE = 9;       // radians a second, each second, while settling
const FINISH = 3.2;    // the least speed it finishes a turn at

function compile(type, source) {
  const shader = gl.createShader(type);
  gl.shaderSource(shader, source);
  gl.compileShader(shader);
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader));
  return shader;
}

function start() {
  canvas = document.createElement("canvas");
  canvas.setAttribute("aria-hidden", "true");
  gl = canvas.getContext("webgl", { premultipliedAlpha: true, alpha: true, antialias: false });
  if (!gl) return false;
  const program = gl.createProgram();
  try {
    gl.attachShader(program, compile(gl.VERTEX_SHADER, vertex));
    gl.attachShader(program, compile(gl.FRAGMENT_SHADER, fragment));
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program));
  } catch (error) {
    console.warn("Airbuild badge:", error);
    return false;
  }
  gl.useProgram(program);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
  const a = gl.getAttribLocation(program, "a");
  gl.enableVertexAttribArray(a);
  gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
  uniforms = Object.fromEntries(["uRes", "uAngle", "uBg", "uDark"].map((name) => [name, gl.getUniformLocation(program, name)]));

  // Drawn larger than shown, so its edges come out smooth.
  const scale = Math.min(devicePixelRatio || 1, 2) * 2;
  canvas.width = canvas.height = Math.round(20 * scale);
  badge.querySelector("svg").replaceWith(canvas);
  return true;
}

function render() {
  const [r, g, b] = getComputedStyle(badge).getPropertyValue("--glass-tone").trim().split(/\s+/).map(Number);
  gl.viewport(0, 0, canvas.width, canvas.height);
  gl.uniform2f(uniforms.uRes, canvas.width, canvas.height);
  gl.uniform1f(uniforms.uAngle, angle);
  gl.uniform3f(uniforms.uBg, r / 255, g / 255, b / 255);
  gl.uniform1f(uniforms.uDark, dark.matches ? 1 : 0);
  gl.clearColor(0, 0, 0, 0);
  gl.clear(gl.COLOR_BUFFER_BIT);
  gl.drawArrays(gl.TRIANGLES, 0, 3);
}

function tick(now) {
  const step = Math.min((now - (last || now)) / 1000, 0.05);
  last = now;
  if (hovered) {
    speed += (TOP - speed) * Math.min(1, step * SPIN_UP);
    angle += speed * step;
  } else {
    // Brake so as to come to rest exactly at the end of a turn.
    const end = Math.ceil(angle / FULL - 1e-6) * FULL;
    const left = end - angle;
    // Never dawdle: a brush past still finishes the turn briskly.
    speed = Math.min(Math.max(speed, FINISH), Math.sqrt(2 * BRAKE * left));
    angle += speed * step;
    if (angle >= end - 1e-3 || speed < 1e-3) {
      angle = 0;
      speed = 0;
    }
  }
  render();
  if (hovered || speed > 0) frame = requestAnimationFrame(tick);
  else {
    frame = 0;
    last = 0;
  }
}

if (badge && start()) {
  render();
  dark.addEventListener("change", () => setTimeout(render, 50));

  badge.addEventListener("pointerenter", () => {
    if (still.matches) return;
    hovered = true;
    if (!frame) frame = requestAnimationFrame(tick);
  });

  badge.addEventListener("pointerleave", () => {
    hovered = false;
    // Too close to face on to stop gently there: go round once more.
    const left = Math.ceil(angle / FULL - 1e-6) * FULL - angle;
    if (speed * speed > 2 * BRAKE * left * 1.6) angle -= FULL;
  });
}

// The words: each character in a span of its own. Hovered, they jump in a wave from the left,
// springing up, swelling and tipping a little, then settling.
if (badge) {
  const words = badge.querySelector("span");
  badge.setAttribute("aria-label", words.textContent.trim());
  words.setAttribute("aria-hidden", "true");
  let index = 0;
  const walker = document.createTreeWalker(words, NodeFilter.SHOW_TEXT);
  const texts = [];
  while (walker.nextNode()) texts.push(walker.currentNode);
  for (const text of texts) {
    const pieces = document.createDocumentFragment();
    for (const character of text.data) {
      if (/\s/.test(character)) {
        pieces.append(character);
        continue;
      }
      const span = document.createElement("span");
      span.className = "ch";
      span.textContent = character;
      span.style.setProperty("--i", index);
      span.style.setProperty("--tilt", `${index % 2 ? 5 : -5}deg`);
      index += 1;
      pieces.append(span);
    }
    text.replaceWith(pieces);
  }

  badge.addEventListener("pointerenter", () => {
    if (still.matches) return;
    badge.classList.remove("wave");
    void badge.offsetWidth;   // so the jump starts over each time
    badge.classList.add("wave");
  });
  badge.addEventListener("pointerleave", () => badge.classList.remove("wave"));
}

// The invite code under the badge: its button copies the code, and shows a tick for a moment.
const copy = document.querySelector(".invite-copy");
if (copy) {
  const code = document.querySelector(".invite-code");
  const label = copy.getAttribute("aria-label");
  let timer = 0;

  const write = async (text) => {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      // No clipboard to write to (an older browser, or a page not served securely): select the
      // code and copy the selection.
      const range = document.createRange();
      range.selectNodeContents(code);
      const selection = getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      const done = document.execCommand("copy");
      selection.removeAllRanges();
      return done;
    }
  };

  copy.addEventListener("click", async () => {
    if (!(await write(code.textContent.trim()))) return;
    copy.classList.add("copied");
    copy.setAttribute("aria-label", copy.dataset.copied);
    clearTimeout(timer);
    timer = setTimeout(() => {
      copy.classList.remove("copied");
      copy.setAttribute("aria-label", label);
    }, 1600);
  });
}
