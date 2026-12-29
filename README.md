<h1 align="center">Caustics</h1>

<p align="center">A deterministic pure Ruby path tracer and teaching example.</p>

<p align="center">
  <a href="https://rubygems.org/gems/caustics"><img src="https://badge.fury.io/rb/caustics.svg" alt="Gem Version"></a>
  <a href="https://rubygems.org/gems/caustics"><img src="https://img.shields.io/gem/dt/caustics?label=downloads" alt="Downloads"></a>
  <a href="https://www.ruby-lang.org/"><img src="https://img.shields.io/badge/ruby-%3E%3D3.1-CC342D?logo=ruby&amp;logoColor=white" alt="Ruby Version"></a>
  <a href="LICENSE.txt"><img src="https://img.shields.io/badge/license-MIT-750014.svg" alt="License"></a>
</p>

[Features](#features) · [Installation](#installation) · [Quick Start](#quick-start) · [Engines](#engines)

***

Caustics is a small ray tracer for experimenting with cameras, materials, textures, acceleration, and renderer backends. The Ruby engine is the reference implementation; optional RLSL and Metal engines render the same scenes many times faster.

## Features

- Rays, spheres, planes, triangles, quads, indexed meshes, and a BVH accelerator.
- OBJ, glTF, STL, PLY, and 3MF models with their materials, through optional Riggle.
- Normal maps, which make flat triangles look rough, dented, or studded.
- Lambertian, metal, glossy, dielectric, emission, checker, image, and Perlin textures.
- A panorama as background and light, also in HDR (`.hdr`).
- Fog that hides distant things.
- Depth of field, deterministic per-pixel sampling, and an accumulator.
- A denoiser for images with few samples.
- Process-parallel rendering where <code>fork</code> is available.
- Interactive preview with progressive sampling.
- Ruby, rlsl C, and Metal command-line engines.

## Installation

Add Caustics to your Gemfile:

~~~ruby
gem "caustics"
~~~

Then run:

~~~sh
bundle install
~~~

Or install the released gem:

~~~sh
gem install caustics
~~~

### Requirements

- Ruby 3.1 or newer.
- The `:rlsl_c` engine requires [RLSL](https://github.com/rbgfx/rlsl) 1.0.1 or newer, and 1.1.0 or newer for image and noise textures.
- The `:metal` engine requires RLSL (1.1.0 or newer for meshes and textures), [Metaco](https://github.com/rbgfx/metaco) 0.3.0 or newer, and macOS with a Metal-capable device. Metaco 0.6.0 and older show a window while the engine works.

## Quick Start

Render the included scene:

~~~sh
caustics render scenes/weekend.rb --size 400x225 --spp 16 -o out.png
caustics render scenes/weekend.rb --size 400x225 --spp 16 --progress-gif -o progress.gif
caustics render scenes/glass.rb --turntable 48 --spp 64 --engine rlsl_c -o turn.gif
caustics preview scenes/weekend.rb --size 400x225 --spp 16 -o preview.png
~~~

`render` and `preview` also take a model instead of a scene, and put it on a white floor below
a lamp. OBJ, glTF, STL, PLY, and 3MF files need the optional
[Riggle](https://github.com/rbgfx/riggle) gem, 3MF files its next version. `--up z` puts a
model for a 3D printer on its feet:

~~~sh
caustics render robot.glb --size 800x600 --spp 64 -o robot.png
caustics render bracket.stl --up z --turntable 36 --spp 32 -o bracket.gif
~~~

`Caustics::Scene.studio("robot.glb")` returns that scene in Ruby, to add more shapes or to
change its camera.

The gem includes `scenes/weekend.rb`, `scenes/cornell.rb`, `scenes/glass.rb`, and
`scenes/shader.rb`. The command finds them from any directory. `preview` opens a window
and needs the optional [RBGL](https://github.com/rbgfx/rbgl) gem. With `--engine rlsl_c`,
the picture gets clear much sooner. `--backend terminal` shows the preview in the terminal,
also over SSH, and needs Termvas and RBGL 1.5.0 or newer. The arrow keys turn the camera
around its target. When you close the window, the command prints the last place of the
camera, to copy into the scene.

`caustics --help` lists every option. `render` uses all processors, and `--workers 1` only one. In a terminal, `render` shows the progress
and the remaining time of the Ruby engine.

`-o -` writes a PNG to the standard output. `caustics render scenes/glass.rb -o - | termvas view -`
shows it in the terminal with [Termvas](https://github.com/rbgfx/termvas).

`--progress-gif` writes a cumulative frame after every sample. `--turntable 48` lets the camera go around its target once, in 48 frames and four seconds. Install the optional [Flipbook](https://github.com/rbgfx/flipbook) gem to use them.

In Ruby, `scene.camera.around(30)` returns a camera that has gone around the target by 30
degrees, and `raised(10)` one that is 10 degrees higher. Assign it with `scene.camera =`.

Use the Ruby API directly:

~~~ruby
require "caustics"

scene = Caustics::Scene.build do
  sphere center: [0, 0, 0], radius: 0.5,
         material: lambertian([0.8, 0.2, 0.2])
end

Caustics.render(scene, width: 320, height: 180, spp: 16, workers: 4).write("out.png")
~~~

Pass `progress:` to follow a long render. It is called with the number of
finished rows and the number of all rows:

~~~ruby
Caustics.render(scene, width: 320, height: 180, workers: 4,
                progress: ->(completed, total) { puts "#{completed}/#{total}" })
~~~

The camera follows the proportions of the image. Pass `aspect:` to `camera` to
fix them instead.

Add an OBJ or glTF model with `model`. It places every mesh of the file with its
colors, textures, metals, and lamps. This needs the optional
[Riggle](https://github.com/rbgfx/riggle) gem, version 0.2.0 or newer. Version 0.3.0
or newer also reads STL and PLY files, and the next version of Riggle reads 3MF files:

~~~ruby
SCENE = Caustics::Scene.build do
  camera from: [0, 3, 8], to: [0, 1, 0], fov: 40
  model "room.glb"
end
~~~

Pass a loaded Riggle scene instead of a path to choose how to load the file, to
render one pose of an animation, or to use a camera of the file:

~~~ruby
require "riggle"

room = Riggle.load("room.glb", normals: :smooth)
view = room.cameras.first
scene = Caustics::Scene.build do
  camera from: view.position, to: view.target, up: view.up, fov: view.fov * 180 / Math::PI
  model room
end
~~~

Riggle 0.5.0 or newer also reads the lights of a glTF file. They have no size, so put a
small glowing sphere in the place of each point light or spotlight:

~~~ruby
exposure = 0.05
radius = 0.03
room.lights.reject { |light| light.type == :directional }.each do |light|
  brightness = exposure * light.intensity / (Math::PI * radius**2)
  scene.sphere center: light.position, radius: radius,
               material: scene.diffuse_light(light.color.map { |value| value * brightness })
end
~~~

The files give the brightness of real lamps, so change `exposure` until the image is
neither dark nor white. A sphere shines to all sides, also in the place of a spotlight.

Pass `position:`, `scale:`, and `rotation:` to place the model. The rotation is in degrees
around the X, Y, and Z axis, in this order. Use the bounds of the file to give it a size:

~~~ruby
statue = Riggle.load("statue.obj")
scene.model statue, position: [0, 1, 0], rotation: [0, 45, 0], scale: 1 / statue.bounds.radius
~~~

`model "statue.obj", material: dielectric(1.5)` replaces the materials of the file.
Otherwise these parts of a file show in the image:

- Vertex colors, and the base color with its texture.
- Metal and its roughness, with the texture that tells metal from paint. Other surfaces
  are matte, however smooth the file makes them.
- Emission. A material with an emission texture lights the scene where the texture is not
  black. Rays find that light only by chance, so it needs more samples than a lamp in one color.
- Transparency. `MASK` and `BLEND` materials of glTF files and the opacity of OBJ files let
  a part of the rays pass. Riggle 0.3.0 or newer also reads the glass of glTF files
  (`KHR_materials_transmission`), which refracts light.
- Normal maps, with Riggle 0.9.0 or newer.

A model texture that is missing or that
[Tessel](https://github.com/rbgfx/tessel) cannot decode is left out.

Add your own triangles with `mesh`. Positions can be arrays or point objects that
respond to `to_a`. Pass `normals:` for smooth shading and `uvs:` to wrap an image
texture around the mesh, one entry per position. Triangles without area are
skipped:

~~~ruby
scene.mesh positions: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], indices: [0, 1, 2, 0, 2, 3],
           uvs: [[0, 1], [1, 1], [1, 0], [0, 0]],
           material: scene.lambertian(scene.image_texture("poster.png"))
~~~

Pass `colors:` for one color per position, which multiplies the color of the material.
`opacity:` is a number from 0 to 1, or an image texture whose alpha cuts shapes such as
leaves out of the triangles.

`normal_map:` takes an image texture that tilts the surface at each point, so that a flat wall
shows its bricks. The red, green, and blue of each pixel tell how far the surface faces to the
right of the image, to its top, and away from the wall, as in glTF. It works with every material
and needs `uvs:`. `retouch bricks.png normalmap` of [Retouch](https://github.com/rbgfx/retouch) makes
such an image from a picture of heights. `NormalMap` makes the bumps weaker, stronger, or, below zero, into dents:

~~~ruby
bumps = scene.image_texture("bricks_normal.png")
scene.mesh positions: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], indices: [0, 1, 2, 0, 2, 3],
           uvs: [[0, 1], [1, 1], [1, 0], [0, 0]], material: scene.glossy([0.6, 0.2, 0.1]),
           normal_map: Caustics::NormalMap.new(bumps, strength: 0.5)
~~~

`metal` and `diffuse_light` accept textures too. `image_texture` multiplies the image by an optional
`tint:` color.

UV coordinates start at the top left of the image, as in glTF. Without `uvs:`, and on every
other shape, an image texture is projected along the Y axis with `scale` pixels
per unit.

`wrap: true` puts an image around a sphere, for example a map of the world that is twice as
wide as high. The center of the map faces the Z axis, and `rotation:` turns it:

~~~ruby
scene.sphere center: [0, 1, 0], radius: 1, wrap: true, rotation: [0, -140, 0],
             material: scene.lambertian(scene.image_texture("earth.png"))
~~~

Such a sphere also takes a `normal_map:`, for example for mountains or craters.

### Shapes, materials, and light

| Shapes | Materials | Textures for `lambertian`, `metal`, `glossy`, and `diffuse_light` |
| --- | --- | --- |
| `sphere center:, radius:, wrap: false` | `lambertian(color)` | `checker(color, color, scale: 1)` |
| `plane point:, normal:` | `metal(color, fuzz: 0)` | `noise_texture(scale: 1)` |
| `triangle a:, b:, c:` | `glossy(color, fuzz: 0)`, such as plastic, varnish, or porcelain | `image_texture("file.png")` |
| `quad a:, b:, c:, d:`, by corners in order | `dielectric(1.5, tint: color)`, by refractive index | |
| `box center:, size:, rotation: [0, 0, 0]`, turned by degrees | `diffuse_light(color)`, a lamp | |
| `cylinder from:, to:, radius:`, by the centers of its ends; `to_radius: 0` for a cone | | |

A color is red, green, and blue light from 0 to 1, or a name or hexadecimal digits, as in
`lambertian("tomato")` and `lambertian("#ff6347")`, for the color as other programs show it.
Half of the light, `[0.5, 0.5, 0.5]`, looks like `"#b4b4b4"`.

Leave a gap of 0.002 or more between glass and the floor below it. If the camera is closer than 1
to its target, the gap can shrink with this distance. If both have a side at
the same height, rounding decides which one the light meets, and the engines differ.

The sky lights a scene by default. Turn it off to light a room with lamps, as
`scenes/cornell.rb` does. A lamp may be brighter than 1:

~~~ruby
SCENE = Caustics::Scene.build do
  camera from: [0, 1, 5], to: [0, 0.5, 0], fov: 40, aperture: 0.1, focus_distance: 5
  background sky: false
  plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.7, 0.7, 0.7])
  sphere center: [0, 0.5, 0], radius: 0.5, material: metal([0.9, 0.7, 0.4], fuzz: 0.1)
  quad a: [-1, 3, -1], b: [1, 3, -1], c: [1, 3, 1], d: [-1, 3, 1], material: diffuse_light([6, 6, 5])
end
~~~

Pass `exposure: 2` to `camera` for an image that shows all light twice as bright, or
`exposure: 0.5` for half, without a change to the lamps and the sky.

Pass a color as `sky:` for a sky that is the same everywhere, or two colors for one that
blends from straight below to straight above, for example for a sunset:

~~~ruby
background sky: [[0.9, 0.5, 0.3], "midnightblue"]
~~~

`fog` hides things the more, the farther away they are. At the distance `visibility:`, a
twentieth of their light is left. The fog fills the whole scene, so no sky is visible behind
it, and its color takes the place of the light from the sky. A dark color suits a night with
lamps:

~~~ruby
SCENE = Caustics::Scene.build do
  camera from: [0, 1.2, 4], to: [0, 0.6, -4], fov: 50
  fog "#d7dee4", visibility: 14
  plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.6, 0.6, 0.6])
  8.times { |row| sphere center: [row.even? ? -1 : 1, 0.6, 1 - row * 2], radius: 0.6, material: lambertian("tomato") }
end
~~~

Pass a panorama as `sky:` to show it behind the scene, in mirrors, and in glass, and to
light the scene with it. It is an image of all directions, twice as wide as high, whose
center lies along the negative Z axis. Use one that is at least 4,000 pixels wide if the
camera sees it. A `tint:` above 1 makes it brighter:

~~~ruby
SCENE = Caustics::Scene.build do
  camera from: [0, 1, 5], to: [0, 0.5, 0], fov: 40
  background sky: image_texture("meadow.png", tint: [1.5, 1.5, 1.5])
  sphere center: [0, 0.5, 0], radius: 0.5, material: metal([0.9, 0.9, 0.9])
end
~~~

A PNG cannot store a sun that is brighter than a white wall, so it casts no shadows. Use an
HDR panorama in the Radiance format (`.hdr`) for daylight, as many websites offer them.
`tint:` then sets the exposure:

~~~ruby
background sky: image_texture("meadow_2k.hdr", tint: [0.5, 0.5, 0.5])
~~~

`image_texture` reads these files for every material, for example for a lamp with
`diffuse_light`. OpenEXR files (`.exr`) are not supported.

Diffuse surfaces look at the sun, windows, and other parts of a panorama that are much
brighter than the rest, so such scenes need no more samples than those with a lamp. Finding
these parts takes up to about a second.

A lamp lights diffuse surfaces directly, so 16 samples per pixel already give a clear
image. The light that a lamp sends through glass or over a mirror needs many more, and
leaves bright specks until then. A lamp shines to both sides, so put one below a ceiling
close to it, with a gap of about 0.005. In a wider gap it lights a bright rim on the ceiling,
which adds specks to the whole room. `aperture` blurs everything that is not
`focus_distance` away from the camera.

Pass `clamp:`, or `--clamp` on the command line, to limit the brightness of the specks:

~~~ruby
Caustics.render(scene, width: 320, height: 180, spp: 16, clamp: 2)
~~~

This removes real light. With `clamp: 2`, `scenes/cornell.rb` needs about a quarter of the
samples for the same noise, but is 4.5% darker. The bright spot below a glass ball nearly
disappears. Direct light and lamps that the camera sees in a mirror keep their brightness.
A lower limit removes more. Leave it out for a final image.

### Motion blur

`Accumulator` averages the light of images. With pictures of several moments, things that move are blurred, as
in a photo with a long exposure. This works for all shapes and for the camera:

~~~ruby
pictures = Caustics::Accumulator.new(320, 180)
images = 16.times.map do |step|
  scene = Caustics::Scene.build do
    camera from: [0, 1, 6], to: [0, 0.6, 0], fov: 35
    plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian("#8d99ae")
    sphere center: [-1.2, 0.6, 0], radius: 0.6, material: metal("gold")
    sphere center: [0.8 + step * 0.05, 0.6, 0], radius: 0.6, material: lambertian("tomato")
  end
  pictures.add(Caustics.render(scene, width: 320, height: 180, spp: 8, workers: 4, seed: step))
end
images.last.write("blur.png")
~~~

### Smoother images from few samples

Pass `denoise: true`, or `--denoise` on the command line, to smooth the noise that is left:

~~~ruby
Caustics.render(scene, width: 320, height: 180, spp: 8, workers: 4, denoise: true).write("out.png")
~~~

It averages neighboring pixels that show the same surface, so edges and textures stay
sharp. In our test scenes, the error was as small as that of a render with two to thirteen
times the samples that take the same time. A room with lamps gains most, and a blurred background
least. Noise inside of glass stays, and small shadows and faint reflections soften, so
compare with a render that has more samples before you rely on such details. From about 256
samples on it no longer helps. It needs the Ruby engine and at least 2 samples. With the
`:rlsl_c` and `:metal` engines, raise `spp` instead: in our tests, `:rlsl_c` rendered 256
samples several times faster than the Ruby engine rendered and smoothed 8, and with a
smaller error.

## Engines

~~~sh
caustics bench scenes/shader.rb --size 64x36 --spp 2 --engine ruby,rlsl_c
caustics render scenes/shader.rb --engine rlsl_c --size 400x225 --spp 2 --max-depth 2 -o out.png
caustics codegen scenes/shader.rb
caustics render scenes/weekend.rb --engine rlsl_c --size 400x225 --spp 256 -o weekend.png
~~~

The <code>:rlsl_c</code> and <code>:metal</code> engines support meshes, triangles, and
quads, with smooth normals, vertex colors, and opacity, and up to 500
spheres, planes, and triangles that emit light. Every material, texture, and camera option
works, and so do models with their textures. The engines converge to the image of the Ruby
engine and need about as many samples, but draw different random numbers.

The last example takes less than a second on a Mac with 12 processors. In that time, the Ruby
engine draws 16 samples instead of 256. Preparing a mesh takes time before the first sample:
with RLSL 1.7.0, about one second for 2,000 triangles, and three seconds for 40,000. The Metal engine requires a Metal-capable macOS
host and reads up to 16 images. A panorama with bright parts counts as three. A material or texture class of your own raises
`Caustics::UnsupportedError`.

## Development

~~~sh
bundle install
bundle exec rake verify
~~~

## Contributing

Bug reports and pull requests are welcome at [rbgfx/caustics](https://github.com/rbgfx/caustics).

## License

[MIT](LICENSE.txt)
