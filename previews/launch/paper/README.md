# Render Paper Passage

The film uses a textured mesh, shape keys, animated cameras, a model stamp and studio lights in Blender Cycles. The PDF prop and texture share one drawing function. Blender receives the same texture in both formats. The vertical camera and final tabletop layout are composed separately.

Use Python with Pycairo for the print step, Python 3.11 with Blender's `bpy==4.3.0` and `numpy<2` for the shoot, and FFmpeg with libx264 and AAC for finishing. An available OptiX device accelerates rendering. The studio lettering uses the adjacent licensed Instrument Serif font and the system's DejaVu Sans Bold. Run from this directory.

```sh
out="$(mktemp -d)"
python3 print_sheet.py "$out/wide"
uv run --no-project --python 3.11 --with 'bpy==4.3.0' --with 'numpy<2' python shoot.py "$out/wide" --samples 24
python3 finish.py "$out/wide"

mkdir -p "$out/vertical"
cp "$out/wide/paper.png" "$out/vertical/paper.png"
uv run --no-project --python 3.11 --with 'bpy==4.3.0' --with 'numpy<2' python shoot.py "$out/vertical" --portrait --samples 18
python3 finish.py "$out/vertical" --portrait
```

Each directory contains `fox-ferry-paper-passage.mp4`. To check the art direction before a full shoot, pass `--frames 1 64 115 187 214 250` to the renderer. [Reference study and shot list](DIRECTION.md)
