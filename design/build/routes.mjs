// The sample trip every routing screen shows: Museum Station (Elizabeth St at Liverpool St) to
// St Mary's Cathedral, three ways. Coordinates are base map points (see map.py); ~1.3 m per point.
// Numbers follow the route API's vocabulary: grade bands gentle <5%, moderate 5–8.33%, steep >8.33%;
// evidence observed / uncertain / unknown; plan tiers surveyed / mapped_paths / through_known_problems.
export const START = [140, 778];
export const DEST = [318, 118];

export const ROUTES = {
  A: {
    key: 'A',
    name: 'Via Elizabeth & Park St',
    badge: ['Smoothest', 'grade/gentle', 'mdi:check-decagram'],
    tier: 'surveyed',
    time: '15 min', arrive: '9:56 arrival', dist: '1.1 km', maxSlope: '4.2%', climb: '14 m',
    surveyed: '94%',
    strip: [['gentle', 1]],
    issue: ['mdi:check-circle', 'No barriers on your profile', 'grade/gentle'],
    callout: 'No barriers',
    pts: [START, [138, 474], [308, 474], [304, 118], DEST],
  },
  B: {
    key: 'B',
    name: 'Through Hyde Park',
    badge: ['Shortest', 'tint/blue', 'mdi:timer-outline'],
    tier: 'mapped_paths',
    time: '12 min', arrive: '9:53 arrival', dist: '0.9 km', maxSlope: '6.1%', climb: '11 m',
    surveyed: '41%',
    strip: [['gentle', 0.34], ['none', 0.3], ['moderate', 0.14], ['gentle', 0.22]],
    issue: ['mdi:help-circle', 'Park paths not surveyed · gravel', 'evidence/unknown'],
    callout: '2 unknowns',
    pts: [START, [139, 642], [150, 640], [290, 500], [296, 470], [296, 128], DEST],
    moderate: [[296, 470], [296, 410]],
  },
  C: {
    key: 'C',
    name: 'Via Liverpool & College St',
    badge: ['2 barriers', 'grade/steep', 'mdi:alert'],
    tier: 'through_known_problems',
    time: '14 min', arrive: '9:55 arrival', dist: '1.1 km', maxSlope: '9.4%', climb: '19 m',
    surveyed: '88%',
    strip: [['gentle', 0.2], ['steep', 0.12], ['gentle', 0.3], ['moderate', 0.08], ['gentle', 0.3]],
    issue: ['mdi:alert', 'Steep 9% for 60 m · no kerb ramp', 'grade/steep'],
    callout: '2 barriers',
    pts: [START, [306, 792], [308, 474], [304, 118], DEST],
    steep: [[306, 790], [307, 712]],
    kerb: [307, 646],
  },
};
export const ORDER = ['A', 'B', 'C'];
