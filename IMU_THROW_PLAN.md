# Throw and scan: placing the cloud from the accelerometer

## Context
The viewer places every point by orientation alone: the sensor origin never moves, because position
tracking (`TRACK_POS 0`, serial `t`) drifts far enough to smear the cloud. Hand-held motion is a
long stream of small accelerations, and a small acceleration is indistinguishable from a small tilt,
so double integration has nothing solid to stand on.

A throw is the opposite kind of signal. Leaving the hand, free fall and landing are three
unmistakable events, and between them the path is not integrated at all: it is a parabola, fixed by
physics. The idea is to throw the scanner up, scan on the way, and place the points from the clock
rather than from the accelerometer's small print.

## What the timing alone gives
In free fall the only force is gravity, so with lift-off at t=0

    p(t) = p0 + v0 t - 1/2 g t^2

For a throw that lands at the height it left (a throw caught in the same hand, near enough), the
airtime T fixes the rest:

    v0 = g T / 2      apex at T / 2      apex height = g T^2 / 8

| Airtime | Launch speed | Apex |
|---|---|---|
| 1.0 s | 4.9 m/s | 1.23 m |
| 1.2 s | 5.9 m/s | 1.77 m |
| 1.4 s | 6.9 m/s | 2.40 m |

The clock is the only thing measured. On a 1.2 s throw an event timed 10 ms late costs
`g T / 4 = 2.9 cm` of apex height, and the accelerometer already runs at 250 Hz (4 ms), so the
height is good to about a centimetre. Nothing in there depends on the accelerometer's scale,
bias or temperature.

What the timing does **not** give is the horizontal part: a parabola leaning 1 m/s sideways has the
same airtime as a vertical one. Either the throw is vertical and the lean is accepted as error, or
the launch push is integrated — it is short (~0.15 s) and violent, so its integration error is far
smaller than a hand-held sweep's, but see the range limit below.

## What `throw_probe` measured (26 Dec 2026, three flights)

Three hand throws, caught by hand, at 16 g / 1024 dps with the filters off. The sketch sustained
700-760 Hz against the 1 kHz ODR, so every edge below is timed to about 1.4 ms, which on a half
second throw is 4 mm of height: timing is not the limit.

| | throw 1 | throw 2 | throw 3 |
|---|---|---|---|
| airtime | 0.375 s | 0.557 s | 0.539 s |
| apex, if caught level | 0.17 m | 0.38 m | 0.36 m |
| push peak | 2.5 g over 101 ms | 2.6 g over 142 ms | 2.8 g over 130 ms |
| \|a\| in free fall | 0.014-0.125 g | 0.021-0.109 g | 0.009-0.191 g |
| spin in free fall | 290-414 dps | 86-190 dps | up to 475 dps |
| impact | 4.3 g | 10.4 g | 8.1 g, peaking 46 ms after contact |

**Free fall is unmistakable.** 9 to 45 mg for most of a flight, against 1000 mg at rest. Detecting
it needs no cleverness at all, and the 0.25 g threshold had a five- to twenty-fold margin.

**But free fall is not 0 g, and that is the finding that matters.** The IMU does not sit on the
centre of mass the board spins about, so in free fall it reads the centripetal `w^2 r`. Fitting
`r` from throw 3 gives 39 mm, which already explains its 0.19 g peak at 1.3 turns a second - 76% of
the way to the threshold - and predicts **1.26 g at the gyro's 1024 dps ceiling**. A briskly
spinning throw would not register as free fall at all. The test has to be on `|a + w x (w x r)|`
with `r` calibrated per board, not on `|a|`. The upside: `r` is a fixed body-frame vector, the
probe fits it from any flight, and the same correction makes the position during flight exact
rather than approximate.

**The catch, not the release, is where the airtime goes wrong.** The release is a 100 ms ramp from
2.5 g down to nothing, but the final crossing out of 1 g into free fall is sharp. The landing is
the opposite: 46 ms from first contact to the 8 g peak in throw 3. Timing the landing at the 3 g
spike, as the probe first did, stretched the airtime by that ramp and the apex with it - 0.42 m
against 0.36 m, a 13% error. Both ends of a flight now have to be taken at the edge of the
free-fall band, with the spike demoted to merely confirming that the contact was real.

**The spin is not the obstacle it looked like.** A deliberate straight-up throw turns at 0.25 to
1.3 turns a second in flight; the 977 and 734 dps readings in the logs were the *hand catching it*,
not the flight. 1024 dps is enough for a controlled throw - the centripetal problem above bites
long before saturation does.

**Both peaks clear the scanner's 4 g range.** Pushes measured 2.5-2.8 g and catches 4.3-10.4 g, so
throw mode must widen the range as planned, while 16 g was never close to running out.

**Unresolved: the absolute height.** Throw 3 read a 0.36 m apex where the thrower judged about
0.6 m. A catch made above the release point shortens the airtime and under-reads the apex, which is
the likely cause, but only experiment 2 below - a drop from a measured height, where the airtime
means `h = g T^2 / 2` and nothing depends on symmetry - can separate that from an error in the
method. That is the next thing to run, and until it passes, none of these heights are trustworthy
in absolute terms.

A gyro bias of about 7 dps shows at rest, uncalibrated: 4 degrees over a half-second flight. The
scanner firmware already learns and removes it, but `throw_probe` does not, so experiment 3 must
use the calibrated bias to mean anything.

## Detecting the events, and only big ones
The firmware already measures how quiet the device is: `STILL_ACC_G` is 0.008 g of jitter and
`STILL_GYRO_DPS` 2.5 dps. Everything below is orders of magnitude above that noise, which is the
point of the whole approach.

| Phase | Test | Measured |
|---|---|---|
| rest | the existing `still` | 0.99-1.01 g, gyro bias ~7 dps |
| push | \|a\| over 2 g for 50-200 ms | 2.5-2.8 g over 100-142 ms |
| flight | the centripetal residual under 0.25 g for over 80 ms | 9-45 mg typical, 191 mg at 1.3 turns/s |
| apex | T/2 after lift-off | not measurable directly; the LiDAR's own floor range is a cross-check |
| landing | leaving the free-fall band, confirmed by a spike over 3 g | catch ramps take up to 46 ms to peak |

`REST -> PUSH -> FLIGHT -> CONTACT -> REST`. Lift-off is backdated to where \|a\| first fell into
the free-fall band and landing to where it first left it, so neither the release ramp nor the catch
ramp is counted as flight. The free-fall test is on the residual after the gyro's predicted
`w x (w x r)` is taken out, not on \|a\| itself - see what the probe measured, above.

## Hardware limits, from the current firmware
- `configAccelerometer(ACC_RANGE_4G, ACC_ODR_250Hz)`: a throw's push and its landing both go past
  4 g and clip. Detection survives clipping, integrating the push does not. Throw mode should raise
  the range to 8 or 16 g, at the cost of a coarser gravity reference for the Mahony filter.
- `configGyroscope(GYR_RANGE_512DPS, ...)`: 512 dps is 1.4 turns a second, which a tumbling board
  passes easily. Over the range the gyro saturates, the orientation is lost mid-flight, and with it
  every ray's direction. Throw mode wants the sensor's widest, `GYR_RANGE_1024DPS` - and that is
  only 2.8 turns a second, so a throw may have to be a gentle lob rather than a spinning one. How
  much spin a throw actually has is the first thing `throw_probe` answers.
- **No gravity reference exists in free fall.** The Mahony filter must drop to gyro only (KP = 0)
  between lift-off and landing, or it will steer the attitude towards a 0 g vector, and re-acquire
  once the device is at rest again.
- Points per throw: a LiDAR frame is 20 rays at roughly 30 Hz, so a 1.2 s flight is about 36 frames,
  some 700 points. One throw is a sparse snapshot from one arc; a room takes several.
- `RETAIN_SEC 10`: the cloud is a rolling 10 s window, so a session of throws has to be streamed to
  the viewer (which keeps its own, larger cloud) or the window raised.
- Spin smears a frame: at 2 turns a second the board rotates 24 degrees during one 33 ms frame, so
  each ray wants the orientation of its own instant, not the frame's. Worth checking whether the
  NOVA20 reports per-ray timing, and interpolating across the frame if not.

## Firmware sketch (`sketches/nova20_cloud/`)
- **New `throw.h`**: the state machine, the event times, the resulting parabola and the apex it
  implies. Pure arithmetic on samples handed to it, so it can be tested off the device.
- **`nova20_cloud.ino`**: serial `T` toggles throw mode — raise both ranges, freeze `gravWorld` and
  the Mahony gain during flight, and drive `sensorPos` from the parabola instead of the double
  integration. Points captured outside a flight keep today's behaviour.
- **`stream.h`**: the POSE frame already carries flags, so add one for "in flight". A throw summary
  (lift-off ms, landing ms, airtime, apex) is worth its own small packet.
- The landing is a real impact: a reading at the top of the range is also a crash detector. Stop
  recording, keep the cloud, say so on screen.

## Viewer sketch (`godot/src/`)
- Draw the arc the points came from, with the apex marked, so a bad throw is obvious.
- Panel: throws so far, last airtime and apex, next to the scan rate.
- Colour the points by which throw they came from, to see whether two throws agree where they
  overlap. That overlap is the real test of the whole idea.

## Experiments first, in this order
1. ~~`sketches/throw_probe`: where do the peaks really sit, and is free fall clean?~~ **Done**, see
   the measurements above. It answered more than it was asked: the free-fall floor is centripetal,
   not zero, and the catch ramp is where the airtime leaks away.
2. **Next, and the one that decides everything: a drop from a measured height.** Release it from
   rest - no push - a measured 60 cm above a cushion, and compare the airtime with
   `T = sqrt(2h/g)` (0.35 s from 60 cm). A drop needs no symmetry assumption, so if this agrees the
   clock is sound and the 0.36 m-against-0.6 m disagreement above belongs to the catch, not the
   method. The probe now prints the drop reading as well as the throw one. Then repeat as a throw
   beside a marked wall, and against the LiDAR's own reading of the ceiling.
3. Gyro-only attitude over 1.5 s: spin the board hard by hand and bring it back to where it started.
   However far the filter is out is how far a flight smears the cloud.
4. Only then a real throw, in a room with both the floor and the ceiling in view, and two throws
   compared where they overlap.

## Open questions
- Catch or land? Measured: a catch ramps up over tens of milliseconds and its height is whatever the
  hand happened to be at, which is the prime suspect for the apex reading low. Landing on a cushion
  at a known height may be the only honest way to end a flight.
- How is `r`, the IMU's offset from the centre of mass, best pinned down? Fitting it per flight
  works but mixes in the angular acceleration term; a few deliberate spins in free fall, or one
  fit over several flights, would be steadier.
- Drag: a light board over 1.4 s is near enough a vacuum parabola, but experiment 2 is what says so.
- Vertical throws only, or integrate the push and allow a lob? A lob buys airtime and coverage.
- Does a throw need the cloud it lands in to be reset, or can the launch point be tied to the pose
  the device already had, so several throws share one frame of reference?
