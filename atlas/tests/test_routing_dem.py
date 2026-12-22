"""Grades from local DEM tiles (the path for NSW 1 m LiDAR tiles) and the grade report's source."""
from __future__ import annotations

import pytest

from atlas.routing import grade
from atlas.routing.graph import Graph
from atlas.routing.policy import Policy
from atlas.routing.router import Router
from routing_town import AS_OF, Town, designations, lnglat

rasterio = pytest.importorskip('rasterio')


def tile(path, crs='EPSG:7856', slope=0.12):
    """A 1 m tile over the test town that rises northwards at `slope`, with a nodata strip in the south."""
    import numpy as np
    from rasterio.transform import from_origin
    from rasterio.warp import transform
    xs, ys = transform('EPSG:4326', crs, [lnglat(-50, -80)[0], lnglat(350, 380)[0]], [lnglat(-50, -80)[1], lnglat(350, 380)[1]])
    west, south, east, north = min(xs), min(ys), max(xs), max(ys)
    w, h = int(east - west) + 1, int(north - south) + 1
    rows = np.arange(h, dtype='float32')[:, None]
    heights = np.repeat(20 + slope * (h - rows), w, axis=1).astype('float32')
    heights[-40:, :] = -9999                         # southernmost 40 m: no data
    with rasterio.open(path, 'w', driver='GTiff', width=w, height=h, count=1, dtype='float32', crs=crs,
                       transform=from_origin(west, north, 1.0, 1.0), nodata=-9999) as ds:
        ds.write(heights, 1)
    return path


def test_local_dem_samples_feed_grades_and_report_their_source(tmp_path):
    dem = grade.LocalDem([tile(tmp_path / 'tile_1m.tif')], 'test attribution')
    assert dem([lnglat(200, 50), lnglat(200, -75), lnglat(5000, 5000)])[1:] == [None, None]
    assert dem([lnglat(200, 50)])[0] == pytest.approx(20 + 0.12 * (50 + 80), abs=1.0)

    town = Town()
    g = Graph(town.snapshot(), Policy(), designations(), AS_OF, keep_coords=True)
    out = tmp_path / 'elevation.json'
    result = grade.build(g, out, sampler=dem, spacing=2.0)
    doc = grade.load(out)
    assert result['lines'] > 0 and doc['source'].startswith('Local DEM, 1 m') and doc['spacing_m'] == 2.0
    assert doc['attribution'] == 'test attribution'

    g = Graph(town.snapshot(), Policy(), designations(), AS_OF, None, doc)
    route = Router(g).route(lnglat(206, 10), lnglat(206, 90))     # up Side Street, 12 %
    assert route['summary']['grade_source']['name'] == doc['source']
    assert route['summary']['grade_m']['steep_m'] > 50
    w = next(w for w in route['warnings'] if w['code'] == 'steep_grade_mapped')
    assert 'a local elevation model' in w['message'] and 'NSW 5 m' not in w['message']

    # A file from another source or spacing is never reused: everything is sampled again.
    again = grade.build(Graph(town.snapshot(), Policy(), designations(), AS_OF, keep_coords=True), out, doc,
                        sampler=dem, spacing=10.0)
    assert again['sampled_points'] > 0 and grade.load(out)['spacing_m'] == 10.0
