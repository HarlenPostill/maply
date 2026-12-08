/**
 * Colours that evoke each material, tuned for a dark ground so pale concrete and
 * warm stone both read. Families group related materials in the legend.
 */
export type Family = { name: string; materials: string[] };

export const MATERIAL_COLOURS: Record<string, string> = {
  concrete: '#cdc8bd',
  asphalt: '#5f6a78',
  concrete_pavers: '#8fb0b4',
  pavers_unspecified: '#a8987c',
  brick_pavers: '#cf5b3e',
  stone_slabs: '#e0b766',
  stone_setts: '#ff9a3c',
  rounded_cobblestones: '#f07a2a',
  compacted_aggregate: '#c4ae7c',
  loose_gravel: '#a98d57',
  earth: '#94683f',
  sand: '#ecd592',
  grass: '#79b35f',
  timber: '#b9783a',
  metal_grating: '#7dc3e6',
  rubber_resin: '#c084dc',
  other: '#ee6aa7',
};

export const FAMILIES: Family[] = [
  { name: 'Poured', materials: ['concrete', 'asphalt'] },
  { name: 'Unit pavers', materials: ['concrete_pavers', 'pavers_unspecified', 'brick_pavers'] },
  { name: 'Stone', materials: ['stone_slabs', 'stone_setts', 'rounded_cobblestones'] },
  { name: 'Loose and natural', materials: ['compacted_aggregate', 'loose_gravel', 'earth', 'sand', 'grass'] },
  { name: 'Other built', materials: ['timber', 'metal_grating', 'rubber_resin', 'other'] },
];

export const STATE_STYLE = {
  surface_not_recorded: { colour: '#8b8577', label: 'Footpath seen, surface not recorded' },
  no_footpath: { colour: '#6e5a58', label: 'No footpath recorded' },
  not_observed: { colour: '#4a4a52', label: 'Not observed (no imagery, skipped or blocked)' },
} as const;

/** Ordered smooth → very rough; unknown never drawn. */
export const TEXTURE_COLOURS: Record<string, string> = {
  smooth: '#9fd8c4',
  slightly_textured: '#d8d39a',
  rough: '#e8955a',
  very_rough: '#e0524a',
};

export const FINISH_COLOURS: Record<string, string> = {
  smooth: '#d9d4c9',
  broom_finished: '#8fb0d8',
  exposed_aggregate: '#d9a060',
  stamped: '#c084dc',
};

/** Imagery year, older = deeper. */
export const YEAR_STOPS: [number, string][] = [
  [2008, '#5b2a6e'],
  [2014, '#8f3f86'],
  [2018, '#c8607a'],
  [2021, '#ec9a6a'],
  [2024, '#f6d48c'],
  [2026, '#fff6cf'],
];

export const AUTHORITY_STYLE = {
  stairs: { colour: '#ff5f6d', label: 'Stairs (City of Sydney)' },
  lifts: { colour: '#6ee7b7', label: 'Lifts and escalators (City of Sydney)' },
  signals: { colour: '#facc15', label: 'Traffic signals (TfNSW)' },
} as const;

export const pretty = (value: string) => value.replaceAll('_', ' ').replace(/^./, (c) => c.toUpperCase());
