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

Caustics is a small ray tracer for experimenting with cameras, materials, textures, acceleration, and renderer backends. The Ruby engine is the reference implementation; optional RLSL and Metal engines cover a deliberately smaller shader subset.

## Features

- Rays, spheres, planes, triangles, quads, indexed meshes, and a BVH accelerator.
- OBJ and glTF models with their materials, through optional Riggle.
- Lambertian, metal, dielectric, emission, checker, image, and Perlin textures.
- Depth of field, deterministic per-pixel sampling, and an accumulator.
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
- The `:rlsl_c` engine requires [RLSL](https://github.com/rbgfx/rlsl) 1.0.1 or newer.
- The `:metal` engine requires RLSL, [Metaco](https://github.com/rbgfx/metaco) 0.3.0 or newer, and macOS with a Metal-capable device.

## Quick Start

Render the included scene:

~~~sh
caustics render scenes/weekend.rb --size 400x225 --spp 16 --workers 4 -o out.png
caustics render scenes/weekend.rb --size 400x225 --spp 16 --progress-gif -o progress.gif
caustics preview scenes/weekend.rb --size 400x225 --spp 16 -o preview.png
~~~

`caustics --help` lists every option. In a terminal, `render` shows the progress
and the remaining time of the Ruby engine.

`--progress-gif` writes a cumulative frame after every sample. Install the optional [Flipbook](https://github.com/rbgfx/flipbook) gem to use it.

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
[Riggle](https://github.com/rbgfx/riggle) gem in a version newer than 0.1.2:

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

`model "statue.obj", material: dielectric(1.5)` replaces the materials of the file.
Transparency, vertex colors, and textures for roughness or emission are ignored.
A model texture that is missing or that
[Tessel](https://github.com/rbgfx/tessel) cannot decode leaves its material in one
color.

Add your own triangles with `mesh`. Positions can be arrays or point objects that
respond to `to_a`. Pass `normals:` for smooth shading and `uvs:` to wrap an image
texture around the mesh, one entry per position. Triangles without area are
skipped:

~~~ruby
scene.mesh positions: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], indices: [0, 1, 2, 0, 2, 3],
           uvs: [[0, 1], [1, 1], [1, 0], [0, 0]],
           material: scene.lambertian(scene.image_texture("poster.png"))
~~~

`metal` accepts textures too. `image_texture` multiplies the image by an optional
`tint:` color.

UV coordinates start at the top left of the image, as in glTF. Without `uvs:`, and on every
other shape, an image texture is projected along the Y axis with `scale` pixels
per unit.

## Engines

~~~sh
caustics bench scenes/shader.rb --size 64x36 --spp 2 --engine ruby,rlsl_c
caustics render scenes/shader.rb --engine rlsl_c --size 400x225 --spp 2 --max-depth 2 -o out.png
caustics codegen scenes/shader.rb
caustics render scenes/glass.rb --engine rlsl_c --size 400x225 --spp 256 -o glass.png
~~~

The <code>:rlsl_c</code> and <code>:metal</code> engines support up to 500
spheres, planes, triangles, and quads with every material in a constant color, and
every camera option. A quad counts as two objects. They
converge to the image of the Ruby engine, but draw different random numbers and need more
samples, above all in scenes with small lamps.
Textures and meshes with `normals:` raise `Caustics::UnsupportedError`. The Metal engine requires a Metal-capable macOS host.

## Development

~~~sh
bundle install
bundle exec rake verify
~~~

## Contributing

Bug reports and pull requests are welcome at [rbgfx/caustics](https://github.com/rbgfx/caustics).

## License

[MIT](LICENSE.txt)
