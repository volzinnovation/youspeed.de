from scripts.tsr import prepare_end_limit_field_intake as intake


def test_neighbouring_views_and_duplicate_pixels_connect_across_routes():
    def row(identifier, coords, rgb):
        return dict(
            id=identifier, picture_id=identifier, coordinates=coords, sha256_rgb=rgb
        )

    first = row("A", (8.5, 48.8), "1")
    second = row("B", (8.501, 48.8), "2")
    third = row("C", (10.4, 49.0), "2")
    distant = row("D", (9.1, 49.1), "3")
    intake.site_components([first, second, third, distant])
    assert first["group_id"] == second["group_id"] == third["group_id"]
    assert third["group_id"] != distant["group_id"]


def test_protected_locations_read_geotags_and_keep_coarse_region_buffers():
    locations = intake.catalogue_locations(
        {
            "1": [278, {"coordinates": [{"lon": 11.6, "lat": 47.7}]}],
            "2": [
                282,
                {
                    "imageinfo": [
                        {
                            "extmetadata": {
                                "GPSLatitude": {"value": "52.5"},
                                "GPSLongitude": {"value": "13.3"},
                            }
                        }
                    ]
                },
            ],
            "3": [278, {"imageinfo": [{}]}],
        }
    )
    by_name = {name: (coords, radius) for name, coords, radius in locations}
    assert by_name["Commons/1"] == ([11.6, 47.7], 250)
    assert by_name["Commons/2"] == ([13.3, 52.5], 250)
    assert "Commons/3" not in by_name
    assert by_name["GTSDB/Bochum"][1] == 100_000
