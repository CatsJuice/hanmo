// 泥金: how gold ink looks. The same functions are in Paper.metal; keep them in
// step. The pool in the inkstone has its own colours: goldPool in inkstone.ts and Inkstone.metal.

/** Towards the light, across the sheet (y down): the upper left, as for the inkstone. */
export const GOLD_GLSL = /* glsl */ `
const vec2 GOLD_LIGHT = vec2(-0.6, -0.8);
// Metal has no colour of its own to speak of, only what it mirrors: tone 0 is a dark room, 0.5
// the wall, 1 the lamp.
vec3 goldRamp(float tone) {
  vec3 c = mix(vec3(0.40, 0.25, 0.02), vec3(0.78, 0.60, 0.07), smoothstep(0.0, 0.45, tone));
  c = mix(c, vec3(0.98, 0.86, 0.25), smoothstep(0.4, 0.8, tone));
  return mix(c, vec3(1.0, 0.98, 0.70), smoothstep(0.8, 1.2, tone));
}
`;
