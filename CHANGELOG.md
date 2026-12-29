# Changelog

## [Unreleased]

- Render a model without a scene file, as in `caustics render robot.glb` or `caustics render bracket.stl --up z --turntable 36`. `Caustics::Scene.studio` puts it on a white floor below a lamp.
- Show the colors of PLY, OBJ, and 3MF models as they are in the file, with the next version of Riggle. They were too bright.
- Start to render large models sooner. The search tree of a scan with 280,000 triangles takes about 40% less time.
- Render the frames of a turntable in about a third less time for a model with 30,000 triangles. The search tree is made once for all frames and workers, not by each worker for each frame.

## [0.11.0] - 2026-12-30

- Hide distant things in fog with `fog "#d7dee4", visibility: 14`, in all engines.
- Take the indices of a `mesh` as a list of triangles too, as in `[[0, 1, 2], [0, 2, 3]]`, as Riggle does.
- Render with several workers in Rails and other programs that set `Encoding.default_internal`. Every render failed with "render worker failed".
- Say in one line that the `:rlsl_c` engine needs a C compiler. The command printed a backtrace.
- Show and save `caustics preview` and `--progress-gif` in nearly the brightness of `caustics render`. They were about 10% darker, because `Accumulator` averaged the bytes of the images instead of their light.
- Add an image to an `Accumulator` in less than half of the time with YJIT.
- Take the background also without `sky:`, as in `background :white`.
- Show images on the first end of a `cylinder` the right way around. They were mirrored there.
- Keep `caustics preview` paused after the space bar is released. It went on at once.
- Take the keys `+`, `-`, and `s` in `caustics preview` on Linux, whose windows report only the names of keys.
- Catch `Caustics::UnsupportedError` with `rescue Caustics::Error` too. It is still a kind of `ArgumentError`.

## [0.10.0] - 2026-12-28

- Render scenes that are only millimeters wide or smaller, such as models in meters of small things. Objects vanished there, and glass was full of noise with the shader engines.
- Print the help with `caustics help` too, as the other commands of rbgfx do.
- Take the names and the hexadecimal digits of colors in materials, lamps, tints, and skies, as in `metal("gold")`. A material with such a string was black.
- Explain surfaces such as `lambertian([255, 0, 0])`, whose numbers go from 0 to 1. They reflected 255 times the light.
- Take objects with a `to_image` method, such as sketches of Gesso, in `image_texture` and as the sky.
- Explain points and colors that are not three numbers. Missing numbers counted as 0.
- Make flat triangles and spheres look rough, dented, or studded with `mesh ..., normal_map:` and `sphere ..., wrap: true, normal_map:`, in all engines. Models show their normal maps too, with Riggle 0.9.0 or newer.
- Prepare large meshes faster for the `:rlsl_c` and `:metal` engines. With RLSL 1.7.0, the first picture of 40,000 triangles takes about 3 seconds in place of 7.5, and half the memory.
- Build the search tree of large meshes in less time, with the same tree.
- Smooth with `denoise: true` in all workers. In our tests, whole renders with 8 workers and 8 samples took 34% to 55% less time. The images are the same.
- Advise more samples when `--denoise` is used with a fast engine.
- Write the code of `caustics codegen -o -` to the standard output, and explain a file that cannot be written.
- Let the camera go around the scene with `caustics render scene.rb --turntable 48 -o turn.gif`, and turn it with the arrow keys in `caustics preview`. `Camera#around` and `Camera#raised` do the same in Ruby.
- Draw a scene from another side with the `:rlsl_c` and `:metal` engines without compiling again.
- Add the material `glossy(color, fuzz: 0)` for plastic, varnish, and porcelain. It has a color and reflects lamps and other objects, most of all at a flat angle. Every engine supports it.
- Get less noise from the `:rlsl_c` and `:metal` engines. They need about a third of the samples for the same picture in scenes that the sky lights, and slightly fewer in rooms with lamps.
- Point to `--engine rlsl_c` after `caustics render` took more than 10 seconds in a terminal.
- Show the preview in the terminal with `caustics preview scene.rb --backend terminal`, for example over SSH. It needs RBGL 1.5.0 or newer.
- Write a PNG to the standard output with `caustics render … -o -`, for example for `| termvas view -`, which shows it in the terminal.
- Write the code to a file with `caustics codegen SCENE.rb -o FILE`. The option had no effect.
- Point to `-o` in `caustics render scene.rb image.png`. The name was ignored.
- Add RBS signatures, which were empty.

## [0.9.0] - 2026-12-26

- Use all processors in `caustics render`. It used one without `--workers`.
- Draw cones, lampshades, and vases: `cylinder` takes another radius for its second end with `to_radius:`. Every engine supports it.
- Render large scenes without dark speckles in the `:rlsl_c` and `:metal` engines, such as a model in millimeters. With coordinates in the hundreds, surfaces were in their own shadow.
- Look straight down or up with `camera`, without `up:`. It raised an error.
- Explain that `material:` needs a material when it gets a color, as soon as the scene is built.
- Name the valid values when an option has an unknown one.
- End without a list of running methods when Ctrl-C stops the command.

## [0.8.0] - 2026-12-26

- Make the whole image brighter or darker with `camera exposure:`. Every engine supports it.
- Render scenes with quads about 25% faster in the Ruby engine, such as `scenes/cornell.rb`. The images are the same.
- Turn photos upright in `image_texture`. Photos from a phone lay on their side.

## [0.7.0] - 2026-12-25

- Wrap an image around a sphere like a globe, with `sphere ..., wrap: true` and `rotation:`. Every engine supports it.
- Render with the `:metal` engine without showing a window or taking the focus, with Metaco newer than 0.6.0.
- Render the same scene again with the `:metal` engine without translating its shader again, as `preview` and `--progress-gif` do for every sample.

## [0.6.0] - 2026-12-25

- Follow `--engine` and `--workers` in `caustics preview`, and `engine:` and `workers:` in `Caustics.preview`. It always used the Ruby engine in one process. In a small scene, one sample took the Ruby engine two seconds and `--engine rlsl_c` a few hundredths of a second.
- Render the same scene again with the `:rlsl_c` engine without preparing its shader again, as `preview` and `--progress-gif` do for every sample.
- Accumulate samples about three times as fast, and always round halves of a color level up.
- Describe a scene in one line at a prompt, as in `#<Caustics::Scene objects=1800>`. The inspection of this scene had over a million characters.

## [0.5.0] - 2026-12-25

- Add `box` and `cylinder` to scenes, for every engine.
- Accept a color, or two colors to blend from below to above, in `background sky:`, for every engine.
- Read HDR images in the Radiance format (`.hdr`) in `image_texture` and `background sky:`. A sun can now be as bright as it is, and cast shadows. Every engine supports them.
- Aim at the bright parts of a panorama, such as the sun or a window, in every engine. A model in a room that a window lights has less noise with 16 samples than it had with 64, and a sample takes about a third longer. The brightness is the same, but the noise pattern of these scenes changes. Scenes without a panorama, and with one that has no such parts, do not change.
- Give the images of the `:rlsl_c` engine the brightness of the Ruby engine. They were up to one level of 256 darker.
- Apply `clamp:` to the light of these bright parts, as to that of lamps.
- Load without warnings when Ruby runs with `-w`, as `rake test` does.

## [0.4.0] - 2026-12-25

- Aim at lamps in the `:rlsl_c` and `:metal` engines too. `scenes/cornell.rb` with 64 samples now has the noise that it had with 1024, in a tenth of the time. The brightness is the same, but the noise pattern of scenes with lamps changes.
- Add `clamp:` to `Caustics.render` and `--clamp` to `caustics render`. They limit the light that lamps send through glass or over mirrors, which leaves bright specks. They also darken the image, so they are off by default.
- Render the vertex colors, emission textures, metal textures, and transparency of models, which were ignored. Models that have them will look different. Add `material:` to `Scene#model` to replace them. The glass of glTF files needs Riggle 0.3.0 or newer.
- Add `colors:` and `opacity:` to `Scene#mesh`, and `tint:` to `dielectric`.
- Accept textures in `diffuse_light`, for a screen or a sign.
- Render meshes of any size in the `:rlsl_c` and `:metal` engines, with smooth normals, vertex colors, and opacity. They raised an error above 500 triangles or with `normals:`. A mesh of 480 triangles renders about six times faster, and the first time, which compiles the shader, more than ten times faster.
- Render every texture in the `:rlsl_c` and `:metal` engines: images, checkers, and noise for colors, lamps, metal, and opacity, so also models with textures. They raised `Caustics::UnsupportedError`. Images and noise need RLSL 1.1.0 or newer, and `:metal` reads up to 16 images. `scenes/weekend.rb` with 256 samples takes a fifth of the time of the Ruby engine with 16.
- Add `denoise: true` to `Caustics.render` and `--denoise` to `caustics render`, which smooth the noise of few samples and keep edges and textures. The error is as small as that of 2 to 13 times the samples that take the same time.
- Accept a panorama in `background sky:`, as a path or an `image_texture`. It shows behind the scene and in reflections, and lights the scene.
- Fix wrong pixels of the `:metal` engine on surfaces that face along the Z axis.

## [0.3.0] - 2026-12-24

Images differ from 0.2.1 because of fixes to glass, texture colors, and proportions, and because of a new noise pattern. Render stored reference images again after you upgrade.

- Fix rays that start inside a sphere, which missed its far side, so glass spheres now refract correctly. Rendered images that contain dielectric spheres will change.
- Refract by the ray direction alone. Refraction previously depended on the camera focus distance, so rendered images that contain dielectric materials will change.
- Keep bounced rays inside a sphere that encloses the camera in the RLSL and Metal engines, as the Ruby engine does.
- Round accumulated samples instead of truncating them, so previews and progress GIFs no longer lose a color level.
- Reject non-finite camera vectors, object positions, and colors when the scene is built instead of failing during rendering.
- Accept small triangles. Collinearity is now relative to the edge lengths.
- Add `Scene#mesh` to add an indexed triangle mesh, such as one loaded by Riggle.
- Add `normals:` and `uvs:` to `Scene#mesh` for smooth shading and image textures, and accept a `Tessel::Image` in `image_texture`.
- Add `Scene#model` to add an OBJ or glTF model with its materials, textures, and transforms, through optional Riggle.
- Add `position:`, `rotation:`, and `scale:` to `Scene#model`.
- Add `scenes/cornell.rb`, and find the included scenes from any directory on the command line.
- Accept textures in `metal`, and add `tint:` to `image_texture`.
- Speed up BVH construction and ray intersection without changing rendered pixels.
- Split the BVH by surface area, which nearly halves render times of triangle meshes.
- Aim at the spheres, triangles, and quads that emit light from every diffuse surface of the Ruby engine. Scenes with small lamps need a small part of the samples for the same noise, so you can lower `spp`.
- Spread the samples of a pixel evenly in the Ruby engine, which leaves less noise in every scene. The noise pattern of all images from this engine changes, so render stored reference images again.
- Draw random numbers and record hits with fewer objects, which shortens renders by 20 to 30% without changing rendered pixels.
- Run the command line tool with YJIT on Ruby 3.3 and later, which more than halves render times.
- Follow the image proportions when the camera has no `aspect`. Images that are not 16:9 were stretched, so they will change.
- Apply the output gamma in the `:rlsl_c` and `:metal` engines. Their images were darker than those of the Ruby engine.
- Support light materials and depth of field in the `:rlsl_c` and `:metal` engines. They ignored `aperture` and the emission of Lambertian materials without an error.
- Draw independent random numbers in the `:rlsl_c` and `:metal` engines. Correlated numbers left grid patterns and darkened surfaces lit by small lights, so images from these engines will change.
- Support metal and dielectric materials in the `:rlsl_c` and `:metal` engines, which raised `Caustics::UnsupportedError`.
- Support planes, triangles, and quads in the `:rlsl_c` and `:metal` engines, which raised `Caustics::UnsupportedError`.
- Report a Metaco version that is too old for the `:metal` engine instead of failing with `NoMethodError`.
- Show image textures in their own colors. They were rendered too bright, so images that use them will change.
- Add `--help` and `--version` to the command line, and report wrong arguments without a backtrace.
- Show the progress and the remaining time of `caustics render` in a terminal.
- Call `progress` for finished rows when several workers render, as with one worker. It was called once per worker, and all workers finish at about the same time.
- Reject an unknown output format or a missing output directory before rendering instead of after it.
- Interleave rows between render workers so that every worker gets a similar amount of work.

## [0.2.1] - 2026-09-26

- Reject non-finite camera, material, and texture settings before rendering.

## [0.2.0] - 2026-09-25

- Add cumulative GIF output to `caustics render` through optional Flipbook.

## [0.1.0] - 2026-09-23

- Initial release.
