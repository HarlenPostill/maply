"""Route preview policy. Settled rules are fixed; pending choices are explicit settings.

Nothing here can make a route verified or enable navigation: every route is an
unverified planning preview.
"""
from __future__ import annotations

from dataclasses import asdict, dataclass, field

POLICY_VERSION = 'manual_chair_v2'
API_VERSION = 'maply-route-preview/1'


@dataclass(frozen=True)
class Policy:
    version: str = POLICY_VERSION
    # Engineering limits and reporting allocations. None of these is an accessibility claim.
    snap_max_m: float = 40.0
    side_ambiguous_m: float = 0.5
    excluded_bypass_m: float = 5.0   # an excluded footpath beside the point blocks matches farther than this beyond it
    # Extended matching, used only when the strict match above finds nothing or no route: the nearest
    # eligible footpath within reach_max_m, on either side and across streets, with prominent warnings.
    reach_max_m: float = 250.0
    reach_penalty_m: float = 20.0    # route-choice cost of using an extended match at all
    evidence_reach_m: float = 10.0
    nearby_m: float = 25.0
    display_offset_m: float = 4.0
    imagery_age_years: int = 3

    # Route preferences. Slope and imagery age never change cost.
    unknown_multiplier: float = 1.5
    uncertain_multiplier: float = 1.3
    connector_multiplier: float = 1.5
    crossing_penalty_m: float = 30.0
    shared_transition_penalty_m: float = 10.0
    gap_weight: float = 3.0

    # "Through known problems": the last fallback. Only when no route avoids excluded footpath does a
    # preview go over it, with every such stretch marked. Never chosen while any other route exists.
    relaxed_fallback: bool = True
    relaxed_absent_multiplier: float = 8.0     # footpath reported absent or ending
    relaxed_barrier_multiplier: float = 20.0   # fixed barriers, steps, mapped steps, mapped wheelchair=no
    relaxed_crossing_penalty_m: float = 300.0  # a crossing excluded for steps reported nearby

    # OpenStreetMap paths, crossings and kerbs: `mapped` evidence, never observed or verified.
    mapped_multiplier: float = 1.5             # the same as unknown surveyed footpath
    mapped_unpaved_multiplier: float = 2.5
    mapped_match_penalty_m: float = 20.0       # an endpoint matched to a mapped path, so survey footpath wins
    mapped_attach_m: float = 18.0              # an OSM path end within this of a street joins its footpath side
    osm_crossing_reach_m: float = 25.0         # OSM crossing node within this of a junction ...
    osm_crossing_arm_m: float = 6.0            # ... and this close to the crossed street's centreline
    mapped_raised_kerb_penalty_m: float = 60.0
    mapped_accessible_crossing_penalty_m: float = 20.0   # signalised or marked, with lowered or flush kerbs
    # A survey "footpath absent" that OSM contradicts with a mapped sidewalk on that side.
    sidewalk_match_m: float = 15.0
    contradicted_absent_multiplier: float = 3.0

    # Longitudinal grade from an elevation model (approximate). 1:12 is 8.33 %.
    grade_window_m: float = 30.0
    moderate_grade_pct: float = 5.0
    steep_grade_pct: float = 8.33
    max_plausible_grade_pct: float = 20.0      # steeper is treated as a model artefact (bridges, cuttings)
    moderate_grade_multiplier: float = 1.15
    steep_grade_multiplier: float = 2.0

    def describe(self) -> dict:
        return {
            'version': self.version,
            'all_routes': 'unverified_preview',
            'navigation_allowed': False,
            'settled': {
                'missing_footpath_ordinary_street': 'excluded',
                'fixed_barrier': 'excluded_even_if_flagged',
                'steps': 'excluded_even_if_flagged',
                'steps_reported_at_crossing': 'every_crossing_at_that_junction_excluded',
                'blocking_permanence_unknown': 'eligible_with_prominent_warning',
                'temporary_obstruction': 'eligible_with_warning',
                'flagged_observation': 'uncertain; excludes only for fixed barriers and steps',
                'missing_fact': 'unknown',
                'steep_slope': 'eligible_with_prominent_warning',
                'slope_cost': 'survey slope tags: none; elevation-model grades: steep x2, moderate x1.15',
                'through_known_problems': 'only when no other route exists; every excluded stretch is marked',
                'osm_paths': 'mapped evidence, never observed; cost as unknown footpath',
                'osm_contradicts_absent_footpath': 'eligible at x3 cost with a prominent warning',
                'imagery_age': 'reported_separately',
                'crossings_and_connectors': 'always_unverified',
                'designated_pedestrian_or_shared_street': 'missing_footpath_allowed_when_per_way_designation_covers_piece',
                'government_registers': 'fill facts the survey lacks, never override it: TfNSW pedestrian signals set a '
                                        'crossing\'s signals fact; council stairs and lifts only warn',
            },
            'pending_decisions': [],
            'parameters': {k: v for k, v in asdict(self).items() if k != 'version'},
        }


DEFAULT_POLICY = Policy()

LIMITS: dict[str, str] = {
    'preview_only': 'No route is verified or fit to navigate by. It is a planning preview.',
    'crossings_inferred_at_junctions': 'Crossings are placed at street junctions from centreline geometry. Crossing '
                                       'locations, signals, kerb heights and crossing widths are not known.',
    'camera_position_not_feature_position': 'Observations are located at the Street View camera, not at the footpath, '
                                            'ramp or kerb they describe.',
    'no_footway_network': 'Only seven road classes are mapped: no park, plaza or laneway paths, service roads or steps.',
    'no_grade_separation': 'Bridges and tunnels are unknown; streets that cross on the map are treated as meeting.',
    'width_not_measured': 'Footpath width is not in the data.',
    'slope_categorical_only': 'Slopes are categories from imagery, on few observations. No gradients exist.',
    'imagery_age': 'Imagery ranges from 2007 to 2026 and much of it is undated.',
    'approximate_boundary': 'The survey boundary is approximate. Endpoints outside it are refused.',
    'endpoint_gap_not_assessed': 'The stretch between the requested point and the footpath is not assessed. '
                                 'Entrances are not in the data.',
    'osm_tags_merged_by_name': 'OSM sidewalk and width tags were merged per street name and are not used.',
    'no_community_observations': 'There are no player reports yet.',
    'designation_unavailable': 'Per-way street designations are not loaded; no street gets the pedestrian or '
                               'shared-zone allowance.',
    'connectors_inferred': 'Some links join streets that stop short of each other. They are inferred.',
    'osm_paths_mapped_not_surveyed': 'Some paths come from OpenStreetMap. Maply has no survey photos of them: surface, '
                                     'width, kerbs and slopes there are not checked.',
    'grade_from_elevation_model': 'Gradients come from an elevation model (the NSW 5 m model unless a finer local DEM '
                                  'was sampled; see summary.grade_source). They are approximate, cover stretches of about 30 m, and miss short ramps, kerbs and cross slopes.',
    'through_known_problems': 'No route avoids footpath that survey photos showed as a problem, so this preview goes '
                              'through it. Those parts are marked and are likely impassable until checked.',
    'government_registers': 'Some crossing and stair facts come from Transport for NSW and City of Sydney asset '
                            'registers. They are not checked by Maply and can be out of date; register locations '
                            'are approximate.',
    'endpoint_extended_match': 'An endpoint had no usable footpath beside it, so the nearest eligible footpath was '
                               'used. The way to it may be long or cross streets, and is not assessed.',
}
