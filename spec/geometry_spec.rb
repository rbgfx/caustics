# frozen_string_literal: true

require "spec_helper"

# Compares hits, cameras, and textures with the definitions of the shapes.
RSpec.describe "Geometry of Caustics" do
  let(:random) { Random.new(3) }
  let(:gray) { Caustics::Material.new }

  def vec(...) = Caustics::Vec3.new(...)
  def ray(origin, direction) = Caustics::Ray.new(vec(*origin), vec(*direction))
  def anywhere(size) = vec(*Array.new(3) { random.rand(-size.to_f..size) })
  def near(vector, distance = 1e-9) = have_attributes(x: be_within(distance).of(vector.x), y: be_within(distance).of(vector.y), z: be_within(distance).of(vector.z))
  def scene(&block) = Caustics::Scene.build(&block)

  it "calculates with vectors" do
    a, b = vec(1, 2, 3), vec(-4, 5, 0.5)
    expect([a + b, a - b, -a, a * b, a * 2, a / 4, a.cross(b)].map(&:to_a)).to eq([[-3, 7, 3.5], [5, -3, 2.5], [-1, -2, -3], [-4, 10, 1.5], [2, 4, 6], [0.25, 0.5, 0.75], [-14, -12.5, 13]])
    expect([a.dot(b), vec(2, 3, 6).length, vec(2, 3, 6).normalize.to_a, vec.normalize.to_a]).to eq([7.5, 7, [2 / 7.0, 3 / 7.0, 6 / 7.0], [0, 0, 0]])
    expect([[0, 0, 0], [9e-9, -9e-9, 9e-9], [2e-8, 0, 0], [0, -2e-8, 0], [0, 0, 1]].map { |numbers| vec(*numbers).near_zero? }).to eq([true, true, false, false, false])
    expect([[1, 2, 3], [Float::NAN, 0, 0], [0, Float::INFINITY, 0], [0, 0, -Float::INFINITY]].map { |numbers| vec(*numbers).finite? }).to eq([true, false, false, false])

    corner = Array.new(300) { Caustics::Vec3.random(random, min: 2.0, max: 3.0).to_a }.transpose
    corner.each { |values| expect(values).to all(be_between(2, 3)).and(include(be < 2.1, be > 2.9)) }
    expect(Caustics::Vec3.random(random).to_a).to all(be_between(0, 1))
    # Each part of a sphere is as large as its height.
    [Array.new(4000) { Caustics::Vec3.random_unit(random) }, Array.new(64) { |row| Array.new(64) { |column| Caustics::Vec3.on_sphere((row + 0.5) / 64, (column + 0.5) / 64) } }.flatten].each do |points|
      expect(points.map(&:length)).to all(be_within(1e-9).of(1))
      %i[x y z].each { |axis| [-0.8, -0.3, 0.0, 0.5].each { |height| expect(points.count { |point| point.public_send(axis) < height }.fdiv(points.length)).to be_within(0.04).of((height + 1) / 2) } }
    end
  end

  it "reflects and refracts in the plane of the ray and the normal" do
    50.times do
      normal, incoming = Caustics::Vec3.random_unit(random), Caustics::Vec3.random_unit(random)
      incoming = -incoming if incoming.dot(normal).positive?
      cosine = -incoming.dot(normal)
      along = incoming + normal * cosine
      expect(incoming.reflect(normal)).to near(along + normal * cosine)
      [0.6, 1.0].each { |ratio| expect(incoming.refract(normal, ratio)).to near(along * ratio - normal * Math.sqrt(1 - ratio**2 * (1 - cosine**2))) }
    end
  end

  it "hits a sphere where the distance from its center is the radius" do
    300.times do
      center, radius = anywhere(3), random.rand(0.5..3)
      sphere = Caustics::Sphere.new(center: center, radius: radius, material: gray)
      line = Caustics::Ray.new(anywhere(5), anywhere(2))
      away = center - line.origin
      # The ray is closest to the center at the foot of a perpendicular.
      foot = away.dot(line.direction) / line.direction.length**2
      gap = (line.at(foot) - center).length
      half = Math.sqrt([radius**2 - gap**2, 0].max) / line.direction.length
      places = gap > radius ? [] : [foot - half, foot + half]
      [[0.001, Float::INFINITY], [foot, Float::INFINITY], [-9, foot]].each do |minimum, maximum|
        wanted = places.find { |place| place.between?(minimum, maximum) }
        hit = sphere.hit(line, minimum, maximum)
        next expect(hit).to be_nil unless wanted

        outward = (line.at(wanted) - center) / radius
        outside = wanted == places.first
        expect(hit).to have_attributes(t: be_within(1e-6).of(wanted), point: near(line.at(wanted), 1e-6), normal: near(outside ? outward : -outward, 1e-6), front_face: outside, material: gray, object: sphere, uv: nil)
      end
    end
    sphere = Caustics::Sphere.new(center: vec(1, 2, 3), radius: 2, material: gray)
    expect([sphere.bounding_box.minimum, sphere.bounding_box.maximum].map(&:to_a)).to eq([[-1, 0, 1], [3, 4, 5]])
    line = ray([1, 2, 10], [0, 0, -1])
    expect([[5, 9], [4, 5], [6, 9], [9, 9], [9.5, 99], [6, 8]].map { |range| sphere.hit(line, *range)&.t }).to eq([5, 5, 9, 9, nil, nil])
    expect(sphere.hit(ray([3, 2, 10], [0, 0, -1]), 0, 99).t).to eq(7)
  end

  it "hits planes and triangles where their equations say" do
    300.times do
      a, b, c = Array.new(3) { anywhere(4) }
      line = Caustics::Ray.new(anywhere(5), anywhere(2))
      # Cramer's rule for origin + t * direction = a + u * (b - a) + v * (c - a).
      determinant = ->(one, two, three) { one.dot(two.cross(three)) }
      first, second, start, back = b - a, c - a, line.origin - a, -line.direction
      whole = determinant.call(first, second, back)
      u, v, t = [determinant.call(start, second, back), determinant.call(first, start, back), determinant.call(first, second, start)].map { |value| value / whole }
      normal = first.cross(second).normalize
      front = line.direction.dot(normal).negative?
      plane = Caustics::Plane.new(point: a, normal: first.cross(second), material: gray)
      triangle = Caustics::Triangle.new(a: a, b: b, c: c, material: gray, uvs: [[0, 0], [1, 0], [0, 1]], colors: [[1, 0, 0], [0, 1, 0], [0, 0, 1]])
      expected = { t: be_within(1e-6).of(t), point: near(line.at(t), 1e-6), normal: near(front ? normal : -normal), front_face: front, material: gray }
      expect(plane.hit(line, 0, Float::INFINITY)).to t.negative? ? be_nil : have_attributes(**expected)
      inside = u >= 0 && v >= 0 && u + v <= 1
      expect(triangle.hit(line, -Float::INFINITY, Float::INFINITY)).to inside ? have_attributes(**expected, object: triangle, uv: [be_within(1e-6).of(u), be_within(1e-6).of(v)], color: near(vec(1 - u - v, u, v), 1e-6)) : be_nil
      next unless inside

      [[t + 0.01, 99], [-99, t - 0.01]].each { |range| expect([plane, triangle].map { |shape| shape.hit(line, *range) }).to eq([nil, nil]) }
      expect([triangle.bounding_box.minimum.to_a, triangle.bounding_box.maximum.to_a]).to eq([a, b, c].map(&:to_a).transpose.map(&:minmax).transpose)
    end
    floor = Caustics::Plane.new(point: vec(0, 1, 0), normal: vec(0, 5, 0), material: gray)
    half = Caustics::Triangle.new(a: vec(0, 1, 0), b: vec(0, 1, 2), c: vec(2, 1, 0), material: gray)
    [floor, half].each do |shape|
      expect([[4, 4], [0, 3], [5, 9]].map { |range| shape.hit(ray([0.5, 5, 0.5], [0, -1, 0]), *range)&.t }).to eq([4, nil, nil])
      expect(shape.hit(ray([0.5, 1, 0.5], [1, 0, 0]), -9, 9)).to be_nil
    end
    # The edges belong to a triangle.
    expect([[0, 0], [2, 0], [0, 2], [1, 1], [1, 0], [0, 1]].map { |x, z| half.hit(ray([x, 5, z], [0, -1, 0]), 0, 9)&.t }).to eq([4] * 6)
    expect([[-0.01, 1], [1, -0.01], [1.01, 1], [3, 0], [0, 3], [-1, 3]].map { |x, z| half.hit(ray([x, 5, z], [0, -1, 0]), 0, 9) }).to eq([nil] * 6)
    expect([floor.normal, half.normal].map(&:to_a)).to eq([[0, 1, 0], [0, 1, 0]])
  end

  it "takes the normal of the side where the normals of the corners cancel each other out" do
    normals = [[0, 1, 0], [0, -1, 0], [0, 1, 0]]
    triangle = Caustics::Triangle.new(a: vec(0, 0, 0), b: vec(1, 0, 0), c: vec(0, 1, 0), material: gray, normals: normals)
    expect(triangle.hit(ray([0.5, 0.25, 1], [0, 0, -1]), 0, 9).normal.to_a).to eq([0, 0, 1])
  end

  it "finds the same hits in a tree of boxes as one by one" do
    shapes = Array.new(300) { |index| index.odd? ? Caustics::Sphere.new(center: anywhere(9), radius: random.rand(0.2..1.5), material: gray) : Caustics::Quad.new(a: (corner = anywhere(9)), b: corner + (first = anywhere(2)), c: corner + first + (second = anywhere(2)), d: corner + second, material: gray) }
    # Many shapes in the same place cannot be told apart by their centers.
    onions = Array.new(100) { |index| Caustics::Sphere.new(center: vec(1, 2, 3), radius: 0.1 + index * 0.01, material: gray) }
    [*[1, 2, 3, 40, 300].map { |count| shapes.first(count) }, onions].each do |some|
      tree = Caustics::BvhNode.new(some)
      expect(tree.bounding_box.minimum.to_a.zip(tree.bounding_box.maximum.to_a)).to eq(some.map(&:bounding_box).flat_map { |box| [box.minimum.to_a, box.maximum.to_a] }.transpose.map(&:minmax))
      axes = [[1, 0, 0], [0, -1, 0], [0, 0, 1], [0, 1, -1], [-1, 0, 2], [3, 1, 0]].map { |direction| vec(*direction) }
      200.times do |index|
        target = some.sample(random: random).bounding_box.then { |box| (box.minimum + box.maximum) / 2 }
        direction = index.odd? ? axes.sample(random: random) : Caustics::Vec3.random_unit(random) * random.rand(0.5..2)
        line = Caustics::Ray.new(target - direction * random.rand(-2.0..12) + anywhere(0.2), direction)
        [[0.001, Float::INFINITY], [2, 6]].each do |range|
          hits = some.filter_map { |shape| shape.hit(line, *range)&.t }
          expect(tree.hit(line, *range)&.t).to eq(hits.min)
          expect(tree.hit(line, *range, any: true)&.t).to hits.empty? ? be_nil : satisfy { |place| hits.include?(place) }
        end
      end
    end
    expect { Caustics::BvhNode.new([]) }.to raise_error(ArgumentError, "BVH needs at least one object")
  end

  it "keeps the tree between two renders until a shape moves, comes, or goes" do
    scene = Caustics::Scene.new
    ball = scene.sphere(center: [0, 0, 0], radius: 0.5, material: scene.lambertian)
    camera = scene.camera(from: [0, 0, 5], to: [0, 0, 0], fov: 60)
    show = ->(workers = 1) { Caustics.render(scene, width: 24, height: 16, spp: 2, workers: workers).bytes }
    fresh = lambda do |*centers|
      other = Caustics::Scene.new
      other.camera = camera
      centers.each { |center| other.sphere(center: center, radius: 0.5, material: other.lambertian) }
      Caustics.render(other, width: 24, height: 16, spp: 2).bytes
    end
    expect(Caustics::BvhNode).to receive(:new).exactly(8).times.and_call_original
    expect([show.call, show.call, show.call(2)]).to eq([fresh.call([0, 0, 0])] * 3)
    ball.center.x = 1.0
    expect(show.call).to eq(fresh.call([1, 0, 0]))
    scene.sphere(center: [-1, 0, 0], radius: 0.5, material: scene.lambertian)
    expect(show.call).to eq(fresh.call([1, 0, 0], [-1, 0, 0]))
    scene.objects = [ball]
    expect(show.call(2)).to eq(fresh.call([1, 0, 0]))
  end

  it "enters a box where the ray is inside of all three pairs of sides" do
    box = Caustics::Aabb.new(minimum: vec(-1, -2, -3), maximum: vec(2, 1, 4))
    300.times do |index|
      direction = [vec(random.rand(-1.0..1), 0, 0), vec(0, random.rand(-1.0..1), random.rand(-1.0..1)), anywhere(2)][index % 3]
      line = Caustics::Ray.new(anywhere(5), direction)
      from, to = [[0, 99], [1, 3]][index % 2]
      inside = %i[x y z].map do |axis|
        start, speed, low, high = line.origin.public_send(axis), direction.public_send(axis), box.minimum.public_send(axis), box.maximum.public_send(axis)
        next start.between?(low, high) ? [from, to] : [1, 0] if speed.zero?

        [(low - start) / speed, (high - start) / speed].minmax
      end
      enter, leave = [*inside.map(&:first), from].max, [*inside.map(&:last), to].min
      expect(box.hit?(line, from, to)).to eq(enter <= leave)
    end
    around = Caustics::Aabb.around(box, Caustics::Aabb.new(minimum: vec(0, -3, -2), maximum: vec(3, 0, 5)))
    expect([around.minimum.to_a, around.maximum.to_a]).to eq([[-1, -3, -3], [3, 1, 5]])
  end

  it "bends quads that are not flat and passes by those behind a ray" do
    bent = Caustics::Quad.new(a: vec(0, 0, 0), b: vec(0, 0, 2), c: vec(2, 0, 2), d: vec(2, 1, 0), material: gray)
    expect([[0.5, 1.5], [1.5, 0.5]].map { |x, z| bent.hit(ray([x, 5, z], [0, -1, 0]), 0, 9).point.y }).to match([be_within(1e-9).of(0), be_within(1e-9).of(0.5)])
    flat = Caustics::Quad.new(a: vec(0, 1, 0), b: vec(0, 1, 2), c: vec(2, 1, 2), d: vec(2, 1, 0), material: gray)
    down = ray([1.5, 5, 0.5], [0, -2, 0])
    expect([[0, 9], [2, 2], [2.1, 9], [0, 1.9]].map { |range| flat.hit(down, *range)&.t }).to eq([2, 2, nil, nil])
    expect([[0, 0, 0], [0, 0, 2]].map { |place| flat.hit(ray(place, [1, 0, 0]), -9, 9) }).to eq([nil, nil])
    # Two crossing parts of a bent quad: the closer one counts.
    fold = Caustics::Quad.new(a: vec(0, 0, 0), b: vec(2, 0, 0), c: vec(2, 0, 2), d: vec(2, 2, 0), material: gray)
    expect([5, -5].map { |height| fold.hit(ray([1.5, height, 0.5], [0, -height, 0]), 0, 9).point.y }).to match([be_within(1e-9).of(1), be_within(1e-9).of(0)])
    expect([fold.bounding_box.minimum.to_a, fold.bounding_box.maximum.to_a]).to eq([[0, 0, 0], [2, 2, 2]])
  end

  it "chooses points of lamps evenly, on the side of the viewer" do
    sphere = Caustics::Sphere.new(center: vec(1, 2, 3), radius: 2, material: gray)
    triangle = Caustics::Triangle.new(a: vec(0, 0, 0), b: vec(3, 0, 0), c: vec(0, 4, 0), material: gray)
    expect([sphere.lamp_area, triangle.lamp_area]).to eq([8 * Math::PI, 6])
    pairs = (0...40).to_a.product((0...40).to_a).map { |pair| pair.map { |value| (value + 0.5) / 40 } }
    points = pairs.map { |pair| sphere.lamp_point(vec(1, 9, 3), *pair) }
    points.each { |point, normal| expect([point, normal.length, normal.y >= 0]).to match([near(vec(1, 2, 3) + normal * 2), be_within(1e-9).of(1), true]) }
    # Half of the half sphere lies above half of its height.
    expect(points.count { |point, _| point.y > 3 }.fdiv(points.length)).to be_within(0.02).of(0.5)
    points = pairs.map { |pair| triangle.lamp_point(vec(0, 0, 1), *pair) }
    expect(points.map(&:last).uniq).to eq([triangle.normal])
    places = points.map(&:first)
    expect(places).to all(satisfy { |place| place.x >= 0 && place.y >= 0 && place.x / 3 + place.y / 4 <= 1 && place.z.zero? })
    expect(places.sum(vec) / places.length).to near(vec(1, 4 / 3.0, 0), 0.02)
    # A corner of half the length holds a quarter of the points.
    expect([places.count { |place| place.x > 1.5 }, places.count { |place| place.y > 2 }, places.count { |place| place.x / 3 + place.y / 4 < 0.5 }].map { |count| count.fdiv(places.length) }).to all(be_within(0.02).of(0.25))
  end

  it "looks from the camera through each part of the image" do
    camera = Caustics::Camera.new(from: [1, 2, 3], to: [4, 2, 7], fov: 90, aspect: 2, focus_distance: 4)
    forward, right = vec(0.6, 0, 0.8), vec(-0.8, 0, 0.6)
    [[0.5, 0.5], [0, 0], [1, 1], [0.25, 0.75]].each do |u, v|
      line = camera.ray(u, v, random)
      expect([line.origin, line.direction]).to match([near(vec(1, 2, 3)), near((forward + right * (4 * u - 2) + vec(0, 1, 0) * (2 * v - 1)) * 4)])
    end
    # With a lens, all rays of a place meet at the distance of the focus.
    camera = Caustics::Camera.new(from: [1, 2, 3], to: [4, 2, 7], fov: 90, aspect: 2, focus_distance: 4, aperture: 1)
    lines = Array.new(400) { camera.ray(0.3, 0.8, random) }
    lines.each { |line| expect(line.at(1)).to near(vec(1, 2, 3) + (forward + right * -0.8 + vec(0, 1, 0) * 0.6) * 4) }
    offsets = lines.map { |line| line.origin - vec(1, 2, 3) }
    offsets.each { |offset| expect(offset.dot(forward)).to be_within(1e-9).of(0) }
    expect(offsets.map(&:length)).to all(be <= 0.5)
    # Half of a disk lies within 0.71 of its radius.
    expect(offsets.count { |offset| offset.length < 0.5 / Math.sqrt(2) }).to be_between(160, 240)
    expect([offsets.count { |offset| offset.y.positive? }, offsets.count { |offset| offset.dot(right).positive? }]).to all(be_between(160, 240))

    plain = Caustics::Camera.new(from: [0, 0, 0], to: [0, 0, -1], fov: 60)
    slope = Math.tan(Math::PI / 6)
    expect([[16.0 / 9, plain], [0.5, plain.for_size(3, 6)], [3, plain.for_size(9, 3)]].map { |aspect, view| view.ray(1, 1, random).direction.then { |way| [way.x / -way.z / aspect, way.y / -way.z] } }).to all(match([be_within(1e-9).of(slope), be_within(1e-9).of(slope)]))
    fixed = Caustics::Camera.new(from: [0, 0, 0], to: [0, 0, -1], aspect: 1)
    expect(fixed.for_size(9, 3)).to equal(fixed)
    expect([[0, 0, -0.5], [0, 0, -7]].map { |to| Caustics::Camera.new(from: [0, 0, 0], to: to).gap }).to eq([0.0005, 0.001])
    expect(Caustics::Camera.new(from: [5, 5, 5], to: [5, 5, 4.5]).gap).to eq(0.0005)
    expect(Caustics::Camera.new).to have_attributes(origin: near(vec(13, 2, 3)), exposure: 1, lens_radius: 0)
    expect(Caustics::Camera.new.vertical.length).to be_within(1e-9).of(20 * Math.tan(Math::PI / 18))
  end

  it "goes around the target and up to the pole" do
    camera = Caustics::Camera.new(from: [1, 2, 7], to: [1, 2, 3], fov: 90, aspect: 1)
    middle = ->(view) { view.ray(0.5, 0.5, random) }
    expect(middle.call(camera.around(90))).to have_attributes(origin: near(vec(5, 2, 3)), direction: near(vec(-10, 0, 0)))
    expect(middle.call(camera.around(30, axis: [0, 0, 2]))).to have_attributes(origin: near(vec(1, 2, 7)), direction: near(vec(0, 0, -10)))
    expect(camera.around(30, axis: [0, 0, 2])).to have_attributes(right: near(vec(Math.cos(Math::PI / 6), 0.5, 0)), up: near(vec(-0.5, Math.cos(Math::PI / 6), 0)))
    expect(camera.around(90, axis: [1, 1, 1]).origin).to near(vec(1, 2, 3) + vec(1 / 3.0 + 1 / Math.sqrt(3), 1 / 3.0 - 1 / Math.sqrt(3), 1 / 3.0) * 4)
    height = ->(view) { Math.asin((view.origin.y - 2) / 4) * 180 / Math::PI }
    expect([30, 89, 95, -40, -95].map { |degrees| height.call(camera.raised(degrees)) }).to match([30, 89, 89, -40, -89].map { |value| be_within(1e-6).of(value) })
    expect(middle.call(camera.raised(30))).to have_attributes(origin: near(vec(1, 4, 3 + 4 * Math.cos(Math::PI / 6))), direction: near(vec(0, -5, -10 * Math.cos(Math::PI / 6))))
    # A camera above the last degree goes down, but not up.
    top = Caustics::Camera.new(from: [0, 9, 0], to: [0, 0, 0])
    expect([top.raised(5).origin.to_a, Math.asin(top.raised(-30).origin.y / 9) * 180 / Math::PI]).to match([[be_within(1e-6).of(0), be_within(1e-6).of(9), be_within(1e-6).of(0)], be_within(1e-6).of(60)])
    expect { camera.around(9, axis: [0, 0, 0]) }.to raise_error(ArgumentError, "camera axis must not be zero")
  end

  it "wraps images around turned spheres" do
    globe = scene { sphere center: [1, 2, 3], radius: 2, material: lambertian, wrap: true, rotation: [0, 90, 0] }.objects.first
    # Turned by 90 degrees, the center of the image faces the X axis, and its right half goes on to -Z.
    { [1, 0, 0] => [0.5, 0.5], [0, 0, -1] => [0.75, 0.5], [0, 0, 1] => [0.25, 0.5], [1, 1, 0] => [0.5, 0.25], [1, -1, 0] => [0.5, 0.75], [1, 0, -1] => [0.625, 0.5] }.each do |outward, place|
      expect(globe.hit(Caustics::Ray.new(vec(1, 2, 3) + vec(*outward) * 9, -vec(*outward)), 0, 99).uv).to match(place.map { |value| be_within(1e-9).of(value) })
    end
    expect([1, -1].map { |side| globe.uv(vec(0, side, 0)).last }).to match([0, be_between(0.99, 0.9999999)])
    right, up = globe.across_image(vec(1, 0, 0))
    expect([right, up]).to match([near(vec(0, 0, -1)), near(vec(0, 1, 0))])

    # The axes turn one after the other.
    turned = scene { sphere center: [0, 0, 0], radius: 1, material: lambertian, wrap: true, rotation: [90, 90, 90] }.objects.first
    # Around X, Y goes to Z, then around Y, Z goes to X, and around Z, X goes to Y.
    expect(turned.axes).to match([near(vec(0, 0, -1)), near(vec(0, 1, 0)), near(vec(1, 0, 0))])
  end

  it "builds boxes and cylinders of the right size" do
    volume = ->(built) { built.objects.sum { |triangle| triangle.a.dot(triangle.b.cross(triangle.c)) } / 6 }
    expect(volume.call(scene { box center: [5, 1, 2], size: [1, 2, 3], rotation: [10, 20, 30], material: lambertian })).to be_within(1e-9).of(6)
    sides = 64 / 2 * Math.sin(2 * Math::PI / 64)
    expect(volume.call(scene { cylinder from: [1, 1, 1], to: [3, 4, 7], radius: 2, material: lambertian })).to be_within(1e-9).of(4 * sides * 7)
    expect(volume.call(scene { cylinder from: [1, 1, 1], to: [1, 1, 7], radius: 3, to_radius: 1, material: lambertian })).to be_within(1e-6).of(sides * 6 * (9 + 3 + 1) / 3)
    [[2, 0], [0, 2], [2, 2], [1, 3]].each do |radius, to_radius|
      cone = scene { cylinder from: [0, 0, 0], to: [0, 4, 0], radius: radius, to_radius: to_radius, material: lambertian }
      16.times do |step|
        angle = (step + 0.3) * Math::PI / 8
        direction = vec(Math.cos(angle), 0, Math.sin(angle))
        hit = cone.hit(Caustics::Ray.new(vec(0, 1, 0) + direction * 9, -direction), 0, 99)
        # The normal stands on the side, which leans by the difference of the radii.
        expect(hit.normal).to near((direction * 4 + vec(0, radius - to_radius, 0)).normalize, 0.09)
        expect(hit.uv.last).to be_within(0.01).of(0.75)
      end
    end
    { { radius: 0, to_radius: 0 } => /only one end may have 0/, { radius: -1 } => /must be positive/, { radius: 2, to_radius: -1 } => /must be positive/, { radius: 1, to: [0, 0, 0] } => "cylinder ends must differ" }.each do |options, message|
      expect { scene { cylinder from: [0, 0, 0], to: [0, 1, 0], material: lambertian, **options } }.to raise_error(ArgumentError, message)
    end
  end

  it "puts images on boxes and cylinders that are not mirrored from outside" do
    [scene { box center: [5, 1, 2], size: [1, 2, 3], rotation: [10, 20, 30], material: lambertian }, scene { cylinder from: [1, 1, 1], to: [3, 4, 7], radius: 2, to_radius: 1, material: lambertian }].each do |built|
      built.objects.each do |triangle|
        right, up = triangle.across_image
        expect(right.cross(up).dot(triangle.normal)).to be_within(0.01).of(1)
      end
    end
  end

  it "knows the directions of an image on any triangle" do
    50.times do
      uvs = Array.new(3) { [random.rand(-1.0..2), random.rand(-1.0..2)] }
      triangle = Caustics::Triangle.new(a: anywhere(2), b: anywhere(2), c: anywhere(2), material: gray, uvs: uvs)
      place = ->(point) { triangle.hit(Caustics::Ray.new(point + triangle.normal, -triangle.normal), 0.001, 9).uv }
      center = (triangle.a + triangle.b + triangle.c) / 3
      right, up = triangle.across_image.map { |direction| [place.call(center), place.call(center + direction * 1e-4)].transpose.map { |from, to| to - from } }

      expect([right.first, -up.last]).to all(be_positive)
      expect([right.last.abs / right.first, up.first.abs / -up.last]).to all(be < 1e-6)
    end
  end

  it "reads textures at a place" do
    checker = Caustics::Scene.new.checker([1, 0, 0], [0, 0, 1], scale: 0.5)
    expect([[1, 1], [3, 1], [1, 3], [3, 3], [-1, 1]].map { |x, z| checker.value(vec(x, 7, z)).to_a }).to eq([[1, 0, 0], [0, 0, 1], [0, 0, 1], [1, 0, 0], [0, 0, 1]])
    bytes = Array.new(3 * 2) { |index| [index * 40, 255 - index * 40, 7 * index, 100 + index] }
    picture = Tessel::Image.from_rgba(3, 2, bytes.flatten.pack("C*"))
    texture = Caustics::Scene.new.image_texture(picture, scale: 2, tint: [0.5, 1, 2])
    light = ->(index) { bytes[index].first(3).zip([0.5, 1, 2]).map { |byte, tint| be_within(1e-12).of((byte / 255.0)**2 * tint) } }
    # On the ground, a unit has as many pixels as the scale. Over an image, the scale repeats it.
    { [0.2, 0.2] => 0, [0.7, 0.2] => 1, [1.2, 0.9] => 5, [1.6, 0.2] => 0, [-0.2, 0.2] => 2, [0.2, -0.2] => 3 }.each { |(x, z), index| expect(texture.value(vec(x, 9, z)).to_a).to match(light.call(index)) }
    { [0, 0] => 0, [0.2, 0.1] => 1, [0.4, 0.3] => 5, [0.6, 0.6] => 0 }.each { |place, index| expect([texture.value_at(*place).to_a, texture.bytes_at(*place)]).to match([light.call(index), bytes[index]]) }
    expect(Caustics::Scene.new.image_texture(Tessel::Image.new(0, 3)).value(vec).to_a).to eq([0, 0, 0])
    expect { Caustics::Scene.new.image_texture(picture, scale: 0) }.to raise_error(ArgumentError, "image texture scale must be positive")

    wide = Tessel::Image.from_rgba(8, 4, Array.new(32) { |index| [index * 8, 0, 0, 255] }.flatten.pack("C*"))
    sky = Caustics::Scene.new.image_texture(wide)
    { [0, 0.1, -1] => [4, 1], [1, -0.1, 0.01] => [6, 2], [-1, -0.1, 0.01] => [1, 2], [0.01, 0.1, 1] => [7, 1], [0.01, 9, -0.02] => [4, 0], [0.01, -9, -0.02] => [4, 3] }.each do |direction, (column, row)|
      expect(sky.toward(vec(*direction).normalize).x).to be_within(1e-12).of(((row * 8 + column) * 8 / 255.0)**2)
    end
    expect([sky.toward(vec(0, -1, 0)).x > (24 * 8 / 255.0)**2 - 1e-9, sky.brightness(3, 2)]).to match([true, be_within(1e-12).of((19 * 8 / 255.0)**2)])
  end

  it "mixes the slopes at the eight corners of a cell to noise" do
    texture = Caustics::Scene.new.noise_texture(scale: 1.5, seed: 9)
    noise = texture.noise
    expect([noise.x, noise.y, noise.z].map(&:sort)).to eq([(0..255).to_a] * 3)
    expect([noise.x, noise.y, noise.z, (0..255).to_a].uniq.length).to eq(4)
    value = lambda do |point|
      place = point.to_a
      [0, 1].product([0, 1], [0, 1]).sum do |offsets|
        corner = place.zip(offsets).map { |number, offset| number.floor + offset }
        slope = noise.vectors[noise.x[corner[0] % 256] ^ noise.y[corner[1] % 256] ^ noise.z[corner[2] % 256]]
        away = place.zip(corner).map { |number, other| number - other }
        slope.dot(vec(*away)) * away.map { |number| 1 - 3 * number**2 + 2 * number.abs**3 }.inject(:*)
      end
    end
    20.times do |index|
      point = index.zero? ? vec(255.5, -0.5, 256.5) : anywhere(9)
      expect(noise.noise(point)).to be_within(1e-9).of(value.call(point))
      sum = 7.times.sum { |octave| value.call(point * 1.5 * 2**octave) / 2**octave }.abs
      expect(noise.turbulence(point * 1.5)).to be_within(1e-9).of(sum)
      expect(noise.turbulence(point, depth: 1)).to be_within(1e-9).of(value.call(point).abs)
      expect(texture.value(point).to_a).to all(be_within(1e-9).of((1 + Math.sin(1.5 * point.z + 10 * sum)) / 2))
    end
    expect(noise.noise(vec(3, -4, 5))).to eq(0)
  end
end
