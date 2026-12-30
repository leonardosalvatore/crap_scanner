# Real colours from the phone's camera, and a demo mode

**Goal:** the phone is fixed to the SR18 and both are moved together. The voxels in front of the camera get the colours of the real room, live. A demo mode shows the same on Android without any sensor.

## The idea
The camera always sits in the same place next to the sensor. So once we know that place, every measured point can be found in the camera's picture by plain geometry: no tracking and no ARCore. The SR18 gives the distance, which also corrects for the camera being some centimetres beside it.

**Low resolution is enough**, as Leonardo suggested. SR18 points are 0.6 degrees apart sideways and about 2.6 up and down. A picture of 640 x 480 has about 6 pixels per 0.6 degrees, so each voxel takes the average of the pixels it covers. The graphics chip does that by itself, with smaller copies of the picture.

**Small pictures often, instead of a photo now and then.** While you move, a photo is out of date at once: turning at 45 degrees per second for one second puts the colours 45 degrees off. A small picture for each turn of the SR18, five per second, costs less than a real photo and always fits.

## What it can and cannot show
- The main camera sees **66 of the 360 degrees**, and 52 up and down if the phone is held sideways. The SR18 measures 48 up and down, so tilted up 16 degrees it just covers it.
- Points outside the camera's view have no colour of their own. They are shown in a dim grey, so that the coloured part stands out.
- The phone may have a wide-angle camera that apps can use. That would cover clearly more than 66 degrees. Step 3 finds out.
- Colours that stay when you turn away need to know how the pair has moved. That is a later project (see below).

## Steps
Each one ends with something you can look at. Steps 1 and 2 need no camera and no sensor.

1. **Demo mode. Built**, works on Linux, not yet tried on the phone. A **Demo** entry in the sensor list, on Android and Linux, with no laptop, sensor or permission needed. It plays the simulated SR18 with the ball going round. The hall is worked out beforehand and shipped with the app, so it starts at once.
2. **Colours in the demo. Works**, Leonardo checked the look on Linux; not yet tried on the phone. The hall is painted, and a new colour mode, **Camera**, shows it through a simulated picture of 640 x 480 with the Pixel 6a's calibration. The camera is fixed and looks along -Y, as the real one will. `test_picture.gd` compares with the true paint: **97% of the voxels in view have the right colour, 99% on the moving ball**. A new picture for each turn takes 0.8 ms on the laptop, on the decoder's thread. Colours are not in recordings yet, that is step 6.
3. **The real camera. Works on the phone** with the live SR18, and Leonardo likes the look, so the camera stays where the app assumes it: 9.6 pictures and 5 turns per second, 59 frames per second with 10 of 712 late, nothing lost. A picture is 109 ms old when it arrives, which step 5 has to make up for. A switch changes to the wide-angle camera (part 3 of camera 0, 94 x 77 degrees), just as fast. Held level, the main camera has 12% of the points in view and the wide one 23%. `PhoneCamera.kt` asks permission, lists the cameras and delivers upright pictures of 640 x 480 with their age and the factory calibration. The SR18 offers the **Camera** colour if the phone has a camera, which is only on while that is chosen and the sensor is live. For now it takes the phone to be level with the sensor. `./android.sh --live` prints how it does, in numbers.
4. **Where the camera sits.** You measure the distance between camera and sensor with a ruler, roughly. Then a setup screen lays the voxels over the camera's picture, and you turn three sliders until edges match. Saved, and only needed again if the mount changes.
5. **Live colours.** Each turn is coloured with the picture taken while the SR18 swept past the camera's view. *You check whether the colours sit on the right things, standing still and moving.*
6. **Finishing.** Keep the pictures in recordings, so that **Play** has colours too. Measure frame rate, lost data and heat with the camera on.
7. **A real demo.** A coloured recording of a real place, made by you, as a second demo in the app.

## Risks
- **Timing:** while turning quickly, a tenth of a second between picture and measurement moves the colours by several degrees. Both have a time stamp, and step 5 lines them up.
- **The mount:** if the phone shifts, the colours shift. One degree is about two columns of voxels.
- **The view:** the phone must not be in the SR18's way, and the SR18 not in the camera's.
- **Edges:** the camera sees slightly behind things that the sensor does not, and the other way round. Expect a thin wrong rim on close objects. The nearer the camera is to the sensor, the thinner.
- **Load and heat:** a small picture five times a second should cost little next to the drawing. Step 6 measures it.
- **Privacy:** pictures stay on the phone. For the Play Store the camera has to be named in the privacy statement, and a real demo must not show people or private things.

## Later, if you like it
**Colours and voxels that stay while you walk**, so that a whole room fills up. For that the app has to work out its own movement from the SR18's turns and motion sensor. This is a much bigger step than everything above. The camera part stays the same for it.

## Decided (30 December 2026)
- The phone is mounted sideways, with a free view past the SR18. Its back camera looks along the SR18's **-Y**. The cable, +Y, points at the user, who looks at the screen and so the same way as the camera.
- In the SR18's axes the camera therefore looks along -Y, the right of the picture is -X, and up is +Z. In Godot's axes: forward +Z, right -X, up +Y. The setup in step 4 only corrects small angles and the distance from this.
- Points outside the camera's view are dim grey.
- **No SLAM yet**: nothing is kept from one turn to the next. Colours and points are only saved, to disk, while **Rec** is on.
