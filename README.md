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

Add an indexed triangle mesh with `mesh`. Positions can be arrays or point
objects that respond to `to_a`, so a mesh loaded by
[Riggle](https://github.com/rbgfx/riggle) works directly. Triangles without area
are skipped:

~~~ruby
require "riggle"

primitive = Riggle.load("model.obj").meshes.first.primitives.first
scene.mesh positions: primitive.positions, indices: primitive.indices,
           material: scene.lambertian([0.7, 0.7, 0.7])
~~~

Pass `normals:` for smooth shading and `uvs:` to wrap an image texture around the
mesh, one entry per position:

~~~ruby
primitive = Riggle.load("model.glb").meshes.first.primitives.first
texture = scene.image_texture(primitive.material.base_color_texture.image)
scene.mesh positions: primitive.positions, indices: primitive.indices,
           normals: primitive.normals, uvs: primitive.uvs,
           material: scene.lambertian(texture)
~~~

UV coordinates start at the top left of the image, as in glTF. Riggle 0.1.2 and
older count the `v` of OBJ files from the bottom, so pass `[u, 1 - v]` with
those versions. Without `uvs:`, and on every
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
spheres with every material in a constant color, and every camera option. They
converge to the image of the Ruby engine, but draw different random numbers. Any
other shape or texture raises `Caustics::UnsupportedError`. The Metal engine requires a Metal-capable macOS host.

## Development

~~~sh
bundle install
bundle exec rake verify
~~~

## Contributing

Bug reports and pull requests are welcome at [rbgfx/caustics](https://github.com/rbgfx/caustics).

## License

[MIT](LICENSE.txt)
