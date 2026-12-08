# lisan icon

The icon combines an ivory waveform and tilted planetary ring on a sage-green tile. The tile’s gradient uses the app’s primary sage green (`#3C644B`) as its reference. The menu bar uses a native template drawing so macOS can display it on light and dark backgrounds.

- Source artwork: [lisan-icon.png](../Sources/VoiceBar/Brand/lisan-icon.png).
- Menu bar and Settings drawing: [BrandIcon.swift](../Sources/VoiceBar/BrandIcon.swift).
- The build script creates the ten standard macOS icon sizes and packages `lisan.icns` automatically. No extra image library is needed.
- macOS System Settings, Finder, and the Dock use the packaged ICNS file. Lisan’s own Settings window and menu bar use the native drawing.

## Generation

The built-in image editor recolored the orange tile and its shading into a sage-green gradient from `#648871` to `#345740`, centered on `#3C644B`. The edit preserves the ivory waveform, orbital ring, and transparent margins. The build uses `sips` to resize the source artwork and `iconutil` to compile the icon set. It decodes the finished ICNS and compares its small standard and Retina images with the resized artwork. The menu bar version is a native drawing based on the seven bars in the artwork.

### Original artwork prompt

> Use case: logo-brand. Asset type: production macOS application icon for lisan, a minimal local voice dictation app inspired by Dune. Create a beautiful crisp, minimal, distinctive square macOS icon, 1024 by 1024 composition. Centered burnt-orange rounded-square tile (#C65D32), taking up about 84% of the canvas with generous transparent outer margins and a soft subtle edge shadow. In the center: a cream-white (#FFF4E6) Saturn-like planet made from exactly nine vertical rounded audio waveform bars, with the outer bars short and the middle bars tallest, so together they form a clean circular globe silhouette. A single thin elegant elliptical orbital ring crosses the waveform globe diagonally, rising from lower-left to upper-right, with a convincing front/back overlap and crisp negative-space separation. The waveform IS the planet body; do not put a waveform inside an otherwise solid planet. Bold balanced graphic geometry, vector-like edge quality, sophisticated Mac utility aesthetic, very restrained warm gradient on the orange tile, mostly flat cream mark with no material texture. The whole planet-and-ring symbol is large and centered with comfortable breathing room. It must read as a waveform planet at small sizes. Exactly one icon, no variations, no presentation board, no text or letters or stars or sparkles or microphone, no mockup, no scenery. Actual transparent pixels outside the rounded tile.

## Preview

Run the UI preview commands in the [developer guide](../DEVELOPMENT.md). The exported `brand.png` shows the actual Settings header and the menu bar mark on light and dark backgrounds.
