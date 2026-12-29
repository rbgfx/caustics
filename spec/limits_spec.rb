# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Limits of Caustics" do
  let(:scene) { Caustics::Scene.new }
  let(:gray) { scene.lambertian }
  let(:points) { [[0, 0, 0], [1, 0, 0], [0, 1, 0]] }

  it "explains values that make no scene" do
    nan, far = Float::NAN, Float::INFINITY
    vec = ->(*numbers) { Caustics::Vec3.new(*numbers) }
    {
      -> { scene.sphere(center: [0, 0], radius: 1, material: gray) } => "expected three numbers, as in [0, 1, -2], got [0, 0]",
      -> { scene.sphere(center: [0, 0, "1"], radius: 1, material: gray) } => 'expected three numbers, as in [0, 1, -2], got [0, 0, "1"]',
      -> { scene.sphere(center: 5, radius: 1, material: gray) } => "expected three numbers, as in [0, 1, -2], got 5",
      -> { scene.sphere(center: [0, nan, 0], radius: 1, material: gray) } => "sphere center must be finite",
      -> { scene.sphere(center: [0, 0, 0], radius: -1, material: gray) } => "sphere radius must be positive and finite",
      -> { scene.sphere(center: [0, 0, 0], radius: far, material: gray) } => "sphere radius must be positive and finite",
      -> { scene.plane(point: [0, far, 0], normal: [0, 1, 0], material: gray) } => "plane point and normal must be finite",
      -> { scene.plane(point: [0, 0, 0], normal: [0, nan, 0], material: gray) } => "plane point and normal must be finite",
      -> { scene.plane(point: [0, 0, 0], normal: [0, 0, 0], material: gray) } => "plane normal must not be zero",
      -> { scene.triangle(a: [0, 0, 0], b: [0, 1, 0], c: [0, 0, far], material: gray) } => "triangle vertices must be finite",
      -> { scene.triangle(a: [0, 0, 0], b: [0, 1, 0], c: [0, 3, 0], material: gray) } => "triangle vertices must not be collinear",
      -> { scene.dielectric(-1) } => "refractive index must be positive and finite",
      -> { scene.dielectric(far) } => "refractive index must be positive and finite",
      -> { scene.metal(fuzz: far) } => "material fuzz must be finite",
      -> { scene.lambertian([0, nan, 0]) } => "material color and emission must be finite",
      -> { scene.diffuse_light([0, 0, far]) } => "material color and emission must be finite",
      -> { scene.camera(from: [0, nan, 0]) } => "camera from, to and up must be finite",
      -> { scene.camera(fov: 0) } => "camera fov must be between 0 and 180 degrees",
      -> { scene.camera(fov: 180) } => "camera fov must be between 0 and 180 degrees",
      -> { scene.camera(aspect: 0) } => "camera aspect must be finite and positive",
      -> { scene.camera(aspect: far) } => "camera aspect must be finite and positive",
      -> { scene.camera(focus_distance: 0) } => "camera focus distance must be finite and positive",
      -> { scene.camera(focus_distance: far) } => "camera focus distance must be finite and positive",
      -> { scene.camera(aperture: -0.1) } => "camera aperture must be finite and non-negative",
      -> { scene.camera(aperture: far) } => "camera aperture must be finite and non-negative",
      -> { scene.camera(exposure: 0) } => "camera exposure must be finite and positive",
      -> { scene.camera(exposure: far) } => "camera exposure must be finite and positive",
      -> { scene.camera(from: [1, 2, 3], to: [1, 2, 3]) } => "camera target must differ from origin",
      -> { scene.camera(from: [0, 0, 0], to: [0, 0, 4], up: [0, 0, 1]) } => "camera up must not be parallel to view direction",
      -> { scene.box(center: [0, 0, 0], size: [1, 1, 0], material: gray) } => "box size must be positive",
      -> { scene.box(center: [0, 0, 0], size: -1, material: gray) } => "box size must be positive",
      -> { scene.fog(scene.checker("red", "blue"), visibility: 3) } => "fog needs one color",
      -> { scene.lambertian([200, 100, 0]) } => 'a surface reflects from 0 to 1 of the light, got [200, 100, 0]; write a color of 0 to 255 as "#c86400"',
      -> { scene.metal([300, -5, 0.5]) } => 'a surface reflects from 0 to 1 of the light, got [300, -5, 0.5]; write a color of 0 to 255 as "#ff0000"',
      -> { scene.lambertian("wood.png") } => 'wood.png is not a color; use image_texture("wood.png") for an image',
      -> { scene.mesh(positions: points, indices: [[0, 1]], material: gray) } => "mesh triangles need three indices each",
      -> { scene.mesh(positions: points, indices: [[0, 1, 2], 0], material: gray) } => "mesh triangles need three indices each",
      -> { scene.mesh(positions: points, indices: [0, 1], material: gray) } => "mesh indices must describe whole triangles",
      -> { scene.mesh(positions: points, indices: [0, 1, 3], material: gray) } => "mesh index out of range: 3, with 3 positions",
      -> { scene.mesh(positions: points, indices: [0, 1.0, 2], material: gray) } => "mesh index out of range: 1.0, with 3 positions",
      -> { scene.mesh(positions: points, indices: [0, 1, -1], material: gray) } => "mesh index out of range: -1, with 3 positions",
      -> { scene.mesh(positions: points, indices: [0, 1, 2], material: gray, uvs: [[0, 0]] * 2) } => "mesh uvs must match the positions",
      -> { scene.mesh(positions: points, indices: [0, 1, 2], material: gray, uvs: [[0, 0, 0]] * 3) } => "mesh uvs must be finite and have 2 components",
      -> { scene.mesh(positions: points, indices: [0, 1, 2], material: gray, normals: [[0, 0, nan]] * 3) } => "mesh normals must be finite and have 3 components",
      -> { Caustics::Accumulator.new(0, 1) } => "accumulator dimensions must be positive",
      -> { Caustics::Accumulator.new(1, 0) } => "accumulator dimensions must be positive",
      -> { Caustics::Accumulator.new(2, 2).add(Tessel::Image.new(2, 1)) } => "accumulator image dimensions do not match",
      -> { Caustics::Accumulator.new(2, 2).add(Tessel::Image.new(1, 2)) } => "accumulator image dimensions do not match",
      -> { scene.noise_texture(scale: 0) } => "noise texture scale must be finite and positive",
      -> { scene.model(Struct.new(:world_primitives).new([]), rotation: [0, nan, 0]) } => "model position and rotation must be finite",
      -> { scene.model(Struct.new(:world_primitives).new([]), scale: far) } => "model scale must be positive and finite"
    }.each { |call, message| expect(&call).to raise_error(ArgumentError, message) }
    expect(scene.objects).to be_empty

    expect(scene.metal([1, 0, 1]).color.to_a).to eq([1, 0, 1])
    expect(scene.diffuse_light([200, 100, 0]).emission.to_a).to eq([200, 100, 0])
    expect(scene.box(center: [0, 0, 0], size: 1, material: gray).length).to eq(12)
    expect(scene.camera(fov: 179.9, aperture: 0).lens_radius).to eq(0)
    expect(scene.triangle(a: vec.call(0, 0, 0), b: vec.call(1, 0, 0), c: vec.call(0, 1e-3, 0), material: gray)).to equal(scene.objects.last)
  end

  it "explains values that make no image" do
    render = ->(**options) { Caustics.render(scene, width: 1, height: 1, **options) }
    positive = "dimensions, spp and max_depth must be positive"
    { { workers: 0 } => "workers must be positive", { width: 0 } => positive, { height: 0 } => positive, { spp: 0 } => positive, { max_depth: 0 } => positive, { spp: 1.5 } => positive,
      { clamp: 0 } => "clamp must be positive and finite", { clamp: Float::INFINITY } => "clamp must be positive and finite", { progress: 5 } => "progress must respond to call",
      { denoise: true } => "denoise needs at least 2 samples per pixel", { denoise: true, spp: 2, engine: :metal } => "denoise needs the :ruby engine; with a faster engine, raise spp instead",
      { engine: "gpu" } => "unknown engine: gpu; use ruby, rlsl_c, or metal" }.each do |options, message|
      expect { render.call(**options) }.to raise_error(ArgumentError, message)
    end
    images = [{}, { seed: 42, max_depth: 8, workers: 1, engine: "ruby", spp: 1 }, { seed: "42" }].map { |options| render.call(**options).bytes }
    expect(images.uniq.length).to eq(1)
    expect(render.call(denoise: true, spp: 2).bytes.bytesize).to eq(4)
  end

  it "counts the objects that a shader tests one by one" do
    # More than 32 triangles are found in a tree, except for those that emit light.
    build = lambda do |spheres:, lamps:|
      Caustics::Scene.build do
        spheres.times { |x| sphere center: [x, 0, 0], radius: 0.4, material: lambertian }
        40.times { |x| triangle a: [x, 0, 0], b: [x + 1, 0, 0], c: [x, 1, 0], material: x < lamps ? diffuse_light([1, 1, 1]) : lambertian }
      end
    end
    sources = ->(**counts) { Caustics::Engines::ShaderCodegen.sources(build.call(**counts), max_objects: 5) }
    expect { sources.call(spheres: 5, lamps: 0) }.not_to raise_error
    expect { sources.call(spheres: 3, lamps: 2) }.not_to raise_error
    [{ spheres: 6, lamps: 0 }, { spheres: 3, lamps: 3 }, { spheres: 0, lamps: 6 }].each do |counts|
      expect { sources.call(**counts) }.to raise_error(ArgumentError, "shader engine supports at most 5 spheres, planes, and triangles that emit light")
    end
  end

  it "measures how long each engine takes" do
    allow(Caustics).to receive(:render).and_call_original
    times = Caustics.benchmark(scene, engines: %i[ruby rlsl_c], width: 2, height: 1)
    %i[ruby rlsl_c].each { |engine| expect(Caustics).to have_received(:render).with(scene, hash_including(engine: engine, width: 2, height: 1)).once }
    expect(times.keys).to eq(%i[ruby rlsl_c])
    expect(times.values).to all(be_between(0, 60)).and(all(be_a(Float)))
  end

  it "takes textures from files and other objects, and names of files from colors" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "red")
      Tessel::Image.new(1, 1, fill: "#ff0000").write("#{path}.png")
      File.rename("#{path}.png", path)
      sources = [path, Pathname(path), Tessel::Image.new(1, 1, fill: "#ff0000"), Struct.new(:to_image).new(Tessel::Image.new(1, 1, fill: "#ff0000"))]
      sources.each do |source|
        expect(scene.image_texture(source).value(Caustics::Vec3.new).to_a).to eq([1, 0, 0])
        expect(scene.background(source)).to be_a(Caustics::ImageTexture)
      end
    end
    expect([true, false, nil].map { |sky| scene.background(sky) }).to eq([true, false, nil])
    expect([:tomato, "#fff", [1, 1, 1], Caustics::Vec3.new(1, 1, 1), %w[red blue]].map { |sky| scene.background(sky).class }).to eq([Caustics::Gradient] * 5)
  end

  it "keeps the objects that were changed in place" do
    down = Caustics::Ray.new(Caustics::Vec3.new(0, 9, 0), Caustics::Vec3.new(0, -1, 0))
    height = -> { scene.hit(down, 0, 99)&.point&.y }
    seen = [height.call]
    scene.sphere(center: [0, 0, 0], radius: 1, material: gray)
    seen << height.call
    ball = scene.sphere(center: [0, 3, 0], radius: 1, material: gray)
    seen << height.call
    scene.objects.delete(ball)
    seen << height.call
    scene.plane(point: [0, 2, 0], normal: [0, 1, 0], material: gray)
    seen << height.call
    expect([0.5, 8].map { |far| scene.blocked?(down, 0, far) }).to eq([false, true])
    scene.objects = [ball]
    seen << height.call
    expect(seen).to eq([nil, 1, 4, 1, 2, 4])
    expect([scene.blocked?(down, 0, 5.5), scene.blocked?(down, 0, 4)]).to eq([true, false])
  end
end
