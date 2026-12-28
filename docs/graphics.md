# Graphics

[← Back to the overview](../README.md)

<p align="center"><img src="images/alchemy.webp" alt="Alchemy" width="85%"></p>

Logic Pro draws in three ways: classic drawing with CoreGraphics, layers of QuartzCore, and Metal for meters, analyzers and plug-in windows. All three end in one Direct3D 11 picture.

## From layers to a picture

1. Views draw into bitmaps in the resolution of the screen. Only damaged areas are drawn again.
2. Changed rows are uploaded to textures. Unchanged layers keep theirs.
3. The host composes the layer tree on the graphics card: position, opacity, masks, rounded corners, shadows, filters.
4. The picture is presented as a whole.

**A picture is complete or it is not shown.** That rule removed all flicker while dragging, even though it costs a little speed.

## Metal shaders

A Mac program contains its Metal shaders as compiled AIR, a form of LLVM bitcode. [`tools/air2hlsl.py`](../tools/air2hlsl.py) reads this bitcode and writes HLSL for shader model 5.0.

```mermaid
flowchart LR
  A[metallib in your copy] --> B[AIR bitcode] --> C[air2hlsl.py] --> D[HLSL] --> E[Direct3D compiler] --> F[your graphics card]
```

- The translation happens on your computer during the installation. **No translated shader of Apple is part of this repository or of the release.**
- A construct that the translator does not know is refused with a message. It does not guess.
- The Metal interface (devices, queues, command buffers, encoders, textures) is mapped to Direct3D 11.
- Metal pictures go straight into the composition. They are not copied through the processor.

## Text

Text is set with the real metrics of the font, including kerning and tracking per size, and drawn for the pixel grid of the screen. Windows scaling of 125 or 150 percent gives sharp text, because everything is drawn in real pixels and not enlarged.

## Speed

Measured in December 2026 on the author's PC with a 4K screen at 125 percent.

| Action | Median per picture |
| --- | --- |
| Divider above an editor | 10 to 12 ms |
| Divider in the header | 5.5 ms |
| Divider with automatic track height | about 15 ms |
| Edge of the library | about 18 ms |
| Playhead while dragging | new position every 8 ms |

The edge of the library is the slowest of these, because the whole window is laid out again at each step.
