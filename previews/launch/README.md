# Fox Ferry launch films

**Paper Passage** is the current 11-second launch film. It was shot in Blender Cycles in landscape and portrait. [Reference films on X and art direction](paper/DIRECTION.md) · [Rebuild the film](paper/README.md)

## Earlier felt harbor cut

A 16-second file handoff, rendered at 30 fps for landscape and portrait. The Send and receipt scenes are motion studies of the app’s controls using a fictional file and device. The harbor scenes use two original generated images of a felt miniature. A displacement shader animates the crossing, including a blink, hull pitch and wave motion. The audio generator produces the score, water, paper and interface cues locally.

### Rebuild the felt harbor cut

From this directory, use Node, npm, Python 3 and FFmpeg with libx264. The finished crossing insert ships in `public/`, so rebuilding the scene in OpenGL is optional.

```sh
npm ci
npm run render
```

The render writes both films and the poster to `dist/harbor/`. Pass an output directory after `npm run render --` to render elsewhere. Set `REMOTION_BROWSER_EXECUTABLE` to use an existing Chromium binary. `npm run studio` opens the editable timeline after `python3 sound.py public` generates the audio.

Edit shot timing and camera framing in `film.jsx`, file and receipt choreography in `ProductShots.jsx`, and the mix in `sound.py`. To rebuild the animated crossing after editing `crossing.frag`, run `bash render-crossing.sh` on Linux with a C++17 compiler, EGL and OpenGL ES 3.

The typography uses Inter and Instrument Serif. Both licenses are beside the fonts in `public/fonts/`.
