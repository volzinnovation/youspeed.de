# Silent lane-departure diagnostics v1

`LaneDepartureEvaluator` and `LaneDepartureMotionHistory` have matching Swift and
Kotlin implementations. They produce diagnostic data only. No driver audio,
haptic, notification or warning is authorized by an evaluation result.

## Evidence and output contract

All x/y coordinates are normalized in the same upright, uncropped camera image,
with a top-left origin. Boundary endpoints, an optional vehicle footprint and the
camera reference must describe the same image row. The row is restricted to
0.50–0.98 of image height. A sample must contain fresh observed boundaries from
its capture; held, extrapolated or interpolated overlay lines do not qualify.

The caller supplies an explicit context key for the capture session, image
resolution, orientation/image transform and calibration revision. Any context
change discards confirmation and cooldown state. The motion history must also be
reset when the capture/sensor clock or session changes. Both helpers require
serial access by their caller.

| Available evidence | Result basis | Permitted interpretation |
| --- | --- | --- |
| Unverified road mask + same-row camera reference | `image_road_edge` | Image reference is near/outside a road-envelope edge; a persistent result remains a **candidate**. |
| Verified road envelope + verified projected vehicle footprint + confidence >= 0.7 | `verified_road_edge` | A persistent footprint crossing is a road-edge departure diagnostic. |
| Verified ego-lane boundaries + verified projected vehicle footprint + confidence >= 0.7 | `verified_ego_lane` | A persistent footprint crossing is an ego-lane departure diagnostic. |
| Unverified ego lane, missing/uncertain geometry or motion | `unavailable` | Abstain with an explicit reason. |

An Intel road mask is a road envelope. A visually calibrated camera midpoint is
an image reference. Neither establishes the actual ego lane or vehicle width.
Current visual calibration does not establish metric geometry; there is no
time-to-line-crossing (TLC), meter clearance or collision-risk estimate.
`verified` must only be supplied after separately validated boundary identity and
vehicle projection. It is not a switch for treating an overlay as ground truth.

Unknown confidence is represented by `nil`/`null`, not a fabricated score.
Unverified road-envelope diagnostics accept a structurally valid outline without
model confidence. A present nonfinite or out-of-range confidence is rejected.
An image reference inside the road returns `unknown` with
`image_reference_within_road`, not a claim that the vehicle is inside its lane.

Every evaluation contains `mode = silent_diagnostic`, `status`, optional `side`,
`basis`, `reason`, `shouldLogEvent`, `persistenceSeconds` and `supportingFrames`.
Swift encodes enum raw values; Kotlin consumers use `rawValue` for identical log
strings. `shouldLogEvent` controls a diagnostic log event only. Suppressed
evaluations remain useful for logging coverage by `reason` and `basis`.

## Motion and temporal gates

All timestamps use a common monotonic clock. Samples with future, duplicate or
regressing capture timestamps abstain. Maximum frame age is 0.30 s; a frame gap
above 0.35 s breaks persistence. Motion evidence older than 1.5 s abstains.
Eligible speed is 5–80 m/s, heading/course accuracy is 0–15 degrees, absolute
course turn rate is at most 8 degrees/s and measured camera stability is required.
Missing motion or camera stability is unknown, not assumed stable.

`LaneDepartureMotionHistory.recordFix(timeSeconds, speed, course, courseAccuracy)`
stores bounded GPS history; `recordRotation(timeSeconds, rateDegreesPerSecond)`
stores measured three-axis angular-speed magnitude. `motion(at:)`/`motion(at)`
selects only causal data. It requires two valid GPS fixes 0.2–2 s apart, the latest
no more than 1.1 s old, and a gyro sample no more than 0.35 s old. Course delta
wraps at north. Camera stability requires angular speed <= 5 degrees/s for at
least 0.3 s with at least three readings and no gap above 0.15 s. High rotation or
stability warmup returns `cameraStable = false`; unavailable/invalid data returns
no motion sample. A returned motion timestamp is the oldest supporting sample,
so the evaluator's 1.5 s evidence-age gate can conservatively suppress a result
even when the latest fix itself is recent. Sparse GPS can reduce coverage.

GPS storage is bounded by 6 s/64 records, gyro storage by 2 s/128 records. A clock
regression resets the affected stream. Invalid readings cannot be skipped in
favor of older, convenient valid data.

Candidate sides must agree across at least four eligible frames and 0.6 s.
Verified footprint crossing requires an image-space margin of 0.01; unverified
reference proximity uses 5% of the observed road-envelope width. Geometry jumps
over 0.12 image width or 0.02 image height reset confirmation. These are engineering
defaults for diagnostics, not empirically validated accuracy or safety thresholds.

Only one event is logged per episode. Missing detections reset confirmation but
preserve that latch. Rearming requires at least three clear-interior observations
over 0.5 s, and an additional global 5 s event cooldown still applies. Clear
interior uses 0.02 image-width footprint clearance or 10% road-envelope reference
clearance. Changes of side or evidence basis restart confirmation.

## Validation and limits

`LaneDepartureEvaluatorTests`/`LaneDepartureEvaluatorTest` contain 13 mirrored
cases; `LaneDepartureMotionHistoryTests`/`LaneDepartureMotionHistoryTest` contain
7. They exercise verified versus unverified boundaries, left/right events,
unknown confidence, invalid inputs, stale/future data, speed/turn/camera gates,
context changes, geometry discontinuities, persistence, dropout latching,
rearming, cooldown, causal motion selection, gyro stability and course wrap.
These are synthetic contract tests and do not read holdout data or recordings.

Passing these tests does not establish lane-departure detection accuracy or the
200 ms capture-to-both-detectors performance target. Those require separate
development-clip review and measured end-to-end app timing. The current result
must remain silent while diagnostic precision, coverage and context-specific
failure modes are evaluated.
