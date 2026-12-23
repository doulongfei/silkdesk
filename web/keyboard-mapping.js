import { modifierBits, swapCodes, swapModBits } from './input-soft-keyboard.js';

const targets = ['Control', 'Alt', 'Meta'];
export const sources = targets.flatMap(key => [key + 'Left', key + 'Right']);
export function mappedKey(code, map, swap) {
  // An explicit side-specific override takes precedence over the global swap.
  const target = map?.[code];
  if (target && sources.includes(code)) return target + (code.endsWith('Right') ? 'Right' : 'Left');
  return (swap && swapCodes[code]) || code;
}

export function mappedFlags(flags, held, map, swap) {
  if (!map) return swap ? swapModBits(flags) : flags;
  let out = flags & ~14;
  for (const name of targets) {
    const left = name + 'Left', right = name + 'Right';
    if (!(flags & modifierBits[left])) continue;
    const l = modifierBits[mappedKey(left, map, swap)];
    const r = modifierBits[mappedKey(right, map, swap)];
    // Focus can return with a modifier already down. If the two sides
    // disagree, never guess Command from an unobserved Ctrl or Option.
    if (!held.has(left) && !held.has(right)) out |= l === r ? l : modifierBits[left];
    if (held.has(left)) out |= l;
    if (held.has(right)) out |= r;
  }
  return out;
}
