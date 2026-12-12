// Unsigned 64-bit arithmetic on two 32-bit halves, wrapping as UInt64 does in Swift, for the
// seeded numbers that have to come out the same as on iOS. Not BigInt: the oldest WebView the
// app runs in (the 小红书 container's, Chrome 61) has none.

export interface U64 {
  hi: number;
  lo: number;
}

const TWO32 = 4294967296;

/** An integer as 64 bits; a negative one wraps round, as `UInt64(truncatingIfNeeded:)`. */
export function u64(n: number): U64 {
  const top = Math.floor(n / TWO32);
  return { hi: top >>> 0, lo: (n - top * TWO32) >>> 0 };
}

/** From decimal digits, for constants too large for a number. */
export function u64of(decimal: string): U64 {
  let v: U64 = { hi: 0, lo: 0 };
  const ten = u64(10);
  for (const d of decimal) v = add(mul(v, ten), u64(Number(d)));
  return v;
}

const limbs = (a: U64) => [a.lo & 0xffff, a.lo >>> 16, a.hi & 0xffff, a.hi >>> 16];
const join = (r: number[]): U64 => ({ hi: (r[3] * 65536 + r[2]) >>> 0, lo: (r[1] * 65536 + r[0]) >>> 0 });

export function add(a: U64, b: U64): U64 {
  const lo = a.lo + b.lo;
  return { hi: (a.hi + b.hi + (lo >= TWO32 ? 1 : 0)) >>> 0, lo: lo >>> 0 };
}

/** The low 64 bits of the product. */
export function mul(a: U64, b: U64): U64 {
  const A = limbs(a), B = limbs(b);
  const r = [0, 0, 0, 0];
  for (let i = 0; i < 4; i++) {
    let carry = 0;
    for (let j = 0; i + j < 4; j++) {
      const t = r[i + j] + A[i] * B[j] + carry;
      r[i + j] = t % 65536;
      carry = Math.floor(t / 65536);
    }
  }
  return join(r);
}

export const xor = (a: U64, b: U64): U64 => ({ hi: (a.hi ^ b.hi) >>> 0, lo: (a.lo ^ b.lo) >>> 0 });
export const or = (a: U64, b: U64): U64 => ({ hi: (a.hi | b.hi) >>> 0, lo: (a.lo | b.lo) >>> 0 });

/** Shifted right by 1…63 bits. */
export function shr(a: U64, n: number): U64 {
  if (n >= 32) return { hi: 0, lo: a.hi >>> (n - 32) };
  return { hi: a.hi >>> n, lo: ((a.lo >>> n) | (a.hi << (32 - n))) >>> 0 };
}

/** The remainder by a small number (under 2²⁰). */
export const mod = (a: U64, m: number) => (((a.hi % m) * (TWO32 % m)) % m + (a.lo % m)) % m;

/** As a number: exact while the value is under 2⁵³. */
export const toNumber = (a: U64) => a.hi * TWO32 + a.lo;

/** The multiplier and increment of the 64-bit LCG the seeded numbers come from. */
export const LCG_A = u64of('6364136223846793005');
export const LCG_C = u64of('1442695040888963407');
