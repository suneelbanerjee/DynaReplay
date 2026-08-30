# DynaReplay: 3D subject view

The task logic is unchanged. What changed is what the subject looks at: each
MDP state is now a rendered place seen in first person, instead of a coloured
text label.

## Files

| File | Role |
| --- | --- |
| `DynaReplayTask.m` | The task. Same design controls, same MDP, same export. |
| `DynaScene.m` | Geometry, camera, lighting and the transitions between rooms. |
| `DynaTextures.m` | Procedural materials: stone, flagstone, cloth, moss, veins, glows, emblems. |
| `FitDynaReplay.m` | Unchanged model fitting. |

All four go in the same folder. Run `DynaReplayTask` as before.

## Requirements

**Base MATLAB only. No toolboxes, no add-ons, no image files.**

Everything uses core graphics: `surface`, `patch`, `light`, perspective
cameras, texture mapping (`FaceColor = 'texturemap'`) and per-texel alpha.
`dictionary` in the original task already requires **R2022b or newer**, which
is well past what the graphics need.

Specifically *not* required: Image Processing Toolbox (the Gaussian blur and
resampling are done with `conv2` and `interp2`), Computer Vision Toolbox,
Simulink 3D Animation, or any hardware beyond a normal OpenGL-capable GPU.
MATLAB will fall back to software OpenGL on a machine without one; expect
lower frame rates during transitions but no other difference.

## The states

Four families, each with its own palette, material weathering, lighting and
props, and three room types:

| Room type | Used for | Shape |
| --- | --- | --- |
| Vault | root states | long colonnaded hall, runner down the middle, wall lights |
| Gallery | `Out_*_Left` | wide, low, four bays a side, reward on a plinth |
| Spire | `Out_*_Right` | tall and narrow, lit by a shaft from the ceiling |

| Family | Root | Look |
| --- | --- | --- |
| Ember | A | warm sandstone, braziers, hanging banners |
| Cistern | B | cold grey-blue stone, standing water channels, caustics |
| Verdant | C | mossy stone, vines from the cornice, ferns |
| Amethyst | D | dark violet stone, glowing crystal growing from the walls |

Every state also carries a unique emblem on its far wall (a polygon order
crossed with a decoration, twelve variants). That gives each of the twelve
states a signature that is legible at a glance without printing its name.

## The fork is never visible

This is enforced by construction, not by drawing doors somewhere off screen:

* Every room is a **sealed box**: floor, ceiling, and all four walls, with no
  opening, archway or corridor anywhere in the geometry. The "arches" in the
  gallery are solid blocks against a solid wall.
* Leaving is animated as a **turn toward the chosen side and a few steps
  forward**, ending in darkness. The turn only ever reveals more wall.
* A black quad pinned in front of the camera covers the cut, and once it is
  fully opaque the whole room is switched off, so nothing can leak past it.
* Arrival is a walk **out** of darkness into the new room.

So the subject feels transported by the button press, never led by a visible
exit, and the branching structure can only be learned from experience.

## Reward

The payoff appears on the pedestal as a rising swarm of glowing motes. Count,
height, core size and the light it casts all scale with magnitude, so 4 vs 10
vs 15 is felt before the number is read. A stochastic omission draws the
extinguished version: cold grey ash, no glow. The HUD prints `+10` or
`nothing` under it.

## Controls

| Key | Action |
| --- | --- |
| `A` / left arrow | choose Left |
| `D` / right arrow | choose Right |
| space / return | continue to the next trial |
| `P` | presentation mode: hide the experimenter panel, world fills the window |

## Experimenter options

Two new checkboxes under **Display**:

* **Show state names (debug)** — off by default. On, it overlays the place
  name and the underlying state key. Leave it off when running subjects: the
  room is supposed to be the only state cue.
* **Instant cuts** — skips the transition animations. Useful when piloting a
  long block, not for real sessions.

The status line under the buttons always shows the experimenter which state
the subject is in, whether or not labels are on.

## Timing

`Start / Apply Block` builds every room the current design can reach before
the first trial, behind a progress dialog. This is deliberate: building on
first visit would put a variable, state-specific delay on the first
occurrence of each state and contaminate reaction times. Expect a few seconds
once per session.

Transitions are time-based rather than frame-based, so a turn takes 0.26 s and
a walk 0.42 s on any machine; a slow renderer drops frames rather than
stretching the trial. Tune them with `task.Scene.TurnDuration`,
`.WalkDuration`, `.ArriveDuration`, or drop `task.Scene.TextureSize` from 192
if the build is slow.

## Data

`Export Data` writes `PilotData` to the base workspace as before, with one
added column: `RT`, the time in seconds from the choice becoming available to
the button press (`NaN` on forced drop-in trials, which involve no choice).
`FitDynaReplay` indexes columns by name and is unaffected.

## Previewing without running the task

```matlab
DynaScene.demo
```

Walks the camera through all twelve rooms with sample rewards. Useful for
checking the look on the actual presentation display before a session.

To restyle a state, edit the palette block in `DynaScene.spec`; to change what
is in a room, edit `buildHall`, `buildGallery`, `buildShaft` or
`buildMotifProps`.
