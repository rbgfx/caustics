# frozen_string_literal: true

require "spec_helper"

# Compares the light of materials, lamps, and skies with the laws that they follow.
RSpec.describe "Light in Caustics" do
  let(:random) { Random.new(4) }

  def vec(...) = Caustics::Vec3.new(...)
  def near(vector, distance = 1e-9) = have_attributes(x: be_within(distance).of(vector.x), y: be_within(distance).of(vector.y), z: be_within(distance).of(vector.z))
  def farthest(vectors, wanted) = vectors.map { |vector| (vector - wanted).length }.max || 0
  def ray(direction) = Caustics::Ray.new(vec(0, 5, 0), vec(*direction))
  def hit(normal: vec(0, 1, 0), front_face: true, **options) = Caustics::Hit.new(point: vec(1, 2, 3), normal: normal, t: 1.0, front_face: front_face, **options)
  def make = Caustics::Scene.new

  # What a grid of samples of the renderer gets in the middle of the image, before the square root.
  def light(scene, spp: 1, **options) = Caustics.render(scene, width: 1, height: 1, spp: spp, **options)[0, 0].first(3).map { |byte| ((byte + 0.5) / 256)**2 }

  # A camera that looks at one point.
  def view(from: [3, 3, 0], to: [0, 0, 0], sky: false, **options, &block)
    Caustics::Scene.build do
      background sky: sky
      camera from: from, to: to, fov: 0.01, **options
      instance_eval(&block)
    end
  end

  it "scatters light from diffuse surfaces by the cosine of the angle" do
    surface, normal = make.lambertian([0.2, 0.4, 0.6]), vec(0, 0.6, 0.8)
    rays = Array.new(4000) { surface.scatter(ray([0, -1, 0]), hit(normal: normal), random) }
    expect(farthest(rays.map(&:last), vec(0.2, 0.4, 0.6))).to be < 1e-9
    expect(farthest(rays.map { |out, _| out.origin }, vec(1, 2, 3))).to be < 1e-9
    cosines = rays.map { |out, _| out.direction.normalize.dot(normal) }
    # A cosine is below a limit with the square of the limit.
    expect(cosines.min).to be >= 0
    [0.3, 0.5, 0.8].each { |limit| expect(cosines.count { |cosine| cosine < limit } / 4000.0).to be_within(0.03).of(limit**2) }
    # The direction that would be zero becomes that of the normal.
    opposite = Struct.new(:numbers) { def rand = numbers.shift }.new([1.0, 0.0])
    expect(surface.scatter(ray([0, -1, 0]), hit(normal: vec(0, 0, 1)), opposite).first.direction).to near(vec(0, 0, 1))
  end

  it "reflects from metal around the mirror direction" do
    down = ray([3, -4, 0])
    expect(make.metal([0.5, 0.6, 0.7]).scatter(down, hit, random)).to match([have_attributes(origin: near(vec(1, 2, 3)), direction: near(vec(0.6, 0.8, 0))), near(vec(0.5, 0.6, 0.7))])
    rough = make.metal(fuzz: 0.5)
    away = Array.new(500) { rough.scatter(down, hit, random).first.direction - vec(0.6, 0.8, 0) }
    expect(away.map(&:length)).to all(be_within(1e-9).of(0.5))
    expect(away.sum(vec) / 500).to near(vec, 0.05)
    # Rays that would go into the metal end.
    flat = Array.new(2000) { make.metal(fuzz: 1).scatter(ray([1, -0.0001, 0]), hit, random) }
    expect(flat.count(&:nil?)).to be_within(100).of(1000)
    expect(flat.compact.map { |out, _| out.direction.y }).to all(be_positive)
    expect([make.metal(fuzz: 7).fuzz, make.metal(fuzz: -1).fuzz, make.metal.color.to_a, make.lambertian.color.to_a, make.glossy.color.to_a]).to eq([1, 0, [0.8] * 3, [0.5] * 3, [0.5] * 3])
  end

  it "splits light at glass as Schlick and Snell say" do
    glass = make.dielectric(1.5, tint: [0.9, 0.8, 0.7])
    [[0, true], [40, true], [80, true], [0, false], [30, false], [60, false]].each do |degrees, front|
      angle = degrees * Math::PI / 180
      ratio = front ? 1 / 1.5 : 1.5
      sine = Math.sin(angle) * ratio
      share = sine > 1 ? 1 : 0.04 + 0.96 * (1 - Math.cos(angle))**5
      incoming = vec(Math.sin(angle), -Math.cos(angle), 0)
      outs = Array.new(3000) { glass.scatter(Caustics::Ray.new(vec, incoming * 2), hit(front_face: front), random) }
      expect(farthest(outs.map(&:last), vec(0.9, 0.8, 0.7))).to be < 1e-9
      mirrored, bent = outs.map { |out, _| out.direction }.partition { |direction| direction.y.positive? }
      expect(mirrored.length / 3000.0).to be_within(0.025).of(share)
      expect(farthest(mirrored, vec(Math.sin(angle), Math.cos(angle), 0))).to be < 1e-9
      expect(farthest(bent, vec(sine, -Math.sqrt([1 - sine**2, 0].max), 0))).to be < 1e-9
    end
  end

  it "reflects from a coat like glass, and in the color of the surface below it" do
    glossy = make.glossy([0.8, 0.2, 0.1], fuzz: 0.1)
    [0, 45, 80].each do |degrees|
      angle = degrees * Math::PI / 180
      down = ray([Math.sin(angle) * 3, -Math.cos(angle) * 3, 0])
      outs = Array.new(3000) { glossy.scatter(down, hit(color: vec(1, 0.5, 1)), random) }
      coat, base = outs.partition { |_, color| color.x == 1 }
      expect(coat.length / 3000.0).to be_within(0.025).of(0.04 + 0.96 * (1 - Math.cos(angle))**5)
      expect(farthest(coat.map(&:last), vec(1, 1, 1))).to eq(0)
      expect(farthest(coat.map { |out, _| out.direction }, vec(Math.sin(angle), Math.cos(angle), 0))).to be_within(1e-9).of(0.1)
      expect(farthest(base.map(&:last), vec(0.8, 0.1, 0.1))).to be < 1e-9
    end
    expect(glossy.pick(hit, random, ray([1, 0, 0]))).to have_attributes(kind: :metal, fuzz: 0.1)
  end

  it "reads metal from the blue and green channel of an image" do
    picture = make.image_texture(Tessel::Image.from_rgba(3, 1, [9, 100, 255, 255, 9, 200, 0, 255, 9, 50, 102, 255].pack("C*")))
    map = Caustics::MetalMap.new(color: vec(0.3, 0.4, 0.5), image: picture, metallic: 0.5, roughness: 0.8)
    kinds = [0.1, 0.5, 0.9].map { |u| Array.new(3000) { map.pick(hit(uv: [u, 0]), random) } }
    expect(kinds.map { |materials| materials.count { |material| material.kind == :metal } / 3000.0 }).to match([be_within(0.03).of(0.5), 0, be_within(0.03).of(0.2)])
    expect(kinds.map { |materials| materials.map { |material| [material.kind, material.fuzz] }.uniq.sort }).to match([
      [[:lambertian, 0], [:metal, be_within(1e-9).of((100 / 255.0 * 0.8)**2)]], [[:lambertian, 0]], [[:lambertian, 0], [:metal, be_within(1e-9).of((50 / 255.0 * 0.8)**2)]]
    ])
    expect(farthest(kinds.flatten.map(&:color), vec(0.3, 0.4, 0.5))).to be < 1e-9
    full = Caustics::MetalMap.new(color: vec(1, 1, 1), image: picture)
    expect(Array.new(50) { [full.pick(hit(uv: [0.1, 0]), random), full.pick(hit, random)].map(&:kind) }.uniq).to eq([%i[metal metal]])
  end

  it "lets a share of the rays through, or none above a cutoff" do
    mask = make.image_texture(Tessel::Image.from_rgba(2, 1, [0, 0, 0, 51, 0, 0, 0, 204].pack("C*")))
    solid = lambda do |opacity, u|
      triangle = Caustics::Triangle.new(a: vec(0, 0, 0), b: vec(4, 0, 0), c: vec(0, 4, 0), material: make.lambertian, opacity: opacity, uvs: [[u, 0]] * 3)
      Array.new(2000) { triangle.hit(Caustics::Ray.new(vec(random.rand * 2, random.rand * 2, 5), vec(0, 0, -1)), 0, 9) ? 1 : 0 }.sum / 2000.0
    end
    expect([Caustics::Opacity.new(0.3), Caustics::Opacity.new(1), Caustics::Opacity.new(0)].map { |opacity| solid.call(opacity, 0) }).to match([be_within(0.04).of(0.3), 1, 0])
    expect([0.2, 0.7].map { |u| solid.call(Caustics::Opacity.new(0.5, image: mask), u) }).to match([be_within(0.03).of(0.1), be_within(0.04).of(0.4)])
    expect([0.2, 0.7].map { |u| solid.call(Caustics::Opacity.new(0.5, image: mask, cutoff: 0.4), u) }).to eq([0, 1])
    [-0.1, 1.1].each { |alpha| expect { Caustics::Opacity.new(alpha) }.to raise_error(ArgumentError, "opacity must be between 0 and 1") }
  end

  it "tilts a surface toward the slope of its normal map" do
    texel = ->(*bytes) { make.image_texture(Tessel::Image.from_rgba(1, 1, [*bytes, 255].pack("C*"))) }
    facing, right, up, down = vec(0, 0, 1), vec(1, 0, 0), vec(0, 1, 0), vec(0, 0, -2)
    slope = [200, 100, 220].map { |byte| byte / 127.5 - 1 }
    { [1, true] => 1, [0.5, true] => 0.5, [0.5, false] => -0.5 }.each do |(strength, front), factor|
      tilted = Caustics::NormalMap.new(texel.call(200, 100, 220), strength: strength).tilt(facing, front, down, [0, 0], right, up)
      expect(tilted).to near(vec(slope[0] * factor, slope[1] * factor, slope[2]).normalize)
    end
    # A steep slope still faces the viewer a little.
    viewer = vec(-3, 0, -4)
    steep = Caustics::NormalMap.new(texel.call(0, 128, 128)).tilt(facing, true, viewer, [0, 0], right, up)
    expect(steep.dot(vec(0.6, 0, 0.8))).to be_between(0.0099, 0.0142)
    expect(steep.length).to be_within(1e-9).of(1)
    expect(Caustics::NormalMap.new(texel.call(128, 128, 0)).tilt(facing, true, down, [0, 0], right, up).z).to be > 0
    { [Tessel::Image.new(1, 1)] => /normal_map must be an image texture/, [texel.call(1, 2, 3), { strength: Float::NAN }] => "normal map strength must be finite" }.each do |(image, options), message|
      expect { Caustics::NormalMap.new(image, **(options || {})) }.to raise_error(ArgumentError, message)
    end
  end

  it "leaves an evenly lit white scene without a trace" do
    inside = Caustics::Scene.build do
      background sky: [0.5, 0.5, 0.5]
      camera from: [0, 1, 4], to: [0, 0, 0], fov: 40
      plane point: [0, -1, 0], normal: [0, 1, 0], material: lambertian([1, 1, 1])
      sphere center: [-1, 0, 0], radius: 0.9, material: glossy([1, 1, 1])
      sphere center: [1, 0, 0], radius: 0.9, material: dielectric
      box center: [0, 0, -2], size: 1, material: metal([1, 1, 1])
    end
    # The fewer bounces are left, the more light gets lost.
    levels = [60, 2].map { |depth| Caustics.render(inside, width: 8, height: 6, spp: 4, max_depth: depth).bytes.bytes.each_slice(4).map(&:first) }
    # The square root of a half is 181 of 256.
    expect(levels.first).to all(be_between(178, 182))
    expect(levels.last.sum).to be < levels.first.sum * 0.9
  end

  it "blends the sky from below to above and turns panoramas" do
    sky = [[0.2, 0.4, 0.6], [0.8, 0.6, 0.0]]
    [[0, 5, 0.001], [0, -5, 0.001], [4, 3, 0], [0, 0, -5]].each do |to|
      share = (to[1] / 5.0 + 1) / 2
      expect(light(view(from: [0, 0, 0], to: to, sky: sky) {})).to match(sky.transpose.map { |below, above| be_within(0.005).of(below + (above - below) * share) })
    end
    expect([light(view(sky: true) {}), light(view(sky: false) {}), light(view(sky: nil) {})]).to match([[be_within(0.01).of(1 - 0.5 * (1 - Math.sqrt(0.5)) / 2), be_within(0.01).of(1 - 0.3 * (1 - Math.sqrt(0.5)) / 2), be > 0.99], [be < 1e-4] * 3, [be < 1e-4] * 3])
    panorama = Tessel::Image.from_rgba(4, 1, [40, 0, 0, 255, 80, 0, 0, 255, 120, 0, 0, 255, 160, 0, 0, 255].pack("C*"))
    { [-1, 0, 0.1] => 40, [-1, 0, -1.1] => 80, [1, 0, -1.1] => 120, [1, 0, 0.1] => 160 }.each do |to, byte|
      expect(light(view(from: [0, 0, 0], to: to, sky: panorama) {}).first).to be_within(0.006).of((byte / 255.0)**2)
    end
  end

  it "gives the light of lamps by their distance, angle, and size" do
    # The light of a ball on a floor falls with the square of the distance and the cosine of the angle.
    [[[0, 2, 0], 0.1], [[1.5, 2, 0], 0.2], [[0, 1, -2], 0.3]].each do |center, radius|
      distance = Math.sqrt(center.sum { |value| value**2 })
      expected = 0.5 * 20 * (radius / distance)**2 * center[1] / distance
      lit = view { plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian; sphere center: center, radius: radius, material: diffuse_light([20, 10, 5]) }
      expect(light(lit, spp: 64, max_depth: 2)).to match([20, 10, 5].map { |power| be_within(expected * power / 20 * 0.06 + 0.002).of(expected * power / 20) })
    end
    # A lamp of any shape that fills the view of the floor lights it like the sky, whether rays find it or it is chosen.
    ceiling = view { plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian; quad a: [-200, 1, -200], b: [200, 1, -200], c: [200, 1, 200], d: [-200, 1, 200], material: diffuse_light([0.8, 0.8, 0.8]) }
    ceiling.camera(from: [0.5, 0.5, 0], to: [0, 0, 0], fov: 0.01)
    expect(light(ceiling, spp: 256, max_depth: 2).first).to be_within(0.02).of(0.4)
    # The two halves and the brightness of lamps get their share.
    pair = view do
      plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([1, 1, 1])
      sphere center: [0, 3, 0], radius: 0.3, material: diffuse_light([9, 0, 0])
      triangle a: [1, 3, -0.2], b: [1.3, 3, 0.2], c: [1.3, 3, -0.2], material: diffuse_light([0, 40, 0])
      sphere center: [-3, 3, 0], radius: 0.3, material: diffuse_light([0, 0, 20])
    end
    path = Math.sqrt(1.2**2 + 9 + 0.0044)
    expect(light(pair, spp: 1024, max_depth: 2)).to match([be_within(0.006).of(9 * 0.01), be_within(0.006).of(40 * 0.06 * (3 / path)**2 / path**2 / Math::PI), be_within(0.006).of(20 * 0.09 / 18 / Math.sqrt(2))])
  end

  it "loses light to fog, whose color takes its place" do
    wall = ->(distance, **options) { view(from: [0, 0, 0], to: [0, 0, -1]) { fog [0.2, 0.3, 0.4], visibility: 8, **options; quad a: [-1, -1, -distance], b: [1, -1, -distance], c: [1, 1, -distance], d: [-1, 1, -distance], material: diffuse_light([0.9, 0.1, 0.5]) } }
    [0.5, 4, 8].each do |distance|
      left = 0.05**(distance / 8.0)
      expect(light(wall.call(distance))).to match([[0.9, 0.2], [0.1, 0.3], [0.5, 0.4]].map { |own, fog| be_within(0.006).of(own * left + fog * (1 - left)) })
    end
    expect(light(view(from: [0, 0, 0], to: [0, 0, -1], sky: "white") { fog [0.2, 0.3, 0.4], visibility: 8 })).to match([0.2, 0.3, 0.4].map { |value| be_within(0.005).of(value) })
    expect([make.fog, make.fog("white", visibility: 5).left(5)]).to match([nil, be_within(1e-9).of(0.05)])
    [[nil, 0], [nil, -1], ["white", nil], [nil, Float::INFINITY], ["white", "far"]].each { |color, distance| expect { make.fog(color, visibility: distance) }.to raise_error(ArgumentError, "fog needs a positive distance, as in visibility: 20") }
  end

  it "multiplies the light by the exposure and the colors on its way" do
    lamp = [0.6, 0.3, 0.2]
    # Two mirrors that face each other send the ray to the lamp after three bounces.
    mirrors = lambda do |**options|
      view(from: [0, 0.5, 0], to: [1, 1.5, 0], **options) do
        plane point: [0, 2, 0], normal: [0, 1, 0], material: metal([0.9, 0.8, 0.7])
        plane point: [0, 0, 0], normal: [0, 1, 0], material: metal([0.5, 1, 1])
        plane point: [5, 0, 0], normal: [1, 0, 0], material: diffuse_light(lamp)
      end
    end
    # From 0.5 up to 2 at 1.5, down to 0 at 3.5, and up to 1.5 at 5.
    product = [0.9 * 0.5, 0.8, 0.7]
    expect(light(mirrors.call)).to match(lamp.zip(product).map { |value, share| be_within(0.005).of(value * share) })
    expect(light(mirrors.call(exposure: 1.5))).to match(lamp.zip(product).map { |value, share| be_within(0.007).of(1.5 * value * share) })
    expect([3, 2].map { |depth| light(mirrors.call, max_depth: depth).first > 0.01 }).to eq([true, false])
  end

  it "limits only the light that comes over a second diffuse surface" do
    # The floor sees a white wall, which a strong lamp lights.
    room = view do
      plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian
      quad a: [-4, 0, -2], b: [4, 0, -2], c: [4, 5, -2], d: [-4, 5, -2], material: lambertian([1, 1, 1])
      sphere center: [0, 3, 0], radius: 0.2, material: diffuse_light([30, 60, 30])
    end
    direct = light(room, spp: 256, max_depth: 2)
    all, limited, dark = [nil, 0.03, 1e-9].map { |clamp| light(room, spp: 256, max_depth: 3, clamp: clamp) }
    expect(all[1] - direct[1]).to be > 0.03
    # The brightest channel stays below the limit, and the others keep their share of it.
    expect(limited[1] - direct[1]).to be_between(0.002, 0.03)
    expect((limited[0] - direct[0]) / (limited[1] - direct[1])).to be_within(0.25).of(0.5)
    expect(dark).to match(direct.map { |value| be_within(0.005).of(value) })
  end

  it "aims at bright parts of a panorama as often as they shine" do
    width, height = 32, 16
    bytes = Array.new(width * height) { |index| index == 5 * width + 7 || index == 9 * width + 20 ? [255, 255, 255, 255] : [10, 10, 10, 255] }
    glare = make.image_texture(Tessel::Image.from_rgba(width, height, bytes.flatten.pack("C*"))).glare
    expect([glare.columns, glare.rows, glare.counts.sum, glare.picks.length]).to eq([32, 16, 65_536, 65_536])
    # Two pixels of the same light count by their part of the sphere.
    sizes = [5, 9].map { |row| Math.sin((row + 0.5) * Math::PI / 16) }
    expect([glare.counts[5 * width + 7], glare.counts[9 * width + 20]].map { |count| count / 65_536.0 }).to match(sizes.map { |size| be_within(0.001).of(size / sizes.sum) })
    directions = Array.new(500) { glare.direction(random.rand, random.rand, random.rand) }
    cells = directions.map { |direction| [((0.5 + Math.atan2(direction.x, -direction.z) / (2 * Math::PI)) * width).floor, (Math.acos(direction.y) / Math::PI * height).floor] }
    expect(cells.uniq).to match_array([[7, 5], [20, 9]])
    expect(directions.map(&:length)).to all(be_within(1e-9).of(1))
    # Over the whole sphere, the density adds up to one.
    total = Array.new(160) do |row|
      descent = (row + 0.5) * Math::PI / 160
      radius = Math.sin(descent)
      Array.new(128) { |column| ((column + 0.5) * Math::PI / 64).then { |turn| glare.density(vec(radius * Math.sin(turn), Math.cos(descent), radius * Math.cos(turn))) } }.sum * radius * Math::PI / 160 * Math::PI / 64
    end.sum
    expect(total).to be_within(0.001).of(1)
    expect(directions.map { |direction| glare.density(direction) }).to all(be_positive)

    even = make.image_texture(Tessel::Image.new(8, 4, fill: "#808080"))
    halves = make.image_texture(Tessel::Image.new(8, 4, fill: "#808080").fill_rect(0, 0, 8, 2, "#b0b0b0"))
    expect([even, halves, make.image_texture(Tessel::Image.new(0, 0))].map(&:glare)).to eq([nil] * 3)
  end

  it "aims at suns of any color, and leaves the shadow of a thing dark" do
    [[255, 0, 0], [0, 255, 0], [0, 0, 255]].each do |color|
      image = Tessel::Image.new(64, 32, fill: [0, 0, 0, 255])
      image[20, 4] = [*color, 255]
      sun = make.image_texture(image, tint: [300, 300, 300])
      expect(sun.glare.counts.each_index.max_by { |cell| sun.glare.counts[cell] }).to eq(4 * 64 + 20)
      open, shaded = [false, true].map do |roof|
        # The camera looks under the roof.
        light(view(from: [3, 0.3, 0], sky: sun) do
          plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.8, 0.8, 0.8])
          quad a: [-1, 0.5, -1], b: [1, 0.5, -1], c: [1, 0.5, 1], d: [-1, 0.5, 1], material: lambertian([0, 0, 0]) if roof
        end, spp: 16, max_depth: 2).max
      end
      expect(open).to be > 0.1
      expect(shaded).to be < 0.001
    end
  end

  it "takes the light of a lamp around the camera from its rays alone" do
    floor = ->(sky, around) do
      view(sky: sky) do
        sphere center: [0, 0, 0], radius: 50, material: diffuse_light([0.5, 0.5, 0.5]) if around
        quad a: [-1, 0, -1], b: [1, 0, -1], c: [1, 0, 1], d: [-1, 0, 1], material: lambertian([0.8, 0.8, 0.8])
        sphere center: [0, 9, 0], radius: 0.5, material: diffuse_light([9, 9, 9])
      end
    end
    inside, outside = [floor.call(false, true), floor.call([0.5, 0.5, 0.5], false)].map { |scene| light(scene, spp: 400, max_depth: 2).first }
    expect(inside).to be_within(0.02).of(outside)
    expect(outside).to be_between(0.4, 0.6)
  end

  it "limits the light that a mirror sends from a shining texture, but not what the camera sees" do
    scene = lambda do |to|
      view(from: [2, 3, 0], to: to) do
        plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian([0.8, 0.8, 0.8])
        plane point: [3, 0, 0], normal: [-1, 0, 0], material: metal([1, 1, 1])
        sphere center: [0, 2, 0], radius: 0.5, material: diffuse_light(checker([80, 80, 80], [80, 80, 80]))
        # Keeps the direct light from the floor.
        quad a: [-0.6, 1, -0.6], b: [0.6, 1, -0.6], c: [0.6, 1, 0.6], d: [-0.6, 1, 0.6], material: lambertian([0, 0, 0])
        # Clamping is for scenes with lamps.
        sphere center: [0, 90, 0], radius: 0.01, material: diffuse_light([0.01, 0.01, 0.01])
      end
    end
    free, limited = [nil, 20].map { |clamp| light(scene.call([0, 0, 0]), spp: 2000, max_depth: 3, clamp: clamp).first }
    expect(free).to be > 0.05
    # The floor leaves 64 of 80.
    expect(limited).to be_within(free * 0.05).of(free * 20 / 64)
    expect(light(scene.call([0, 2, 0]), spp: 2, max_depth: 2, clamp: 0.2).first).to be > 0.9
  end

  it "notes the first surface that a path shows for the denoiser" do
    noted = lambda do |spp: 2, **options, &block|
      scene = view(from: [0, 3, 0], up: [0, 0, 1], **options, &block)
      record, rng = Caustics::Denoiser::Record.new, Caustics::Rng.new(1)
      spp.times { record.add(Caustics::Renderer.send(:trace, ray([0, -1, 0]), scene, nil, rng, 3, nil, record)) }
      record.pack(vec).unpack("e*").then { |values| [values[3, 3], values[6, 3], values[9]].flatten.map { |value| value.round(4) } }
    end
    floor = { point: [0, 0, 0], normal: [0, 1, 0] }
    expect(noted.call { plane(**floor, material: lambertian([0.5, 0.25, 0.75])) }).to eq([0.5, 0.25, 0.75, 0, 1, 0, 5])
    expect(noted.call { plane(**floor, material: diffuse_light([0.5, 0.25, 0.75])) }).to eq([0.5, 0.25, 0.75, 0, 1, 0, 5])
    # Some of these paths leave at the coat.
    expect(noted.call(spp: 400) { plane(**floor, material: glossy([0.5, 0.25, 0.75])) }).to eq([0.5, 0.25, 0.75, 0, 1, 0, 5])
    # A texture that shines counts together with the color of its surface.
    expect(noted.call { plane(**floor, material: diffuse_light(checker([0.5, 0.25, 0.75], [0.5, 0.25, 0.75]))) }.first(3)).to eq([0.5, 0.25, 0.75])
    expect(noted.call(sky: [0.5, 0.25, 0.75]) {}).to eq([0.5, 0.25, 0.75, 0, 0, 0, 1_000_000])
    # The mirror shows the ceiling, which is another five away.
    room = noted.call do
      plane(**floor, material: metal([1, 1, 1]))
      plane point: [0, 5, 0], normal: [0, -1, 0], material: lambertian([0.5, 0.25, 0.75])
    end
    expect(room).to eq([0.5, 0.25, 0.75, 0, -1, 0, 10])
    foggy = noted.call do
      fog [1, 1, 1], visibility: 5
      plane(**floor, material: lambertian([0, 0, 0]))
    end
    expect(foggy.first).to be_within(0.001).of(0.95)
  end

  it "lights a floor from a small sun in a panorama as from a lamp" do
    bytes = Array.new(64 * 32) { |index| index == 8 * 64 + 40 ? [255] * 4 : [0, 0, 0, 255] }
    sun = Tessel::Image.from_rgba(64, 32, bytes.flatten.pack("C*"))
    tint = [90, 45, 9]
    height = Math.cos(8.5 * Math::PI / 32)
    size = 2 * Math::PI / 64 * (Math.cos(8 * Math::PI / 32) - Math.cos(9 * Math::PI / 32))
    lit = view(sky: Caustics::Scene.new.image_texture(sun, tint: tint)) { plane point: [0, 0, 0], normal: [0, 1, 0], material: lambertian }
    expected = tint.map { |power| 0.5 * power * size * height / Math::PI }
    expect(light(lit, spp: 64)).to match(expected.map { |value| be_within(0.02 * value + 0.003).of(value) })
    # With a lamp, half of the rays go to each of them.
    lit.sphere(center: [0, 2, 0], radius: 0.1, material: lit.diffuse_light([0, 0, 90]))
    expect(light(lit, spp: 512)).to match([expected[0], expected[1], expected[2] + 0.5 * 90 / 400].map { |value| be_within(0.06 * value + 0.003).of(value) })
  end

  it "spreads the numbers of the paths through a pixel evenly" do
    sampler = Caustics::Sampler.new(5)
    paths = Array.new(1024) { sampler.next_path; Array.new(12) { sampler.rand } }
    numbers = paths.transpose
    expect(numbers.flatten).to all(be >= 0).and(all(be < 1))
    # Each of the first ten numbers comes once in each of 1024 equal parts, up to its start.
    numbers.first(10).each { |values| expect(values.map { |value| ((value - values.min) * 1024).round }.sort).to eq((0..1023).to_a) }
    # In every pair, sixteen paths in a row fill sixteen rows and columns.
    numbers.first(10).each_slice(2) do |pair|
      shift = pair.map { |values| values.min }
      pair.transpose.each_slice(16) { |points| points.transpose.zip(shift) { |values, start| expect(values.map { |value| ((value - start) * 16 + 1e-6).floor }.sort).to eq((0..15).to_a) } }
    end
    expect(numbers.last(2).map { |values| values.map { |value| (value * 1024).floor }.uniq.length }).to all(be < 800)
    again = Caustics::Sampler.new(5).tap(&:next_path)
    expect([Array.new(12) { again.rand }, again.rand(3).class, Caustics::Sampler.new(6).tap(&:next_path).rand == paths[0][0]]).to eq([paths[0], Integer, false])
  end
end
