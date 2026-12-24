# Owlid character artwork

She keeps watch beside a closed Mac. When you return, she raises one hand and gives two small waves. After a while she tilts her head as if she heard something and blinks once. When sleep is allowed, she rests her face on her sleeve and her ahoge rises and falls with each breath.

## Design

The short feather tufts with two pale spots, heart-shaped cream sidelocks, and crescent ahoge define both proportions. The small crescent and four-point star at the collar echo the ahoge. The dark brown panels at the sides of the capelet come from layered flight feathers. There are no extra wings at the waist. The chibi version keeps a round face and higher eyes. The normal proportion uses wide almond-shaped eyes. The artwork is based on the approved Owlid V7 face and was drawn with image-generation tools. Some views have small hand-drawn differences in hair strands and clothing folds.

| File | Contents |
|---|---|
| `Chibi.png` | Three-head-tall front, side, and back views with smiles, sleep poses, and clothing details |
| `Standard.png` | Normal-proportion turnaround with portrait, collar pin, ear feathers, and color swatches |
| `Portraits.png` | Transparent full-body art in both proportions |
| `Expressions.png` | Eight normal-proportion expressions |
| `Motion.png` | Chibi motion drawings arranged as a 4 × 4 sheet |
| `Breathing.png` | Eight independent breathing drawings arranged as a 4 × 2 sheet |
| `Wake.png` | A 10 × 7 motion sheet covering the head lift, open eyes, smile, raised hand, and wrist turn |
| `Rest.png` | A 13 × 19 sheet of 224-pixel cells covering idle, sleep, and breathing |
| `WakeSources/` | Eye-opening storyboards, sleeve references, a winking portrait, and generation prompts |
| `Prompts.txt` | Reference order and generation prompts for the six original sheets |

The motion sheets are read row by row from left to right. `Wake.png` uses the new drawings and Motion frames 00 and 03 through 06, aligned to the sleeve baseline and interpolated offline with RIFE 4.9. Frames 38, 44, 54, 60, and 70 show the open eyes, smile, raised hand, forward-facing palm, and outward wrist turn. `Rest.png` uses the Motion blink and side-ear expressions, the winking portrait and head-lift storyboard from `WakeSources`, and the eight breathing drawings. The sources are aligned to the sleeve baseline, interpolated with RIFE 4.9, and sampled into the final sprite sheet. Frame numbers below start at 1.

| Frames | Action |
|---|---|
| 1–52 | A gentle head tilt, return to center, and one-eye smile |
| 53–58 | Blink, with the opening played in reverse |
| 59–138 | Slowly close the eyes and settle onto the sleeve |
| 139–247 | One 216-frame inhale-to-exhale cycle |

## Playback in the app

| State | Motion |
|---|---|
| Awake | After the interface opens, she raises a hand, waves, and lowers it over about two seconds. She then repeats a blink, listening tilt, one-eye smile, and quiet idle every 12 seconds. |
| Transition | Waking starts with a head lift and open eyes over about 0.63 seconds, followed by the greeting. Going to sleep first lowers the hand or returns the head to center, then settles face-down over 1.35 seconds. The first Z appears after the cheek reaches the sleeve. |
| Sleep allowed | Her arms overlap and her cheek moves with the breath. One cycle takes about 3.6 seconds, with the Z drifting to the upper right. |
| Reduced motion | The app shows a still open-eye smile or a still face-down sleep pose. |

Wake, wave, idle, sleep, and breathing are scheduled at 60 frames per second. Held poses keep the same frame. The wrist return and arm lowering reuse the same image sequence in reverse. The interpolated frames are stored in `Wake.png` and `Rest.png`, so the build and the app do not need a model.

The app selects the expression from the **Keep awake with lid closed** setting. Both light and dark appearances support both states. The animation pauses during actual system sleep.

Running `./build.sh` uses the macOS image frameworks to convert the source art into transparent frames sampled at 68 × 68 and 112 × 112. When updating a source layout, check the crop baseline in `Artwork/Sprites.swift` and the frame order in `Owl.swift`. To export transparent frames and sprites again, run this command from the repository root.

```sh
swift Artwork/Sprites.swift .build/OwlidV7 --originals
```
