# frozen_string_literal: true

require "open3"
require "pty"
require "rbconfig"
require "tmpdir"
require "flipbook"

RSpec.describe Caustics do
  it "catches all of its errors by their base class" do
    [Caustics::UnsupportedError].each do |kind|
      caught = begin
        raise kind, "message"
      rescue Caustics::Error => error
        error
      end
      expect(caught).to be_a(kind).and be_a(ArgumentError)
    end
    expect(Caustics::Error === ArgumentError.new).to be(false)
  end

  it "has a version number" do
    expect(Caustics::VERSION).not_to be nil
  end

  it "describes a scene without its triangles" do
    scene = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian([1, 1, 1]) }

    expect(scene.inspect).to eq("#<Caustics::Scene objects=1>")
    expect(scene.noise_texture.inspect.length).to be < 200
  end

  it "renders a deterministic small scene" do
    scene = Caustics::Scene.build do
      camera from: [0, 0, 3], to: [0, 0, 0], fov: 45
      background sky: true
      sphere center: [0, 0, 0], radius: 0.5, material: lambertian([0.8, 0.2, 0.2])
    end

    first = Caustics.render(scene, width: 8, height: 4, spp: 2, max_depth: 2, seed: 9)
    second = Caustics.render(scene, width: 8, height: 4, spp: 2, max_depth: 2, seed: 9)

    expect(first.bytes).to eq(second.bytes)
  end

  it "writes one accumulated frame per sample with --progress-gif" do
    root = File.expand_path("..", __dir__)
    scene = File.join(root, "scenes", "weekend.rb")
    Dir.mktmpdir do |directory|
      output = File.join(directory, "progress.gif")
      stdout, stderr, status = Open3.capture3(ENV.to_h, RbConfig.ruby, "exe/caustics", "render", scene,
                                               "--size", "4x3", "--spp", "3", "--max-depth", "1",
                                               "--progress-gif", "-o", output, chdir: root)

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("#{output}\n")
      frames = Flipbook.read(output)
      expect(frames.length).to eq(3)
      expect([frames.last.width, frames.last.height]).to eq([4, 3])
    end
  end

  it "explains command line mistakes before rendering" do
    root = File.expand_path("..", __dir__)
    run = ->(*arguments) { Open3.capture3(ENV.to_h, RbConfig.ruby, "exe/caustics", *arguments, chdir: root) }
    scene = File.join(root, "scenes", "shader.rb")
    Dir.mktmpdir do |directory|
      stripes = File.join(directory, "stripes.rb")
      File.write(stripes, "SCENE = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian(Class.new { def value(point) = point }.new) }")
      [
        [["render"], /scene file is required/],
        [["render", "missing.rb"], /scene file not found: missing\.rb/],
        [["render", scene, "--size", "10"], /--size 10/],
        [["render", scene, "--bogus"], /--bogus/],
        [["render", scene, "room.png"], /unexpected argument: room\.png; name the output with -o/],
        [["render", scene, "--engine", "gpu"], /unknown engine: gpu/],
        [["render", scene, "--clamp", "0"], /--clamp must be positive/],
        [["codegen", scene, "--clamp", "2"], /--clamp is only valid with render/],
        [["bench", scene, "--denoise"], /--denoise is only valid with render/],
        [["render", scene, "--denoise", "--engine", "rlsl_c"], /--denoise needs the ruby engine; .*--spp/],
        [["render", scene, "--denoise", "--spp", "1"], /at least 2 samples/],
        [["render", scene, "--denoise", "--progress-gif"], /does not work with --progress-gif/],
        [["render", scene, "-o", File.join(directory, "missing", "out.png")], /output directory not found/],
        [["render", scene, "-o", File.join(directory, "out.webp")], /unknown image format/],
        [["preview", scene, "--backend", "screen"], /Unknown backend: screen/],
        [["codegen", scene, "-o", File.join(directory, "missing", "room.rlsl")], /No such file or directory - /],
        [["codegen", stripes], /textures of Caustics/]
      ].then { |cases| at_once(cases) { |arguments, message| [message, *run.call(*arguments)] } }.each do |message, _stdout, stderr, status|
        expect(status.exitstatus).to eq(1)
        expect(stderr).to match(/\Acaustics: .*#{message}.*\n\z/)
      end
    end

    Dir.mktmpdir do |directory|
      code = File.join(directory, "room.rlsl")
      expect(run.call("codegen", scene, "-o", code).first).to eq("#{code}\n")
      expect(File.read(code)).to eq(run.call("codegen", scene).first)
      expect(run.call("codegen", scene, "-o", "-").first).to eq(File.read(code))
    end

    help, _stderr, status = run.call("render", "--help")
    expect(status.success?).to be(true)
    expect(help).to include("--size", "--max-depth", "--engine")
    expect(run.call("--version").first).to include(Caustics::VERSION)
    expect(run.call("help")).to eq(run.call("--help"))
  end

  it "computes sphere hits" do
    sphere = Caustics::Sphere.new(center: Caustics::Vec3.new, radius: 1, material: Caustics::Material.new)
    hit = sphere.hit(Caustics::Ray.new(Caustics::Vec3.new(0, 0, 3), Caustics::Vec3.new(0, 0, -1)), 0.001, Float::INFINITY)

    expect(hit.t).to eq(2.0)
  end

  it "takes colors by name, and shows them as other programs do" do
    lamp = lambda do |color|
      scene = Caustics::Scene.build do
        background sky: false
        sphere center: [0, 0, 0], radius: 9, material: diffuse_light(color)
      end
      Caustics.render(scene, width: 1, height: 1, spp: 1)[0, 0]
    end
    expect(lamp.call("tomato")).to match([be_within(1).of(255), be_within(1).of(99), be_within(1).of(71), 255])
    expect(lamp.call("#336699")).to match([be_within(1).of(51), be_within(1).of(102), be_within(1).of(153), 255])

    scene = Caustics::Scene.new
    gold = scene.metal("gold").color.to_a
    expect(gold).to eq(scene.metal([1.0, (215 / 255.0)**2, 0]).color.to_a)
    expect(scene.checker("white", [0, 0, 0]).first.to_a).to eq([1, 1, 1])
    expect(scene.background(sky: ["white", "#000"]).to_a.map(&:to_a)).to eq([[1, 1, 1], [0, 0, 0]])
    expect(scene.background(sky: "white").to_a.map(&:to_a)).to eq([[1, 1, 1], [1, 1, 1]])
    expect { scene.lambertian("reddish") }.to raise_error(ArgumentError, /color must be/)
    expect { scene.background(sky: "reddish") }.to raise_error(ArgumentError, /color must be/)
    expect { scene.background(sky: "missing.png") }.to raise_error(Errno::ENOENT)
    expect(scene.lambertian(:tomato).color.to_a).to eq(scene.lambertian("tomato").color.to_a)
    expect(scene.background(sky: :white).to_a.map(&:to_a)).to eq([[1, 1, 1], [1, 1, 1]])
    expect(scene.background("white").to_a.map(&:to_a)).to eq([[1, 1, 1], [1, 1, 1]])
    expect(scene.background(%w[white #000]).to_a.map(&:to_a)).to eq([[1, 1, 1], [0, 0, 0]])
    expect([scene.background(false), scene.background]).to eq([false, true])
    expect(scene.diffuse_light([15, 15, 15]).emission.to_a).to eq([15, 15, 15])
    expect { scene.lambertian([255, 0, 0]) }.to raise_error(ArgumentError, /from 0 to 1.*as "#ff0000"/)
    expect { scene.lambertian("wood.png") }.to raise_error(ArgumentError, 'wood.png is not a color; use image_texture("wood.png") for an image')
  end

  it "takes objects with to_image as textures" do
    image = Tessel::Image.new(2, 2, fill: "#ff0000")
    drawing = Struct.new(:to_image).new(image)
    scene = Caustics::Scene.new
    expect(scene.image_texture(drawing).image).to eq(image)
    expect(scene.background(sky: drawing).image).to eq(image)
  end

  it "explains points and colors that are not three numbers" do
    scene = Caustics::Scene.new
    gray = scene.lambertian
    expect { scene.sphere(center: [0, 1], radius: 1, material: gray) }.to raise_error(ArgumentError, "expected three numbers, as in [0, 1, -2], got [0, 1]")
    expect { scene.lambertian(0.5) }.to raise_error(ArgumentError, /three numbers.*got 0\.5/)
    expect { scene.camera(from: nil) }.to raise_error(ArgumentError, /three numbers.*got nil/)
    expect { scene.plane(point: [0, "1", 0], normal: [0, 1, 0], material: gray) }.to raise_error(ArgumentError, /three numbers/)
  end

  it "hides things in fog with their distance, but not inside of glass" do
    draw = lambda do |engine, color: "white", &shapes|
      scene = Caustics::Scene.build { camera from: [0, 0, 0], to: [0, 0, -1], fov: 0.1 }
      scene.fog color, visibility: 10
      scene.instance_eval(&shapes) if shapes
      (Caustics.render(scene, width: 1, height: 1, spp: 4, max_depth: 8, engine: engine)[0, 0].first / 255.0)**2
    end
    %i[ruby rlsl_c].each do |engine|
      expect(draw.call(engine)).to be > 0.98
      [1, 5, 10].each do |distance|
        light = draw.call(engine) { plane point: [0, 0, -distance], normal: [0, 0, 1], material: lambertian([0, 0, 0]) }
        expect(light).to be_within(0.01).of(1 - 0.05**(distance / 10.0))
      end
      # A ball that does not bend the light, 6 wide, in front of a lamp that is 10 away.
      through = draw.call(engine, color: "black") do
        sphere center: [0, 0, -5], radius: 3, material: dielectric(1)
        plane point: [0, 0, -10], normal: [0, 0, 1], material: diffuse_light([1, 1, 1])
      end
      expect(through).to be_within(0.01).of(0.05**0.4)
    end
  end

  it "renders with several workers in programs that convert what they read, as Rails does" do
    script = 'require "caustics"; print Caustics.render(Caustics::Scene.new, width: 4, height: 4, workers: 2) == Caustics.render(Caustics::Scene.new, width: 4, height: 4)'
    expect(Open3.capture2e(RbConfig.ruby, "-EUTF-8:UTF-8", "-I#{File.expand_path("../lib", __dir__)}", "-e", script)).to match(["true", be_success])
  end

  it "takes the triangles of a mesh as one list or as groups of three" do
    build = lambda do |indices|
      Caustics::Scene.build { mesh positions: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], indices: indices, material: lambertian }.objects.map { |triangle| [triangle.a, triangle.b, triangle.c].map(&:to_a) }
    end
    expect(build.call([[0, 1, 2], [0, 2, 3]])).to eq(build.call([0, 1, 2, 0, 2, 3]))
    expect { build.call([[0, 1, 2, 3]]) }.to raise_error(ArgumentError, /three indices each/)
    expect { build.call([[0, 1, 4]]) }.to raise_error(ArgumentError, "mesh index out of range: 4, with 4 positions")
    expect { build.call([0, 1, nil]) }.to raise_error(ArgumentError, /out of range: nil/)
  end

  it "takes a color and a distance for fog" do
    scene = Caustics::Scene.new
    expect(scene.fog).to be_nil
    scene.fog visibility: 5
    expect(scene.fog.left(5)).to be_within(1e-9).of(0.05)
    [["red"], ["red", { visibility: 0 }], ["red", { visibility: "far" }], [Caustics::Scene.new.checker("red", "blue"), { visibility: 1 }]].each do |color, options|
      expect { scene.fog(color, **options.to_h) }.to raise_error(ArgumentError, /fog needs/)
    end
  end

  it "explains that a shader does not compile" do
    require "rlsl"
    allow_any_instance_of(RLSL::ShaderBuilder).to receive(:compile_and_load).and_raise(RLSL::CompilationError, "install make")
    scene = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 0.123, material: lambertian }
    expect { Caustics.render(scene, width: 1, height: 1, engine: :rlsl_c) }
      .to raise_error(Caustics::UnsupportedError, "the :rlsl_c engine cannot compile the scene, but the :ruby engine needs no compiler: install make")
  end

  it "renders a scene as small as a coin like a large one" do
    scene = lambda do |size|
      Caustics::Scene.build do
        camera from: [0, 1.5 * size, 4 * size], to: [0, 0.6 * size, 0], fov: 45
        background sky: false
        plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian
        sphere center: [-0.6 * size, 0.5 * size, 0], radius: 0.5 * size, material: dielectric
        sphere center: [0.6 * size, 0.5 * size, 0], radius: 0.5 * size, material: lambertian("tomato")
        quad a: [-size, 3 * size, -size], b: [size, 3 * size, -size], c: [size, 3 * size, size], d: [-size, 3 * size, size], material: diffuse_light([8, 8, 8])
      end
    end
    %i[ruby rlsl_c].each do |engine|
      large, small = [1.0, 0.00001].map { |size| Caustics.render(scene.call(size), width: 24, height: 16, spp: 8, engine: engine).bytes.bytes }
      expect(large.zip(small).sum { |first, second| (first - second).abs }.fdiv(large.length)).to be < 1
    end
  end

  it "wraps an image around a sphere like a globe" do
    colors = Array.new(8) { |index| [index * 30, 255 - index * 30, 0, 255] }
    image = Tessel::Image.from_rgba(4, 2, colors.flatten.pack("C*"))
    texel = lambda do |direction, **options|
      sphere = Caustics::Scene.new.then { |scene| scene.sphere(center: [5, 0, 0], radius: 2, material: scene.lambertian(scene.image_texture(image)), wrap: true, **options) }
      direction = Caustics::Vec3.new(*direction)
      hit = sphere.hit(Caustics::Ray.new(sphere.center + direction * 4, -direction), 0.001, Float::INFINITY)
      colors.index(image[(hit.uv[0] * 4).floor % 4, (hit.uv[1] * 2).floor % 2])
    end

    expect([[-0.6, 0.1, 0.8], [0.6, 0.1, 0.8], [0.6, 0.1, -0.8], [-0.6, 0.1, -0.8]].map(&texel)).to eq([1, 2, 3, 0])
    expect([[0.6, -0.1, 0.8], [0.01, 1, 0.01], [0.01, -1, 0.01], [0, -1, 0]].map { |direction| texel.call(direction) / 4 }).to eq([1, 0, 1, 1])
    expect(texel.call([0.8, 0.1, -0.6], rotation: [0, 90, 0])).to eq(2)
    expect(texel.call([0.1, -0.8, 0.6], rotation: [90, 0, 0])).to eq(2)
  end

  it "hits the far side of a sphere from inside it" do
    sphere = Caustics::Sphere.new(center: Caustics::Vec3.new, radius: 2, material: Caustics::Material.new)
    hit = sphere.hit(Caustics::Ray.new(Caustics::Vec3.new(0, 0, 1), Caustics::Vec3.new(0, 0, -2)), 0.001, Float::INFINITY)

    expect(hit.t).to eq(1.5)
    expect(hit.point.to_a).to eq([0.0, 0.0, -2.0])
    expect(hit.normal.to_a).to eq([0.0, 0.0, 1.0])
    expect(hit.front_face).to be(false)
  end

  it "refracts by Snell's law whatever the ray length" do
    normal = Caustics::Vec3.new(0, 0, 1)
    material = Caustics::Material.new(index: 1.5, kind: :dielectric)
    hit = Caustics::Hit.new(point: Caustics::Vec3.new, normal: normal, t: 1, front_face: true, material: material)
    sines = [1, 10].map do |length|
      ray = Caustics::Ray.new(Caustics::Vec3.new, Caustics::Vec3.new(0.6, 0, -0.8) * length)
      material.scatter(ray, hit, instance_double(Caustics::Rng, rand: 0.99)).first.direction.normalize.x
    end

    expect(sines).to all(be_within(1e-12).of(0.4))
  end

  it "passes light through a glass sphere with a matching refractive index" do
    build = lambda do |glass|
      Caustics::Scene.build do
        camera from: [0, 0, 3], to: [0, 0, 0], fov: 5, aspect: 1
        sphere center: [0, 0, 0], radius: 0.5, material: dielectric(1.0) if glass
      end
    end
    clear, glass = [false, true].map { |value| Caustics.render(build.call(value), width: 8, height: 8, spp: 1, max_depth: 8).bytes.bytes }

    expect(glass.zip(clear).map { |left, right| (left - right).abs }.max).to be <= 1
  end

  it "matches linear sphere hits through the BVH" do
    scene = Caustics::Scene.new
    scene.sphere center: [0, 0, 0], radius: 0.5, material: Caustics::Material.new
    scene.sphere center: [3, 0, 0], radius: 0.5, material: Caustics::Material.new
    scene.sphere center: [-3, 0, 0], radius: 0.5, material: Caustics::Material.new
    scene.sphere center: [0, 3, 0], radius: 0.5, material: Caustics::Material.new
    ray = Caustics::Ray.new(Caustics::Vec3.new(0, 0, 3), Caustics::Vec3.new(0, 0, -1))

    expected = scene.objects.filter_map { |object| object.hit(ray, 0.001, Float::INFINITY) }.min_by(&:t)
    expect(scene.hit(ray, 0.001, Float::INFINITY)&.t).to eq(expected&.t)
  end

  it "rejects degenerate spheres" do
    expect { Caustics::Sphere.new(center: Caustics::Vec3.new, radius: 0, material: Caustics::Material.new) }
      .to raise_error(ArgumentError, /radius must be positive/)
    expect { Caustics::Material.new(index: 0) }
      .to raise_error(ArgumentError, /refractive index must be positive/)
  end

  it "rejects non-finite scene parameters" do
    center = Caustics::Vec3.new
    material = Caustics::Material.new
    expect { Caustics::Sphere.new(center: center, radius: Float::INFINITY, material: material) }.to raise_error(ArgumentError, /radius/)
    expect { Caustics::Material.new(index: Float::INFINITY) }.to raise_error(ArgumentError, /refractive index/)
    expect { Caustics::Material.new(fuzz: Float::NAN) }.to raise_error(ArgumentError, /fuzz/)
    expect { Caustics::NoiseTexture.new(scale: Float::INFINITY) }.to raise_error(ArgumentError, /scale/)
    %i[aspect focus_distance aperture exposure].each do |name|
      expect { Caustics::Camera.new(**{ name => Float::INFINITY }) }.to raise_error(ArgumentError, /camera/)
    end
  end

  it "names a color that is given in place of a material" do
    scene = Caustics::Scene.new
    message = "material must be a material such as lambertian([0.8, 0.2, 0.2]), got [1, 0, 0]"
    expect { scene.sphere(center: [0, 0, 0], radius: 1, material: [1, 0, 0]) }.to raise_error(ArgumentError, message)
    expect { scene.box(center: [0, 0, 0], size: [1, 1, 1], material: [1, 0, 0]) }.to raise_error(ArgumentError, message)
    expect(scene.objects).to be_empty
  end

  it "rejects non-finite positions and colors when the scene is built" do
    scene = Caustics::Scene.new
    material = scene.lambertian
    [Float::NAN, Float::INFINITY].each do |value|
      bad = [value, 0, 0]
      expect { scene.sphere(center: bad, radius: 1, material: material) }.to raise_error(ArgumentError, /center/)
      expect { scene.plane(point: bad, normal: [0, 1, 0], material: material) }.to raise_error(ArgumentError, /plane/)
      expect { scene.plane(point: [0, 0, 0], normal: bad, material: material) }.to raise_error(ArgumentError, /plane/)
      expect { scene.triangle(a: bad, b: [0, 1, 0], c: [0, 0, 1], material: material) }.to raise_error(ArgumentError, /vertices/)
      expect { scene.lambertian(bad) }.to raise_error(ArgumentError, /color/)
      expect { scene.diffuse_light(bad) }.to raise_error(ArgumentError, /emission/)
      %i[from to up].each { |name| expect { scene.camera(name => bad) }.to raise_error(ArgumentError, /camera/) }
    end
    expect(scene.objects).to be_empty
  end

  it "keeps spheres round in images of any shape unless the aspect is fixed" do
    extent = lambda do |width, height, **options|
      scene = Caustics::Scene.build do
        camera from: [0, 0, 4], to: [0, 0, 0], fov: 60, **options
        sphere center: [0, 0, 0], radius: 1, material: lambertian([0, 0, 0])
      end
      image = Caustics.render(scene, width: width, height: height, spp: 1, max_depth: 1)
      dark = height.times.flat_map { |y| width.times.map { |x| [x, y] } }.select { |x, y| image[x, y].first(3).sum.zero? }
      dark.transpose.map { |values| values.max - values.min + 1 }
    end

    [[60, 60], [90, 40], [40, 90]].each do |width, height|
      horizontal, vertical = extent.call(width, height)
      expect(horizontal).to be_within(2).of(vertical)
    end
    horizontal, vertical = extent.call(60, 60, aspect: 2)
    expect(horizontal).to be_within(2).of(vertical / 2.0)
  end

  it "looks straight down and up with the far side of the scene at the top" do
    down, up = [1, -1].map { |side| Caustics::Camera.new(from: [0, 5 * side, 0], to: [0, 0, 0]) }
    expect(down.up.to_a).to eq([0, 0, -1])
    expect(up.up.to_a).to eq([0, 0, 1])
    expect(Caustics::Camera.new(from: [0, 5, 0], to: [0, 0, 0], up: [1, 0, 0]).up.to_a).to eq([1, 0, 0])
  end

  it "rejects invalid camera bases" do
    expect { Caustics::Camera.new(from: [0, 0, 0], to: [0, 0, 0]) }
      .to raise_error(ArgumentError, /target must differ/)
    expect { Caustics::Camera.new(from: [0, 0, 1], to: [0, 0, 0], up: [0, 0, 1]) }
      .to raise_error(ArgumentError, /parallel to view direction/)
  end

  it "closes boxes and cylinders with sides that face outward" do
    shapes = {
      [2, 1, 0.5] => ->(scene) { scene.box(center: [1, 2, 3], size: [4, 2, 1], rotation: [20, 30, 40], material: scene.lambertian) },
      [0.8, 0.8, 1.5] => ->(scene) { scene.cylinder(from: [1, 2, 1.5], to: [1, 2, 4.5], radius: 0.8, material: scene.lambertian) }
    }
    center = Caustics::Vec3.new(1, 2, 3)
    rng = Caustics::Rng.new(3)
    shapes.each do |half, add|
      scene = Caustics::Scene.new
      add.call(scene)
      volume = scene.objects.sum { |side| (side.a - center).dot((side.b - center).cross(side.c - center)) / 6 }
      expected = half[0] == half[1] ? Math::PI * half[0]**2 * half[2] * 2 : half.reduce(:*) * 8
      expect(volume).to be_within(expected * 0.002).of(expected)

      200.times do
        direction = Caustics::Vec3.random_unit(rng)
        inside = scene.hit(Caustics::Ray.new(center, direction), 0.001, Float::INFINITY)
        outside = scene.hit(Caustics::Ray.new(center + direction * 20, -direction), 0.001, Float::INFINITY)
        expect([inside.front_face, outside.front_face]).to eq([false, true])
        expect(inside.t + outside.t).to be_within(1e-6).of(20)
      end
    end
  end

  it "narrows a cylinder toward one end, down to the tip of a cone" do
    [[1.0, 0.0], [0, 1], [1.5, 0.5]].each do |radius, to_radius|
      scene = Caustics::Scene.new
      scene.cylinder(from: [0, 0, 0], to: [0, 2, 0], radius: radius, to_radius: to_radius, material: scene.lambertian)
      center = Caustics::Vec3.new(0, 1, 0)
      volume = scene.objects.sum { |side| (side.a - center).dot((side.b - center).cross(side.c - center)) / 6 }
      expected = Math::PI * 2 / 3 * (radius**2 + radius * to_radius + to_radius**2)
      expect(volume).to be_within(expected * 0.002).of(expected)

      hit = scene.hit(Caustics::Ray.new(Caustics::Vec3.new(9, 1, 0), Caustics::Vec3.new(-1, 0, 0)), 0.001, 99)
      expect(hit.point.x).to be_within(0.002).of((radius + to_radius) / 2.0)
      side = Caustics::Vec3.new(to_radius - radius, 2, 0).normalize
      expect([hit.normal.length, hit.normal.dot(side), hit.normal.z]).to match([be_within(1e-9).of(1), be_within(0.002).of(0), be_within(0.06).of(0)])
      expect(hit.normal.x).to be > 0.8
    end
  end

  it "puts an image on each side of a box and around a cylinder" do
    image = Tessel::Image.new(2, 2, fill: "#00ff00")
    image[0, 0] = [255, 0, 0, 255]
    texture = Caustics::ImageTexture.new(image: image)
    material = Caustics::Scene.new.lambertian(texture)
    box = Caustics::Scene.build { box center: [0, 0, 0], size: 2, material: material }
    cylinder = Caustics::Scene.build { cylinder from: [0, -1, 0], to: [0, 1, 0], radius: 1, material: material }
    look = lambda do |scene, x, y, z|
      hit = scene.hit(Caustics::Ray.new(Caustics::Vec3.new(x, y, z), Caustics::Vec3.new(0, 0, -z / 5)), 0.001, 99)
      texture.value_at(*hit.uv).to_a
    end

    # The red corner is at the top left of each upright side.
    expect([[-0.5, 0.5, 5.0], [0.5, 0.5, 5.0], [-0.5, -0.5, 5.0], [0.5, 0.5, -5.0]].map { |point| look.call(box, *point) }).to eq([[1, 0, 0], [0, 1, 0], [0, 1, 0], [1, 0, 0]])
    around = [5.0, -5.0].product([-0.5, 0.5]).map { |z, x| look.call(cylinder, x, 0.5, z) }
    expect(around).to contain_exactly([1, 0, 0], [1, 0, 0], [0, 1, 0], [0, 1, 0])
    expect(look.call(cylinder, 0.5, -0.5, 5.0)).to eq([0, 1, 0])
  end

  it "rejects boxes and cylinders without a volume" do
    scene = Caustics::Scene.new
    expect { scene.box(center: [0, 0, 0], size: [1, 0, 1], material: scene.lambertian) }.to raise_error(ArgumentError, /size/)
    expect { scene.cylinder(from: [0, 0, 0], to: [0, 0, 0], radius: 1, material: scene.lambertian) }.to raise_error(ArgumentError, /ends/)
    expect { scene.cylinder(from: [0, 0, 0], to: [0, 1, 0], radius: 0, material: scene.lambertian) }.to raise_error(ArgumentError, /radius/)
    expect { scene.cylinder(from: [0, 0, 0], to: [0, 1, 0], radius: 1, to_radius: -1, material: scene.lambertian) }.to raise_error(ArgumentError, /radius/)
  end

  it "hits planes, triangles, and quads" do
    material = Caustics::Material.new
    ray = Caustics::Ray.new(Caustics::Vec3.new(0, 0, 1), Caustics::Vec3.new(0, 0, -1))
    plane = Caustics::Plane.new(point: Caustics::Vec3.new, normal: Caustics::Vec3.new(0, 0, 1), material: material)
    triangle = Caustics::Triangle.new(a: Caustics::Vec3.new(-1, -1, 0), b: Caustics::Vec3.new(1, -1, 0), c: Caustics::Vec3.new(0, 1, 0), material: material)
    quad = Caustics::Quad.new(a: Caustics::Vec3.new(-1, -1, 0), b: Caustics::Vec3.new(1, -1, 0), c: Caustics::Vec3.new(1, 1, 0), d: Caustics::Vec3.new(-1, 1, 0), material: material)

    expect(plane.hit(ray, 0.001, Float::INFINITY).t).to eq(1.0)
    expect(triangle.hit(ray, 0.001, Float::INFINITY).t).to eq(1.0)
    expect(quad.hit(ray, 0.001, Float::INFINITY).t).to eq(1.0)
    expect([quad.hit(ray, 0.001, 1.0).t, quad.hit(ray, 0.001, 0.999), quad.hit(ray, 1.001, 2.0)]).to eq([1.0, nil, nil])
    bent = Caustics::Quad.new(a: Caustics::Vec3.new(-1, -1, 0), b: Caustics::Vec3.new(1, -1, 0), c: Caustics::Vec3.new(1, 1, 0), d: Caustics::Vec3.new(-1, 1, 1), material: material)
    corner = Caustics::Ray.new(Caustics::Vec3.new(-0.5, 0.5, 1), Caustics::Vec3.new(0, 0, -1))
    expect(bent.hit(corner, 0.001, 0.9).t).to be_within(1e-9).of(0.5)
  end

  it "accepts small triangles and rejects collinear ones at any scale" do
    scene = Caustics::Scene.new
    [1e-5, 1.0, 1e5].each do |size|
      small = scene.triangle(a: [0, 0, 0], b: [size, 0, 0], c: [0, size, 0], material: scene.lambertian)
      ray = Caustics::Ray.new(Caustics::Vec3.new(size / 4, size / 4, 1), Caustics::Vec3.new(0, 0, -1))
      expect(small.hit(ray, 0.001, Float::INFINITY).t).to eq(1.0)
      expect { scene.triangle(a: [0, 0, 0], b: [size, 0, 0], c: [size * 2, 0, 0], material: scene.lambertian) }
        .to raise_error(ArgumentError, /collinear/)
    end
  end

  it "adds indexed meshes as triangles" do
    positions = [[-1, -1, 0], [1, -1, 0], [1, 1, 0], [-1, 1, 0]].freeze
    quad = Caustics::Scene.build { quad a: positions[0], b: positions[1], c: positions[2], d: positions[3], material: lambertian }
    mesh = Caustics::Scene.build { mesh positions: positions, indices: [0, 1, 2, 0, 2, 3, 1, 1, 2], material: lambertian }

    expect(mesh.objects.length).to eq(2)
    images = [quad, mesh].map { |scene| Caustics.render(scene, width: 8, height: 8, spp: 2).bytes }
    expect(images.last).to eq(images.first)
  end

  it "interpolates mesh normals and maps image textures by UV" do
    image = Tessel::Image.new(2, 2)
    { [0, 0] => [255, 0, 0, 255], [1, 0] => [0, 255, 0, 255], [0, 1] => [0, 0, 255, 255], [1, 1] => [255, 255, 255, 255] }.each { |(x, y), color| image[x, y] = color }
    scene = Caustics::Scene.build do
      mesh positions: [[-1, 1, 0], [1, 1, 0], [-1, -1, 0], [1, -1, 0]], indices: [0, 2, 1, 1, 2, 3],
           normals: [[-1, 0, 1], [1, 0, 1], [-1, 0, 1], [1, 0, 1]], uvs: [[0, 0], [1, 0], [0, 1], [1, 1]],
           material: lambertian(image_texture(image))
    end
    look = lambda do |x, y, from: 3|
      ray = Caustics::Ray.new(Caustics::Vec3.new(x, y, from), Caustics::Vec3.new(0, 0, -from))
      hit = scene.hit(ray, 0.001, Float::INFINITY)
      [hit.normal.to_a.map { |value| value.round(6) }, hit.material.scatter(ray, hit, Caustics::Rng.new(1)).last.to_a]
    end

    expect(look.call(0.5, 0.5)).to eq([[0.447214, 0.0, 0.894427], [0.0, 1.0, 0.0]])
    expect(look.call(-0.5, 0.5).last).to eq([1.0, 0.0, 0.0])
    expect(look.call(-0.5, -0.5).last).to eq([0.0, 0.0, 1.0])
    expect(look.call(0.5, 0.5, from: -3).first).to eq([-0.447214, 0.0, -0.894427])
  end

  it "adds the triangles of a model with matching materials" do
    corner = Struct.new(:x, :y, :z)
    texture = Struct.new(:image, :path, keyword_init: true)
    look = Struct.new(:base_color_factor, :base_color_texture, :metallic, :roughness, :metallic_roughness_texture, :emissive, :emissive_texture, keyword_init: true)
    part = Struct.new(:mode, :positions, :indices, :normals, :uvs, :material, keyword_init: true)
    primitive = lambda do |material, mode: :triangles|
      part.new(mode: mode, positions: [corner.new(0, 0, 0), corner.new(1, 0, 0), corner.new(0, 1, 0)], indices: [0, 1, 2], uvs: [[0, 0]] * 3, material: material)
    end
    gray = [0.5, 0.25, 1, 1]
    image = Tessel::Image.from_rgba(1, 1, [255, 0, 255, 255].pack("C4"))
    ref = texture.new(image: image)
    directory = Dir.mktmpdir
    path = File.join(directory, "file.png")
    Tessel::Image.from_rgba(1, 1, [0, 255, 0, 255].pack("C4")).write(path)
    primitives = [
      primitive.call(look.new(base_color_factor: gray, metallic: 0, roughness: 1, emissive: [0, 0, 0])),
      primitive.call(look.new(base_color_factor: gray), mode: :lines),
      primitive.call(look.new(base_color_factor: gray, metallic: 1, roughness: 0.5)),
      primitive.call(look.new(base_color_factor: gray, metallic: 1, roughness: 0.5, metallic_roughness_texture: texture.new(path: "missing.png"))),
      primitive.call(look.new(base_color_factor: gray, base_color_texture: ref, metallic: 1, roughness: 0)),
      primitive.call(look.new(base_color_factor: gray, base_color_texture: texture.new(path: path))),
      primitive.call(look.new(base_color_factor: gray, emissive: [3, 2, 1])),
      primitive.call(look.new(base_color_factor: gray, emissive: [1, 1, 1], emissive_texture: ref)),
      primitive.call(nil)
    ]
    source = Struct.new(:world_primitives).new(primitives)
    scene = Caustics::Scene.new
    triangles = nil
    expect { triangles = scene.model(source) }.to output(/skipped a model texture.*missing\.png/).to_stderr
    toward = Caustics::Ray.new(Caustics::Vec3.new(0.2, 0.2, 1), Caustics::Vec3.new(0, 0, -1))
    seen = triangles.map do |triangle|
      material = triangle.material
      next material.emission.to_a if material.kind == :light

      [material.kind, material.fuzz, material.scatter(toward, triangle.hit(toward, 0.001, 10), Caustics::Rng.new(1)).last.to_a]
    end

    expect(scene.objects).to eq(triangles)
    expect(seen).to eq([
      [:lambertian, 0, [0.5, 0.25, 1]],
      [:metal, 0.25, [0.5, 0.25, 1]],
      [:lambertian, 0, [0.5, 0.25, 1]],
      [:metal, 0, [0.5, 0, 1]],
      [:lambertian, 0, [0, 0.25, 0]],
      [3, 2, 1],
      [:lambertian, 0, [0.5, 0.25, 1]],
      [:lambertian, 0, [0.5, 0.5, 0.5]]
    ])

    glass = scene.dielectric(1.5)
    expect(scene.model(source, material: glass).map(&:material)).to all(be(glass))
    missing = Struct.new(:world_primitives).new([primitive.call(look.new(base_color_factor: gray, base_color_texture: texture.new(path: "missing.png")))])
    expect { expect(scene.model(missing).first.material.color.to_a).to eq([0.5, 0.25, 1]) }.to output(/skipped a model texture.*missing\.png/).to_stderr
    expect { scene.model(Object.new) }.to raise_error(Caustics::UnsupportedError, /world_primitives/)
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  it "renders vertex colors, opacity, and textures that shine" do
    scene = Caustics::Scene.new
    square = lambda do |z, **look|
      scene.mesh(positions: [[-1, 1, z], [1, 1, z], [-1, -1, z], [1, -1, z]], indices: [0, 2, 1, 1, 2, 3], uvs: [[0, 0], [1, 0], [0, 1], [1, 1]], **look)
    end
    hits = lambda do |x, y|
      scene.hit(Caustics::Ray.new(Caustics::Vec3.new(x, y, 3), Caustics::Vec3.new(0, 0, -1)), 0.001, Float::INFINITY)
    end

    square.call(0, material: scene.lambertian([0.5, 1, 1]), colors: [[1, 0, 0], [0, 1, 0], [1, 0, 0, 0.5], [0, 1, 0]])
    hit = hits.call(-0.5, 0.25)
    color = hit.material.scatter(Caustics::Ray.new(Caustics::Vec3.new, Caustics::Vec3.new(0, 0, -1)), hit, Caustics::Rng.new).last
    expect(color.to_a.map { |value| value.round(9) }).to eq([0.375, 0.25, 0])

    # The left half is solid, so rays reach the first square on the right only.
    half = Tessel::Image.from_rgba(2, 1, [0, 0, 255, 255, 255, 255, 255, 0].pack("C*"))
    square.call(1, material: scene.lambertian, opacity: scene.image_texture(half))
    expect([-0.5, 0.5].map { |x| hits.call(x, 0.25).t.round(6) }).to eq([2, 3])

    square.call(2, material: scene.lambertian, opacity: 0.25)
    random = Random.new(1)
    solid = Array.new(4000) { hits.call(random.rand(-1.0..1.0), random.rand(-1.0..1.0)).t < 1.5 }.count(true)
    expect(solid.fdiv(4000)).to be_within(0.03).of(0.25)
    [-0.1, 1.5].each { |opacity| expect { square.call(3, material: scene.lambertian, opacity: opacity) }.to raise_error(ArgumentError, /opacity/) }
    expect { square.call(3, material: scene.lambertian, colors: [[1, 1, 1]]) }.to raise_error(ArgumentError, /mesh colors must match/)

    screen = Caustics::Scene.build do
      background sky: false
      camera from: [0, 0, 3], to: [0, 0, 0], fov: 60
      mesh positions: [[-1, 1, 0], [1, 1, 0], [-1, -1, 0], [1, -1, 0]], indices: [0, 2, 1, 1, 2, 3], uvs: [[0, 0], [1, 0], [0, 1], [1, 1]],
           material: diffuse_light(image_texture(half))
      plane point: [0, -1, 0], normal: [0, 1, 0], material: lambertian
    end
    image = Caustics.render(screen, width: 8, height: 8, spp: 64, max_depth: 2)
    expect([image[3, 3], image[4, 3], image[3, 0]]).to eq([[0, 0, 255, 255], [255, 255, 255, 255], [0, 0, 0, 255]])
    expect(image[4, 6].first).to be > 40
  end

  it "keeps the metal, glass, glow, and opacity of glTF materials" do
    texture = Struct.new(:image, :path, keyword_init: true)
    look = Struct.new(:base_color_factor, :base_color_texture, :metallic, :roughness, :metallic_roughness_texture, :emissive, :emissive_texture,
                      :alpha_mode, :alpha_cutoff, :transmission, :ior, :normal_texture, :normal_scale, keyword_init: true)
    part = Struct.new(:mode, :positions, :indices, :normals, :uvs, :colors, :material, keyword_init: true)
    pixels = ->(*bytes) { texture.new(image: Tessel::Image.from_rgba(2, 1, bytes.pack("C8"))) }
    triangle = lambda do |scene, colors: nil, uvs: [[0, 0], [1, 0], [0, 1]], **options|
      source = part.new(mode: :triangles, positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2], uvs: uvs, colors: colors,
                        material: look.new(base_color_factor: [1, 1, 1, 1], metallic: 0, roughness: 1, **options))
      scene.model(Struct.new(:world_primitives).new([source])).first
    end
    scene = Caustics::Scene.new
    relief = triangle.call(scene, normal_texture: pixels.call(*[218, 128, 218, 255] * 2), normal_scale: -1)
    expect(relief.hit(Caustics::Ray.new(Caustics::Vec3.new(0.2, 0.1, 1), Caustics::Vec3.new(0, 0, -1)), 0.001, 10).normal.x).to be_within(0.01).of(-Math.sqrt(0.5))
    left, right = [0.2, 0.7].map { |x| Caustics::Ray.new(Caustics::Vec3.new(x, 0.1, 1), Caustics::Vec3.new(0, 0, -1)) }
    relief = triangle.call(scene, normal_texture: pixels.call(*[218, 128, 218, 255] * 2))
    expect(relief.hit(left, 0.001, 10).normal.x).to be_within(0.01).of(Math.sqrt(0.5))
    flat = triangle.call(scene, uvs: nil, normal_texture: pixels.call(*[218, 128, 218, 255] * 2))
    expect([flat.normal_map, flat.hit(left, 0.001, 10).normal.to_a]).to eq([nil, [0, 0, 1]])
    color = ->(shape, ray) { shape.material.scatter(ray, shape.hit(ray, 0.001, 10), Caustics::Rng.new(1)).last.to_a }

    painted = triangle.call(scene, colors: [[1, 0.5, 0, 1]] * 3, base_color_texture: pixels.call(255, 255, 255, 255, 0, 255, 0, 255))
    expect([left, right].map { |ray| color.call(painted, ray).map { |value| value.round(9) } }).to eq([[1, 0.5, 0], [0, 0.5, 0]])

    worn = triangle.call(scene, metallic: 1, roughness: 0.5, metallic_roughness_texture: pixels.call(0, 255, 255, 255, 0, 255, 0, 255))
    expect([left, right].map { |ray| worn.material.pick(worn.hit(ray, 0.001, 10), Caustics::Rng.new).then { |material| [material.kind, material.fuzz] } })
      .to eq([[:metal, 0.25], [:lambertian, 0]])

    glowing = triangle.call(scene, emissive: [2, 2, 2], emissive_texture: pixels.call(255, 0, 0, 255, 0, 0, 0, 255))
    expect([left, right].map { |ray| glowing.material.emission_at(glowing.hit(ray, 0.001, 10)).to_a }).to eq([[2, 0, 0], [0, 0, 0]])
    expect(color.call(glowing, right)).to eq([1, 1, 1])

    bottle = triangle.call(scene, base_color_factor: [0.2, 0.9, 0.3, 1], transmission: 1, ior: 1.33)
    expect([bottle.material.kind, bottle.material.index, color.call(bottle, left)]).to eq([:dielectric, 1.33, [0.2, 0.9, 0.3]])

    faint = pixels.call(9, 9, 9, 200, 9, 9, 9, 100)
    seen = ->(**options) { triangle.call(scene, base_color_texture: faint, **options).then { |shape| [left, right].map { |ray| !shape.hit(ray, 0.001, 10).nil? } } }
    expect(seen.call(alpha_mode: "MASK")).to eq([true, false])
    expect(seen.call(alpha_mode: "MASK", alpha_cutoff: 0.2)).to eq([true, true])
    expect(seen.call(alpha_mode: "OPAQUE", alpha_cutoff: 0.9)).to eq([true, true])
    expect([0.4, 0.6].map { |alpha| seen.call(alpha_mode: "MASK", base_color_texture: nil, base_color_factor: [1, 1, 1, alpha]) }).to eq([[false, false], [true, true]])
    expect(seen.call(alpha_mode: "BLEND", base_color_factor: [1, 1, 1, 0])).to eq([false, false])
    expect(seen.call(base_color_factor: [1, 1, 1, 0])).to eq([true, true])
  end

  it "loads a model by its path with Riggle" do
    part = Struct.new(:mode, :positions, :indices, :normals, :uvs, :material).new(:triangles, [[0, 0, 0], [1, 0, 0], [0, 1, 0]], [0, 1, 2])
    source = Struct.new(:world_primitives).new([part])
    riggle = stub_const("Riggle", Module.new { def self.load(_path) = nil })
    allow(riggle).to receive(:load).and_return(source)
    scene = Caustics::Scene.new
    allow(scene).to receive(:require).with("riggle")

    ["duck.glb", Pathname("duck.glb")].each { |path| expect(scene.model(path).map { |triangle| triangle.b.to_a }).to eq([[1, 0, 0]]) }
    expect(riggle).to have_received(:load).with("duck.glb").once
    expect(riggle).to have_received(:load).with(Pathname("duck.glb")).once
    allow(scene).to receive(:require).with("riggle").and_raise(LoadError, "cannot load such file -- riggle")
    expect { scene.model("duck.glb") }.to raise_error(Caustics::UnsupportedError, "Riggle is required to load models: cannot load such file -- riggle")
  end

  describe "a model without a scene" do
    let(:riggle) do
      <<~RUBY
        module Riggle
          Point = Struct.new(:x, :y, :z)
          Box = Struct.new(:min, :max) { def radius = Math.sqrt(min.to_a.zip(max.to_a).sum { |low, high| (high - low)**2 }) / 2 }
          Part = Struct.new(:mode, :positions, :indices, :normals, :uvs, :material)
          Model = Struct.new(:world_primitives) do
            def bounds = Box.new(*%i[min max].map { |side| Point.new(*world_primitives.first.positions.map(&:to_a).transpose.map(&side)) })
          end

          def self.load(path, **options)
            raise ArgumentError, "\#{File.basename(path)} is broken" if path.include?("broken")

            corners = [[10, 0, 0], [14, 0, 0], [10, 2, 0], [10, 0, 4]].map { |point| Point.new(*point) }
            Model.new([Part.new(path.include?("points") ? :points : :triangles, corners, [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3], ([Point.new(0, 0, 1)] * 4 if options[:normals]))])
          end
        end
      RUBY
    end

    it "stands on the floor in the middle, in front of the camera" do
      stub_const("Riggle", Module.new)
      eval(riggle)
      allow_any_instance_of(Caustics::Scene).to receive(:require).with("riggle").and_return(true)
      model = Riggle.load("a.stl")
      boxes = %i[y z].map do |up|
        scene = Caustics::Scene.studio(model, up: up)
        expect(scene.camera.origin.y).to be > 1
        points = scene.objects.grep(Caustics::Triangle).flat_map { |triangle| [triangle.a, triangle.b, triangle.c].map(&:to_a) }
        points.transpose.map { |values| values.minmax.map { |value| (value * 3).round(6) } }
      end
      # The model is 4 wide, 2 high, and 4 deep, so its ball has a radius of 3. With z up, it is 4 high and 2 deep.
      expect(boxes).to eq([[[-2, 2], [0, 2], [-2, 2]], [[-2, 2], [0, 4], [-1, 1]]])
      expect(Caustics::Scene.studio("a.ply").objects.first.normals).not_to be_nil
      expect(Caustics::Scene.studio("a.stl").objects.first.normals).to be_nil
      distances = [16 / 9.0, 0.5].map { |aspect| (Caustics::Scene.studio(model, aspect: aspect).camera.origin - Caustics::Vec3.new(0, 1 / 3.0, 0)).length }
      expect(distances).to match([be_within(0.01).of(1.05 / Math.sin(Math::PI / 12)), be_within(0.01).of(1.05 / Math.sin(Math.atan(Math.tan(Math::PI / 12) / 2)))])
      expect { Caustics::Scene.studio(model, up: :x) }.to raise_error(ArgumentError, "up must be :y or :z, got :x")
      expect { Caustics::Scene.studio(Riggle.load("points.ply")) }.to raise_error(ArgumentError, "the model has no triangles")
    end

    it "renders with the command" do
      Dir.mktmpdir do |directory|
        File.write("#{directory}/riggle.rb", riggle)
        %w[a.stl a.3mf broken.obj].each { |name| File.write("#{directory}/#{name}", "") }
        root = File.expand_path("..", __dir__)
        run = ->(*arguments) { Open3.capture3(ENV.to_h.merge("RUBYLIB" => [directory, ENV["RUBYLIB"]].compact.join(":")), RbConfig.ruby, "-I#{root}/lib", "#{root}/exe/caustics", "render", *arguments, "--size", "24x16", "--spp", "2", chdir: directory) }
        results = { "a.stl" => [], "a.3mf" => [], "z" => %w[--up z] }.map do |name, options|
          expect(run.call(name == "z" ? "a.stl" : name, *options, "-o", "#{name}.png")).to match(["#{name}.png\n", "", be_success])
          Tessel.read("#{directory}/#{name}.png")
        end
        expect([results[0] == results[1], results[1] == results[2]]).to eq([false, true])
        expect(run.call("broken.obj")[1]).to eq("caustics: broken.obj is broken\n")
        File.write("#{directory}/scene.rb", "SCENE = Caustics::Scene.new")
        expect(run.call("scene.rb", "--up", "z")[1]).to eq("caustics: --up is only valid with a model\n")
      end
    end
  end

  it "turns the screen colors of PLY and OBJ models into light, as those of images" do
    look = Struct.new(:base_color_factor, :base_color_texture, :emissive, :metallic, :roughness, :alpha_mode, keyword_init: true)
    part = Struct.new(:mode, :positions, :indices, :normals, :uvs, :colors, :material, keyword_init: true)
    source = Struct.new(:world_primitives, :linear_colors)
    corners = { mode: :triangles, positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2] }
    parts = [part.new(**corners, colors: [[0.5, 1, 0, 1]] * 3), part.new(**corners, material: look.new(base_color_factor: [0.5, 0.1, 1, 1], emissive: [0, 0, 0]))]
    results = [false, true, nil].map do |linear|
      painted, plain = Caustics::Scene.new.model(source.new(parts, linear))
      [painted.colors.first.to_a, plain.material.color.to_a]
    end
    expect(results.first).to match([[0.25, 1, 0], [0.25, be_within(1e-12).of(0.01), 1]])
    expect(results.drop(1)).to eq([[[0.5, 1, 0], [0.5, 0.1, 1]]] * 2)
  end

  it "scales, turns, and moves a model" do
    part = Struct.new(:mode, :positions, :indices, :normals, :uvs, :material, keyword_init: true)
    source = Struct.new(:world_primitives).new([part.new(mode: :triangles, positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2], normals: [[0, 0, 1]] * 3)])
    scene = Caustics::Scene.new

    triangle, = scene.model(source, position: [5, 6, 7], rotation: [90, 90, 0], scale: 2)
    expect([triangle.a, triangle.b, triangle.c].map { |corner| corner.to_a.map { |value| value.round(9) } }).to eq([[5, 6, 7], [5, 6, 5], [7, 6, 7]])
    hit = triangle.hit(Caustics::Ray.new(Caustics::Vec3.new(5.5, 5, 6.5), Caustics::Vec3.new(0, 1, 0)), 0.001, 10)
    expect(hit.normal.to_a.map { |value| value.round(9) }).to eq([0, -1, 0])

    [{ scale: 0 }, { scale: Float::NAN }, { position: [0, 0, Float::INFINITY] }].each do |options|
      expect { scene.model(source, **options) }.to raise_error(ArgumentError, /model/)
    end
    expect(scene.objects.length).to eq(1)
  end

  it "rejects mesh normals and UVs that do not fit the positions" do
    scene = Caustics::Scene.new
    material = scene.lambertian([1, 1, 1])
    [{ normals: [[0, 0, 1]] }, { uvs: [[0, 0]] }, { uvs: [[0, 0, 0]] * 3 }, { uvs: [[0, Float::NAN]] * 3 }].each do |attributes|
      expect { scene.mesh(positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2], material: material, **attributes) }.to raise_error(ArgumentError, /mesh (normals|uvs)/)
    end
    expect(scene.objects).to be_empty
  end

  it "rejects malformed mesh indices without changing the scene" do
    scene = Caustics::Scene.new
    positions = [[0, 0, 0], [1, 0, 0], [0, 1, 0]]
    [[0, 1], [0, 1, 3], [0, 1, -1], [0, 1, nil]].each do |indices|
      expect { scene.mesh(positions: positions, indices: indices, material: scene.lambertian) }.to raise_error(ArgumentError, /mesh ind/)
    end
    expect(scene.objects).to be_empty
  end

  it "combines bounded and unbounded scene objects" do
    scene = Caustics::Scene.new
    material = Caustics::Material.new
    scene.plane(point: [0, 0, 0], normal: [0, 0, 1], material: material)
    scene.sphere(center: [0, 0, -1], radius: 0.25, material: material)
    ray = Caustics::Ray.new(Caustics::Vec3.new(0, 0, 1), Caustics::Vec3.new(0, 0, -1))

    expect(scene.hit(ray, 0.001, Float::INFINITY).t).to be_within(1e-10).of(1.0)
  end

  it "renders the same pixels with one or multiple workers" do
    scene = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 0.5, material: lambertian([0.8, 0.2, 0.2]) }
    single = Caustics.render(scene, width: 4, height: 7, spp: 2, workers: 1, seed: 7)
    [2, 3, 7, 9].each do |workers|
      parallel = Caustics.render(scene, width: 4, height: 7, spp: 2, workers: workers, seed: 7)
      expect(parallel.bytes).to eq(single.bytes)
    end
  end

  it "reports completed rows with any number of workers" do
    [1, 3].each do |workers|
      progress = []
      Caustics.render(Caustics::Scene.new, width: 4, height: 5, spp: 1, workers: workers, progress: ->(completed, total) { progress << [completed, total] })

      expect(progress.map(&:last).uniq).to eq([5])
      expect(progress.map(&:first)).to eq(progress.map(&:first).uniq.sort)
      expect(progress.last).to eq([5, 5])
    end
  end

  it "fails when a render worker fails" do
    scene = Caustics::Scene.new
    allow(scene).to receive(:hit).and_raise("broken")

    expect { Caustics.render(scene, width: 4, height: 4, workers: 2) }.to raise_error(Caustics::Error, /render worker failed/)
  end

  it "writes an image to the standard output" do
    command = [RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), File.expand_path("../exe/caustics", __dir__)]
    Dir.mktmpdir do |directory|
      stdout, stderr, status = Open3.capture3(*command, "render", "scenes/shader.rb", "--size", "4x2", "--spp", "1", "-o", "-", chdir: directory)
      expect(status.success?).to be(true), stderr
      image = Tessel::PNG.decode(stdout.b)
      expect([image.width, image.height, Dir.children(directory)]).to eq([4, 2, []])
      expect(Open3.capture3(*command, "preview", "scenes/shader.rb", "-o", "-", chdir: directory)[1]).to eq("caustics: unknown image format: -\n")
    end
  end

  it "finds the included scenes from any directory" do
    command = File.expand_path("../exe/caustics", __dir__)
    library = File.expand_path("../lib", __dir__)
    Dir.mktmpdir do |directory|
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", library, command, "render", "scenes/cornell.rb", "--size", "4x4", "--spp", "1", chdir: directory)
      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("out.png\n")

      Dir.mkdir(File.join(directory, "scenes"))
      File.write(File.join(directory, "scenes", "shader.rb"), "abort 'my own scene'")
      expect(Open3.capture3(RbConfig.ruby, "-I", library, command, "render", "scenes/shader.rb", chdir: directory)[1]).to eq("my own scene\n")
    end
  end

  it "shows the progress of a render in a terminal only" do
    root = File.expand_path("..", __dir__)
    Dir.mktmpdir do |directory|
      output = File.join(directory, "out.png")
      command = [RbConfig.ruby, "exe/caustics", "render", File.join(root, "scenes", "shader.rb"), "--size", "8x8", "--workers", "1", "-o", output]
      terminal = +""
      PTY.spawn(*command, chdir: root) do |reader, _writer, pid|
        loop { terminal << reader.readpartial(4096) }
      rescue EOFError, Errno::EIO
        Process.wait(pid)
      end

      expect(terminal).to match(/\rcaustics: 12%, \d+:\d\d left +.*\r +\r#{Regexp.escape(output)}\r\n\z/)
      expect(Open3.capture3(*command, chdir: root).first(2)).to eq(["#{output}\n", ""])
    end
  end

  it "handles one-pixel images" do
    expect(Caustics.render(Caustics::Scene.new, width: 1, height: 1).bytes.bytesize).to eq(4)
  end

  it "names what the shader engines cannot draw" do
    fog = Class.new { def bounding_box = Caustics::Aabb.new(minimum: Caustics::Vec3.new, maximum: Caustics::Vec3.new) }
    stub_const("Fog", fog)
    stripes = Class.new { def value(_point) = Caustics::Vec3.new(1, 0, 0) }.new
    striped = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian(stripes) }
    foggy = Caustics::Scene.new.tap { |scene| scene.objects << fog.new }

    expect { Caustics::Engines::ShaderCodegen.generate(striped) }.to raise_error(Caustics::UnsupportedError, /textures of Caustics/)
    expect { Caustics::Engines::ShaderCodegen.generate(foggy) }.to raise_error(Caustics::UnsupportedError, /cannot draw Fog/)
  end

  it "scatters a ray that would have no direction in the shader engines" do
    scene = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian }

    expect(Caustics::Engines::ShaderCodegen.generate(scene)).to match(/if dot\(ray_direction, ray_direction\) < [\d.]+\s+ray_direction = hit_normal/)
  end

  it "generates RLSL source for constant-colored spheres" do
    scene = Caustics::Scene.build do
      camera from: [0, 0, 3], to: [0, 0, 0]
      sphere center: [0, 0, 0], radius: 0.5, material: lambertian([1, 0, 0])
    end

    source = Caustics::Engines::ShaderCodegen.generate(scene)
    expect(source).to include("center_0 = vec3(0.000000000, 0.000000000, 0.000000000)")
    expect(source).to include("color")
    expect(source).to include("while sample < uniforms.spp")
    expect(source).to match(/if dot\(ray_direction, hit_normal\) > 0\.0\s+hit_normal = hit_normal \* -1\.0/)
  end

  it "uses checker textures as diffuse material colors" do
    scene = Caustics::Scene.build do
      sphere center: [0, 0, 0], radius: 1, material: lambertian(checker([1, 0, 0], [0, 0, 1]))
    end
    expect(Caustics.render(scene, width: 2, height: 2, spp: 1).bytes.bytesize).to eq(16)
  end

  it "samples image textures from repeatable point coordinates" do
    image = Tessel::Image.from_rgba(2, 1, [255, 0, 0, 255, 0, 255, 0, 255].pack("C*"))
    texture = Caustics::ImageTexture.new(image: image)

    expect(texture.value(Caustics::Vec3.new(0.1, 0, 0)).to_a).to eq([1.0, 0.0, 0.0])
    expect(texture.value(Caustics::Vec3.new(1.1, 0, 0)).to_a).to eq([0.0, 1.0, 0.0])
    expect(Caustics::Scene.new.lambertian(texture).scatter(
      Caustics::Ray.new(Caustics::Vec3.new(0, 0, 1), Caustics::Vec3.new(0, 0, -1)),
      Caustics::Hit.new(point: Caustics::Vec3.new(0.1, 0, 0), normal: Caustics::Vec3.new(0, 0, 1),
                        t: 1, front_face: true, material: nil), Caustics::Rng.new
    ).last.to_a).to eq([1.0, 0.0, 0.0])
  end

  it "shows image textures in their own colors under white light" do
    image = Tessel::Image.new(1, 1)
    image[0, 0] = [200, 128, 40, 255]
    scene = Caustics::Scene.build do
      camera from: [0, 0, 3], to: [0, 0, 0], fov: 20
      sphere center: [0, 0, 0], radius: 100, material: diffuse_light([1, 1, 1])
      quad a: [-2, -2, 0], b: [2, -2, 0], c: [2, 2, 0], d: [-2, 2, 0], material: lambertian(Caustics::ImageTexture.new(image: image))
    end

    expect(Caustics.render(scene, width: 1, height: 1, spp: 1)[0, 0]).to eq([200, 128, 40, 255])
  end

  describe "lamps" do
    # Looks at the point of a floor below a lamp and returns its brightness.
    def floor_light(spp:, max_depth: 2, material: nil, engine: :ruby, clamp: nil, &block)
      scene = Caustics::Scene.build do
        background sky: false
        camera from: [3, 3, 0], to: [0, 0, 0], fov: 0.1
        plane point: [0, 0, 0], normal: [0, 1, 0], material: material || lambertian([0.5, 0.5, 0.5])
        instance_eval(&block)
      end
      Caustics.render(scene, width: 1, height: 1, spp: spp, max_depth: max_depth, engine: engine, clamp: clamp)[0, 0].first.fdiv(255)**2
    end

    # Paths that meet the lamps by chance need many more samples.
    { ruby: 64, rlsl_c: 4096 }.each do |engine, spp|
      it "lights diffuse surfaces from small lamps with few samples of the #{engine} engine" do
        ball = floor_light(spp: spp, engine: engine) { sphere center: [0, 2, 0], radius: 0.05, material: diffuse_light([800, 800, 800]) }
        expect(ball).to be_within(0.01).of(0.5 * 800 * (0.05 / 2)**2)

        sheet = floor_light(spp: spp, engine: engine) { quad a: [-0.05, 2, -0.05], b: [0.05, 2, -0.05], c: [0.05, 2, 0.05], d: [-0.05, 2, 0.05], material: diffuse_light([400, 400, 400]) }
        expect(sheet).to be_within(0.01).of(0.5 * 400 * 0.01 / 4 / Math::PI)

        both = floor_light(spp: spp * 8, engine: engine) do
          sphere center: [0, 2, 0], radius: 0.05, material: diffuse_light([400, 400, 400])
          sphere center: [0, 2, 0.5], radius: 0.05, material: diffuse_light([10, 10, 10])
          sphere center: [0, 1.5, 3], radius: 0.05, material: lambertian([0, 0, 0])
        end
        expect(both).to be_within(0.01).of(0.5 * (400 * (0.05 / 2)**2 + 10 * 0.05**2 / 4.25 * 4 / 4.25))
      end
    end

    it "counts the light of large lamps once in the shader engines" do
      near = floor_light(spp: 4096, engine: :rlsl_c) { sphere center: [0, 1, 0], radius: 0.6, material: diffuse_light([2, 2, 2]) }
      expect(near).to be_within(0.01).of(0.5 * 2 * 0.6**2)

      dome = floor_light(spp: 4096, engine: :rlsl_c) do
        sphere center: [0, 0, 0], radius: 20, material: diffuse_light([0.4, 0.4, 0.4])
        sphere center: [0, 2, 0], radius: 0.05, material: diffuse_light([400, 400, 400])
      end
      expect(dome).to be_within(0.01).of(0.5 * (0.4 + 400 * (0.05 / 2)**2))
    end

    it "clamps the lamp light that arrives over a mirror, but not the direct light" do
      lit = lambda do |scene|
        scene.sphere center: [0, 1, 1], radius: 0.5, material: scene.diffuse_light([8, 8, 8])
        scene.plane point: [-1, 0, 0], normal: [1, 0, 0], material: scene.metal([1, 1, 1])
      end

      { ruby: 2048, rlsl_c: 8192 }.each do |engine, spp|
        direct = floor_light(spp: spp, engine: engine) { lit.call(self) }
        expect(floor_light(spp: spp, max_depth: 3, engine: engine) { lit.call(self) }).to be > direct + 0.04
        expect(floor_light(spp: spp, max_depth: 3, engine: engine, clamp: 1e-6) { lit.call(self) }).to be_within(0.005).of(direct)
        expect(floor_light(spp: spp, engine: engine, clamp: 1e-6) { lit.call(self) }).to eq(direct)
      end
    end

    it "does not clamp the lamps that the camera sees in a mirror" do
      scene = Caustics::Scene.build do
        background sky: false
        camera from: [0, 1, 3], to: [0, 0, 0], fov: 0.1
        plane point: [0, 0, 0], normal: [0, 1, 0], material: metal([1, 1, 1])
        sphere center: [0, 1, -3], radius: 0.5, material: diffuse_light([0.5, 0.5, 0.5])
        sphere center: [9, 1, 0], radius: 0.5, material: lambertian
      end
      images = %i[ruby rlsl_c].product([nil, 0.01]).map { |engine, clamp| Caustics.render(scene, width: 1, height: 1, engine: engine, clamp: clamp)[0, 0].first }

      expect(images).to all(be_within(1).of(180))
    end

    it "loses the light of lamps in fog" do
      %i[ruby rlsl_c].each do |engine|
        clear, foggy = [false, true].map do |fog|
          scene = Caustics::Scene.build do
            camera from: [0, 1, 0.001], to: [0, 0, 0], fov: 0.1
            background sky: false
            fog "black", visibility: 20 if fog
            plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.5, 0.5, 0.5])
            sphere center: [0, 10, 0], radius: 0.1, material: diffuse_light([4000, 4000, 4000])
          end
          Caustics.render(scene, width: 1, height: 1, spp: 64, engine: engine)[0, 0].first
        end
        # The light travels 10 from the lamp to the floor and 1 to the camera.
        expect((foggy / clear.to_f)**2).to be_within(0.02).of(0.05**(11 / 20.0))
      end
    end

    it "rejects a clamp that would remove all light" do
      [0, -1, Float::NAN, Float::INFINITY].each do |clamp|
        expect { Caustics.render(Caustics::Scene.new, width: 1, height: 1, clamp: clamp) }.to raise_error(ArgumentError, /clamp must be positive/)
      end
    end

    it "keeps shadows and the limit of bounces" do
      lamp = ->(scene) { scene.sphere center: [0, 2, 0], radius: 0.05, material: scene.diffuse_light([800, 800, 800]) }

      %i[ruby rlsl_c].each do |engine|
        expect(floor_light(spp: 16, engine: engine) { lamp.call(self) }).to be > 0.1
        expect(floor_light(spp: 16, max_depth: 1, engine: engine) { lamp.call(self) }).to eq(0)
      end
      [->(scene) { scene.sphere center: [0, 1, 0], radius: 0.2, material: scene.lambertian },
       ->(scene) { scene.plane point: [0, 1.5, 0], normal: [0, 1, 0], material: scene.lambertian([0, 0, 0]) }].each do |cover|
        from_below = Caustics::Scene.build { background sky: false }
        lamp.call(from_below)
        cover.call(from_below)
        from_below.quad(a: [-1, 0, -1], b: [1, 0, -1], c: [1, 0, 1], d: [-1, 0, 1], material: from_below.lambertian)
        from_below.camera(from: [0.5, 0.5, 0], to: [0, 0, 0], fov: 0.1)
        %i[ruby rlsl_c].each do |engine|
          expect(Caustics.render(from_below, width: 1, height: 1, spp: 16, max_depth: 2, engine: engine)[0, 0]).to eq([0, 0, 0, 255])
        end
      end
    end

    it "counts the lamps that a material with its own scattering finds" do
      upward = Class.new(Caustics::Material) do
        def scatter(_ray, hit, _rng) = [Caustics::Ray.new(hit.point, Caustics::Vec3.new(0, 1, 0)), color]
      end.new(color: Caustics::Vec3.new(0.5, 0.5, 0.5))

      expect(floor_light(spp: 4, material: upward) { sphere center: [0, 2, 0], radius: 0.05, material: diffuse_light([0.5, 0.5, 0.5]) }).to be_within(0.005).of(0.25)
    end
  end

  describe "denoising" do
    room = Caustics::Scene.build do
      background sky: false
      camera from: [0, 2, 5], to: [0, 0.8, 0], fov: 40
      plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian(checker([0.8, 0.8, 0.8], [0.1, 0.3, 0.1]))
      sphere center: [-0.7, 0.7, 0], radius: 0.7, material: lambertian([0.8, 0.3, 0.2])
      sphere center: [0.9, 0.6, 0], radius: 0.6, material: metal([0.9, 0.9, 0.9], fuzz: 0.2)
      sphere center: [2, 4, 3], radius: 0.8, material: diffuse_light([20, 20, 20])
    end
    size = { width: 64, height: 48 }
    channels = ->(image) { image.bytes.bytes.each_slice(4).flat_map { |pixel| pixel.first(3) } }
    error = ->(image, truth) { channels.call(image).zip(channels.call(truth)).sum { |value, right| (value - right)**2 } }

    it "comes closer to an image with many samples, in every part of it" do
      truth = Caustics.render(room, **size, spp: 1024, seed: 7, engine: :rlsl_c)
      plain, denoised = [false, true].map { |denoise| Caustics.render(room, **size, spp: 4, denoise: denoise) }

      expect(error.call(denoised, truth)).to be < error.call(plain, truth) / 3
      brightness = [truth, denoised].map { |image| channels.call(image).sum { |value| value.fdiv(255)**2 } }
      expect(brightness.last).to be_within(brightness.first * 0.05).of(brightness.first)
    end

    it "does not depend on the number of workers" do
      images = [1, 3].map { |workers| Caustics.render(room, **size, spp: 2, denoise: true, workers: workers).bytes }

      expect(images.uniq.length).to eq(1)
    end

    it "keeps what has no noise" do
      picture = Tessel::Image.new(4, 4)
      16.times { |index| picture[index % 4, index / 4] = [index * 16, 255 - index * 16, index.even? ? 0 : 255, 255] }
      screen = Caustics::Scene.build do
        background sky: false
        camera from: [0, 0, 2], to: [0, 0, 0], fov: 40
        mesh positions: [[-1, -1, 0], [1, -1, 0], [1, 1, 0], [-1, 1, 0]], indices: [0, 1, 2, 0, 2, 3],
             uvs: [[0, 1], [1, 1], [1, 0], [0, 0]], material: diffuse_light(image_texture(picture))
      end
      plain, denoised = [false, true].map { |denoise| Caustics.render(screen, width: 5, height: 5, spp: 2, denoise: denoise) }

      expect(channels.call(denoised).zip(channels.call(plain)).map { |left, right| (left - right).abs }.max).to be <= 40
    end

    it "rejects what it cannot smooth" do
      expect { Caustics.render(room, **size, spp: 1, denoise: true) }.to raise_error(ArgumentError, /at least 2 samples/)
      expect { Caustics.render(room, **size, spp: 2, denoise: true, engine: :rlsl_c) }.to raise_error(Caustics::UnsupportedError, /:ruby engine/)
    end
  end

  it "covers a pixel evenly with few samples" do
    scene = Caustics::Scene.build do
      background sky: false
      camera from: [0, 0, 3], to: [0, 0, 0], fov: 40
      quad a: [-9, -9, 0], b: [0, -9, 0], c: [0, 9, 0], d: [-9, 9, 0], material: diffuse_light([1, 1, 1])
    end
    covered = (1..20).map { |seed| Caustics.render(scene, width: 1, height: 1, spp: 64, seed: seed)[0, 0].first.fdiv(255)**2 }

    expect(covered).to all(be_within(0.04).of(0.5))
  end

  it "gives a color the same level with the Ruby and RLSL engines" do
    [0.0, 0.3, 0.55, 1.0].each do |light|
      scene = Caustics::Scene.build do
        camera from: [0, 0, 1], to: [0, 0, 0]
        plane point: [0, 0, 0], normal: [0, 0, 1], material: diffuse_light([light, light, light])
      end
      images = %i[ruby rlsl_c].map { |engine| Caustics.render(scene, width: 2, height: 2, engine: engine) }

      expect(images.last.bytes).to eq(images.first.bytes)
    end
  end

  it "makes the image brighter with the exposure of the camera" do
    scene = lambda do |light, exposure|
      Caustics::Scene.build do
        camera from: [0, 0, 3], to: [0, 0, 0], fov: 40, exposure: exposure
        background sky: [light, light, light]
        sphere center: [0, 0, 0], radius: 0.5, material: lambertian([0.5, 0.5, 0.5])
      end
    end

    [:ruby, :rlsl_c].each do |engine|
      images = [[0.125, 4], [0.5, 1], [4, 0.125]].map { |light, exposure| Caustics.render(scene.call(light, exposure), width: 8, height: 8, spp: 2, engine: engine).bytes }
      expect(images.uniq.length).to eq(1)
    end
    denoised = [[0.125, 4], [0.5, 1]].map { |light, exposure| Caustics.render(scene.call(light, exposure), width: 8, height: 8, spp: 2, denoise: true).bytes }
    expect(denoised.uniq.length).to eq(1)
    expect { Caustics::Camera.new(exposure: 0) }.to raise_error(ArgumentError, "camera exposure must be finite and positive")
  end

  it "renders the same image with the Ruby and RLSL engines" do
    ball = Caustics::Scene.build do
      camera(from: [0, 0, 3], to: [0, 0, 0], fov: 40)
      sphere(center: [0, 0, 0], radius: 1, material: lambertian([0.2, 0.4, 0.6]))
    end
    blurred = Caustics::Scene.build do
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40, aperture: 1.5, focus_distance: 1.5)
      sphere(center: [0, 0, 0], radius: 1, material: lambertian([0.1, 0.1, 0.1]))
    end
    lit = Caustics::Scene.build do
      background(sky: false)
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40)
      sphere(center: [0, 0, -3], radius: 2.5, material: lambertian([0.9, 0.5, 0.2]))
      sphere(center: [0, 0, 20], radius: 15, material: diffuse_light([0.8, 0.8, 0.8]))
      sphere(center: [-0.9, 0.9, 0], radius: 0.3, material: diffuse_light([4, 0, 0.5]))
      sphere(center: [0.9, 0.9, 0], radius: 0.3, material: diffuse_light([0, 0, 0]))
    end
    mirrors = Caustics::Scene.build do
      background(sky: false)
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40)
      sphere(center: [-0.7, 0.7, 0], radius: 0.65, material: metal([0.9, 0.3, 0.1]))
      sphere(center: [0.7, -0.7, 0], radius: 0.65, material: metal([0.2, 0.9, 0.6], fuzz: 0.8))
      sphere(center: [0.7, 0.7, 0], radius: 0.65, material: dielectric(2.4))
      sphere(center: [0, 8, 10], radius: 6, material: diffuse_light([3, 3, 3]))
    end
    glass = Caustics::Scene.build do
      background(sky: false)
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40)
      sphere(center: [-0.7, 0.7, 0], radius: 0.65, material: dielectric(1.5))
      sphere(center: [0.7, 0.7, 0], radius: 0.65, material: dielectric(0.3))
      sphere(center: [-0.7, -0.7, 0], radius: 0.65, material: dielectric(2.4))
      sphere(center: [0.7, -0.7, 0], radius: 0.65, material: metal([0.8, 0.8, 0.8], fuzz: 0.2))
      sphere(center: [0, 0, -20], radius: 12, material: diffuse_light([0.9, 0.7, 0.5]))
    end
    flat = Caustics::Scene.build do
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40)
      plane(point: [0, -1, 0], normal: [0, 1, 0], material: lambertian([0.2, 0.3, 0.1]))
      triangle(a: [-1.3, 0.1, 0], b: [-0.1, 0.1, 0], c: [-0.1, 1.3, 0.2], material: lambertian([0.9, 0.1, 0.1]))
      quad(a: [0.1, 0.1, 0], b: [0.1, 1.2, 0], c: [1.2, 1.2, 0], d: [1.2, 0.1, 0], material: diffuse_light([0.1, 0.8, 0.3]))
      quad(a: [-1.2, -0.9, 0], b: [-0.1, -0.9, 0], c: [-0.1, -0.1, 0], d: [-1.2, -0.1, 0], material: metal([0.3, 0.4, 0.9]))
      triangle(a: [0.1, -0.9, 0.3], b: [1.3, -0.9, 0], c: [0.1, 0, 0], material: dielectric(1.5))
    end
    # A wavy sheet of 648 triangles in each quarter, more than the shader tests one by one.
    waves = Caustics::Scene.build do
      background(sky: false)
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40)
      sphere(center: [3, 3, 5], radius: 2, material: diffuse_light([6, 5, 4]))
      side = 19
      steps = [*0...side].product([*0...side])
      indices = steps.reject { |x, y| x == side - 1 || y == side - 1 }.flat_map { |x, y| (y + x * side).then { |first| [first, first + side, first + 1, first + 1, first + side, first + side + 1] } }
      sheet = lambda do |left, bottom, **look|
        points = steps.map { |x, y| [left + 1.2 * x / (side - 1), bottom + 1.2 * y / (side - 1), 0.1 * Math.sin(x)] }
        mesh(positions: points, indices: indices, **look)
      end
      sheet.call(-1.25, 0.05, material: lambertian([0.8, 0.8, 0.8]), colors: steps.map { |x, y| [x / 18.0, y / 18.0, 0.5] })
      sheet.call(0.05, 0.05, material: metal([0.9, 0.7, 0.5], fuzz: 0.3), normals: steps.map { |x, _| [-0.3 * Math.cos(x), 0, 1] })
      sheet.call(-1.25, -1.25, material: lambertian([0.9, 0.3, 0.3]), opacity: 0.4)
      sheet.call(0.05, -1.25, material: dielectric(1.5, tint: [0.4, 0.9, 0.6]))
      plane(point: [0, 0, -1], normal: [0, 0, 1], material: lambertian([0.2, 0.5, 0.9]))
    end
    patterns = Caustics::Scene.build do
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40)
      sphere(center: [-0.7, 0.7, 0], radius: 0.65, material: metal(noise_texture(scale: 3), fuzz: 0.4))
      sphere(center: [0.7, 0.7, 0], radius: 0.65, material: diffuse_light(checker([0.9, 0.4, 0.1], [0.1, 0.2, 0.8], scale: 3)))
      sphere(center: [-0.7, -0.7, 0], radius: 0.65, material: lambertian(noise_texture(scale: 2, seed: 7)))
      sphere(center: [0.7, -0.7, 0], radius: 0.65, material: lambertian(checker([0.9, 0.9, 0.9], [0.1, 0.5, 0.2], scale: 2)))
    end
    # Each quarter is a sheet with an image, whose left and right half have different colors.
    images = Caustics::Scene.build do
      background(sky: false)
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 40)
      sphere(center: [3, 3, 5], radius: 2, material: diffuse_light([6, 5, 4]))
      picture = ->(*pixels, **options) { image_texture(Tessel::Image.from_rgba(2, 1, pixels.flatten.pack("C*")), **options) }
      sheet = lambda do |left, bottom, **look|
        points = [[left, bottom, 0], [left + 1.2, bottom, 0], [left + 1.2, bottom + 1.2, 0], [left, bottom + 1.2, 0]]
        mesh(positions: points, indices: [0, 1, 2, 0, 2, 3], uvs: [[0, 1], [1, 1], [1, 0], [0, 0]], **look)
      end
      colors = picture.call([230, 60, 20, 255], [20, 200, 90, 255], tint: [1, 0.8, 1])
      plane(point: [0, 0, -1], normal: [0, 0, 1], material: lambertian(picture.call([90, 90, 200, 255], [200, 90, 90, 255], scale: 3)))
      sheet.call(-1.25, 0.05, material: lambertian(colors))
      sheet.call(0.05, 0.05, material: Caustics::MetalMap.new(color: colors, image: picture.call([0, 90, 255, 255], [0, 0, 40, 255])))
      sheet.call(-1.25, -1.25, material: lambertian([0.9, 0.9, 0.2]), opacity: picture.call([0, 0, 0, 200], [0, 0, 0, 60]))
      sheet.call(0.05, -1.25, material: Caustics::Material.new(color: vec([0.4, 0.4, 0.4]), emission: colors),
                 opacity: Caustics::Opacity.new(1, image: picture.call([0, 0, 0, 128], [0, 0, 0, 127]), cutoff: 0.5))
    end
    scenes = [ball, blurred, lit, mirrors, glass, flat, waves]
    require "rlsl"
    outside = Caustics::Scene.build do
      camera(from: [0, 0, 4], to: [0, 0, 0], fov: 60)
      background(sky: Tessel::Image.from_rgba(4, 2, [[90, 20, 20, 255], [20, 160, 20, 255], [20, 20, 220, 255], [200, 200, 20, 255]].rotate(1).cycle(2).to_a.flatten.pack("C*")))
      sphere(center: [-1.2, 1.2, 0], radius: 1, material: metal([0.9, 0.9, 0.9]))
      sphere(center: [1.2, -1.2, 0], radius: 1, material: lambertian([0.9, 0.9, 0.9]))
    end
    globes = Caustics::Scene.build do
      camera from: [0, 0, 4], to: [0, 0, 0], fov: 60
      picture = image_texture(Tessel::Image.from_rgba(4, 2, Array.new(8) { |index| [index * 30, 255 - index * 30, (index % 3) * 100, 255] }.flatten.pack("C*")))
      sphere center: [-1.1, 1.1, 0], radius: 0.9, material: lambertian(picture), wrap: true
      sphere center: [1.1, 1.1, 0], radius: 0.9, material: diffuse_light(picture), wrap: true, rotation: [40, 70, 20]
      sphere center: [-1.1, -1.1, 0], radius: 0.9, material: lambertian(picture)
      mesh positions: [[0.2, -2, 0.3], [2, -2, 0.3], [1.1, -0.2, 0.3]], indices: [0, 1, 2], normals: [[0, 0, 1]] * 3, material: lambertian(picture)
    end
    coats = Caustics::Scene.build do
      camera from: [0, 0, 4], to: [0, 0, 0], fov: 40
      sphere center: [-0.7, 0.7, 0], radius: 0.65, material: glossy([0.8, 0.1, 0.1])
      sphere center: [0.7, 0.7, 0], radius: 0.65, material: glossy(checker([0.9, 0.9, 0.9], [0.1, 0.5, 0.2], scale: 2), fuzz: 0.3)
      mesh positions: [[-1.4, -1.4, 0], [1.4, -1.4, 0], [0, 0, 0]], indices: [0, 1, 2], colors: [[0, 0, 1]] * 3, material: glossy([1, 1, 1])
      sphere center: [0, 3, 3], radius: 1, material: diffuse_light([5, 5, 5])
    end
    # The left sheets are flat, and one shows its back. The right ones have smooth normals or a mirrored image.
    reliefs = Caustics::Scene.build do
      background sky: false
      camera from: [0, 0, 4], to: [0, 0, 0], fov: 40
      sphere center: [3, 3, 5], radius: 2, material: diffuse_light([6, 5, 4])
      picture = ->(*pixels) { image_texture(Tessel::Image.from_rgba(2, 1, pixels.flatten.pack("C*"))) }
      right, up = picture.call([240, 128, 180, 255], [128, 128, 255, 255]), Caustics::NormalMap.new(picture.call([128, 240, 180, 255], [20, 60, 160, 255]), strength: 0.8)
      sheet = lambda do |left, bottom, indices: [0, 1, 2, 0, 2, 3], uvs: [[0, 1], [1, 1], [1, 0], [0, 0]], **look|
        points = [[left, bottom, 0.2], [left + 1.2, bottom, 0], [left + 1.2, bottom + 1.2, 0], [left, bottom + 1.2, 0.2]]
        mesh positions: points, indices: indices, uvs: uvs, **look
      end
      sheet.call(-1.25, 0.05, material: lambertian([0.8, 0.8, 0.8]), normal_map: right)
      sheet.call(-1.25, -1.25, material: lambertian([0.9, 0.5, 0.3]), normal_map: up, indices: [0, 2, 1, 0, 3, 2])
      sheet.call(0.05, 0.05, material: lambertian([0.9, 0.9, 0.9]), normal_map: up, normals: [[-0.5, 0, 1], [0.5, 0, 1], [0.5, 0, 1], [-0.5, 0, 1]])
      sheet.call(0.05, -1.25, material: lambertian([0.3, 0.5, 0.9]), normal_map: right, uvs: [[1, 1], [0, 1], [0, 0], [1, 0]])
    end
    globe_reliefs = Caustics::Scene.build do
      background sky: false
      camera from: [0, 0, 4], to: [0, 0, 0], fov: 40
      map = image_texture(Tessel::Image.from_rgba(1, 1, [218, 170, 200, 255].pack("C*")))
      sphere center: [3, 3, 5], radius: 2, material: diffuse_light([6, 5, 4])
      sphere center: [-0.7, 0.4, 0], radius: 0.65, material: lambertian([0.8, 0.8, 0.8]), wrap: true, rotation: [40, 20, 0], normal_map: map
      sphere center: [0.7, 0.4, 0], radius: 0.65, material: lambertian([0.9, 0.5, 0.3]), wrap: true, normal_map: Caustics::NormalMap.new(map, strength: -1)
    end
    # A normal map does not change what a lamp gives.
    lamp_relief = Caustics::Scene.build do
      background sky: false
      camera from: [0, 0, 4], to: [0, 0, 0], fov: 40
      map = image_texture(Tessel::Image.from_rgba(1, 1, [250, 128, 135, 255].pack("C*")))
      mesh positions: [[-3, 0.6, 3], [3, 0.6, 3], [0, 0.6, -3]], indices: [0, 1, 2], uvs: [[0, 0], [1, 0], [0, 1]], normal_map: map, material: diffuse_light([0.7, 0.7, 0.7])
      plane point: [0, -0.6, 0], normal: [0, 1, 0], material: lambertian([0.5, 0.6, 0.7])
    end
    scenes.push(patterns, images, outside, globes, coats, reliefs, globe_reliefs, lamp_relief) unless Gem::Version.new(RLSL::VERSION) < Gem::Version.new("1.1.0")
    # Each process compiles one shader for the cache. Threads must not compile at the same time with RLSL 1.7 and older.
    scenes.map do |scene|
      fork do
        Caustics.render(scene, width: 16, height: 16, spp: 1, engine: :rlsl_c)
      ensure
        exit!
      end
    end.each { |pid| Process.wait(pid) }
    scenes.each do |scene|
      quarters = [Caustics.render(scene, width: 16, height: 16, spp: 64, workers: 4), Caustics.render(scene, width: 16, height: 16, spp: 512, engine: :rlsl_c)].map do |image|
        rows = image.bytes.bytes.each_slice(4).each_slice(16).each_slice(8).flat_map { |half| [half.flat_map { |row| row.first(8) }, half.flat_map { |row| row.last(8) }] }
        rows.flat_map { |quarter| quarter.transpose.first(3).map { |channel| channel.sum.fdiv(channel.length) } }
      end

      quarters.transpose.each { |ruby, shader| expect(shader).to be_within(6).of(ruby) }
    end
  end

  it "tilts a mesh as its normal map tells" do
    scene = Caustics::Scene.new
    # The normal faces 45 degrees to the right of the image, or up.
    right, up, away = [[218, 128, 218], [128, 218, 218], [255, 128, 128]].map { |pixel| scene.image_texture(Tessel::Image.from_rgba(1, 1, [*pixel, 255].pack("C*"))) }
    normal = lambda do |map, uvs: [[0, 0], [1, 0], [0, 1], [1, 1]], indices: [0, 2, 1, 1, 2, 3]|
      sheet = Caustics::Scene.new
      sheet.mesh(positions: [[-1, 1, 0], [1, 1, 0], [-1, -1, 0], [1, -1, 0]], indices: indices, uvs: uvs, normal_map: map, material: sheet.lambertian)
      sheet.hit(Caustics::Ray.new(Caustics::Vec3.new(0.5, 0.25, 3), Caustics::Vec3.new(0, 0, -1)), 0.001, Float::INFINITY).normal.to_a
    end
    near = ->(*values) { match(values.map { |value| be_within(0.01).of(value) }) }
    slope = Math.sqrt(0.5)

    expect(normal.call(right)).to near.call(slope, 0, slope)
    expect(normal.call(up)).to near.call(0, slope, slope)
    expect(normal.call(right, uvs: [[1, 0], [0, 0], [1, 1], [0, 1]])).to near.call(-slope, 0, slope)
    expect(normal.call(Caustics::NormalMap.new(right, strength: 0))).to near.call(0, 0, 1)
    # From behind, a bump is a dent.
    expect(normal.call(right, indices: [0, 1, 2, 1, 3, 2])).to near.call(-slope, 0, slope)
    expect(normal.call(away)[2]).to be > 0
    # An image that shows one point on the whole triangle has no direction.
    expect(normal.call(right, uvs: [[0, 0]] * 4)).to eq([0, 0, 1])

    # On a globe, right is east and up is north.
    [[right, near.call(slope, 0, slope)], [up, near.call(0, slope, slope)]].each do |map, expected|
      globe = Caustics::Scene.new
      globe.sphere(center: [0, 0, 0], radius: 1, wrap: true, normal_map: map, material: globe.lambertian)
      expect(globe.hit(Caustics::Ray.new(Caustics::Vec3.new(0, 0, 3), Caustics::Vec3.new(0, 0, -1)), 0.001, Float::INFINITY).normal.to_a).to expected
    end
    expect { scene.sphere(center: [0, 0, 0], radius: 1, material: scene.lambertian, normal_map: right) }.to raise_error(ArgumentError, /normal_map needs wrap/)

    points = { positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2], material: scene.lambertian }
    expect { scene.mesh(**points, normal_map: right) }.to raise_error(ArgumentError, /normal_map needs uvs/)
    expect { scene.mesh(**points, uvs: [[0, 0], [1, 0], [0, 1]], normal_map: "bricks.png") }.to raise_error(ArgumentError, /normal_map must be an image texture/)
  end

  it "asks for a newer Metaco when it cannot read pixels" do
    # RLSL can autoload Metaco, and stubbing the constant would load the gem, which is optional.
    Object.send(:remove_const, :Metaco) if Object.autoload?(:Metaco)
    stub_const("Metaco", Module.new)
    allow(Caustics::Engines::Metal).to receive(:require)
    expect { Caustics.render(Caustics::Scene.new, width: 1, height: 1, engine: :metal) }
      .to raise_error(Caustics::UnsupportedError, /Metaco 0\.3\.0/)
  end

  it "hides the window that Metal needs, if Metaco can" do
    require "rlsl"
    Object.send(:remove_const, :Metaco) if Object.autoload?(:Metaco)
    allow(Caustics::Engines::Metal).to receive(:require)
    metaco = Module.new do
      def self.read_pixels = nil
      def self.metal_compute_available?(_) = false
      def self.window_destroy(_) = nil
      def self.init(activate: true) = activate
      def self.window_create(_, _, _, visible: true) = visible
    end
    older = Module.new do
      def self.read_pixels = nil
      def self.metal_compute_available?(_) = false
      def self.window_destroy(_) = nil
      def self.init = nil
      def self.window_create(_, _, _) = nil
    end
    expect(metaco).to receive(:init).with(activate: false).and_call_original
    expect(metaco).to receive(:window_create).with(3, 2, "Caustics", visible: false).and_call_original

    [metaco, older].each do |version|
      stub_const("Metaco", version)
      expect { Caustics.render(Caustics::Scene.new, width: 3, height: 2, engine: :metal) }.to raise_error(Caustics::UnsupportedError, /Metal is not available/)
    end
  end

  it "translates a scene once for all samples with Metal" do
    require "rlsl"
    Object.send(:remove_const, :Metaco) if Object.autoload?(:Metaco)
    allow(Caustics::Engines::Metal).to receive(:require)
    stub_const("Metaco", Module.new do
      def self.read_pixels(_, source:) = "\xFF".b * 4
      def self.metal_compute_available?(_) = true
      def self.window_destroy(_) = nil
      def self.init(activate: true) = nil
      def self.window_create(_, _, _, visible: true) = Object.new
    end)
    shader = double(render_metal: nil)
    builds = 0
    allow_any_instance_of(RLSL::ShaderBuilder).to receive(:build_metal_shader) do
      builds += 1
      shader
    end
    scenes = [0.25, 0.75].map { |radius| Caustics::Scene.build { sphere center: [0, 0, 0], radius: radius, material: lambertian } }
    draw = ->(scene, seed) { Caustics.render(scene, width: 1, height: 1, spp: 1, seed: seed, engine: :metal) }

    3.times { |seed| draw.call(scenes.first, seed) }
    expect(builds).to eq(1)
    draw.call(scenes.last, 0)
    expect(builds).to eq(2)
  ensure
    Caustics::Engines::Metal.instance_variable_set(:@last, nil)
  end

  it "asks for a newer RLSL when it cannot draw meshes with Metal" do
    require "rlsl"
    Object.send(:remove_const, :Metaco) if Object.autoload?(:Metaco)
    stub_const("Metaco", Module.new { def self.read_pixels = nil })
    stub_const("RLSL::VERSION", "1.0.1")
    allow(Caustics::Engines::Metal).to receive(:require)
    scene = Caustics::Scene.build do
      mesh positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2], normals: [[0, 0, 1]] * 3, material: lambertian
    end
    expect { Caustics.render(scene, width: 1, height: 1, engine: :metal) }.to raise_error(Caustics::UnsupportedError, /RLSL 1\.1\.0/)
  end

  describe "colors as the sky" do
    def look(sky, to, engine)
      scene = Caustics::Scene.build do
        camera from: [0, 0, 0], to: to, up: [0.1, 0.2, 1], fov: 0.1
        background sky: sky
      end
      Caustics.render(scene, width: 1, height: 1, engine: engine)[0, 0]
    end

    %i[ruby rlsl_c].each do |engine|
      it "blends from below to above with #{engine}" do
        sunset = [[1, 0.25, 0], [0, 0.25, 1]]

        expect(look(sunset, [0, -1, 0], engine)).to eq([255, 127, 0, 255])
        expect(look(sunset, [0, 1, 0], engine)).to eq([0, 127, 255, 255])
        expect(look(sunset, [1, 0, 0], engine)).to match([be_within(1).of(180), 127, be_within(1).of(180), 255])
        expect(look([0.25, 0, 1], [1, 2, 0], engine)).to eq([127, 0, 255, 255])
        expect(look(Caustics::Vec3.new(0.25, 0, 1), [1, -2, 0], engine)).to eq([127, 0, 255, 255])
      end
    end

    it "rejects other lists" do
      [[], [1], [1, 2], [1, 2, 3, 4], [[1, 1, 1]], [[1, 1, 1]] * 3, [[1, 1], [1, 1, 1]], [nil, nil]].each do |sky|
        expect { Caustics::Scene.build { background sky: sky } }.to raise_error(ArgumentError, /sky must be a color/)
      end
    end
  end

  describe "a panorama as the sky" do
    # The columns look to the back, the left, the front, and the right. The rows are above and below.
    panorama = Tessel::Image.new(4, 2)
    8.times { |index| panorama[index % 4, index / 4] = [index * 30 + 20, 200 - index * 20, 90, 255] }

    def look(sky, to, engine: :ruby)
      scene = Caustics::Scene.build do
        camera from: [0, 0, 0], to: to, up: [0.1, 0.2, 1], fov: 0.1
        background sky: sky
      end
      Caustics.render(scene, width: 1, height: 1, engine: engine)[0, 0]
    end

    it "shows each part in its direction" do
      { [-0.1, 1, 1] => [0, 0], [-1, 1, 0.1] => [0, 0], [-1, 1, -0.1] => [1, 0], [0.1, 1, -1] => [2, 0], [1, 1, 0.1] => [3, 0],
        [0.1, -1, -1] => [2, 1], [0.01, -1, -0.01] => [2, 1] }.each do |to, place|
        expect(look(panorama, to)).to eq(panorama[*place])
      end
    end

    it "reads a file and applies the tint" do
      Dir.mktmpdir do |directory|
        panorama.write(File.join(directory, "sky.png"))
        expect(look(File.join(directory, "sky.png"), [0.1, 1, -1])).to eq(panorama[2, 0])
      end
      red, green, blue, = look(Caustics::ImageTexture.new(image: panorama, tint: Caustics::Vec3.new(0.25, 1, 0)), [0.1, 1, -1])

      expect([red, green, blue]).to eq([panorama[2, 0][0] / 2, panorama[2, 0][1], 0])
    end

    def engines
      require "rlsl"
      Gem::Version.new(RLSL::VERSION) < Gem::Version.new("1.1.0") ? %i[ruby] : %i[ruby rlsl_c]
    end

    # Fills a panorama with one color, except for a small sun.
    def sunny(size, sun, rest)
      Tessel::Image.new(size * 2, size, fill: rest).tap { |image| image[size / 2, size / 4] = sun }
    end

    # The light that a white floor sends back.
    def floor_light(sky)
      rows, columns = 256, 512
      (0...rows / 2).sum do |row|
        descent = (row + 0.5) * Math::PI / rows
        (0...columns).sum do |column|
          turn = (column + 0.5) * 2 * Math::PI / columns
          light = sky.toward(Caustics::Vec3.new(Math.sin(descent) * Math.cos(turn), Math.cos(descent), Math.sin(descent) * Math.sin(turn)))
          light.x * Math.cos(descent) * Math.sin(descent)
        end
      end * 2 * Math::PI / (rows * columns)
    end

    it "aims at a small sun, also next to a lamp and in the shader engine" do
      sky = Caustics::ImageTexture.new(image: sunny(64, [255, 255, 255, 255], [20, 20, 20, 255]), tint: Caustics::Vec3.new(200, 200, 200))
      expected = floor_light(sky)
      [false, true].product(engines).each do |lamp, engine|
        scene = Caustics::Scene.build do
          camera from: [0, 1, 0], to: [0, 0, 0], up: [0, 0, 1]
          background sky: sky
          plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.4, 0.4, 0.4])
          sphere center: [0, 50, 0], radius: 0.01, material: diffuse_light([1, 1, 1]) if lamp
        end
        image = Caustics.render(scene, width: 16, height: 16, spp: 32, engine: engine)
        shades = Array.new(256) { |pixel| (image[pixel % 16, pixel / 16][0] / 255.0)**2 }

        expect(shades.sum / 256).to be_within(expected * 0.4 * 0.03).of(expected * 0.4)
        expect(shades.minmax.reduce(:-).abs).to be < expected * 0.3
      end
    end

    it "aims at suns anywhere in a panorama with more than 256 columns and rows with the shader engine" do
      # A single sun has all 65536 choices, which need three bytes.
      [[[400, 280]], [[400, 280], [3, 290], [300, 200]], [[256, 40]]].each do |suns|
        panorama = Tessel::Image.new(512, 300, fill: [0, 0, 0, 255])
        suns.each { |x, y| panorama[x, y] = [255, 255, 255, 255] }
        side = suns[0][1] < 150 ? 1 : -1
        scene = Caustics::Scene.build do
          camera from: [0, side * 3, 0.1], to: [0, 0, 0], fov: 30
          background image_texture(panorama, tint: [5000, 5000, 5000])
          plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.9, 0.9, 0.9])
        end
        ruby, shader = %i[ruby rlsl_c].map do |engine|
          image = Caustics.render(scene, width: 8, height: 8, spp: 16, max_depth: 2, engine: engine)
          Array.new(64) { |pixel| (image[pixel % 8, pixel / 8][0] / 255.0)**2 }.sum / 64
        end
        expect(ruby).to be > 0.03
        expect(shader).to be_within(ruby * 0.06).of(ruby)
      end
    end

    it "divides its rays between two lamps and two suns like the Ruby engine" do
      # Each lamp and the sky give a color of their own. The low sun gives less light than the high one.
      panorama = Tessel::Image.new(64, 32, fill: [0, 0, 0, 255])
      [[10, 3], [40, 13]].each { |x, y| panorama[x, y] = [0, 0, 255, 255] }
      scene = Caustics::Scene.build do
        camera from: [0, 3, 0], to: [0, 0, 0], up: [0, 0, 1], fov: 20
        background image_texture(panorama, tint: [400, 400, 400])
        plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.8, 0.8, 0.8])
        sphere center: [1.7, 0.9, 0], radius: 0.8, material: diffuse_light([3, 0, 0])
        sphere center: [-4, 5, 0], radius: 0.8, material: diffuse_light([0, 20, 0])
      end
      ruby, shader = { ruby: 128, rlsl_c: 1024 }.map do |engine, spp|
        image = Caustics.render(scene, width: 8, height: 8, spp: spp, max_depth: 2, engine: engine)
        Array.new(3) { |channel| Array.new(64) { |pixel| (image[pixel % 8, pixel / 8][channel] / 255.0)**2 }.sum / 64 }
      end
      expect(ruby).to all(be_between(0.03, 0.9))
      shader.zip(ruby).each { |value, wanted| expect(value).to be_within(wanted * 0.05).of(wanted) }
    end

    it "shows the outermost rows of a panorama straight up and down with the shader engine" do
      rows = Tessel::Image.from_rgba(1, 3, [255, 0, 0, 255, 0, 0, 255, 255, 0, 255, 0, 255].pack("C*"))
      seen = [1, -1].map do |height|
        scene = Caustics::Scene.build do
          camera from: [0, 0, 0], to: [0, height, 0], fov: 0.0001
          background image_texture(rows)
        end
        Caustics.render(scene, width: 1, height: 1, spp: 1, engine: :rlsl_c)[0, 0]
      end
      expect(seen).to eq([[255, 0, 0, 255], [0, 255, 0, 255]])
    end

    it "leaves an even panorama to chance" do
      texture = ->(image) { Caustics::ImageTexture.new(image: image) }

      expect(texture.call(sunny(64, [255, 255, 255, 255], [20, 20, 20, 255])).glare).not_to be_nil
      expect(texture.call(sunny(64, [90, 90, 90, 255], [80, 80, 80, 255])).glare).to be_nil
      expect(texture.call(Tessel::Image.new(4, 2, fill: [0, 0, 0, 255])).glare).to be_nil
      expect(texture.call(Tessel::Image.new(0, 0)).glare).to be_nil
    end

    it "finds bright parts in a panorama that is much wider than high" do
      image = Tessel::Image.new(4096, 300, fill: [20, 20, 20, 255])
      image.fill_rect(2048, 80, 40, 20, [255, 255, 255, 255])

      expect(Caustics::ImageTexture.new(image: image).glare.picks).not_to be_empty
    end

    it "limits the sun that a mirror sends to a floor with clamp:" do
      scene = Caustics::Scene.build do
        camera from: [0, 1, 0], to: [0, 0, 0], up: [0, 0, 1]
        plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.4, 0.4, 0.4])
        sphere center: [2, 1, 0], radius: 1, material: metal([1, 1, 1])
      end
      scene.background(sky: Caustics::ImageTexture.new(image: sunny(64, [255, 255, 255, 255], [1, 1, 1, 255]), tint: Caustics::Vec3.new(100, 100, 100)))

      engines.each do |engine|
        open, clamped = [nil, 0.1].map { |clamp| Caustics.render(scene, width: 16, height: 16, spp: engine == :ruby ? 64 : 1024, clamp: clamp, engine: engine).bytes.sum }
        expect(clamped).to be < open
      end
    end

    describe "in the Radiance format" do
      header = "#?RADIANCE\n# comment\nFORMAT=32-bit_rle_rgbe\n\n"
      # Two rows of eight pixels: 0.5, 1, and 2 times a color, and one with an exponent for darkness.
      row = [[128, 64, 32, 128], [128, 64, 32, 129], [128, 64, 32, 130], [128, 64, 32, 0], *[[200, 100, 50, 129]] * 4]
      plain = "#{header}-Y 2 +X 8\n".b + (row + row.reverse).flatten.pack("C*")
      packed = "#{header}-Y 2 +X 8\n".b + [row, row.reverse].map do |pixels|
        [2, 2, 8].pack("CCn") + pixels.transpose.map { |channel| channel.slice_when { |a, b| a != b }.map { |run| run.length > 2 ? [128 + run.length, run[0]] : [run.length, *run] }.flatten.pack("C*") }.join
      end.join

      def write(bytes)
        Dir.mktmpdir do |directory|
          path = File.join(directory, "sky.hdr")
          File.binwrite(path, bytes)
          yield path
        end
      end

      it "reads light above 1 from plain and packed files" do
        [plain, packed].each do |bytes|
          write(bytes) do |path|
            texture = Caustics::Scene.new.image_texture(path, tint: [1, 2, 1])
            expect(Array.new(5) { |column| texture.value_at((column + 0.5) / 8, 0.25).to_a.map { |value| value.round(6) } })
              .to eq([[0.5, 0.5, 0.125], [1, 1, 0.25], [2, 2, 0.5], [0, 0, 0], [1.5625, 1.5625, 0.390625]])
            expect(texture.value_at(0.99, 0.75).to_a).to eq([0.5, 0.5, 0.125])
          end
        end
      end

      it "reads long and narrow rows, and refuses damaged ones" do
        read = ->(bytes, width) { write("#{header}-Y 2 +X #{width}\n".b + bytes) { |path| Caustics::ImageTexture.from_file(path).image.bytes } }
        # At most 128 different bytes or 127 equal ones follow each other.
        channel = Array.new(128) { |x| (x * 7 + 3) % 256 }
        different, equal, short = [128, *channel].pack("C*"), [255, 9, 129, 9].pack("C*"), [136, 5].pack("C*")
        expect(read.call(([2, 2, 128].pack("CCn") + different + equal * 3) * 2, 128)).to eq(channel.flat_map { |value| [value, 9, 9, 9] }.pack("C*") * 2)
        start = [2, 2, 8].pack("CCn")
        expect(read.call((start + short * 4) * 2, 8)).to eq([5].pack("C") * 64)
        # Rows of less than 8 pixels are never packed.
        narrow = ([2, 2, 0, 7] + [6] * 52).pack("C*")
        expect(read.call(narrow, 7)).to eq(narrow)

        long, empty = [137, 5].pack("C*"), [0, 136, 5].pack("C*")
        [start + short * 4 + [2, 2, 9].pack("CCn") + short * 4, start + long + short * 3 + start + short * 4, start + empty + short * 3 + start + short * 4].each do |bytes|
          expect { read.call(bytes, 8) }.to raise_error(ArgumentError, /invalid Radiance file/)
        end
        expect { read.call("", 0) }.to raise_error(ArgumentError, /invalid Radiance file/)
      end

      it "looks the same in every engine" do
        write(packed) do |path|
          sky = Caustics::Scene.new.image_texture(path, tint: [0.3, 0.3, 0.3])
          [[-0.1, 1, 1], [-1, 1, 0.1], [0.1, 1, -1], [1, 1, 0.1], [0.1, -1, -1]].each do |to|
            pixels = engines.map { |engine| look(sky, to, engine: engine) }
            expect(pixels.transpose.map { |values| values.max - values.min }).to all(be <= 1)
          end
        end
      end

      it "names files that it cannot read" do
        texture = ->(path) { Caustics::ImageTexture.from_file(path) }
        write(plain.sub("rgbe", "xyze")) { |path| expect { texture.call(path) }.to raise_error(Caustics::UnsupportedError, /sky\.hdr.*XYZ/) }
        write(plain.sub("-Y 2 +X 8", "+X 8 -Y 2")) { |path| expect { texture.call(path) }.to raise_error(Caustics::UnsupportedError, /-Y \+X/) }
        [plain, packed].each do |bytes|
          (bytes.index("+X 8") + 5...bytes.bytesize).each do |size|
            write(bytes.byteslice(0, size)) { |path| expect { texture.call(path) }.to raise_error(ArgumentError, /invalid Radiance file: .*sky\.hdr/) }
          end
        end
      end
    end
  end

  it "loads a photo upright" do
    skip "needs Tessel 0.4" unless Tessel::Image.method_defined?(:upright)

    Dir.mktmpdir do |directory|
      # A red and a blue pixel side by side, which the Exif data turns by 90 degrees.
      png = Tessel::PNG.encode(Tessel::Image.from_rgba(2, 1, [255, 0, 0, 255, 0, 0, 255, 255].pack("C*")))
      exif = "MM\0*".b + [8, 1, 0x112, 3, 1, 6, 0].pack("NnnnNnn")
      chunk = [exif.bytesize].pack("N") + "eXIf" + exif + [Zlib.crc32("eXIf".b + exif)].pack("N")
      path = File.join(directory, "photo.png")
      File.binwrite(path, png.byteslice(0, 33) + chunk + png.byteslice(33..))

      photo = Caustics::ImageTexture.from_file(path).image
      expect([photo.width, photo.height, photo[0, 0]]).to eq([1, 2, [255, 0, 0, 255]])
    end
  end

  it "asks for a newer RLSL when it cannot read images or draw noise" do
    require "rlsl"
    stub_const("RLSL::VERSION", "1.0.1")
    [Caustics::Scene.new.noise_texture, Caustics::ImageTexture.new(image: Tessel::Image.new(1, 1))].each do |texture|
      scene = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian(texture) }

      expect { Caustics.render(scene, width: 1, height: 1, engine: :rlsl_c) }.to raise_error(Caustics::UnsupportedError, /RLSL 1\.1\.0/)
    end
  end

  it "counts the images that Metal can hold" do
    require "rlsl"
    Object.send(:remove_const, :Metaco) if Object.autoload?(:Metaco)
    stub_const("Metaco", Module.new { def self.read_pixels = nil })
    stub_const("RLSL::VERSION", "1.1.0")
    allow(Caustics::Engines::Metal).to receive(:require)
    scene = Caustics::Scene.new
    17.times { |x| scene.sphere(center: [x, 0, 0], radius: 0.4, material: scene.lambertian(scene.image_texture(Tessel::Image.new(1, 1)))) }

    expect { Caustics.render(scene, width: 1, height: 1, engine: :metal) }.to raise_error(Caustics::UnsupportedError, /at most 16 images.*17/)
  end

  it "produces deterministic Perlin noise textures" do
    point = Caustics::Vec3.new(0.25, 0.5, 0.75)
    first = Caustics::NoiseTexture.new(seed: 7).value(point).to_a
    second = Caustics::NoiseTexture.new(seed: 7).value(point).to_a

    expect(first).to eq(second)
    expect(first.all? { |channel| channel.between?(0.0, 1.0) }).to be(true)
  end

  it "accumulates matching images and rejects mismatched dimensions" do
    accumulator = Caustics::Accumulator.new(1, 1)
    image = Tessel::Image.new(1, 1, fill: [128, 64, 32, 255])

    expect(accumulator.add(image)[0, 0]).to eq([128, 64, 32, 255])
    expect(accumulator.samples).to eq(1)
    expect { accumulator.add(Tessel::Image.new(2, 1)) }.to raise_error(ArgumentError, /dimensions/)
  end

  it "averages the light of images as a render averages its samples" do
    scene = Caustics::Scene.build { background sky: [0.5, 0.5, 0.5] }
    accumulator = Caustics::Accumulator.new(1, 1)
    accumulator.add(Tessel::Image.new(1, 1, fill: :black))

    expect(accumulator.add(Tessel::Image.new(1, 1, fill: :white))[0, 0]).to eq(Caustics.render(scene, width: 1, height: 1)[0, 0])
  end

  it "rounds halves of accumulated colors up and keeps the result opaque" do
    accumulator = Caustics::Accumulator.new(256, 1)
    images = [0, 1].map { |step| Tessel::Image.from_rgba(256, 1, (0..255).flat_map { |value| [[value + step, 255].min] * 3 + [0] }.pack("C*")) }
    accumulator.add(images[0])

    expect(accumulator.add(images[1]).bytes.unpack("C*").each_slice(4).to_a).to eq((0..255).map { |value| [[value + 1, 255].min] * 3 + [255] })
  end

  it "previews with the chosen engine and number of processes" do
    window = Object.new
    shown = []
    window.define_singleton_method(:should_close?) { shown.length == 3 }
    window.define_singleton_method(:poll_events_raw) { [] }
    window.define_singleton_method(:set_pixels) { |bytes| shown << bytes }
    window.define_singleton_method(:close) {}
    stub_const("RBGL::GUI::Window", Class.new { define_singleton_method(:new) { |**| window } })
    allow(described_class).to receive(:require).with("rbgl")
    allow(described_class).to receive(:render).and_call_original
    scene = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian([1, 1, 1]) }

    described_class.preview(scene, width: 4, height: 3, spp: 8, engine: :rlsl_c, workers: 2)

    expect(described_class).to have_received(:render).with(scene, hash_including(engine: :rlsl_c, workers: 2, spp: 1)).exactly(3).times
    # Every sample has other random numbers.
    [42, 43, 44].each { |seed| expect(described_class).to have_received(:render).with(scene, hash_including(seed: seed)).once }
    expect(shown.map(&:bytesize)).to eq([48] * 3)
  end

  it "turns the camera around its target" do
    camera = Caustics::Camera.new(from: [1, 3, 6], to: [1, 2, 3], fov: 50, aspect: 2, aperture: 0.2, focus_distance: 4, exposure: 2)
    places = ->(turned) { %i[origin horizontal vertical lower_left right up lens_radius exposure].flat_map { |name| [*turned.public_send(name)].flat_map { |value| value.respond_to?(:to_a) ? value.to_a : value } } }
    same = ->(from) { Caustics::Camera.new(from: from, to: [1, 2, 3], fov: 50, aspect: 2, aperture: 0.2, focus_distance: 4, exposure: 2) }
    places.call(camera.around(90)).zip(places.call(same.call([4, 3, 3]))).each { |value, expected| expect(value).to be_within(1e-9).of(expected) }
    places.call(camera.around(360)).zip(places.call(camera)).each { |value, expected| expect(value).to be_within(1e-9).of(expected) }

    distance = Math.sqrt(10)
    higher = Math.atan2(1, 3) + 20 * Math::PI / 180
    expected = same.call([1, 2 + distance * Math.sin(higher), 3 + distance * Math.cos(higher)])
    places.call(camera.raised(20)).zip(places.call(expected)).each { |value, other| expect(value).to be_within(1e-9).of(other) }
    expect(camera.raised(500).origin.z).to be_between(3, 3.1)
    expect(camera.raised(-500).origin.y).to be < -1.1
    expect { camera.around(10, axis: [0, 0, 0]) }.to raise_error(ArgumentError, "camera axis must not be zero")
  end

  it "draws another view with the same shader" do
    require "rlsl"
    scene = Caustics::Scene.build do
      camera from: [2, 1, 4], to: [0, 0, 0], fov: 40, aperture: 0.1, focus_distance: 4
      sphere center: [0, 0, 0], radius: 1, material: lambertian(checker([1, 0, 0], [0, 0, 1]))
    end
    camera = scene.camera
    draw = -> { Caustics.render(scene, width: 24, height: 16, spp: 8, engine: :rlsl_c).bytes }
    first = draw.call
    allow(RLSL::ShaderBuilder).to receive(:new).and_call_original
    scene.camera = camera.around(120)
    expect(draw.call).not_to eq(first)
    scene.camera = camera
    expect(draw.call).to eq(first)
    expect(RLSL::ShaderBuilder).not_to have_received(:new)
  end

  it "turns the camera with the arrow keys of a preview" do
    window = Object.new
    shown = 0
    keys = [%i[right], %i[left left left], %i[up up up], %i[down]]
    window.define_singleton_method(:should_close?) { shown == 4 }
    window.define_singleton_method(:poll_events_raw) { keys.shift.map { |key| { type: :key_press, key: key } } }
    window.define_singleton_method(:set_pixels) { |_| shown += 1 }
    window.define_singleton_method(:close) {}
    stub_const("RBGL::GUI::Window", Class.new { define_singleton_method(:new) { |**| window } })
    allow(described_class).to receive(:require).with("rbgl")
    scene = Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian([1, 1, 1]) }
    expected = scene.camera.around(-20).raised(20).origin.to_a

    # Each turn starts again with one sample, so the limit of two samples is not reached.
    described_class.preview(scene, width: 4, height: 3, spp: 2)
    scene.camera.origin.to_a.zip(expected).each { |value, other| expect(value).to be_within(1e-9).of(other) }
  end

  describe "the keys of a preview" do
    let(:scene) { Caustics::Scene.build { sphere center: [0, 0, 0], radius: 1, material: lambertian([1, 1, 1]) } }

    # Shows a preview whose window gives one list of events per turn, and closes after the last one. Returns the number of samples after each turn.
    def turns(*lists, **options)
      window = Struct.new(:lists, :samples, :closed).new(lists.dup, [], false)
      drawn = 0
      window.define_singleton_method(:should_close?) { closed || lists.empty? }
      window.define_singleton_method(:poll_events_raw) { (samples << drawn) && lists.shift.map { |event| event.is_a?(Hash) ? event : { type: :key_press, key: event } } }
      window.define_singleton_method(:set_pixels) { |_| drawn += 1 }
      window.define_singleton_method(:close) { self.closed = true }
      stub_const("RBGL::GUI::Window", Class.new { define_singleton_method(:new) { |**| window } })
      allow(described_class).to receive(:require).with("rbgl")
      allow(described_class).to receive(:sleep)
      described_class.preview(scene, width: 4, height: 3, **options)
      expect(window.closed).to be(true)
      window.samples.drop(1) << drawn
    end

    it "pause it until the next press of the space bar" do
      press, release = %i[key_press key_release].map { |type| { type: type, key: :space, char: (" " if type == :key_press) } }

      expect(turns([], [press], [release], [], [press], [release], [], spp: 9)).to eq([1, 1, 1, 1, 2, 3, 3])
      expect(turns([], [{ type: :key_press, key: :" ", char: " " }], [], spp: 9)).to eq([1, 1, 1])
    end

    it "change the number of samples, which is at least one" do
      plus, equal, minus = ["+", "=", "-"].map { |char| { type: :key_press, key: :other, char: char } }

      expect(turns([], [], [], [plus], [], [equal], [], [], spp: 2)).to eq([1, 2, 2, 3, 3, 4, 4, 4])
      expect(turns([minus, minus, minus], [], [plus], [], [], spp: 3)).to eq([1, 1, 2, 2, 2])
      expect(turns([minus], [], [], [], spp: 3)).to eq([1, 2, 2, 2])
      # Windows on Linux report only the names of keys.
      expect(turns([], [:minus], [:equal], [], spp: 2)).to eq([1, 1, 2, 2])
      expect(turns([], [:keypad_minus], [:keypad_plus], [], spp: 2)).to eq([1, 1, 2, 2])
      expect(turns([], [:minus], [:plus], [], spp: 2)).to eq([1, 1, 2, 2])
    end

    it "save the image that is shown, and the last one at the end" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "preview.png")
        saved = []
        allow_any_instance_of(Tessel::Image).to receive(:write).and_wrap_original { |_, *arguments| saved << arguments }

        turns([], [{ type: :key_press, key: :s, char: "s" }], [{ type: :key_press, key: :s, char: "S" }], output: path)
        expect(saved).to eq([[path]] * 3)
        turns([:s], [{ type: :key_release, key: :s }], output: path)
        expect(saved.length).to eq(5)
        turns([{ type: :key_press, key: :s, char: "s" }], [])
        expect(saved.length).to eq(5)
      end
    end

    it "close it" do
      [:close, :escape, "escape", { type: :key_press, key: :c, char: "\u0003" }].each { |key| expect(turns([], [key], [], [])).to eq([1, 1]) }
    end

    it "leave the camera alone when they are released" do
      before = scene.camera
      expect(turns([], [{ type: :key_release, key: :left }], [{ type: :scroll, dy: 3 }], [], spp: 9)).to eq([1, 2, 3, 3])
      expect(scene.camera).to equal(before)
    end

    it "need a positive number of samples" do
      expect { described_class.preview(scene, width: 4, height: 3, spp: 0) }.to raise_error(ArgumentError, "preview spp must be positive")
    end
  end

  it "lights the smooth sides of a mesh from the side of the viewer with the shader engine" do
    [1, -1].each do |side|
      scene = Caustics::Scene.build do
        camera from: [0, 0, 4 * side], to: [0, 0, 0], fov: 30
        background false
        sphere center: [0, 6, 4 * side], radius: 1, material: diffuse_light([20, 20, 20])
        mesh positions: [[-1, -1, 0], [1, -1, 0], [1, 1, 0], [-1, 1, 0]], indices: [0, 1, 2, 0, 2, 3], normals: [[0, -0.6, 0.8], [0, -0.6, 0.8], [0, 0.6, 0.8], [0, 0.6, 0.8]], material: lambertian([0.9, 0.9, 0.9])
      end
      ruby, shader = %i[ruby rlsl_c].map do |engine|
        image = Caustics.render(scene, width: 1, height: 5, spp: 256, max_depth: 2, engine: engine)
        Array.new(5) { |y| image[0, y][0] }
      end
      expect(ruby.uniq.length).to be > 3
      shader.zip(ruby).each { |value, wanted| expect(value).to be_within(3).of(wanted) }
    end
  end

  it "goes around the scene in the frames of an animation" do
    root = File.expand_path("..", __dir__)
    run = ->(*arguments) { Open3.capture3(ENV.to_h, RbConfig.ruby, "exe/caustics", "render", "scenes/weekend.rb", "--size", "12x8", "--spp", "1", *arguments, chdir: root) }
    Dir.mktmpdir do |directory|
      %w[gif apng].each do |format|
        output = File.join(directory, "turn.#{format}")
        stdout, stderr, status = run.call("--turntable", "4", "-o", output)
        expect([stdout, stderr, status.success?]).to eq(["#{output}\n", "", true])
      end
      frames = Flipbook.read(File.join(directory, "turn.gif"))
      expect([frames.length, frames.map(&:bytes).uniq.length]).to eq([4, 4])
      expect(File.binread(File.join(directory, "turn.apng"))).to include("acTL\x00\x00\x00\x04".b)
    end
    expect(run.call("--turntable", "1")[1]).to eq("caustics: --turntable needs at least 2 frames\n")
    expect(run.call("--turntable", "4", "-o", "a.jpg")[1]).to eq("caustics: --turntable output must end in .gif, .apng, or .png\n")
    expect(run.call("--turntable", "4", "--progress-gif")[1]).to eq("caustics: --turntable does not work with --progress-gif\n")
  end

  it "reflects white light from the coat of a glossy surface, and more of it at a flat angle" do
    floor = Caustics::Scene.build { plane point: [0, 0, 0], normal: [0, 0, 1], material: glossy([0.8, 0, 0]) }.objects.first
    green = lambda do |direction|
      ray = Caustics::Ray.new(Caustics::Vec3.new(0, 0, 1), Caustics::Vec3.new(*direction))
      hit = floor.hit(ray, 0.001, 100)
      rng = Caustics::Rng.new(1)
      Array.new(4000) { floor.material.scatter(ray, hit, rng).last.y }.sum / 4000
    end

    expect(green.call([0, 0, -1])).to be_within(0.015).of(0.04)
    expect(green.call([1, 0, -0.1])).to be_within(0.03).of(0.6)
  end

  it "leaves about as little noise in the :rlsl_c engine as in the :ruby engine" do
    scene = Caustics::Scene.build do
      camera from: [0, 1, 4], to: [0, 0.5, 0], fov: 50
      plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian(checker([0.9, 0.9, 0.9], [0.1, 0.1, 0.1], scale: 2))
      sphere center: [0, 0.5, 0], radius: 0.5, material: lambertian([0.8, 0.3, 0.2])
    end
    exact = Caustics.render(scene, width: 24, height: 16, spp: 16_384, engine: :rlsl_c).bytes.bytes
    ruby, shader = %i[ruby rlsl_c].map do |engine|
      Caustics.render(scene, width: 24, height: 16, spp: 64, engine: engine).bytes.bytes.zip(exact).sum { |value, right| (value - right)**2 }
    end

    expect(shader).to be < ruby * 2
  end

  it "gives a scene the same light at any size with the :rlsl_c engine" do
    begin
      require "rlsl"
    rescue LoadError
      skip "RLSL is not available"
    end

    lights = [1, 3000].map do |size|
      scene = Caustics::Scene.build do
        camera from: [3 * size, 2.5 * size, 5 * size], to: [0, 0.6 * size, 0], fov: 35
        plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.6, 0.6, 0.6])
        sphere center: [-0.8 * size, 0.7 * size, 0], radius: 0.7 * size, material: lambertian([0.8, 0.4, 0.3])
        box center: [0.9 * size, 0.5 * size, 0], size: [size] * 3, rotation: [0, 30, 0], material: lambertian([0.3, 0.5, 0.8])
      end
      Caustics.render(scene, width: 48, height: 30, spp: 64, engine: :rlsl_c).bytes.unpack("C*").sum.fdiv(48 * 30 * 4)
    end
    expect(lights[1]).to be_within(0.3).of(lights[0])
  end

  it "notices a change of the scene between two renders of the :rlsl_c engine" do
    scene = Caustics::Scene.new
    colors = [[1, 0, 0], [1, 0, 0], [0, 0, 1]].map do |sky|
      scene.background sky: sky
      Caustics.render(scene, width: 1, height: 1, engine: :rlsl_c)[0, 0]
    end

    expect(colors).to eq([[255, 0, 0, 255], [255, 0, 0, 255], [0, 0, 255, 255]])
  end

  it "keeps every byte value when identical frames accumulate" do
    image = Tessel::Image.from_rgba(256, 1, (0..255).flat_map { |value| [value, value, value, 255] }.pack("C*"))
    accumulator = Caustics::Accumulator.new(256, 1)

    7.times { expect(accumulator.add(image).bytes).to eq(image.bytes) }
  end
end
