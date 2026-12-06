#!/usr/bin/env node
// Generates the finer decoration pieces (底纹、字底、边框、角花) with OpenAI's image model, then
// turns each into a mask for the app: white where the motif is, clear elsewhere. The app
// colours the mask in the tone chosen (金/墨/朱/白).
//
//   OPENAI_API_KEY=… node scripts/decor/generate.mjs            # all missing pieces
//   OPENAI_API_KEY=… node scripts/decor/generate.mjs edge-ruyi  # just these, again
//
// Without OPENAI_API_KEY it goes through the Codex CLI instead, logged in with a ChatGPT
// plan (`codex login`), whose image tool draws each piece: node scripts/decor/generate.mjs
//
// Optional: OPENAI_IMAGE_MODEL (default gpt-image-1), DECOR_TRIES (candidates per piece, default 1).
// Raw images are kept in scripts/decor/raw/ (not committed) so a mask can be redone without
// paying again: node scripts/decor/generate.mjs --mask-only

import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const rawDir = join(here, "raw");
const outDir = join(here, "../../apps/ios/Hanmo/Decor");
const model = process.env.OPENAI_IMAGE_MODEL ?? "gpt-image-1";
const tries = Number(process.env.DECOR_TRIES ?? 1);

// What every piece shares. Most are drawn open and clean, so a character written over them
// still reads and they hold up small; a few (`fine`) keep the denser engraving.
const base =
  "Traditional Chinese ornament as printed in gold foil on Spring Festival couplet paper (烫金春联纸). ";
const looks = {
  open: "Clean, confident linework of medium, even weight with generous open space between the lines, " +
    "like a silkscreened gold-foil design: elegant, airy, readable even when small. Not dense, not cluttered, " +
    "no fine hatching, no tiny scales, no hairlines; not clip-art blobs either. ",
  fine: "Fine engraved linework with inner contour lines, the quality of a Qing palace pattern book, " +
    "but still with breathing room between the elements. ",
};
const mono = "Drawn in pure black on a pure white background (it is turned into a mask later), no grey, " +
  "no gradients, no shading, no paper texture, no frame around the image, no text, no characters, no seal, no signature.";
// Two inks: black for the gold lines, pure blue for the filled accents, which the app prints in
// a deep indigo beside the gold, as on the blue-and-gold couplet papers.
const duo = "Drawn in exactly two flat inks on a pure white background: pure black (#000000) for all the " +
  "linework, and pure blue (#0000FF) filling some shapes (petals, cloud bodies, leaves) as colour accents. " +
  "No other colours, no grey, no gradients, no shading, no paper texture, no frame around the image, " +
  "no text, no characters, no seal, no signature.";
function styleFor(piece) {
  return base + looks[piece.look ?? "open"] + (piece.duo ? duo : mono);
}

// file name (as the app's catalog names it) → how it is made
const pieces = {
  "ground-xiangyun": {
    size: "1024x1024", trim: false, look: "fine",
    prompt: "A seamless repeating tile of auspicious clouds (祥云纹): clouds of several sizes and shapes, " +
      "staggered and drifting at different angles, linked by long flowing tails, NOT arranged in a grid, " +
      "each cloud with nested inner curls, filling the square edge to edge so it tiles without seams.",
  },
  "ground-mudan": {
    size: "1024x1024", trim: false, look: "fine",
    prompt: "A seamless repeating tile of scrolling peony vines (缠枝牡丹) in fine outline: peonies with " +
      "every petal outlined and veined, thin curling stems and tendrils, open and airy with plenty of empty " +
      "ground between, filling the square edge to edge so it tiles without seams.",
  },
  "cell-longfeng": {
    size: "1024x1024", trim: true, look: "fine",
    prompt: "A round medallion (团花) of a dragon and a phoenix (龙凤呈祥) circling a flaming pearl, " +
      "with small clouds, filling a circle, fine detailed engraved linework like gold foil printing. Centred.",
  },
  "cell-tuanlong": {
    size: "1024x1024", trim: true,
    prompt: "A traditional imperial coiled-dragon roundel (团龙纹) as embroidered on a Qing dragon robe: " +
      "a single majestic five-clawed dragon whose long serpentine body coils round to make a perfect circle, " +
      "head shown in side profile near the top, turned to face a flaming pearl at the centre, mane and " +
      "whiskers streaming back like flames, legs spread with sharp claws, a few flame-shaped fins along the " +
      "spine, scales only hinted by evenly spaced arcs. Dignified, fierce, classical — NOT a cartoon, NOT cute, " +
      "no front-facing face, no big round eyes, no grin. A few small ruyi clouds in the gaps. The whole " +
      "design fits inside a circle, square overall. Centred.",
  },
  "cell-yuntuan": {
    size: "1024x1024", trim: true,
    prompt: "A perfectly circular ring of auspicious cloud scrolls (祥云团) like a gold-foil stamp, with exact " +
      "six-fold rotational symmetry: six identical cloud scrolls, each the same size and shape, evenly spaced " +
      "every 60 degrees round the circle and overlapping the next in the same way, each drawn as three bold, " +
      "evenly spaced concentric outlines curling into a spiral, giving a lobed scalloped outer rim that is a " +
      "true circle; the centre a plain empty round space about half the diameter. Geometric and regular, " +
      "as if drawn with a compass. Square image, centred.",
  },
  "cell-baoxiang": {
    size: "1024x1024", trim: true,
    prompt: "A 宝相花 rosette: eight broad lotus-peony petals in one ring round a small eight-petal centre, " +
      "each petal a bold double outline with a single curl inside, lots of open space, circular overall. " +
      "Centred, radially symmetric.",
  },
  "cell-jiexiang": {
    size: "1024x1024", trim: true,
    prompt: "A Chinese knot (中国结, 盘长结) seen flat: a square knot of interlaced cord loops set on its " +
      "corner like a diamond, with small loops round its edges, drawn as a bold double-line cord with clear " +
      "gaps where the cords cross over and under. Centred, symmetric.",
  },
  "cell-yanhua": {
    size: "1024x1024", trim: true,
    prompt: "A firework burst (烟花): one round burst of thin radiating rays from the centre, each ray " +
      "ending in a small dot or star, with a few shorter rays between, open and sparkling, the centre " +
      "left fairly empty. Centred.",
  },
  "cell-yunkaiguang": {
    size: "1024x1024", trim: false,
    prompt: "A square filled edge to edge with layered auspicious clouds (祥云) drawn in bold outlines, " +
      "except for one large plain empty circle in the middle, about three quarters of the width, framed " +
      "by the clouds (开光). The clouds run off all four edges so squares can stack without seams.",
  },
  "cell-mudantuan": {
    size: "1024x1024", trim: true, duo: true,
    prompt: "A round peony medallion (牡丹团花): four peony blossoms with leaves arranged in a ring round " +
      "an empty centre, the peony petals filled with blue, the outlines and leaf veins in black. Centred.",
  },
  // Borders are drawn in the app, in code, so they run unbroken and turn their corners.
  "corner-ruyi": {
    size: "1024x1024", trim: true,
    prompt: "A corner ornament for the top-left corner of a page: scrolling ruyi clouds running along the " +
      "top edge and down the left edge in equal length, exactly mirror-symmetric about the diagonal from " +
      "the top-left corner, its corner at the top-left of the image, the rest empty.",
  },
  "corner-bianfu": {
    size: "1024x1024", trim: true, look: "fine",
    prompt: "A corner ornament for the top-left corner of a page: a bat (蝙蝠, for 福) with spread wings set " +
      "diagonally in the corner, its body on the diagonal, with fine scrolling clouds running along the top " +
      "and left edges in equal length, exactly mirror-symmetric about the diagonal, the rest empty.",
  },
  "corner-lanyun": {
    size: "1024x1024", trim: true, duo: true,
    prompt: "A corner ornament for the top-left corner of a page: a cluster of curling auspicious clouds " +
      "and waves filling the corner, their bodies filled with blue, outlined in black, running a short " +
      "way along the top and left edges, exactly mirror-symmetric about the diagonal, the rest empty.",
  },
  "corner-mudan": {
    size: "1024x1024", trim: true, duo: true,
    prompt: "A corner ornament for the top-left corner of a page: one large peony blossom with buds and " +
      "leaves set in the corner, the petals filled with blue, the outlines and veins in black, spreading " +
      "along the top and left edges, mirror-symmetric about the diagonal, the rest empty.",
  },
  "ends-erlong": {
    size: "1536x1024", trim: true, look: "fine",
    prompt: "A lavish header ornament for the top of a couplet scroll: two dragons playing with a pearl " +
      "(二龙戏珠), one from the left and one from the right, mirror images of each other, their heads turned " +
      "towards a flaming pearl in the centre, scaly bodies undulating outward to both edges among clouds, " +
      "a straight top edge running the full width, about one third of the image tall. Left-right mirror-symmetric.",
  },
  "ends-ruyi": {
    size: "1536x1024", trim: true, look: "fine",
    prompt: "A lavish header ornament for the top of a tall narrow couplet scroll: a large ruyi cloud head " +
      "(如意云头) in the centre holding a round medallion, with layered scrolling clouds spreading symmetrically " +
      "to both edges, its top edge straight and running the full width, the bottom edge a scalloped arch, " +
      "about one third of the image tall. Left-right mirror-symmetric.",
  },
  "ends-mudan": {
    size: "1536x1024", trim: true, look: "fine",
    prompt: "A lavish header ornament for the top of a tall narrow couplet scroll: a full spray of peony " +
      "blossoms (牡丹) in fine outline, every petal and leaf veined, spreading across the full width from a " +
      "straight top edge and hanging down in a soft arch. Left-right mirror-symmetric.",
  },
  "ends-huiwen": {
    size: "1536x1024", trim: true, look: "fine",
    prompt: "A lavish header ornament for the top of a tall narrow couplet scroll, in palace style: a band of " +
      "meander fret (回纹) along the straight top edge running the full width, below it a canopy of " +
      "interlaced ruyi scrolls, a central cloud-shaped cartouche with a coin motif, and fine tassels of beads " +
      "hanging down on both sides. Left-right mirror-symmetric.",
  },
  "emblem-tu2027": {
    size: "1536x1024", trim: true,
    prompt: "A Year of the Rabbit 2027 emblem in the manner of a brush-painted gold-foil mark: a leaping " +
      "rabbit silhouette drawn in a few fluid, calligraphic brush strokes with a flowing tail of cloud wisps, " +
      "its body sweeping into the large stylised Arabic numerals 2027 written in the same brush strokes, " +
      "the numerals clearly legible, solid black shapes with dry-brush edges, a few scattered flecks around. " +
      "This one may contain the digits 2027 but no other text.",
  },
};

const args = process.argv.slice(2);
const maskOnly = args.includes("--mask-only");
// --try=N: one candidate, kept as raw/<name>.N.png and not masked, so several can run side by side;
// pick one by copying it to raw/<name>.png, then --mask-only.
const attempt = args.find((a) => a.startsWith("--try="))?.slice(6);
const wanted = args.filter((a) => !a.startsWith("--"));
const names = wanted.length ? wanted : Object.keys(pieces).filter((n) => !existsSync(join(outDir, `${n}.png`)));

const viaCodex = !process.env.OPENAI_API_KEY;
mkdirSync(rawDir, { recursive: true });
mkdirSync(outDir, { recursive: true });

function generateWithCodex(name, piece, file = join(rawDir, `${name}.png`)) {
  const [w, h] = piece.size.split("x");
  const prompt =
    `Use your image generation tool to generate ONE image, then save the resulting PNG file to ${file} ` +
    `(copy it from wherever the tool saved it; resize to ${w}x${h} with sips if needed). Image spec ` +
    `(${w}x${h}): ${piece.prompt} ${styleFor(piece)} ` +
    `Do nothing else; when done, print the saved path.`;
  execFileSync("codex", ["exec", "--skip-git-repo-check", "-s", "workspace-write", "-C", join(here, "../.."), prompt],
    { stdio: ["ignore", "ignore", "inherit"] });
  if (!existsSync(file)) throw new Error(`${name}: Codex saved no image`);
  console.log(`  raw → ${file}`);
}

async function generate(name, piece) {
  if (viaCodex) return generateWithCodex(name, piece, attempt == null ? undefined : join(rawDir, `${name}.${attempt}.png`));
  const res = await fetch("https://api.openai.com/v1/images/generations", {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${process.env.OPENAI_API_KEY}` },
    body: JSON.stringify({
      model,
      prompt: `${piece.prompt} ${styleFor(piece)}`,
      size: piece.size,
      background: "transparent",
      output_format: "png",
      quality: "high",
      n: tries,
    }),
  });
  if (!res.ok) throw new Error(`${name}: ${res.status} ${await res.text()}`);
  const json = await res.json();
  json.data.forEach((d, i) => {
    const file = join(rawDir, tries > 1 ? `${name}.${i}.png` : `${name}.png`);
    writeFileSync(file, Buffer.from(d.b64_json, "base64"));
    console.log(`  raw → ${file}`);
  });
}

function mask(name, piece) {
  const raw = join(rawDir, `${name}.png`);
  if (!existsSync(raw)) {
    console.warn(`  no raw image for ${name}`);
    return;
  }
  const out = join(outDir, `${name}.png`);
  execFileSync("swift", [join(here, "mask.swift"), raw, out, piece.trim ? "trim" : "keep", ...(piece.duo ? ["duo"] : [])],
    { stdio: "inherit" });
  console.log(`  mask → ${out}`);
}

for (const name of names) {
  const piece = pieces[name];
  if (!piece) {
    console.warn(`Unknown piece ${name}`);
    continue;
  }
  console.log(name);
  if (!maskOnly) await generate(name, piece);
  // With several candidates, pick one by copying it to raw/<name>.png, then run --mask-only.
  if ((tries === 1 && attempt == null) || maskOnly) mask(name, piece);
}
