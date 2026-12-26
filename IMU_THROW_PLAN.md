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

## Detecting the events, and only big ones
The firmware already measures how quiet the device is: `STILL_ACC_G` is 0.008 g of jitter and
`STILL_GYRO_DPS` 2.5 dps. Everything below is orders of magnitude above that noise, which is the
point of the whole approach.

| Phase | Test | Note |
|---|---|---|
| rest | the existing `still` | gravity reference is refined here |
| push | \|a\| over ~2 g, 50-200 ms | clipped at 4 g today |
| flight | \|a\| under ~0.25 g for over 100 ms | nothing else in normal handling reads 0 g |
| apex | T/2 after lift-off | not measurable directly; the LiDAR's own floor range is a cross-check |
| landing | \|a\| over ~3 g, ending the flight | a catch is softer and may need its own test |

`REST -> PUSH -> FLIGHT -> IMPACT -> REST`, with lift-off taken as the last sample before \|a\|
collapses and landing as the first sample of the spike.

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
1. **`sketches/throw_probe`** (written, not yet run): 16 g at 1 kHz and 1024 dps with both low-pass
   filters off, watching for `REST -> PUSH -> FLIGHT -> IMPACT` and printing the airtime, the apex it
   implies, the push and impact peaks, the spin, and a dump of the samples around the flight. Start
   by dropping the board a few centimetres onto a cushion: does free fall read a clean 0 g, and
   where do the peaks really sit? This sets every threshold above.
2. Airtime against a tape measure: throw it straight up beside a marked wall and compare
   `g T^2 / 8` with where it got to. The LiDAR's own reading of the ceiling is a second, independent
   check.
3. Gyro-only attitude over 1.5 s: spin the board hard by hand and bring it back to where it started.
   However far the filter is out is how far a flight smears the cloud.
4. Only then a real throw, in a room with both the floor and the ceiling in view, and two throws
   compared where they overlap.

## Open questions
- Catch or land? A caught board shows no clean impact, and the catch height is not the launch
  height, which breaks the symmetry the airtime relies on.
- Drag: a light board over 1.4 s is near enough a vacuum parabola, but experiment 2 is what says so.
- Vertical throws only, or integrate the push and allow a lob? A lob buys airtime and coverage.
- Does a throw need the cloud it lands in to be reset, or can the launch point be tied to the pose
  the device already had, so several throws share one frame of reference?
