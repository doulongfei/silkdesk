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
    // A pointer event can arrive without a preceding physical keydown.
    if (!held.has(right) || held.has(left)) out |= modifierBits[mappedKey(left, map, swap)];
    if (held.has(right)) out |= modifierBits[mappedKey(right, map, swap)];
  }
  return out;
}
