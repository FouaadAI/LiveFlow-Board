"""Vision lanes (plan SS5.4).

Phase 2 implements Lane A (camera, lane_a_camera.py) and Lane B
(screen/ROI, lane_b_screen.py) behind the LaneManager; Lane C
(full-screen scanner) lands in Phase 4. The lanes are isolated from
each other and from the API layer: they communicate through the
runtime EventHub and their status payloads only.
"""
