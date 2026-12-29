# frozen_string_literal: true

require "tessel"

require_relative "caustics/version"
require_relative "caustics/denoiser"

module Caustics
  class Error < StandardError
    # These errors are kinds of ArgumentError, and `rescue Error` catches them too.
    def self.===(error) = super || (equal?(Error) && UnsupportedError === error)
  end
  class UnsupportedError < ArgumentError; end

  class Vec3
    attr_accessor :x, :y, :z
    def initialize(x = 0, y = 0, z = 0)
      @x = x.to_f
      @y = y.to_f
      @z = z.to_f
    end
    def +(other) = Vec3.new(x + other.x, y + other.y, z + other.z)
    def -(other) = Vec3.new(x - other.x, y - other.y, z - other.z)
    def -@ = Vec3.new(-x, -y, -z)
    def *(other) = other.is_a?(Vec3) ? Vec3.new(x * other.x, y * other.y, z * other.z) : Vec3.new(x * other, y * other, z * other)
    def /(other) = self * (1.0 / other)
    def dot(other) = x * other.x + y * other.y + z * other.z
    def cross(other) = Vec3.new(y * other.z - z * other.y, z * other.x - x * other.z, x * other.y - y * other.x)
    def length = Math.sqrt(dot(self))
    def normalize = length.zero? ? self : self / length
    def near_zero? = [x, y, z].all? { |value| value.abs < 1e-8 }
    def finite? = x.finite? && y.finite? && z.finite?
    def to_a = [x, y, z]

    # Takes a vector, also one of another library, or an array of three numbers.
    def self.from(value)
      return value if value.is_a?(Vec3)

      numbers = value.respond_to?(:to_a) ? value.to_a : []
      raise ArgumentError, "expected three numbers, as in [0, 1, -2], got #{value.inspect}" unless numbers.length == 3 && numbers.all?(Numeric)

      new(*numbers)
    end

    def self.random(rng, min: 0.0, max: 1.0) = new(rng.rand(min...max), rng.rand(min...max), rng.rand(min...max))
    def self.random_unit(rng)
      loop do
        x, y, z = rng.rand * 2 - 1, rng.rand * 2 - 1, rng.rand * 2 - 1
        square = x * x + y * y + z * z
        next if square >= 1 || square.zero?

        scale = 1.0 / Math.sqrt(square)
        return new(x * scale, y * scale, z * scale)
      end
    end
    # Turns two numbers between 0 and 1 into a point of the unit sphere. Unlike random_unit, it
    # always takes the same amount of numbers, so a Sampler can spread them evenly.
    def self.on_sphere(first, second)
      z = 1 - 2 * first
      turn = 2 * Math::PI * second
      radius = Math.sqrt(1 - z * z)
      new(radius * Math.cos(turn), radius * Math.sin(turn), z)
    end
    def reflect(normal) = self - normal * 2 * dot(normal)
    def refract(normal, ratio)
      cos_theta = [-self.dot(normal), 1.0].min
      perpendicular = (self + normal * cos_theta) * ratio
      parallel = normal * -Math.sqrt((1.0 - perpendicular.dot(perpendicular)).abs)
      perpendicular + parallel
    end
  end

  Ray = Struct.new(:origin, :direction) do
    def at(distance) = origin + direction * distance
  end
  Hit = Struct.new(:point, :normal, :t, :front_face, :material, :uv, :object, :color) do
    # Much faster than keyword_init: true, which builds a hash for every hit.
    def initialize(point: nil, normal: nil, t: nil, front_face: nil, material: nil, uv: nil, object: nil, color: nil)
      super(point, normal, t, front_face, material, uv, object, color)
    end
  end

  class Aabb
    attr_reader :minimum, :maximum

    def initialize(minimum:, maximum:)
      @minimum, @maximum = minimum, maximum
    end

    def hit?(ray, minimum, maximum)
      axis = 0
      while axis < 3
        case axis
        when 0 then origin, direction, lower, upper = ray.origin.x, ray.direction.x, @minimum.x, @maximum.x
        when 1 then origin, direction, lower, upper = ray.origin.y, ray.direction.y, @minimum.y, @maximum.y
        else origin, direction, lower, upper = ray.origin.z, ray.direction.z, @minimum.z, @maximum.z
        end
        axis += 1
        if direction.abs < Float::EPSILON
          return false if origin < lower || origin > upper
          next
        end

        inverse = 1.0 / direction
        first = (lower - origin) * inverse
        last = (upper - origin) * inverse
        first, last = last, first if first > last
        minimum = first if first > minimum
        maximum = last if last < maximum
        return false if maximum < minimum
      end
      true
    end

    def self.around(left, right)
      new(
        minimum: Vec3.new(
          [left.minimum.x, right.minimum.x].min,
          [left.minimum.y, right.minimum.y].min,
          [left.minimum.z, right.minimum.z].min
        ),
        maximum: Vec3.new(
          [left.maximum.x, right.maximum.x].max,
          [left.maximum.y, right.maximum.y].max,
          [left.maximum.z, right.maximum.z].max
        )
      )
    end
  end

  # Nodes are stored depth first. A ray that misses a box skips to the node after its subtree.
  class BvhNode
    # Larger nodes split between slices of this number, which is nearly as good as between any two objects.
    SLICES = 32
    LARGE = 64
    private_constant :SLICES, :LARGE

    attr_reader :box, :bounds, :objects, :skips

    # An entry is an object followed by the six bounds of its box.
    def self.entries(objects) = objects.map { |object| object.bounding_box.then { |box| [object, *box.minimum.to_a, *box.maximum.to_a] } }

    def initialize(objects, entries = BvhNode.entries(objects))
      raise ArgumentError, "BVH needs at least one object" if objects.empty?

      @bounds = []
      @objects = []
      @skips = []
      build(entries)
      @box = Aabb.new(minimum: Vec3.new(*@bounds[0, 3]), maximum: Vec3.new(*@bounds[3, 3]))
    end

    # Returns the closest hit, or the first one that it finds with any: true.
    def hit(ray, minimum, maximum, any: false)
      origin, direction = ray.origin, ray.direction
      ox, oy, oz = origin.x, origin.y, origin.z
      dx, dy, dz = direction.x, direction.y, direction.z
      ix = 1.0 / dx unless dx.abs < Float::EPSILON
      iy = 1.0 / dy unless dy.abs < Float::EPSILON
      iz = 1.0 / dz unless dz.abs < Float::EPSILON
      bounds, objects, skips = @bounds, @objects, @skips
      count = objects.length
      closest = nil
      index = 0
      while index < count
        if (object = objects[index])
          if (hit = object.hit(ray, minimum, maximum))
            return hit if any

            closest = hit
            maximum = hit.t
          end
          index += 1
          next
        end

        near, far = minimum, maximum
        offset = index * 6
        lower, upper = bounds[offset], bounds[offset + 3]
        if ix
          first, last = (lower - ox) * ix, (upper - ox) * ix
          first, last = last, first if ix < 0
          near = first if first > near
          far = last if last < far
        elsif ox < lower || ox > upper
          far = -Float::INFINITY
        end
        if far >= near
          lower, upper = bounds[offset + 1], bounds[offset + 4]
          if iy
            first, last = (lower - oy) * iy, (upper - oy) * iy
            first, last = last, first if iy < 0
            near = first if first > near
            far = last if last < far
          elsif oy < lower || oy > upper
            far = -Float::INFINITY
          end
          if far >= near
            lower, upper = bounds[offset + 2], bounds[offset + 5]
            if iz
              first, last = (lower - oz) * iz, (upper - oz) * iz
              first, last = last, first if iz < 0
              near = first if first > near
              far = last if last < far
            elsif oz < lower || oz > upper
              far = -Float::INFINITY
            end
          end
        end
        index = far >= near ? index + 1 : skips[index]
      end
      closest
    end

    def bounding_box = @box

    private

    def build(entries, box = around(entries))
      node = @objects.length
      @objects << nil
      @bounds.concat(box)
      halves = (slice(entries, box) if entries.length > LARGE) || (entries.length == 1 ? [entries] : split(entries, box)).map { |half| [half, around(half)] }
      halves.each { |half, inside| half.length == 1 ? add_leaf(half.first.first) : build(half, inside) }
      @skips[node] = @objects.length
    end

    def add_leaf(object)
      @objects << object
      @bounds.concat([nil] * 6)
    end

    # Splits where the boxes of both halves have the smallest area, weighted by their
    # objects, because a ray hits a box in proportion to its area.
    def split(entries, box)
      axis = (1..3).max_by { |index| box[index + 2] - box[index - 1] }
      sorted = entries.sort_by { |entry| entry[axis] + entry[axis + 3] }
      count = sorted.length
      left = grow(sorted)
      right = grow(sorted.reverse)
      # Of equal areas, the most even halves win.
      size = smallest = nil
      (1...count).each do |first|
        area = left[first - 1] * first + right[count - first - 1] * (count - first)
        next if smallest && (area > smallest || (area == smallest && (first * 2 - count).abs >= (size * 2 - count).abs))

        smallest = area
        size = first
      end
      [sorted.take(size), sorted.drop(size)]
    end

    # Splits like #split, but only between slices of the box. Returns the halves with their boxes, or nil if one slice
    # holds all centers.
    def slice(entries, box)
      axis = (1..3).max_by { |index| box[index + 2] - box[index - 1] }
      low = box[axis - 1] * 2
      scale = SLICES / (box[axis + 2] * 2 - low)
      return unless scale.finite?

      slices = entries.group_by { |entry| ((entry[axis] + entry[axis + 3] - low) * scale).to_i }.sort_by(&:first).map(&:last)
      return if slices.length == 1

      boxes = slices.map { |inside| [nil, *around(inside)] }
      left = grow(boxes)
      right = grow(boxes.reverse)
      total = entries.length
      count = 0
      size = (1...slices.length).min_by do |first|
        count += slices[first - 1].length
        left[first - 1] * count + right[slices.length - first - 1] * (total - count)
      end
      [slices.take(size), slices.drop(size)].zip([boxes.take(size), boxes.drop(size)]).map { |halves, inside| [halves.flatten(1), around(inside)] }
    end

    def around(entries)
      _, ax, ay, az, bx, by, bz = entries.first
      entries.each do |_, lx, ly, lz, hx, hy, hz|
        ax = lx if lx < ax
        ay = ly if ly < ay
        az = lz if lz < az
        bx = hx if hx > bx
        by = hy if hy > by
        bz = hz if hz > bz
      end
      [ax, ay, az, bx, by, bz]
    end

    # Returns the areas of the boxes around the first entry, the first two, and so on.
    def grow(entries)
      _, ax, ay, az, bx, by, bz = entries.first
      entries.map do |_, lx, ly, lz, hx, hy, hz|
        ax = lx if lx < ax
        ay = ly if ly < ay
        az = lz if lz < az
        bx = hx if hx > bx
        by = hy if hy > by
        bz = hz if hz > bz
        x, y, z = bx - ax, by - ay, bz - az
        x * y + y * z + z * x
      end
    end
  end

  class Sphere
    # An image would start again at 1.
    BOTTOM = 0.999999

    attr_reader :center, :radius, :material, :axes, :normal_map

    # The axes tell how the sphere is turned, where an image wraps around it.
    def initialize(center:, radius:, material:, axes: nil, normal_map: nil)
      @center, @radius, @material, @axes, @normal_map = center, radius.to_f, material, axes, normal_map
      raise ArgumentError, "sphere center must be finite" unless @center.finite?
      raise ArgumentError, "sphere radius must be positive and finite" unless @radius.finite? && @radius.positive?
    end

    def hit(ray, minimum, maximum)
      origin, direction = ray.origin, ray.direction
      x, y, z = origin.x - @center.x, origin.y - @center.y, origin.z - @center.z
      half_b = x * direction.x + y * direction.y + z * direction.z
      length_squared = direction.dot(direction)
      discriminant = half_b * half_b - length_squared * (x * x + y * y + z * z - @radius * @radius)
      return unless discriminant >= 0
      offset_root = Math.sqrt(discriminant)
      root = (-half_b - offset_root) / length_squared
      root = (-half_b + offset_root) / length_squared unless root >= minimum && root <= maximum
      return unless root >= minimum && root <= maximum

      point = ray.at(root)
      outward = (point - @center) / @radius
      front_face = ray.direction.dot(outward).negative?
      normal, place = front_face ? outward : -outward, @axes && uv(outward)
      normal = @normal_map.tilt(normal, front_face, direction, place, *across_image(outward)) if @normal_map
      Hit.new(point: point, normal: normal, t: root, front_face: front_face, material: @material, uv: place, object: self)
    end

    # The center of the image faces the Z axis, and its first row is at the top.
    def uv(outward)
      x, y, z = @axes.map { |axis| axis.dot(outward) }
      [0.5 + Math.atan2(x, z) / (2 * Math::PI), [Math.acos(y.clamp(-1.0, 1.0)) / Math::PI, BOTTOM].min]
    end

    # Returns the directions in which an image around the sphere runs to the right and up.
    def across_image(outward)
      right = @axes[1].cross(outward).normalize
      [right, outward.cross(right)]
    end

    def bounding_box
      radius = Vec3.new(@radius, @radius, @radius)
      Aabb.new(minimum: @center - radius, maximum: @center + radius)
    end

    # The half that faces a point outside the sphere.
    def lamp_area = 2 * Math::PI * @radius * @radius

    def lamp_point(viewer, first, second)
      outward = Vec3.on_sphere(first, second)
      outward = -outward if outward.dot(viewer - @center).negative?
      [@center + outward * @radius, outward]
    end
  end

  class Plane
    attr_reader :point, :normal, :material

    def initialize(point:, normal:, material:)
      raise ArgumentError, "plane point and normal must be finite" unless point.finite? && normal.finite?
      @point, @normal, @material = point, normal.normalize, material
      raise ArgumentError, "plane normal must not be zero" if @normal.near_zero?
    end

    def hit(ray, minimum, maximum)
      denominator = ray.direction.dot(@normal)
      return if denominator.abs < Float::EPSILON

      distance = (@point - ray.origin).dot(@normal) / denominator
      return unless distance.between?(minimum, maximum)

      front_face = ray.direction.dot(@normal).negative?
      Hit.new(point: ray.at(distance), normal: front_face ? @normal : -@normal, t: distance,
              front_face: front_face, material: @material)
    end
  end

  class Triangle
    attr_reader :a, :b, :c, :material, :normal, :normals, :uvs, :colors, :opacity, :normal_map

    def initialize(a:, b:, c:, material:, normals: nil, uvs: nil, colors: nil, opacity: nil, normal_map: nil)
      @a, @b, @c, @material = a, b, c, material
      @normals, @uvs, @colors, @opacity = normals, uvs, colors, opacity
      @normal_map = normal_map if uvs && !turned_uvs.zero?
      raise ArgumentError, "triangle vertices must be finite" unless [a, b, c].all?(&:finite?)
      raise ArgumentError, "triangle vertices must not be collinear" if self.class.collinear?(a, b, c)
      @normal = (b - a).cross(c - a).normalize
      # The first corner and the two edges from it, which every ray needs.
      @ax, @ay, @az = a.to_a
      @e1x, @e1y, @e1z = (b - a).to_a
      @e2x, @e2y, @e2z = (c - a).to_a
    end

    def self.collinear?(a, b, c)
      first, second = b - a, c - a
      area = first.cross(second)
      area.near_zero? && area.length <= 1e-8 * first.length * second.length
    end

    def hit(ray, minimum, maximum)
      origin, direction = ray.origin, ray.direction
      dx, dy, dz = direction.x, direction.y, direction.z
      e1x, e1y, e1z = @e1x, @e1y, @e1z
      e2x, e2y, e2z = @e2x, @e2y, @e2z
      hx, hy, hz = dy * e2z - dz * e2y, dz * e2x - dx * e2z, dx * e2y - dy * e2x
      determinant = e1x * hx + e1y * hy + e1z * hz
      return if determinant.abs < Float::EPSILON

      inverse = 1.0 / determinant
      sx, sy, sz = origin.x - @ax, origin.y - @ay, origin.z - @az
      u = inverse * (sx * hx + sy * hy + sz * hz)
      return unless u >= 0.0 && u <= 1.0

      qx, qy, qz = sy * e1z - sz * e1y, sz * e1x - sx * e1z, sx * e1y - sy * e1x
      v = inverse * (dx * qx + dy * qy + dz * qz)
      return unless v >= 0.0 && u + v <= 1.0

      distance = inverse * (e2x * qx + e2y * qy + e2z * qz)
      return unless distance >= minimum && distance <= maximum

      uv = @uvs && interpolate(@uvs, u, v)
      return if @opacity && !@opacity.solid?(uv, u, v, distance)

      front_face = ray.direction.dot(@normal).negative?
      normal = front_face ? @normal : -@normal
      normal = smooth_normal(normal, u, v) if @normals
      normal = @normal_map.tilt(normal, front_face, direction, uv, *across_image) if @normal_map
      Hit.new(point: ray.at(distance), normal: normal, t: distance,
              front_face: front_face, material: @material, uv: uv, object: self, color: @colors && Vec3.new(*interpolate(@colors, u, v)))
    end

    def bounding_box
      Aabb.new(
        minimum: Vec3.new([@a.x, @b.x, @c.x].min, [@a.y, @b.y, @c.y].min, [@a.z, @b.z, @c.z].min),
        maximum: Vec3.new([@a.x, @b.x, @c.x].max, [@a.y, @b.y, @c.y].max, [@a.z, @b.z, @c.z].max)
      )
    end

    # Returns the directions in which an image on the triangle runs to the right and up.
    def across_image
      return @across_image if @across_image

      (ax, ay), (bx, by), (cx, cy) = @uvs
      first, second = @b - @a, @c - @a
      right = first * (cy - ay) - second * (by - ay)
      up = first * (cx - ax) - second * (bx - ax)
      @across_image = [right, up].map { |axis| (turned_uvs.negative? ? -axis : axis).normalize }
    end

    def lamp_area = (@b - @a).cross(@c - @a).length / 2

    def lamp_point(_viewer, first, second)
      across = Math.sqrt(first)
      along = across * second
      [@a * (1 - across) + @b * (across - along) + @c * along, @normal]
    end

    private

    def interpolate(values, u, v)
      values[0].zip(values[1], values[2]).map { |a, b, c| a * (1.0 - u - v) + b * u + c * v }
    end

    def smooth_normal(facing, u, v)
      normal = Vec3.new(*interpolate(@normals, u, v))
      return facing if normal.near_zero?

      (normal.dot(facing).negative? ? -normal : normal).normalize
    end

    # Twice the area of the triangle on its image, and negative if the image is mirrored.
    def turned_uvs
      (ax, ay), (bx, by), (cx, cy) = @uvs
      (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
    end
  end

  class Quad
    attr_reader :material, :triangles

    def initialize(a:, b:, c:, d:, material:)
      @material = material
      @triangles = [Triangle.new(a: a, b: b, c: c, material: material),
                    Triangle.new(a: a, b: c, c: d, material: material)]
      normal = @triangles[0].normal
      @x, @y, @z = normal.to_a
      @offset = normal.dot(a)
      @flat = (normal.dot(d) - @offset).abs <= 1e-9 * (d - a).length
    end

    def hit(ray, minimum, maximum)
      if @flat
        # A plane that is clearly behind the ray or farther than another hit rules out both triangles.
        origin, direction = ray.origin, ray.direction
        slope = direction.x * @x + direction.y * @y + direction.z * @z
        distance = (@offset - origin.x * @x - origin.y * @y - origin.z * @z) / slope
        margin = 1e-6 * (1 + distance.abs)
        return if distance + margin < minimum || distance - margin > maximum
      end
      first = @triangles[0].hit(ray, minimum, maximum)
      second = @triangles[1].hit(ray, minimum, maximum)
      first && second ? (second.t < first.t ? second : first) : first || second
    end

    def bounding_box
      @triangles.map(&:bounding_box).reduce { |left, right| Aabb.around(left, right) }
    end
  end

  class Material
    def initialize(color: Vec3.new(1, 1, 1), fuzz: 0, index: 1.5, emission: Vec3.new(0, 0, 0), kind: :lambertian)
      @index = Float(index)
      raise ArgumentError, "refractive index must be positive and finite" unless @index.finite? && @index.positive?
      fuzz = Float(fuzz)
      raise ArgumentError, "material fuzz must be finite" unless fuzz.finite?
      raise ArgumentError, "material color and emission must be finite" unless [color, emission].all? { |value| value.respond_to?(:value) || value.finite? }
      @color, @fuzz, @emission, @kind = color, fuzz.clamp(0, 1), emission, kind
    end
    attr_reader :color, :emission, :fuzz, :index, :kind

    def scatter(ray, hit, rng)
      case @kind
      when :lambertian
        direction = hit.normal + Vec3.on_sphere(rng.rand, rng.rand)
        direction = hit.normal if direction.near_zero?
        [Ray.new(hit.point, direction), color_at(hit)]
      when :metal
        direction = ray.direction.normalize.reflect(hit.normal) + Vec3.on_sphere(rng.rand, rng.rand) * @fuzz
        direction.dot(hit.normal).positive? ? [Ray.new(hit.point, direction), color_at(hit)] : nil
      when :dielectric
        ratio = hit.front_face ? 1.0 / @index : @index
        incoming = ray.direction.normalize
        cosine = [-incoming.dot(hit.normal), 1.0].min
        sine = Math.sqrt(1.0 - cosine * cosine)
        cannot_refract = ratio * sine > 1
        reflectance = ((1 - ratio) / (1 + ratio))**2
        reflectance += (1 - reflectance) * (1 - cosine)**5
        direction = cannot_refract || reflectance > rng.rand ? incoming.reflect(hit.normal) : incoming.refract(hit.normal, ratio)
        [Ray.new(hit.point, direction), color_at(hit)]
      else nil
      end
    end

    # Reads the texture of a material whose emission is not one color.
    def emission_at(hit) = read(@emission, hit)

    private

    def color_at(hit)
      color = @color.respond_to?(:value) ? read(@color, hit) : @color
      hit.color ? color * hit.color : color
    end

    def read(texture, hit) = hit.uv && texture.respond_to?(:value_at) ? texture.value_at(*hit.uv) : texture.value(hit.point)
  end

  # A material that acts as one plain material for some rays and as another for the rest.
  module Mixed
    def scatter(ray, hit, rng) = pick(hit, rng, ray).scatter(ray, hit, rng)
  end

  # Plastic, varnish, or porcelain: a color below a clear coat. The coat reflects white light, and the more of it the
  # flatter the ray is.
  class Glossy < Material
    include Mixed

    # What glass with a refractive index of 1.5 reflects from straight above.
    REFLECTANCE = 0.04

    class Coat < Material
      private

      # The colors of the vertices of a mesh lie below the coat.
      def color_at(_hit) = @color
    end
    private_constant :Coat

    def initialize(color:, fuzz: 0)
      super
      @coat = Coat.new(fuzz: fuzz, kind: :metal)
      @base = Material.new(color: color)
    end

    def pick(hit, rng, ray)
      cosine = [ray.direction.normalize.dot(hit.normal).abs, 1.0].min
      rng.rand < REFLECTANCE + (1 - REFLECTANCE) * (1 - cosine)**5 ? @coat : @base
    end

    public :color_at
  end

  # A surface that is metal in some places. As in glTF, the blue channel of the image tells where,
  # and the green channel how rough the metal is.
  class MetalMap < Material
    include Mixed

    attr_reader :image, :metallic, :roughness

    def initialize(color:, image:, metallic: 1, roughness: 1, emission: Vec3.new(0, 0, 0))
      super(color: color, emission: emission)
      @image, @metallic, @roughness = image, metallic, roughness
      @diffuse = Material.new(color: color)
      @metals = {}
    end

    # Returns the plain material at a hit. Where metal fades into the rest, chance decides.
    def pick(hit, rng, _ray = nil)
      _, green, blue, = @image.bytes_at(*(hit.uv || [0, 0]))
      share = blue / 255.0 * @metallic
      return @diffuse unless share >= 1 || (share.positive? && rng.rand < share)

      @metals[green] ||= Material.new(color: @color, fuzz: (green / 255.0 * @roughness)**2, kind: :metal)
    end
  end

  # Lets a part of the rays pass through a triangle: at random, or where alpha is below a cutoff.
  class Opacity
    attr_reader :alpha, :image, :cutoff

    def initialize(alpha, image: nil, cutoff: nil)
      @alpha, @image, @cutoff = Float(alpha), image, cutoff
      raise ArgumentError, "opacity must be between 0 and 1" unless @alpha.between?(0, 1)
    end

    def solid?(uv, u, v, distance)
      alpha = @image && uv ? @alpha * @image.bytes_at(*uv)[3] / 255.0 : @alpha
      # The last digits of where a ray hits are as good as a random number, and spare every caller an rng.
      @cutoff ? alpha >= @cutoff : alpha > (u * 78_233.17 + v * 129_898.71 + distance * 43_758.55) % 1.0
    end
  end

  # Tilts the surface of a triangle or a sphere at each point, so that a flat one looks as if it had bumps. The red, green, and
  # blue of the image tell how far to the right, up, and away from the surface it faces, as in glTF.
  class NormalMap
    # The cosine of the angle at which the viewer still sees a slope.
    FLATTEST = 0.01

    attr_reader :image, :strength

    def initialize(image, strength: 1)
      @image, @strength = image, Float(strength)
      raise ArgumentError, "normal_map must be an image texture, such as image_texture(\"bricks_normal.png\")" unless image.instance_of?(ImageTexture)
      raise ArgumentError, "normal map strength must be finite" unless @strength.finite?
    end

    # Takes the normal that faces the viewer, and where the image runs to the right and up on the front.
    # What stands out on the front is a dent on the back.
    def tilt(facing, front_face, direction, uv, right, up)
      red, green, blue, = @image.bytes_at(*uv)
      strength = front_face ? @strength : -@strength
      normal = (facing * [blue / 127.5 - 1, 0.001].max + right * ((red / 127.5 - 1) * strength) + up * ((green / 127.5 - 1) * strength)).normalize
      # A slope that faces away from the viewer would be black.
      toward = -direction.normalize
      hidden = FLATTEST - normal.dot(toward)
      hidden.positive? ? (normal + toward * hidden).normalize : normal
    end
  end

  class Camera
    # A ray that starts at a surface misses this much of its way, so that rounding cannot make it hit the same surface again.
    attr_reader :origin, :horizontal, :vertical, :lower_left, :right, :up, :lens_radius, :exposure, :gap
    def initialize(from: [13, 2, 3], to: [0, 0, 0], up: nil, fov: 20, aspect: nil, aperture: 0, focus_distance: 10, exposure: 1)
      @origin = vec(from)
      raise ArgumentError, "camera from, to and up must be finite" unless [from, to, up || [0, 1, 0]].all? { |value| vec(value).finite? }
      @fixed_aspect = !aspect.nil?
      fov, aspect, aperture, focus_distance, exposure = [fov, aspect || 16.0 / 9, aperture, focus_distance, exposure].map { |value| Float(value) }
      raise ArgumentError, "camera fov must be between 0 and 180 degrees" unless fov.positive? && fov < 180
      raise ArgumentError, "camera aspect must be finite and positive" unless aspect.finite? && aspect.positive?
      raise ArgumentError, "camera focus distance must be finite and positive" unless focus_distance.finite? && focus_distance.positive?
      raise ArgumentError, "camera aperture must be finite and non-negative" unless aperture.finite? && !aperture.negative?
      raise ArgumentError, "camera exposure must be finite and positive" unless exposure.finite? && exposure.positive?
      theta = fov * Math::PI / 180
      @viewport_height = 2 * Math.tan(theta / 2)
      forward = (vec(to) - @origin).normalize
      raise ArgumentError, "camera target must differ from origin" if forward.near_zero?
      # Straight up or down, the top of the image is the far side of the scene, as on a map.
      up ||= forward.cross(vec([0, 1, 0])).near_zero? ? [0, 0, forward.y] : [0, 1, 0]
      right = forward.cross(vec(up)).normalize
      raise ArgumentError, "camera up must not be parallel to view direction" if right.near_zero?
      @lens_radius = aperture / 2
      @focus_distance = focus_distance
      @exposure = exposure
      @right, @up, @forward = right, right.cross(forward), forward
      @target = vec(to)
      # A model in meters can be as small as a coin, and is seen from close by.
      @gap = 0.001 * [(@target - @origin).length, 1.0].min
      frame(aspect)
    end

    # Returns a camera that has gone around the target by an angle in degrees, counterclockwise seen from the tip of the axis.
    def around(degrees, axis: [0, 1, 0])
      axis = vec(axis).normalize
      raise ArgumentError, "camera axis must not be zero" if axis.near_zero?

      angle = Float(degrees) * Math::PI / 180
      cos, sin = Math.cos(angle), Math.sin(angle)
      turn = ->(vector) { vector * cos + axis.cross(vector) * sin + axis * (axis.dot(vector) * (1 - cos)) }
      dup.tap { |camera| camera.place(@target + turn.call(@origin - @target), *[@right, @up, @forward].map(&turn)) }
    end

    # Returns a camera that has gone up around the target by an angle in degrees, but not over it.
    def raised(degrees)
      height = Math.asin((-@forward.y).clamp(-1, 1)) * 180 / Math::PI
      around(height - (height + degrees).clamp([-89, height].min, [89, height].max), axis: @right)
    end

    def for_size(width, height)
      return self if @fixed_aspect

      dup.tap { |camera| camera.frame(width.fdiv(height)) }
    end

    def ray(u, v, rng)
      offset = @lens_radius.zero? ? Vec3.new : on_disk(rng) * @lens_radius
      Ray.new(@origin + @right * offset.x + @up * offset.y, @lower_left + @horizontal * u + @vertical * v - @origin - @right * offset.x - @up * offset.y)
    end

    private

    def vec(value)
      Vec3.from(value)
    end

    def on_disk(rng)
      radius = Math.sqrt(rng.rand)
      turn = 2 * Math::PI * rng.rand
      Vec3.new(radius * Math.cos(turn), radius * Math.sin(turn), 0)
    end

    protected

    def place(origin, right, up, forward)
      @origin, @right, @up, @forward = origin, right, up, forward
      frame(@aspect)
    end

    def frame(aspect)
      @aspect = aspect
      viewport_width = aspect * @viewport_height
      @horizontal = @right * (@focus_distance * viewport_width)
      @vertical = @up * (@focus_distance * @viewport_height)
      @lower_left = @origin - @horizontal / 2 - @vertical / 2 + @forward * @focus_distance
    end
  end

  # The colors straight below and straight above the camera, which blend in between.
  Gradient = Struct.new(:below, :above) do
    def self.of(sky) = sky.is_a?(self) ? sky : self::DAYLIGHT
  end
  Gradient::DAYLIGHT = Gradient.new(Vec3.new(1.0, 1.0, 1.0), Vec3.new(0.5, 0.7, 1.0)).freeze

  # Fills the whole scene, except for the inside of glass, and shines a little everywhere, as fog in daylight does.
  Fog = Struct.new(:color, :density) do
    # The share of the light that gets through the fog.
    def left(distance) = Math.exp(-density * distance)
    def sky = @sky ||= Gradient.new(color, color)
  end

  class Scene
    attr_writer :camera, :sky
    attr_reader :objects

    def initialize
      @objects = []
      @camera = Camera.new
      @sky = true
      @bvh = nil
    end

    # The default output would hold every triangle.
    def inspect = "#<#{self.class} objects=#{@objects.length}>"

    def self.build(&block)
      scene = new
      scene.instance_eval(&block)
      scene
    end

    # Returns a scene that shows a model, a path or a Riggle scene, on a white floor below a lamp. The model is as large
    # as a ball with a radius of 1, whatever its unit is, and fits into an image with this aspect.
    def self.studio(model, up: :y, aspect: 16 / 9.0)
      raise ArgumentError, "up must be :y or :z, got #{up.inspect}" unless %i[y z].include?(up)

      build do
        model = load_model(model, scan: true) unless model.respond_to?(:world_primitives)
        box = model.bounds
        raise ArgumentError, "the model has no triangles" unless box&.radius&.positive?

        low, high = [box.min, box.max].map { |corner| up == :z ? [corner.x, corner.z, -corner.y] : corner.to_a }
        scale = 1.0 / box.radius
        place = [-(low[0] + high[0]) / 2 * scale, -[low[1], high[1]].min * scale, -(low[2] + high[2]) / 2 * scale]
        parts = model(model, position: place, rotation: [up == :z ? -90 : 0, 0, 0], scale: scale)
        raise ArgumentError, "the model has no triangles" if parts.empty?

        plane point: [0, -0.001, 0], normal: [0, 1, 0], material: lambertian([0.8, 0.8, 0.8])
        quad a: [-3, 5, 1], b: [-1, 5, 3], c: [1, 5, 1], d: [-1, 5, -1], material: diffuse_light([6, 5.8, 5.5])
        background [0.55, 0.6, 0.66]
        middle = (high[1] - low[1]).abs / 2 * scale
        narrow = [1.0, aspect].min * Math.tan(15 * Math::PI / 180)
        camera from: [0, middle, 1.05 / Math.sin(Math.atan(narrow))], to: [0, middle, 0], fov: 30
        self.camera = self.camera.around(30).raised(20)
      end
    end

    def camera(**options)
      return @camera if options.empty?
      @camera = Camera.new(**options)
    end
    # Accepts true, false, a color, the two colors below and above, or a panorama as a path, an image, or an image texture.
    # A string without an extension is a color, unless a file has this name.
    def background(value = true, sky: value)
      @sky = case sky
             when ->(value) { value.is_a?(String) && File.extname(value).empty? && !File.file?(value) } then gradient(sky)
             when String, Tessel::Image, ->(source) { source.respond_to?(:to_path) || source.respond_to?(:to_image) } then image_texture(sky)
             when Vec3, Array, Symbol then gradient(sky)
             else sky
             end
    end

    # Hides things the more, the farther away they are, and the sky entirely. From the distance of
    # visibility, a twentieth of their light is left.
    def fog(color = nil, visibility: nil)
      return @fog unless color || visibility

      color = paint(color || "#d7dee4")
      raise ArgumentError, "fog needs one color" unless color.is_a?(Vec3)
      raise ArgumentError, "fog needs a positive distance, as in visibility: 20" unless visibility.is_a?(Numeric) && visibility.positive? && visibility.finite?

      @fog = Fog.new(color, Math.log(20) / visibility)
    end

    def sky = @fog ? @fog.sky : @sky

    def objects=(objects)
      @objects = objects
      @bvh = nil
    end

    # With wrap, an image texture covers the sphere like a globe, which the rotation turns as in #box.
    def sphere(center:, radius:, material:, wrap: false, rotation: [0, 0, 0], normal_map: nil)
      raise ArgumentError, "sphere normal_map needs wrap: true" if normal_map && !wrap
      axes = [[1, 0, 0], [0, 1, 0], [0, 0, 1]].map { |axis| rotation_by(vec(rotation)).call(vec(axis)) } if wrap
      add_object(Sphere.new(center: vec(center), radius: radius, material: material, axes: axes, normal_map: relief(normal_map)))
    end

    def plane(point:, normal:, material:)
      add_object(Plane.new(point: vec(point), normal: vec(normal), material: material))
    end

    def triangle(a:, b:, c:, material:)
      add_object(Triangle.new(a: vec(a), b: vec(b), c: vec(c), material: material))
    end

    def quad(a:, b:, c:, d:, material:)
      add_object(Quad.new(a: vec(a), b: vec(b), c: vec(c), d: vec(d), material: material))
    end

    # The rotation turns by degrees around the X, Y, and Z axis in this order. An image texture covers each side once.
    def box(center:, size:, material:, rotation: [0, 0, 0])
      center = vec(center)
      half = vec(size.is_a?(Numeric) ? [size] * 3 : size) / 2
      raise ArgumentError, "box size must be positive" unless half.to_a.all?(&:positive?)

      turn = rotation_by(vec(rotation))
      sides = [[1, 0, 0], [-1, 0, 0], [0, 0, 1], [0, 0, -1], [0, 1, 0], [0, -1, 0]].map { |side| vec(side) }
      positions = sides.flat_map do |side|
        up = side.y.zero? ? Vec3.new(0, 1, 0) : Vec3.new(0, 0, -side.y)
        right = up.cross(side)
        [side - right - up, side + right - up, side + right + up, side - right + up].map { |corner| turn.call(corner * half) + center }
      end
      mesh(positions: positions, indices: 6.times.flat_map { |side| [0, 1, 2, 0, 2, 3].map { |corner| side * 4 + corner } },
           uvs: [[0, 1], [1, 1], [1, 0], [0, 0]] * 6, material: material)
    end

    # The ends are the centers of the two flat sides. With another radius at one end, it is a cone.
    def cylinder(from:, to:, radius:, material:, to_radius: radius)
      from, to = vec(from), vec(to)
      raise ArgumentError, "cylinder radius must be positive, and only one end may have 0" unless [radius, to_radius].minmax.then { |low, high| low >= 0 && high.positive? }
      raise ArgumentError, "cylinder ends must differ" if (to - from).length.zero?

      axis = (to - from).normalize
      side = axis.cross(axis.x.abs < 0.8 ? Vec3.new(1, 0, 0) : Vec3.new(0, 1, 0)).normalize
      other = axis.cross(side)
      count = 64
      directions = Array.new(count + 1) { |step| (step * 2 * Math::PI / count).then { |angle| side * Math.cos(angle) + other * Math.sin(angle) } }
      bottom, top = [[from, radius], [to, to_radius]].map { |center, size| directions.map { |direction| center + direction * size } }
      slope = (radius - to_radius) / (to - from).length
      outward = slope.zero? ? directions : directions.map { |direction| (direction + axis * slope).normalize }
      row = count + 1
      indices = count.times.flat_map do |step|
        low, high = step, row + step
        [low, low + 1, high + 1, low, high + 1, high]
      end
      caps = (1...count - 1).flat_map { |step| [2 * row, 2 * row + step + 1, 2 * row + step, 3 * row, 3 * row + step, 3 * row + step + 1] }
      around = [1, 0].flat_map { |v| Array.new(row) { |step| [step.fdiv(count), v] } }
      # Seen from outside, the two ends turn opposite ways.
      ends = [1, -1].flat_map { |turn| directions.map { |direction| [0.5 + direction.dot(side) / 2, 0.5 + turn * direction.dot(other) / 2] } }
      mesh(positions: bottom + top + bottom + top, indices: indices + caps, uvs: around + ends,
           normals: outward * 2 + [-axis] * row + [axis] * row, material: material)
    end

    # The indices are one list, or a list of triangles with three each.
    def mesh(positions:, indices:, material:, normals: nil, uvs: nil, colors: nil, opacity: nil, normal_map: nil)
      if indices.first.is_a?(Array)
        raise ArgumentError, "mesh triangles need three indices each" unless indices.all? { |corners| corners.is_a?(Array) && corners.length == 3 }

        indices = indices.flatten(1)
      end
      raise ArgumentError, "mesh indices must describe whole triangles" unless (indices.length % 3).zero?
      wrong = indices.index { |index| !index.is_a?(Integer) || !index.between?(0, positions.length - 1) }
      raise ArgumentError, "mesh index out of range: #{indices[wrong].inspect}, with #{positions.length} positions" if wrong

      points = positions.map { |position| vec(position) }
      normals = vertex_values(normals, "normals", points.length, 3)
      uvs = vertex_values(uvs, "uvs", points.length, 2)
      colors = vertex_values(colors&.map { |color| color&.to_a&.first(3) }, "colors", points.length, 3)
      opacity = opacity.is_a?(ImageTexture) ? Opacity.new(1, image: opacity) : Opacity.new(opacity) unless opacity.nil? || opacity.is_a?(Opacity)
      raise ArgumentError, "mesh normal_map needs uvs" if normal_map && !uvs
      normal_map = relief(normal_map)
      triangles = indices.each_slice(3).filter_map do |corners|
        a, b, c = points.values_at(*corners)
        next if Triangle.collinear?(a, b, c)

        Triangle.new(a: a, b: b, c: c, material: material, opacity: opacity, normal_map: normal_map, normals: corner_values(normals, corners),
                     uvs: corner_values(uvs, corners), colors: corner_values(colors, corners))
      end
      triangles.each { |triangle| add_object(triangle) }
    end

    # Accepts a path or a loaded Riggle scene, which keeps its current pose. The model is scaled,
    # turned by degrees around the X, Y, and Z axis in this order, and moved.
    def model(source, material: nil, position: [0, 0, 0], rotation: [0, 0, 0], scale: 1)
      position, rotation, scale = vec(position), vec(rotation), Float(scale)
      raise ArgumentError, "model position and rotation must be finite" unless position.finite? && rotation.finite?
      raise ArgumentError, "model scale must be positive and finite" unless scale.finite? && scale.positive?

      source = load_model(source) if source.is_a?(String) || source.respond_to?(:to_path)
      raise UnsupportedError, "models require a Riggle version with Scene#world_primitives" unless source.respond_to?(:world_primitives)

      # Files other than glTF hold colors as screens show them. Riggle before 0.11.0 does not tell.
      light = optional(source, :linear_colors) == false ? ->(color) { color.map { |channel| channel**2 } } : :itself.to_proc
      looks = Hash.new { |cache, key| cache[key] = model_look(key, light) }.compare_by_identity
      turn = rotation_by(rotation)
      source.world_primitives.select { |primitive| primitive.mode == :triangles }.flat_map do |primitive|
        look = material ? { material: material } : { colors: optional(primitive, :colors)&.map { |color| color && light.call(color.to_a.first(3)) }, **looks[primitive.material] }
        look = look.except(:normal_map) unless primitive.uvs
        mesh(positions: primitive.positions.map { |point| turn.call(point) * scale + position }, indices: primitive.indices,
             normals: primitive.normals&.map { |normal| normal && turn.call(normal) }, uvs: primitive.uvs, **look)
      end
    end

    def hit(ray, minimum, maximum)
      rebuild_acceleration! if @bvh_objects != @objects
      closest = @bvh&.hit(ray, minimum, maximum)
      @unbounded_objects.each do |object|
        hit = object.hit(ray, minimum, maximum)
        closest = hit if hit && (closest.nil? || hit.t < closest.t)
      end
      closest
    end

    def blocked?(ray, minimum, maximum)
      return true if @bvh&.hit(ray, minimum, maximum, any: true)

      @unbounded_objects.any? { |object| object.hit(ray, minimum, maximum) }
    end

    # Keeps the tree while no box has changed, for example between the frames of a turntable.
    def rebuild_acceleration!
      bounded, @unbounded_objects = @objects.partition { |object| object.respond_to?(:bounding_box) }
      entries = BvhNode.entries(bounded)
      shapes = entries.hash
      @bvh = bounded.empty? ? nil : BvhNode.new(bounded, entries) unless @bvh && shapes == @bvh_shapes
      @bvh_shapes = shapes
      @bvh_objects = @objects.dup
    end

    def lambertian(color = [0.5, 0.5, 0.5]) = Material.new(color: reflection(color), kind: :lambertian)
    def metal(color = [0.8, 0.8, 0.8], fuzz: 0) = Material.new(color: reflection(color), fuzz: fuzz, kind: :metal)
    def glossy(color = [0.5, 0.5, 0.5], fuzz: 0) = Glossy.new(color: reflection(color), fuzz: fuzz)
    def dielectric(index = 1.5, tint: [1, 1, 1]) = Material.new(index: index, color: paint(tint), kind: :dielectric)
    def diffuse_light(color) = Material.new(emission: paint(color), kind: :light)
    def checker(first, second, scale: 1) = Texture.new(first: paint(first), second: paint(second), scale: scale)
    def image_texture(source, scale: 1, tint: [1, 1, 1])
      source = source.to_image if !source.is_a?(Tessel::Image) && source.respond_to?(:to_image)
      return ImageTexture.new(image: source, scale: scale, tint: paint(tint)) if source.is_a?(Tessel::Image)

      ImageTexture.from_file(source, scale: scale, tint: paint(tint))
    end
    def noise_texture(scale: 1, seed: 42) = NoiseTexture.new(scale: scale, seed: seed)

    private

    # Textures stay as they are. Strings name a color as it looks in the image, which holds the square root of the light.
    def paint(color)
      return color if color.respond_to?(:value)

      color = color.name if color.is_a?(Symbol)
      return vec(color) unless color.is_a?(String)
      raise ArgumentError, "#{color} is not a color; use image_texture(#{color.inspect}) for an image" unless File.extname(color).empty?

      vec(Tessel::Color.pack(color).bytes.first(3).map { |byte| (byte / 255.0)**2 })
    end

    # Only a lamp gives off more light than it gets, so whole numbers above 1 count to 255 as in other programs.
    def reflection(color)
      if color.is_a?(Array) && color.any? { |channel| channel.is_a?(Integer) && channel > 1 }
        raise ArgumentError, "a surface reflects from 0 to 1 of the light, got #{color.inspect}; write a color of 0 to 255 as \"##{color.first(3).map { |channel| format("%02x", channel.to_i.clamp(0, 255)) }.join}\""
      end

      paint(color)
    end

    def gradient(sky)
      color = ->(value) { value.is_a?(Vec3) || value.is_a?(String) || value.is_a?(Symbol) || (value.is_a?(Array) && value.length == 3 && value.all?(Numeric)) }
      colors = color.call(sky) ? [sky, sky] : sky
      return Gradient.new(*colors.map { |value| paint(value) }) if colors.length == 2 && colors.all?(&color)

      raise ArgumentError, "sky must be a color, as in [0.5, 0.7, 1.0], or two colors, below and above"
    end

    def vec(value)
      Vec3.from(value)
    end

    # A scan has no normals, but its surface is smooth.
    def load_model(path, scan: false)
      require "riggle"
      scan && File.extname(path).casecmp?(".ply") ? Riggle.load(path, normals: :smooth) : Riggle.load(path)
    rescue LoadError => error
      raise UnsupportedError, "Riggle is required to load models: #{error.message}"
    end

    def rotation_by(degrees)
      radians = degrees * (Math::PI / 180)
      sine_x, sine_y, sine_z = radians.to_a.map { |angle| Math.sin(angle) }
      cosine_x, cosine_y, cosine_z = radians.to_a.map { |angle| Math.cos(angle) }
      lambda do |point|
        x, y, z = point.to_a
        y, z = y * cosine_x - z * sine_x, y * sine_x + z * cosine_x
        z, x = z * cosine_y - x * sine_y, z * sine_y + x * cosine_y
        x, y = x * cosine_z - y * sine_z, x * sine_z + y * cosine_z
        Vec3.new(x, y, z)
      end
    end

    # Returns the material and the opacity of a Riggle material. Riggle 0.2.0 lacks some of its values.
    def model_look(source, light)
      return { material: lambertian } unless source

      image, metal_map, glow = %i[base_color_texture metallic_roughness_texture emissive_texture].map { |name| model_image(optional(source, name)) }
      factor = light.call(source.base_color_factor.first(3))
      color = image ? ImageTexture.new(image: image, tint: vec(factor)) : vec(factor)
      { material: model_material(source, color, metal_map, glow), opacity: model_opacity(source, image), normal_map: model_relief(source) }
    end

    def model_material(source, color, metal_map, glow)
      shines = source.emissive&.any?(&:positive?)
      return diffuse_light(source.emissive) if shines && !source.emissive_texture

      emission = shines && glow ? ImageTexture.new(image: glow, tint: vec(source.emissive)) : vec([0, 0, 0])
      if optional(source, :transmission).to_f >= 0.5
        ior = optional(source, :ior).to_f
        return Material.new(color: color, emission: emission, index: ior.positive? ? ior : 1.5, kind: :dielectric)
      end
      if metal_map
        return MetalMap.new(color: color, emission: emission, image: ImageTexture.new(image: metal_map), metallic: source.metallic, roughness: source.roughness)
      end
      return Material.new(color: color, emission: emission) if source.metallic.to_f < 0.5 || source.metallic_roughness_texture

      Material.new(color: color, emission: emission, fuzz: source.roughness**2, kind: :metal)
    end

    # OBJ materials have no alpha mode. Some of their exporters write 0 for solid materials.
    def model_opacity(source, image)
      mode, alpha = optional(source, :alpha_mode), (source.base_color_factor[3] || 1).clamp(0, 1)
      cutoff = optional(source, :alpha_cutoff) || 0.5 if mode == "MASK"
      return if mode == "OPAQUE" || (mode.nil? && alpha.zero?)
      return Opacity.new(alpha, image: ImageTexture.new(image: image), cutoff: cutoff) if image && mode

      alpha = alpha < cutoff ? 0 : 1 if cutoff
      Opacity.new(alpha) if alpha < 1
    end

    def model_relief(source)
      relief = model_image(optional(source, :normal_texture))
      relief && NormalMap.new(ImageTexture.new(image: relief), strength: source.normal_scale || 1)
    end

    def optional(source, name) = source.respond_to?(name) ? source.public_send(name) : nil

    def model_image(texture)
      image = texture&.image || texture&.path
      image.is_a?(String) ? Tessel.read(image) : image
    rescue SystemCallError, Tessel::UnsupportedError => error
      warn "Caustics: skipped a model texture: #{error.message}"
      nil
    end

    def relief(map) = map.nil? || map.is_a?(NormalMap) ? map : NormalMap.new(map)

    def vertex_values(values, name, count, size)
      return unless values
      raise ArgumentError, "mesh #{name} must match the positions" unless values.length == count

      values.map do |value|
        value&.to_a&.map { |component| Float(component) }.tap do |components|
          raise ArgumentError, "mesh #{name} must be finite and have #{size} components" unless components.nil? || (components.length == size && components.all?(&:finite?))
        end
      end
    end

    def corner_values(values, corners)
      corner = values&.values_at(*corners)
      corner if corner&.all?
    end

    def add_object(object)
      unless object.material.respond_to?(:emission)
        raise ArgumentError, "material must be a material such as lambertian([0.8, 0.2, 0.2]), got #{object.material.inspect}"
      end

      @objects << object
      @bvh = nil
      object
    end
  end

  class Texture
    attr_reader :first, :second, :scale

    def initialize(first:, second:, scale: 1) = (@first, @second, @scale = first, second, scale)
    def value(point) = ((Math.sin(point.x * @scale * Math::PI) * Math.sin(point.z * @scale * Math::PI)).negative? ? @second : @first)
  end

  class ImageTexture
    attr_reader :image, :scale, :tint

    def initialize(image:, scale: 1, tint: Vec3.new(1, 1, 1))
      @image, @scale, @tint = image, Float(scale), tint
      raise ArgumentError, "image texture scale must be positive" unless @scale.positive?
    end

    def self.from_file(path, scale: 1, tint: Vec3.new(1, 1, 1))
      return HdrTexture.new(image: HdrTexture.read(path), scale: scale, tint: tint) if HdrTexture.file?(path)

      image = Tessel.read(path)
      # Phones store many photos sideways.
      new(image: image.respond_to?(:upright) ? image.upright : image, scale: scale, tint: tint)
    end

    def value(point) = pixel(point.x * @scale, point.z * @scale)
    def value_at(u, v) = pixel(u * @scale * @image.width, v * @scale * @image.height)

    # Returns the color of a panorama in a direction. The center of the image lies along the
    # negative Z axis, and the first row is above.
    def toward(direction)
      turn = 0.5 + Math.atan2(direction.x, -direction.z) / (2 * Math::PI)
      height = Math.acos(direction.y.clamp(-1.0, 1.0)) / Math::PI
      pixel(turn * @image.width, [height * @image.height, @image.height - 1].min)
    end

    # Returns where a panorama is much brighter than on average, if anywhere.
    def glare
      return @glare if defined?(@glare)

      @glare = Glare.of(self)
    end

    # Returns the light of one pixel as a single number.
    def brightness(x, y) = pixel(x, y).then { |color| color.x + color.y + color.z }

    # Returns the red, green, blue, and alpha bytes as they are in the image.
    def bytes_at(u, v) = bytes(u * @scale * @image.width, v * @scale * @image.height)

    private

    def bytes(x, y)
      return [0, 0, 0, 0] if @image.width.zero? || @image.height.zero?

      @image[x.floor % @image.width, y.floor % @image.height]
    end

    def pixel(x, y)
      red, green, blue, = bytes(x, y)
      Vec3.new(decode(red) * @tint.x, decode(green) * @tint.y, decode(blue) * @tint.z)
    end

    # Undoes the square root that the renderer applies to its output.
    def decode(byte) = (byte / 255.0)**2
  end

  class Rng < Random
    def initialize(seed = 42) = super
  end

  # Spreads the first numbers of the paths through a pixel evenly over their range, which
  # leaves less noise than independent numbers.
  class Sampler < Rng
    SIZE = 1024
    PAIRS = 5
    private_constant :SIZE, :PAIRS

    # Every row holds one number of each path. Two rows are the first two dimensions of the
    # Sobol sequence. Each pair has its own order, so that pairs do not depend on each other.
    def self.rows
      @rows ||= begin
        halves = Array.new(SIZE.bit_length - 1) { |bit| SIZE >> (bit + 1) }
        mixed = halves.drop(1).each_with_object([halves.first]) { |_, steps| steps << (steps.last ^ (steps.last >> 1)) }
        first, second = [halves, mixed].map do |steps|
          Array.new(SIZE) { |path| steps.each_with_index.reduce(0) { |sum, (step, bit)| sum ^ (path[bit] * step) }.fdiv(SIZE) }
        end
        random = Random.new(1)
        Array.new(PAIRS) { shuffle([*0...SIZE], random).then { |order| [first.values_at(*order), second.values_at(*order)] } }.flatten(1)
      end
    end

    # Swaps halves, quarters, and so on at random. Paths that cover the range together, such as
    # the first 16, stay together.
    def self.shuffle(paths, random)
      return paths if paths.length == 1

      halves = paths.each_slice(paths.length / 2).map { |half| shuffle(half, random) }
      random.rand(2).zero? ? halves.flatten : halves.reverse.flatten
    end
    private_class_method :shuffle

    def initialize(seed = 42)
      super
      @rows = Sampler.rows
      @used = @rows.length
      @path = -1
    end

    def next_path
      @path = (@path + 1) % SIZE
      @used = @rows.length
      @starts = @rows.map { rand } if @path.zero?
      @used = 0
    end

    def rand(limit = nil)
      return super if limit
      return super() if @used == @rows.length

      number = (@starts[@used] + @rows[@used][@path]) % 1.0
      @used += 1
      number
    end
  end

  class Perlin
    attr_reader :vectors, :x, :y, :z

    def initialize(seed = 42)
      rng = Rng.new(seed)
      @vectors = Array.new(256) { Vec3.random_unit(rng) }
      @x = permutation(rng)
      @y = permutation(rng)
      @z = permutation(rng)
    end

    # The default output would hold hundreds of random vectors.
    def inspect = "#<#{self.class}>"

    def noise(point)
      cell = [point.x.floor, point.y.floor, point.z.floor]
      fraction = [point.x - cell[0], point.y - cell[1], point.z - cell[2]]
      smooth = fraction.map { |value| value * value * (3 - 2 * value) }
      value = 0.0
      2.times do |i|
        2.times do |j|
          2.times do |k|
            index = @x[(cell[0] + i) & 255] ^ @y[(cell[1] + j) & 255] ^ @z[(cell[2] + k) & 255]
            weight = Vec3.new(fraction[0] - i, fraction[1] - j, fraction[2] - k)
            blend = (i.zero? ? 1 - smooth[0] : smooth[0]) * (j.zero? ? 1 - smooth[1] : smooth[1]) * (k.zero? ? 1 - smooth[2] : smooth[2])
            value += blend * @vectors[index].dot(weight)
          end
        end
      end
      value
    end

    def turbulence(point, depth: 7)
      weight = 1.0
      result = 0.0
      depth.times do
        result += weight * noise(point)
        weight *= 0.5
        point *= 2
      end
      result.abs
    end

    private

    def permutation(rng)
      values = (0...256).to_a
      255.downto(1) do |index|
        swap = rng.rand(index + 1)
        values[index], values[swap] = values[swap], values[index]
      end
      values
    end
  end

  class NoiseTexture
    attr_reader :scale, :noise

    def initialize(scale: 1, seed: 42)
      @scale = Float(scale)
      raise ArgumentError, "noise texture scale must be finite and positive" unless @scale.finite? && @scale.positive?
      @noise = Perlin.new(seed)
    end

    def value(point)
      value = 0.5 * (1.0 + Math.sin(@scale * point.z + 10.0 * @noise.turbulence(point * @scale)))
      Vec3.new(value, value, value)
    end
  end

  # Knows where a panorama is much brighter than on average, such as at the sun or a window.
  class Glare
    PICKS = 65_536
    COLUMNS, ROWS = 1024, 512
    # A panorama of this width shows the sun. Reading more pixels only takes longer.
    WIDEST = 2048
    # The part of all light that bright places must add for aiming to be worth its time.
    LEAST = 0.02
    private_constant :COLUMNS, :ROWS, :WIDEST, :LEAST

    # Returns nil for a sky that rays from diffuse surfaces find well enough by chance.
    def self.of(sky)
      return unless sky.image.width.positive? && sky.image.height.positive?

      step = [sky.image.width / WIDEST, 1].max
      columns, rows = [sky.image.width, COLUMNS].min, (sky.image.height / step).clamp(1, ROWS)
      cells = brightness(sky, columns, rows, step)
      sizes = Array.new(rows) { |row| Math.sin((row + 0.5) * Math::PI / rows) }.flat_map { |size| [size] * columns }
      mean = cells.zip(sizes).sum { |light, size| light * size } / sizes.sum
      extra = cells.zip(sizes).map { |light, size| [light - mean, 0.0].max * size }
      return if extra.sum <= LEAST * mean * sizes.sum
      # Half a sky that is a little brighter than the ground is easy to find.
      return if cells.zip(extra).sum { |light, more| (light - mean) * more } <= mean * extra.sum

      new(extra, columns, rows)
    end

    def self.brightness(sky, columns, rows, step)
      width, height = sky.image.width, sky.image.height
      sums, counts = Array.new(columns * rows, 0.0), Array.new(columns * rows, 0)
      0.step(height - 1, step) do |y|
        first = y * rows / height * columns
        0.step(width - 1, step) do |x|
          cell = first + x * columns / width
          sums[cell] += sky.brightness(x, y)
          counts[cell] += 1
        end
      end
      sums.zip(counts).map { |sum, count| sum / count }
    end
    private_class_method :brightness

    # The cells of the panorama as often as #direction chooses them, and that number for each cell.
    attr_reader :picks, :counts, :columns, :rows

    def initialize(weights, columns, rows)
      @columns, @rows = columns, rows
      share = PICKS / weights.sum
      sum = 0.0
      ends = weights.map { |weight| ((sum += weight) * share).round }
      @counts = [0, *ends].each_cons(2).map { |first, last| last - first }
      @picks = @counts.each_with_index.flat_map { |count, cell| [cell] * count }
      @scale = columns * rows / (2 * Math::PI * Math::PI * PICKS)
    end

    # Turns three numbers between 0 and 1 into a direction.
    def direction(across, down, choice)
      row, column = @picks[(choice * @picks.length).to_i].divmod(@columns)
      turn = ((column + across) / @columns - 0.5) * 2 * Math::PI
      descent = (row + down) / @rows * Math::PI
      radius = Math.sin(descent)
      Vec3.new(radius * Math.sin(turn), Math.cos(descent), -radius * Math.cos(turn))
    end

    # The probability per solid angle that #direction returns a direction.
    def density(direction)
      height = direction.y.clamp(-1.0, 1.0)
      column = ((0.5 + Math.atan2(direction.x, -direction.z) / (2 * Math::PI)) * @columns).to_i % @columns
      row = [(Math.acos(height) / Math::PI * @rows).to_i, @rows - 1].min
      count = @counts[row * @columns + column]
      count.zero? ? 0.0 : count * @scale / [Math.sqrt(1 - height * height), 1e-6].max
    end
  end

  # Lets diffuse surfaces look at the lamps of a scene and the bright parts of its panorama
  # instead of finding them by chance.
  class Lamps
    def self.of(scene)
      shapes = scene.objects.flat_map { |object| object.is_a?(Quad) ? object.triangles : [object] }.select do |shape|
        shape.respond_to?(:lamp_area) && lamp?(shape.material.emission) && !surrounds?(shape, scene.camera.origin)
      end
      glare = scene.sky.glare if scene.sky.is_a?(ImageTexture)
      new(shapes, glare) if shapes.any? || glare
    end

    def self.surrounds?(shape, point) = shape.is_a?(Sphere) && (point - shape.center).length <= shape.radius
    private_class_method :surrounds?

    # Rays find what shines in several colors by chance.
    def self.lamp?(emission) = !emission.respond_to?(:value) && !emission.near_zero?
    private_class_method :lamp?

    attr_reader :shapes, :limits, :power, :glare, :odds

    def initialize(shapes, glare = nil)
      @glare = glare
      # How often #light chooses a lamp and not the panorama.
      @odds = if glare then shapes.any? ? 0.5 : 0.0 else 1.0 end
      @power = 0.0
      @limits = shapes.map { |shape| @power += shape.lamp_area * shape.material.emission.length }
      @shapes = shapes
      @known = shapes.to_h { |shape| [shape, true] }
    end

    # Returns the light from one point of one lamp. A scattered ray can find the same light,
    # so each of them counts in proportion to its probability.
    def light(hit, scene, rng)
      first, second, choice = rng.rand, rng.rand, rng.rand
      return sky_light(hit, scene, first, second, (choice - @odds) / (1 - @odds)) if choice >= @odds

      target = @power * (choice / @odds)
      shape = @shapes[@limits.bsearch_index { |limit| limit > target } || -1]
      point, normal = shape.lamp_point(hit.point, first, second)
      path = point - hit.point
      distance = path.length
      gap = scene.camera.gap
      return if distance <= 2 * gap

      direction = path / distance
      scattered = Lamps.diffuse_density(hit.normal, direction)
      return if scattered.zero? || scene.blocked?(Ray.new(hit.point, direction), gap, distance - gap)

      light = shape.material.emission * (scattered / (scattered + density(shape, normal.dot(direction), distance)))
      scene.fog ? light * scene.fog.left(distance) : light
    end

    # Returns the part of a lamp that a ray counts, because #light has the rest.
    def share(ray, hit, scattered)
      return 1.0 unless @known[hit.object]

      length = ray.direction.length
      normal = hit.object.is_a?(Triangle) ? hit.object.normal : hit.normal
      scattered / (scattered + density(hit.object, normal.dot(ray.direction) / length, hit.t * length))
    end

    # Returns the part of the panorama that a ray counts.
    def sky_share(direction, scattered)
      density = @glare ? (1 - @odds) * @glare.density(direction) : 0.0
      density.zero? ? 1.0 : scattered / (scattered + density)
    end

    # The probability per solid angle that a diffuse surface scatters a ray in a direction.
    def self.diffuse_density(normal, direction) = [normal.dot(direction), 0.0].max / Math::PI

    private

    def sky_light(hit, scene, first, second, choice)
      direction = @glare.direction(first, second, choice)
      scattered = Lamps.diffuse_density(hit.normal, direction)
      return if scattered.zero? || scene.blocked?(Ray.new(hit.point, direction), scene.camera.gap, Float::INFINITY)

      scene.sky.toward(direction) * sky_share(direction, scattered)
    end

    # The probability per solid angle that #light chooses a point of a lamp.
    def density(shape, cosine, distance)
      @odds * distance * distance * shape.material.emission.length / (@power * cosine.abs)
    end
  end

  module Renderer
    module_function

    def render(scene, width:, height:, spp:, max_depth:, seed: 42, clamp: nil, denoise: false, progress: nil)
      scene.rebuild_acceleration!
      image(render_rows(scene, width: width, height: height, y_range: 0...height, spp: spp, max_depth: max_depth, seed: seed, clamp: clamp, denoise: denoise, progress: progress), width, height, denoise)
    end

    # Makes an image from all rows of #render_rows.
    def image(data, width, height, denoise, workers: 1)
      data = Denoiser.new(data, width, height, workers: workers).pixels.map { |color| encode(color) }.join if denoise
      Tessel::Image.from_rgba(width, height, data)
    end

    def encode(color)
      [Math.sqrt(color.x.clamp(0, 1)), Math.sqrt(color.y.clamp(0, 1)), Math.sqrt(color.z.clamp(0, 1))].map { |channel| (channel * 255.999).to_i }.push(255).pack("C4")
    end

    # Returns the bytes of each pixel of a scene whose tree is ready, or with denoise: what a Denoiser needs to know about it.
    def render_rows(scene, width:, height:, y_range:, spp:, max_depth:, seed:, clamp: nil, denoise: false, progress: nil)
      raise ArgumentError, "dimensions, spp and max_depth must be positive" unless [width, height, spp, max_depth].all? { |value| value.is_a?(Integer) && value.positive? }
      data = "".b
      camera = scene.camera.for_size(width, height)
      lamps = Lamps.of(scene)
      y_range.each do |y|
        row = "".b
        (0...width).each do |x|
          rng = Sampler.new(seed ^ ((y * width + x) * 0x9e37_79b9))
          color = Vec3.new
          record = Denoiser::Record.new if denoise
          spp.times do
            rng.next_path
            ray = camera.ray((x + rng.rand) / width.to_f, (height - 1 - y + rng.rand) / height.to_f, rng)
            sample = trace(ray, scene, lamps, rng, max_depth, clamp, record)
            sample *= camera.exposure unless camera.exposure == 1
            color += sample
            record&.add(sample)
          end
          color = color / spp
          row << (record ? record.pack(color) : encode(color))
        end
        block_given? ? yield(row) : data << row
        progress.call(y + 1, height) if progress
      end
      data
    end

    # clamp limits what a path finds after a diffuse surface, except for the light that this
    # surface gets straight from a lamp. The record notes the first surface that is neither a
    # mirror nor glass.
    def trace(ray, scene, lamps, rng, depth, clamp, record = nil)
      attenuation = Vec3.new(1, 1, 1)
      diffuse_surfaces = 0
      gathered = Vec3.new
      scattered_density = nil
      gap = scene.camera.gap
      fog = scene.fog
      depth.times do |bounce|
        hit = scene.hit(ray, gap, Float::INFINITY)
        unless hit
          light = attenuation * background(ray, scene)
          record&.see(light)
          if lamps&.glare
            light *= lamps.sky_share(ray.direction.normalize, scattered_density) if scattered_density
            light = limit(light, clamp) if clamp && diffuse_surfaces > (scattered_density ? 1 : 0)
          end
          return gathered + light
        end
        record&.travel(ray, hit)
        material = hit.material
        if fog && (hit.front_face || material.kind != :dielectric)
          left = fog.left(hit.t * ray.direction.length)
          light = attenuation * fog.color * (1 - left)
          record&.glow(light)
          gathered += light
          attenuation *= left
        end
        emission = material.emission
        if emission.respond_to?(:value)
          light = attenuation * material.emission_at(hit)
          record&.glow(light)
          light = limit(light, clamp) if clamp && diffuse_surfaces > (scattered_density ? 1 : 0)
          gathered += light
        elsif emission.dot(emission).positive?
          light = attenuation * emission * (scattered_density ? lamps.share(ray, hit, scattered_density) : 1.0)
          light = limit(light, clamp) if clamp && diffuse_surfaces > (scattered_density ? 1 : 0)
          record&.see(attenuation * emission, hit.normal)
          return gathered + light
        end
        if material.is_a?(Mixed)
          # The coat reflects only some rays, so its surface counts as the color below.
          record&.see(attenuation * material.color_at(hit), hit.normal) if material.is_a?(Glossy)
          material = material.pick(hit, rng, ray)
        end
        scattered = material.scatter(ray, hit, rng)
        return gathered unless scattered
        ray, color = scattered
        attenuation *= color
        record&.see(attenuation, hit.normal) unless material.kind == :dielectric || (material.kind == :metal && material.fuzz <= 0.05)
        next unless lamps

        # A subclass or another object may scatter in its own way.
        diffuse = material.instance_of?(Material) && material.kind == :lambertian
        light = diffuse && bounce + 1 < depth ? lamps.light(hit, scene, rng) : nil
        if light
          light = attenuation * light
          light = limit(light, clamp) if clamp && diffuse_surfaces.positive?
          gathered += light
        end
        diffuse_surfaces += 1 if diffuse
        scattered_density = diffuse ? Lamps.diffuse_density(hit.normal, ray.direction.normalize) : nil
      end
      gathered
    end

    def limit(light, brightest)
      light * [1.0, brightest / [light.x, light.y, light.z].max].min
    end

    def background(ray, scene)
      return Vec3.new(0.0, 0.0, 0.0) unless scene.sky
      return scene.sky.toward(ray.direction.normalize) if scene.sky.is_a?(ImageTexture)

      t = 0.5 * (ray.direction.normalize.y + 1)
      sky = Gradient.of(scene.sky)
      sky.below * (1 - t) + sky.above * t
    end
    private_class_method :encode, :trace, :limit, :background
  end

  # Averages the light of images. Their bytes are square roots of it, whose average would be too dark.
  class Accumulator
    LIGHT = Array.new(256) { |byte| { 0 => 0.0, 255 => 1.0 }.fetch(byte) { (byte + 0.5) / 255.999 }**2 }.freeze
    private_constant :LIGHT

    attr_reader :samples
    def initialize(width, height)
      @width, @height = Integer(width), Integer(height)
      raise ArgumentError, "accumulator dimensions must be positive" unless @width.positive? && @height.positive?

      @sums = Array.new(@width * @height * 3, 0.0)
      @samples = 0
    end

    def add(image)
      raise ArgumentError, "accumulator image dimensions do not match" unless image.width == @width && image.height == @height

      bytes = image.bytes
      sums = @sums
      @samples += 1
      share = 255.999**2 / @samples
      pixels = Array.new(@width * @height) do |pixel|
        sum = pixel * 3
        byte = pixel * 4
        red = sums[sum] += LIGHT[bytes.getbyte(byte)]
        green = sums[sum + 1] += LIGHT[bytes.getbyte(byte + 1)]
        blue = sums[sum + 2] += LIGHT[bytes.getbyte(byte + 2)]
        (Math.sqrt(red * share).to_i << 24) | (Math.sqrt(green * share).to_i << 16) | (Math.sqrt(blue * share).to_i << 8) | 255
      end
      Tessel::Image.from_rgba(@width, @height, pixels.pack("N*"))
    end
  end

  module Engines
    module Parallel
      module_function

      def render(scene, width:, height:, spp:, max_depth:, seed:, workers:, clamp: nil, denoise: false, progress: nil)
        return Renderer.render(scene, width: width, height: height, spp: spp, max_depth: max_depth, seed: seed, clamp: clamp, denoise: denoise, progress: progress) unless Process.respond_to?(:fork) && RUBY_PLATFORM !~ /mswin|mingw/ && workers > 1

        # The workers share what is ready before they start.
        scene.rebuild_acceleration!
        scene.sky.glare if scene.sky.is_a?(ImageTexture)
        count = [workers, height].min
        jobs = Array.new(count) { |first| (first...height).step(count) }
        children = []
        jobs.each do |range|
          reader, writer = IO.pipe(binmode: true)
          pid = Process.fork do
            reader.close
            writer.sync = true
            begin
              Renderer.render_rows(scene, width: width, height: height, y_range: range, spp: spp, max_depth: max_depth, seed: seed, clamp: clamp, denoise: denoise) { |row| writer.write(row) }
              writer.close
              exit! 0
            rescue StandardError
              writer.close
              exit! 1
            end
          end
          writer.close
          children << [reader, pid, range]
        end
        row_size = width * (denoise ? Denoiser::Record::SIZE : 4)
        parts = children.map { "".b }
        pending = children.map(&:first)
        completed = 0
        until pending.empty?
          IO.select(pending).first.each do |reader|
            parts[children.index { |child| child.first == reader }] << reader.readpartial(65_536)
          rescue EOFError
            pending -= [reader]
          end
          rows = parts.sum { |bytes| bytes.bytesize / row_size }
          progress.call(rows, height) if progress && rows > completed
          completed = rows
        end
        children.zip(parts) do |(_reader, pid, range), bytes|
          _, status = Process.waitpid2(pid)
          raise Error, "render worker failed" unless status.success? && bytes.bytesize == range.size * row_size
        end
        data = Array.new(height) { |y| parts[y % count].byteslice(y / count * row_size, row_size) }.join
        Renderer.image(data, width, height, denoise, workers: count)
      ensure
        children&.each do |reader, pid, _range|
          reader.close unless reader.closed?
          Process.waitpid(pid)
        rescue Errno::ECHILD
          nil
        end
      end
    end

    module ShaderCodegen
      # Shaders add the seed to the sample number as a 32-bit float.
      SEEDS = 65_536
      # Multiples of these numbers, without their whole parts, spread evenly. A search found the ones that leave
      # the smallest error in all pairs for 4 to 1024 samples, above all in the pairs that belong together.
      STEPS = [0.1882208, 0.2786233, 0.6498008, 0.8673179, 0.5854123, 0.1073744, 0.4847858, 0.0774700].freeze
      private_constant :STEPS
      # Up to this number, testing every triangle is faster than searching for the closest one.
      FEW_TRIANGLES = 32
      TEXTURES = [Texture, ImageTexture, NoiseTexture].freeze
      PICKS_WIDTH = 256
      private_constant :FEW_TRIANGLES, :TEXTURES, :PICKS_WIDTH

      module_function

      # Returns one fragment that includes its constants.
      def generate(scene, **options)
        constants, fragment, = sources(scene, **options)
        header, body = fragment.split("\n", 2)
        [header, *constants, body].join("\n")
      end

      # Returns the lines of the constants, the fragment that reads them, and the images that it
      # reads from the uniforms image_0, image_1, and so on. A target copies constants inside of
      # a fragment for every pixel. With `moving`, the fragment reads the camera from the uniforms of
      # camera_uniforms, so that a picture from another side needs no new shader.
      def sources(scene, max_objects: 500, camera: scene.camera, clamp: nil, moving: false)
        view = camera_uniforms(camera).to_h { |name, value| [name, moving ? "uniforms.#{name}" : vector(value)] }
        objects = scene.objects.flat_map { |object| object.is_a?(Quad) ? object.triangles : [object] }
        objects.each { |object| check(object) }
        triangles, shapes = objects.partition { |object| object.is_a?(Triangle) }
        paints = objects.map(&:material).select { |material| textured?(material) }.uniq
        if triangles.length <= FEW_TRIANGLES && triangles.none? { |triangle| triangle.normals || triangle.colors || triangle.opacity || relief(triangle) || (triangle.uvs && textured?(triangle.material)) }
          triangles, shapes = [], objects
        end
        if shapes.length + triangles.count { |triangle| light?(triangle.material) } > max_objects
          raise ArgumentError, "shader engine supports at most #{max_objects} spheres, planes, and triangles that emit light"
        end
        lights, surfaces = objects.partition { |object| light?(object.material) }
        lamps = Lamps.of(scene) if surfaces.any? { |object| object.material.kind == :lambertian }
        metal, glass = %i[metal dielectric].map { |kind| surfaces.any? { |object| object.material.kind == kind } }
        metal ||= paints.any?(Mixed)
        sky = scene.sky if scene.sky.is_a?(ImageTexture)
        images = [*sky, *paints.flat_map { |material| [material.color, material.emission, (material.image if material.is_a?(MetalMap))] },
                  *triangles.map { |triangle| triangle.opacity&.image }, *[*triangles, *shapes].map { |object| relief(object)&.image }].grep(ImageTexture).map(&:image).uniq(&:object_id)
        images += glare_images(lamps.glare) if lamps&.glare
        properties = lambda do |object|
          material = object.material
          {
            "hit_color" => vector(light?(material) ? material.emission : base_color(material)),
            **(paints.any? ? { "hit_paint" => paints.index(material) || -1 } : {}),
            **(lights.any? ? { "hit_light" => light?(material) } : {}),
            **(lamps ? { "hit_spread" => spread(lamps, object) } : {}),
            **(metal ? { "hit_fuzz" => float(material.kind == :metal ? material.fuzz : -1) } : {}),
            **(glass ? { "hit_index" => float(material.kind == :dielectric ? material.index : 0) } : {})
          }
        end
        wrapped = images.any? && (triangles.any?(&:uvs) || shapes.any? { |object| object.is_a?(Sphere) && object.axes })
        constants, search = triangles.any? ? mesh(triangles, camera, properties, images, wrapped, !lamps.nil?) : [[], []]
        noises = paints.flat_map { |material| [material.color, material.emission] }.grep(NoiseTexture).map(&:noise).uniq
        constants += noises.each_with_index.flat_map { |noise, index| noise_tables(noise, index) }
        smooth = triangles.any?(&:normals) || [*triangles, *shapes].any? { |object| relief(object) }

        lines = [
          "|frag_coord, resolution, uniforms|",
          "origin = #{view[:view_origin]}",
          "sample = 0",
          "radiance = vec3(0.0, 0.0, 0.0)",
          "while sample < uniforms.spp",
          "  depth = 0",
          "  sample_block = floor((sample + 0.0) / 1024.0)",
          "  sample_step = sample - sample_block * 1024.0",
          *random("  ", "jitter_x", 0),
          *random("  ", "jitter_y", 1),
          "  sample_u = (frag_coord.x + jitter_x) / resolution.x",
          "  sample_v = (frag_coord.y + jitter_y) / resolution.y",
          *lens(camera, view),
          "  ray_direction = #{view[:view_corner]} + #{view[:view_across]} * sample_u + #{view[:view_upward]} * sample_v - ray_origin",
          "  throughput = vec3(1.0, 1.0, 1.0)",
          "  nearest = #{float(camera.gap)}",
          *(["  scatter_density = -1.0", "  aiming = false", "  lamp_limit = 0.0", "  lamp_light = vec3(0.0, 0.0, 0.0)", "  scattered = vec3(0.0, 0.0, 0.0)"] if lamps),
          *("  diffuse_surfaces = 0" if lamps && clamp),
          "  while depth < uniforms.max_depth",
          "    closest = 1000000000.0",
          "    hit = false",
          "    hit_point = vec3(0.0, 0.0, 0.0)",
          "    hit_normal = vec3(0.0, 1.0, 0.0)",
          *("    hit_face = hit_normal" if smooth),
          "    hit_color = vec3(0.0, 0.0, 0.0)"
        ]
        lines.concat(["    if aiming", "      closest = lamp_limit", "    end"]) if lamps
        lines << "    hit_light = false" if lights.any?
        lines << "    hit_spread = 0.0" if lamps
        lines << "    hit_fuzz = -1.0" if metal
        lines << "    hit_index = 0.0" if glass
        lines << "    hit_paint = -1" if paints.any?
        lines << "    hit_uv = vec3(0.0, 0.0, 0.0)" if wrapped
        lines.concat(["    ray_square = dot(ray_direction, ray_direction)", "    ray_share = 1.0 / ray_square"]) if shapes.any?(Sphere)
        shapes.each_with_index do |object, index|
          surface = properties.call(object).map { |name, value| "#{name} = #{value}" }
          surface << "hit_face = hit_normal" if smooth
          surface += object.is_a?(Sphere) && object.axes ? globe(object.axes) : ["hit_uv = vec3(0.0, 0.0, 0.0)"] if wrapped
          surface += globe_relief(object, images) if relief(object)
          lines.concat(object.is_a?(Sphere) ? sphere(object, index, surface) : flat(object, index, surface))
        end
        lines.concat(search.map { |line| "    #{line}" })
        lines.concat(fog(scene.fog, lamps, glass, smooth)) if scene.fog
        lines.concat(lamp_reached) if lamps
        if lights.any?
          lines.concat([
            "    #{"els" if lamps}if hit_light",
            *(lamp_share if lamps),
            *(lamps && clamp ? ["found = throughput * hit_color", *clamped_light(clamp)].map { |line| "      #{line}" } : "      radiance += throughput * hit_color"),
            "      depth = uniforms.max_depth"
          ])
        end
        lines.concat([
          lights.any? || lamps ? "    elsif hit" : "    if hit",
          *paints.each_with_index.flat_map { |material, index| paint(material, index, images, noises, wrapped, lamps && clamp) }.map { |line| "      #{line}" },
          *("      refraction_ratio = 1.0 / max(hit_index, 0.000001)" if glass),
          *("      hit_shade = hit_normal" if smooth),
          *("      hit_normal = hit_face" if smooth),
          "      if dot(ray_direction, hit_normal) > 0.0",
          "        hit_normal = hit_normal * -1.0",
          *("        hit_shade = hit_shade * -1.0" if smooth),
          *("        refraction_ratio = hit_index" if glass),
          "      end",
          *("      hit_normal = hit_shade" if smooth),
          *random("      ", "scatter_z", 2),
          *random("      ", "scatter_turn", 3),
          "      scatter_z = scatter_z * 2.0 - 1.0",
          "      scatter_angle = scatter_turn * #{float(2 * Math::PI)}",
          "      scatter_radius = sqrt(max(1.0 - scatter_z * scatter_z, 0.0))",
          "      scatter = vec3(cos(scatter_angle) * scatter_radius, sin(scatter_angle) * scatter_radius, scatter_z)",
          # A 32-bit float has about seven digits, so points with large coordinates miss their surface by more.
          "      nearest = max(#{float(camera.gap)}, (length(ray_origin) + length(hit_point)) * 0.000001)",
          "      ray_origin = hit_point",
          *("      scatter_density = -1.0" if lamps),
          *scatter_direction(metal, glass, lamps ? lamp_light(lamps, clamp, sky, images, scene.fog) : []),
          "      throughput = throughput * hit_color",
          "    else",
          "      unit_direction = normalize(ray_direction)",
          *background(scene.sky, images, lamps, clamp).map { |line| "      #{line}" },
          "      depth = uniforms.max_depth",
          "    end",
          "    depth += 1",
          "  end",
          "  sample += 1",
          "end",
          "average = radiance#{" * #{float(camera.exposure)}" unless camera.exposure == 1} / (uniforms.spp + 0.0)",
          "vec3(sqrt(average.x), sqrt(average.y), sqrt(average.z))"
        ])
        [constants, lines.join("\n"), images]
      end

      # Mirrors the fog of Renderer.trace. A ray that meets the back of glass comes from its inside.
      def fog(fog, lamps, glass, smooth)
        [
          "if hit#{" && !aiming" if lamps}",
          "  fog_left = exp(closest * length(ray_direction) * #{float(-fog.density)})",
          *(["  if hit_index > 0.0 && dot(ray_direction, #{smooth ? "hit_face" : "hit_normal"}) > 0.0", "    fog_left = 1.0", "  end"] if glass),
          "  radiance += throughput * #{vector(fog.color)} * (1.0 - fog_left)",
          "  throughput = throughput * fog_left",
          "end"
        ].map { |line| "    #{line}" }
      end
      private_class_method :fog

      # Mirrors Renderer.background and Lamps#sky_share.
      def background(sky, images, lamps, clamp)
        return ["background_t = 0.0", "radiance += throughput * vec3(0.0, 0.0, 0.0)"] unless sky
        unless sky.is_a?(ImageTexture)
          sky = Gradient.of(sky)
          return ["background_t = 0.5 * (unit_direction.y + 1.0)", "radiance += throughput * (#{vector(sky.below)} * (1.0 - background_t) + #{vector(sky.above)} * background_t)"]
        end

        light = "throughput * #{vector(sky.tint)} * #{decoded(sky)}"
        return [*panorama(sky, "unit_direction", images), "radiance += #{light}"] unless lamps&.glare

        [
          *panorama(sky, "unit_direction", images),
          "found = #{light}",
          "if scatter_density >= 0.0",
          *glare_density(lamps, "unit_direction", images).map { |line| "  #{line}" },
          "  if glare_density > 0.0",
          "    found = found * (scatter_density / (scatter_density + glare_density))",
          "  end",
          "end",
          *(clamp ? clamped_light(clamp) : ["radiance += found"])
        ]
      end
      private_class_method :background

      # Mirrors ImageTexture#toward, except for the color.
      def panorama(sky, direction, images)
        width, height = sky.image.width, sky.image.height
        [
          "turn = 0.5 + atan2(#{direction}.x, #{direction}.z * -1.0) * #{float(0.5 / Math::PI)}",
          "descent = acos(clamp(#{direction}.y, -1.0, 1.0)) * #{float(height / Math::PI)}",
          "place = vec2(turn * #{float(width)}, min(descent, #{float(height - 1)}))",
          texel(sky, images)
        ]
      end
      private_class_method :panorama

      # Returns the cells that Glare chooses and their number as images, which hold more than constants.
      def glare_images(glare)
        picks = glare.picks.map { |cell| cell.divmod(glare.columns) }.flat_map { |row, column| [column & 255, column >> 8, row & 255, row >> 8] }
        counts = glare.counts.flat_map { |count| [count & 255, (count >> 8) & 255, count >> 16, 255] }
        [Tessel::Image.from_rgba(PICKS_WIDTH, glare.picks.length / PICKS_WIDTH, picks.pack("C*")), Tessel::Image.from_rgba(glare.columns, glare.rows, counts.pack("C*"))]
      end
      private_class_method :glare_images

      # Mirrors Glare#density for the turn and descent of #panorama.
      def glare_density(lamps, direction, images)
        glare = lamps.glare
        scale = (1 - lamps.odds) * glare.columns * glare.rows / (2 * Math::PI**2 * Glare::PICKS)
        [
          "place = vec2(fract(turn) * #{float(glare.columns)}, min(acos(clamp(#{direction}.y, -1.0, 1.0)) * #{float(glare.rows / Math::PI)}, #{float(glare.rows - 1)}))",
          read_image(images.length - 1, glare.columns, glare.rows),
          "glare_density = floor(texel.x * 255.0 + texel.y * 65280.0 + texel.z * 16711680.0 + 0.5) * #{float(scale)} / max(sqrt(max(1.0 - #{direction}.y * #{direction}.y, 0.0)), 0.000001)"
        ]
      end
      private_class_method :glare_density

      def check(object)
        raise UnsupportedError, "shader engines cannot draw #{object.class}" unless [Sphere, Plane, Triangle].any? { |type| object.is_a?(type) }

        material = object.material
        known = %i[lambertian metal dielectric light].include?(material.kind) && [material.color, material.emission].all? { |value| [Vec3, *TEXTURES].any? { |type| value.is_a?(type) } }
        raise UnsupportedError, "shader engines only draw the materials and textures of Caustics" unless known
      end
      private_class_method :check

      def textured?(material) = material.is_a?(Mixed) || [material.color, material.emission].any? { |value| !value.is_a?(Vec3) }
      private_class_method :textured?

      # Returns what #paint multiplies by the texture.
      def base_color(material)
        color = material.color
        return color if color.is_a?(Vec3)

        color.is_a?(ImageTexture) ? color.tint : Vec3.new(1, 1, 1)
      end
      private_class_method :base_color

      # Returns the lines that read the textures of one material where a ray hits it.
      def paint(material, index, images, noises, wrapped, clamp)
        body = []
        unless material.emission.is_a?(Vec3)
          glow = material.emission.is_a?(ImageTexture) ? vector(material.emission.tint) : "vec3(1.0, 1.0, 1.0)"
          body.concat(["found = throughput * #{glow}", *texture(material.emission, "found", images, noises, wrapped)])
          body.concat(clamp ? clamped_light(clamp) : ["radiance += found"])
          body << "depth = uniforms.max_depth" if material.kind == :light
        end
        body.concat(texture(material.color, "hit_color", images, noises, wrapped)) unless material.color.is_a?(Vec3)
        body.concat(metal_map(material, images, wrapped)) if material.is_a?(MetalMap)
        body.concat(coat(material)) if material.is_a?(Glossy)
        ["if hit_paint == #{index}", *body.map { |line| "  #{line}" }, "end"]
      end
      private_class_method :paint

      # Returns the lines that multiply a variable by the value of a texture at the hit.
      def texture(texture, target, images, noises, wrapped)
        case texture
        when ImageTexture
          projected = "place = vec2(hit_point.x, hit_point.z) * #{float(texture.scale)}"
          [
            *(wrapped ? ["if hit_uv.z > 0.5", "  #{image_place("hit_uv", texture)}", "else", "  #{projected}", "end"] : [projected]),
            texel(texture, images),
            "#{target} = #{target} * #{decoded(texture)}"
          ]
        when Texture
          turn = float(texture.scale * Math::PI)
          [
            "if sin(hit_point.x * #{turn}) * sin(hit_point.z * #{turn}) < 0.0",
            "  #{target} = #{target} * #{vector(texture.second)}",
            "else",
            "  #{target} = #{target} * #{vector(texture.first)}",
            "end"
          ]
        when NoiseTexture then [*turbulence(texture, noises.index(texture.noise)), "#{target} = #{target} * (0.5 + 0.5 * sin(hit_point.z * #{float(texture.scale)} + 10.0 * abs(noise)))"]
        end
      end
      private_class_method :texture

      # The place of a texel, counted in pixels.
      def image_place(uv, texture)
        "place = vec2(#{uv}.x * #{float(texture.scale * texture.image.width)}, #{uv}.y * #{float(texture.scale * texture.image.height)})"
      end
      private_class_method :image_place

      # Reads the center of a texel, where the linear filter of the targets returns it unchanged.
      def texel(texture, images)
        read_image(images.index { |image| image.equal?(texture.image) }, texture.image.width, texture.image.height)
      end
      private_class_method :texel

      def read_image(number, width, height)
        "texel = texture(uniforms.image_#{number}, fract((floor(place) + vec2(0.5, 0.5)) / vec2(#{float(width)}, #{float(height)})))"
      end
      private_class_method :read_image

      # Mirrors ImageTexture#decode and HdrTexture#pixel.
      def decoded(texture)
        return "vec3(texel.x * texel.x, texel.y * texel.y, texel.z * texel.z)" unless texture.is_a?(HdrTexture)

        "vec3(texel.x, texel.y, texel.z) * (#{float(255 / 256.0)} * pow(2.0, floor(texel.w * 255.0 + 0.5) - 128.0))"
      end
      private_class_method :decoded

      # Mirrors MetalMap#pick.
      def metal_map(material, images, wrapped)
        [
          wrapped ? image_place("hit_uv", material.image) : "place = vec2(0.0, 0.0)",
          texel(material.image, images),
          *random("", "metal_choice", 10),
          "if texel.z * #{float(material.metallic)} > metal_choice",
          "  hit_fuzz = min(texel.y * #{float(material.roughness)} * (texel.y * #{float(material.roughness)}), 1.0)",
          "end"
        ]
      end
      private_class_method :metal_map

      # Mirrors Glossy#pick.
      def coat(material)
        [
          "coat_cosine = min(abs(dot(normalize(ray_direction), hit_normal)), 1.0)",
          *random("", "coat_choice", 10),
          "if #{float(Glossy::REFLECTANCE)} + #{float(1 - Glossy::REFLECTANCE)} * pow(1.0 - coat_cosine, 5.0) > coat_choice",
          "  hit_color = vec3(1.0, 1.0, 1.0)",
          "  hit_fuzz = #{float(material.fuzz)}",
          "end"
        ]
      end
      private_class_method :coat

      def noise_tables(noise, index)
        [
          constant("NOISE_VECTOR_#{index}", noise.vectors.map { |value| exact(value) }),
          *%i[x y z].map { |axis| constant("NOISE_#{axis.upcase}_#{index}", noise.public_send(axis)) }
        ]
      end
      private_class_method :noise_tables

      # Mirrors Perlin#turbulence, except for the absolute value.
      def turbulence(texture, index)
        [
          "place_3d = hit_point * #{float(texture.scale)}",
          "noise = 0.0",
          "noise_weight = 1.0",
          "octave = 0",
          "while octave < 7",
          "  cell = floor(place_3d)",
          "  inner_cell = place_3d - cell",
          "  smooth_x = inner_cell.x * inner_cell.x * (3.0 - 2.0 * inner_cell.x)",
          "  smooth_y = inner_cell.y * inner_cell.y * (3.0 - 2.0 * inner_cell.y)",
          "  smooth_z = inner_cell.z * inner_cell.z * (3.0 - 2.0 * inner_cell.z)",
          "  corner = 0",
          "  while corner < 8",
          "    corner_x = (corner & 1) + 0.0",
          "    corner_y = ((corner >> 1) & 1) + 0.0",
          "    corner_z = (corner >> 2) + 0.0",
          "    slot = NOISE_X_#{index}[(cell.x + corner_x).to_i & 255] ^ NOISE_Y_#{index}[(cell.y + corner_y).to_i & 255] ^ NOISE_Z_#{index}[(cell.z + corner_z).to_i & 255]",
          "    share = mix(1.0 - smooth_x, smooth_x, corner_x) * mix(1.0 - smooth_y, smooth_y, corner_y) * mix(1.0 - smooth_z, smooth_z, corner_z)",
          "    noise += noise_weight * share * dot(NOISE_VECTOR_#{index}[slot], inner_cell - vec3(corner_x, corner_y, corner_z))",
          "    corner += 1",
          "  end",
          "  noise_weight = noise_weight * 0.5",
          "  place_3d = place_3d * 2.0",
          "  octave += 1",
          "end"
        ]
      end
      private_class_method :turbulence

      def sphere(object, index, surface)
        [
          "center_#{index} = #{vector(object.center)}",
          "offset_#{index} = ray_origin - center_#{index}",
          "half_b_#{index} = dot(offset_#{index}, ray_direction)",
          "discriminant_#{index} = half_b_#{index} * half_b_#{index} - ray_square * (dot(offset_#{index}, offset_#{index}) - #{float(object.radius * object.radius)})",
          "if discriminant_#{index} >= 0.0",
          "  root_#{index} = (-half_b_#{index} - sqrt(discriminant_#{index})) * ray_share",
          "  if root_#{index} <= nearest || root_#{index} >= closest",
          "    root_#{index} = (-half_b_#{index} + sqrt(discriminant_#{index})) * ray_share",
          "  end",
          "  if root_#{index} > nearest && root_#{index} < closest",
          "    closest = root_#{index}",
          "    hit = true",
          "    hit_normal = normalize(offset_#{index} + ray_direction * root_#{index})",
          "    hit_point = center_#{index} + hit_normal * #{float(object.radius)}",
          *surface.map { |line| "    #{line}" },
          "  end",
          "end"
        ]
      end
      private_class_method :sphere

      # Mirrors Sphere#uv.
      def globe(axes)
        [
          "outward = vec3(#{axes.map { |axis| "dot(hit_normal, #{vector(axis)})" }.join(", ")})",
          "hit_uv = vec3(0.5 + atan2(outward.x, outward.z) * #{float(0.5 / Math::PI)}, min(acos(clamp(outward.y, -1.0, 1.0)) * #{float(1 / Math::PI)}, #{float(Sphere::BOTTOM)}), 1.0)"
        ]
      end
      private_class_method :globe

      # Mirrors Sphere#across_image.
      def globe_relief(object, images)
        [
          "image_right = cross(#{vector(object.axes[1])}, hit_face)",
          "image_right = image_right / max(length(image_right), 0.000001)",
          *relief_texel(object.normal_map, images),
          *tilt("image_right", "cross(hit_face, image_right)", float(object.normal_map.strength))
        ]
      end
      private_class_method :globe_relief

      # A triangle is a plane with a limit. The dot products of a point with two fixed
      # vectors give its weights of b and c.
      def flat(object, index, surface)
        point, normal, limit = object.is_a?(Plane) ? [object.point, object.normal] : [object.a, object.normal, triangle_limits(object)]
        inside = limit ? [
          "  across_#{index} = dot(point_#{index}, #{vector(limit[0])})",
          "  along_#{index} = dot(point_#{index}, #{vector(limit[1])})"
        ] : []
        [
          "normal_#{index} = #{vector(normal)}",
          "slope_#{index} = dot(ray_direction, normal_#{index})",
          "if abs(slope_#{index}) > 0.000001",
          "  offset_#{index} = ray_origin - #{vector(point)}",
          "  root_#{index} = dot(offset_#{index}, normal_#{index}) * -1.0 / slope_#{index}",
          *("  point_#{index} = offset_#{index} + ray_direction * root_#{index}" if limit),
          *inside,
          "  if root_#{index} > nearest && root_#{index} < closest#{" && across_#{index} >= 0.0 && along_#{index} >= 0.0 && across_#{index} + along_#{index} <= 1.0" if limit}",
          "    closest = root_#{index}",
          "    hit = true",
          "    hit_point = ray_origin + ray_direction * root_#{index}",
          "    hit_normal = normal_#{index}",
          *surface.map { |line| "    #{line}" },
          "  end",
          "end"
        ]
      end
      private_class_method :flat

      # Returns constants that hold the triangles in the order of a BvhNode, and the lines that
      # find the closest one. NODE_NEXT of a box is the node after its subtree, and that of the
      # triangle n is -1 - n. The other two values of a node are the corners of the box, or a
      # corner and the normal of the triangle.
      def mesh(triangles, camera, properties, images, wrapped, aims)
        tree = BvhNode.new(triangles)
        triangles = tree.objects.compact
        # A power of two stays the same for most steps of the camera.
        margin = 2.0**Math.log2([*tree.bounds.first(6), *camera.origin.to_a].map(&:abs).max).ceil * 1e-6
        numbers = triangles.each_with_index.to_h
        nodes = tree.objects.each_with_index.map do |triangle, node|
          next [-1 - numbers[triangle], triangle.a, triangle.normal] if triangle

          bounds = tree.bounds[node * 6, 6]
          [tree.skips[node], bounds.first(3).map { |value| value - margin }, bounds.last(3).map { |value| value + margin }]
        end
        looks = triangles.map { |triangle| [triangle.material, triangle.opacity, relief(triangle)] }
        kinds = looks.uniq.each_with_index.to_h
        values = kinds.keys.map { |kind| properties.call(triangles[looks.index(kind)]) }
        smooth, painted, faint = %i[normals colors opacity].map { |name| triangles.any?(&name) }
        masks = wrapped ? kinds.keys.filter_map { |_, opacity| opacity&.image }.uniq : []
        cut = triangles.any? { |triangle| triangle.opacity&.cutoff }
        reliefs = kinds.keys.filter_map(&:last).uniq
        limits = triangles.map { |triangle| triangle_limits(triangle) }
        constants = [
          constant("NODE_NEXT", nodes.map(&:first)),
          constant("NODE_FIRST", nodes.map { |node| exact(node[1]) }),
          constant("NODE_SECOND", nodes.map { |node| exact(node[2]) }),
          constant("ACROSS", limits.map { |limit| exact(limit[0]) }),
          constant("ALONG", limits.map { |limit| exact(limit[1]) }),
          constant("LOOK", looks.map { |look| kinds[look] }),
          *values.first.keys.map { |name| constant("LOOK_#{name.upcase}", values.map { |value| value[name] }) },
          *(constant("LOOK_OPACITY", kinds.keys.map { |_, opacity| float(opacity ? opacity.alpha : 2) }) if faint),
          *(constant("LOOK_MASK", kinds.keys.map { |_, opacity| masks.index(opacity&.image) || -1 }) if masks.any?),
          *(constant("LOOK_CUTOFF", kinds.keys.map { |_, opacity| float(opacity&.cutoff || -1) }) if cut),
          *(constant("CORNER_UV", triangles.flat_map { |triangle| triangle.uvs ? triangle.uvs.map { |uv| exact([*uv, 1]) } : ["vec3(0.0, 0.0, 0.0)"] * 3 }) if wrapped),
          *(constant("CORNER_NORMAL", corners(triangles, :normals, [0, 0, 0])) if smooth),
          *(constant("CORNER_COLOR", corners(triangles, :colors, [1, 1, 1])) if painted),
          *(relief_constants(triangles, kinds, reliefs) if reliefs.any?)
        ]
        mask = [*(mask_lines(masks, images) if masks.any?), *(["if LOOK_CUTOFF[LOOK[leaf]] >= 0.0", "  solid = LOOK_CUTOFF[LOOK[leaf]] - 0.000001", "end"] if cut)]
        [constants, mesh_search(nodes.length, values.first.keys, smooth: smooth, painted: painted, faint: faint, wrapped: wrapped, mask: mask, aims: aims, relief: reliefs.any? ? relief_lines(reliefs, images) : [])]
      end
      private_class_method :mesh

      # Returns the lines that read the alpha of the image of a triangle.
      def mask_lines(masks, images)
        [
          "mask = LOOK_MASK[LOOK[leaf]]",
          "mask_uv = CORNER_UV[leaf * 3] * (1.0 - across - along) + CORNER_UV[leaf * 3 + 1] * across + CORNER_UV[leaf * 3 + 2] * along",
          "if mask_uv.z > 0.5",
          *masks.each_with_index.flat_map do |texture, index|
            ["  if mask == #{index}", "    #{image_place("mask_uv", texture)}", "    #{texel(texture, images)}", "    opaque = opaque * texel.w", "  end"]
          end,
          "end"
        ]
      end
      private_class_method :mask_lines

      def relief_constants(triangles, kinds, reliefs)
        axes = triangles.map { |triangle| relief(triangle) ? triangle.across_image : [[0, 0, 0]] * 2 }
        [
          constant("IMAGE_RIGHT", axes.map { |right, _| exact(right) }),
          constant("IMAGE_UP", axes.map { |_, up| exact(up) }),
          constant("LOOK_RELIEF", kinds.keys.map { |_, _, relief| reliefs.index(relief) || -1 })
        ]
      end
      private_class_method :relief_constants

      # Returns the normal map of an object. A lamp in one color looks the same everywhere.
      def relief(object) = (object.normal_map if !object.is_a?(Plane) && !light?(object.material))
      private_class_method :relief

      def relief_texel(relief, images) = [image_place("hit_uv", relief.image), texel(relief.image, images)]
      private_class_method :relief_texel

      def relief_lines(reliefs, images)
        choices = reliefs.each_with_index.flat_map do |relief, index|
          [
            "  if relief == #{index}",
            *relief_texel(relief, images).map { |line| "    #{line}" },
            "    relief_strength = #{float(relief.strength)}",
            "  end"
          ]
        end
        [
          "relief = LOOK_RELIEF[look]",
          "if relief >= 0",
          "  relief_strength = 0.0",
          "  texel = vec4(0.5, 0.5, 1.0, 1.0)",
          *choices,
          *tilt("IMAGE_RIGHT[leaf]", "IMAGE_UP[leaf]", "relief_strength").map { |line| "  #{line}" },
          "end"
        ]
      end
      private_class_method :relief_lines

      # Mirrors NormalMap#tilt.
      def tilt(right, up, strength)
        [
          "hit_normal = normalize(hit_normal * max(texel.z * 2.0 - 1.0, 0.001) + (#{right} * (texel.x * 2.0 - 1.0) + #{up} * (texel.y * 2.0 - 1.0)) * #{strength})",
          "toward = normalize(ray_direction)",
          "if dot(toward, hit_face) < 0.0",
          "  toward = toward * -1.0",
          "end",
          "hidden = #{float(NormalMap::FLATTEST)} - dot(hit_normal, toward)",
          "if hidden > 0.0",
          "  hit_normal = normalize(hit_normal + toward * hidden)",
          "end"
        ]
      end
      private_class_method :tilt

      def mesh_search(count, names, smooth:, painted:, faint:, wrapped:, mask:, aims:, relief:)
        axes = %w[x y z]
        inside = "across >= 0.0 && along >= 0.0 && across + along <= 1.0"
        blend = lambda do |name|
          "#{name}[leaf * 3] * (1.0 - hit_across - hit_along) + #{name}[leaf * 3 + 1] * hit_across + #{name}[leaf * 3 + 2] * hit_along"
        end
        [
          *axes.flat_map do |axis|
            ["step_#{axis} = ray_direction.#{axis}", "if abs(step_#{axis}) < 0.000000000001", "  step_#{axis} = 0.000000000001", "end", "step_#{axis} = 1.0 / step_#{axis}"]
          end,
          *(random("", "pass", 9) if faint),
          "hit_node = -1",
          "hit_across = 0.0",
          "hit_along = 0.0",
          "node = 0",
          "while node < #{count}",
          "  follow = NODE_NEXT[node]",
          "  from_first = NODE_FIRST[node] - ray_origin",
          "  second = NODE_SECOND[node]",
          "  if follow < 0",
          "    leaf = -1 - follow",
          "    slope = dot(ray_direction, second)",
          "    if abs(slope) > 0.000001",
          "      root = dot(from_first, second) / slope",
          "      if root > nearest && root < closest",
          "        inner = ray_direction * root - from_first",
          "        across = dot(inner, ACROSS[leaf])",
          "        along = dot(inner, ALONG[leaf])",
          *("        solid = fract(pass + across * 781.3 + along * 1297.1 + root * 437.5)" if faint),
          *(["        opaque = LOOK_OPACITY[LOOK[leaf]]", "        if #{inside}", *mask.map { |line| "          #{line}" }, "        end"] if mask.any?),
          "        if #{inside}#{" && #{mask.any? ? "opaque" : "LOOK_OPACITY[LOOK[leaf]]"} > solid" if faint}",
          "          closest = root",
          "          hit_node = node",
          "          hit_across = across",
          "          hit_along = along",
          *(["          if aiming", "            node = #{count}", "          end"] if aims),
          "        end",
          "      end",
          "    end",
          "    node += 1",
          "  else",
          "    from_second = second - ray_origin",
          *axes.flat_map { |axis| ["    #{axis}_first = from_first.#{axis} * step_#{axis}", "    #{axis}_second = from_second.#{axis} * step_#{axis}"] },
          "    enter = max(max(min(x_first, x_second), min(y_first, y_second)), max(min(z_first, z_second), 0.0))",
          "    leave = min(min(max(x_first, x_second), max(y_first, y_second)), min(max(z_first, z_second), closest))",
          "    if enter <= leave",
          "      node += 1",
          "    else",
          "      node = follow",
          "    end",
          "  end",
          "end",
          "if hit_node >= 0",
          "  leaf = -1 - NODE_NEXT[hit_node]",
          "  look = LOOK[leaf]",
          "  hit = true",
          "  hit_point = ray_origin + ray_direction * closest",
          "  hit_normal = NODE_SECOND[hit_node]",
          *names.map { |name| "  #{name} = LOOK_#{name.upcase}[look]" },
          *("  hit_color = hit_color * (#{blend.call("CORNER_COLOR")})" if painted),
          *("  hit_uv = #{blend.call("CORNER_UV")}" if wrapped),
          *("  hit_face = hit_normal" if smooth || relief.any?),
          *(["  shade = #{blend.call("CORNER_NORMAL")}", "  if dot(shade, shade) > 0.000000000001", "    hit_normal = normalize(shade)", "    if dot(shade, hit_face) < 0.0", "      hit_normal = hit_normal * -1.0", "    end", "  end"] if smooth),
          *relief.map { |line| "  #{line}" },
          "end"
        ]
      end
      private_class_method :mesh_search

      def triangle_limits(triangle)
        first, second = triangle.b - triangle.a, triangle.c - triangle.a
        normal = first.cross(second)
        scale = 1.0 / normal.dot(normal)
        [second.cross(normal) * scale, normal.cross(first) * scale]
      end
      private_class_method :triangle_limits

      # A triangle that emits light looks the same everywhere.
      def corners(triangles, name, default)
        triangles.flat_map { |triangle| (!light?(triangle.material) && triangle.public_send(name) || [default] * 3).map { |value| exact(value) } }
      end
      private_class_method :corners

      def constant(name, values) = "#{name} = [#{values.join(", ")}]"
      private_class_method :constant

      # Mirrors Lamps#light. The density that a lamp point is chosen with is
      # distance * distance / (cosine * spread). The next turn of the loop follows the ray
      # to the lamp, so that the shader tests the objects in one place only.
      def lamp_light(lamps, clamp, sky, images, fog)
        chosen = lamps.shapes.each_with_index.flat_map do |shape, index|
          body = [
            *lamp_point(shape),
            "lamp_color = #{vector(shape.material.emission)}",
            "lamp_spread = #{spread(lamps, shape)}"
          ]
          index.zero? ? body : ["if lamp_choice >= #{float(lamps.limits[index - 1] / lamps.power * lamps.odds)}", *body.map { |line| "  #{line}" }, "end"]
        end
        dim = clamp ? ["    if diffuse_surfaces > 1", "      #{limit("lamp_light", clamp)}", "    end"] : []
        aim = ["    aiming = true", "    scattered = ray_direction", "    ray_direction = lamp_direction"]
        lamp = [
          *chosen.map { |line| "  #{line}" },
          "  lamp_path = lamp_point - hit_point",
          "  lamp_distance = length(lamp_path)",
          "  lamp_direction = lamp_path / max(lamp_distance, 0.000001)",
          "  lamp_density = max(dot(hit_normal, lamp_direction), 0.0) * #{float(1 / Math::PI)}",
          "  if lamp_density > 0.0 && lamp_distance > nearest * 2.0",
          "    lamp_weight = lamp_density * abs(dot(lamp_normal, lamp_direction)) * lamp_spread",
          "    lamp_light = throughput * hit_color * lamp_color * (lamp_weight / (lamp_weight + lamp_distance * lamp_distance))",
          *("    lamp_light = lamp_light * exp(lamp_distance * #{float(-fog.density)})" if fog),
          *dim,
          "    lamp_limit = lamp_distance - nearest",
          *aim,
          "  end"
        ]
        if lamps.glare
          glare = [
            *glare_direction(lamps, images).map { |line| "  #{line}" },
            "  lamp_density = max(dot(hit_normal, lamp_direction), 0.0) * #{float(1 / Math::PI)}",
            "  if lamp_density > 0.0",
            *panorama(sky, "lamp_direction", images).map { |line| "    #{line}" },
            "    lamp_light = throughput * hit_color * #{vector(sky.tint)} * #{decoded(sky)}",
            *glare_density(lamps, "lamp_direction", images).map { |line| "    #{line}" },
            "    lamp_light = lamp_light * (lamp_density / (lamp_density + glare_density))",
            *dim,
            "    lamp_limit = 1000000000.0",
            *aim,
            "  end"
          ]
          lamp = lamps.shapes.any? ? ["  if lamp_choice >= #{float(lamps.odds)}", *glare.map { |line| "  #{line}" }, "  else", *lamp.map { |line| "  #{line}" }, "  end"] : glare
        end
        [
          *("diffuse_surfaces += 1" if clamp),
          "scatter_density = max(dot(hit_normal, ray_direction), 0.0) * #{float(1 / Math::PI)}",
          "if depth + 1 < uniforms.max_depth",
          *random("  ", "lamp_first", 6),
          *random("  ", "lamp_second", 7),
          *random("  ", "lamp_choice", 8),
          *lamp,
          "end"
        ]
      end
      private_class_method :lamp_light

      # Mirrors Glare#direction.
      def glare_direction(lamps, images)
        glare = lamps.glare
        rows = glare.picks.length / PICKS_WIDTH
        [
          "pick = (lamp_choice - #{float(lamps.odds)}) * #{float(rows / (1 - lamps.odds))}",
          "place = vec2(fract(pick) * #{float(PICKS_WIDTH)}, min(pick, #{float(rows - 1)}))",
          read_image(images.length - 2, PICKS_WIDTH, rows),
          "lamp_turn = (floor(texel.x * 255.0 + texel.y * 65280.0 + 0.5) + lamp_first) * #{float(2 * Math::PI / glare.columns)} - #{float(Math::PI)}",
          "lamp_descent = (floor(texel.z * 255.0 + texel.w * 65280.0 + 0.5) + lamp_second) * #{float(Math::PI / glare.rows)}",
          "lamp_direction = vec3(sin(lamp_descent) * sin(lamp_turn), cos(lamp_descent), sin(lamp_descent) * cos(lamp_turn) * -1.0)"
        ]
      end
      private_class_method :glare_direction

      # Mirrors the lamp_point method of the shape.
      def lamp_point(shape)
        if shape.is_a?(Sphere)
          return [
            "lamp_z = 1.0 - 2.0 * lamp_first",
            "lamp_angle = lamp_second * #{float(2 * Math::PI)}",
            "lamp_radius = sqrt(max(1.0 - lamp_z * lamp_z, 0.0))",
            "lamp_normal = vec3(cos(lamp_angle) * lamp_radius, sin(lamp_angle) * lamp_radius, lamp_z)",
            "if dot(lamp_normal, hit_point - #{vector(shape.center)}) < 0.0",
            "  lamp_normal = lamp_normal * -1.0",
            "end",
            "lamp_point = #{vector(shape.center)} + lamp_normal * #{float(shape.radius)}"
          ]
        end

        [
          "lamp_across = sqrt(lamp_first)",
          "lamp_normal = #{vector(shape.normal)}",
          "lamp_point = #{vector(shape.a)} + (#{vector(shape.b - shape.a)} + #{vector(shape.c - shape.b)} * lamp_second) * lamp_across"
        ]
      end
      private_class_method :lamp_point

      def lamp_reached
        [
          "    if aiming",
          "      if !hit",
          "        radiance += lamp_light",
          "      end",
          "      aiming = false",
          "      ray_direction = scattered",
          "      depth -= 1"
        ]
      end
      private_class_method :lamp_reached

      # Mirrors Lamps#share.
      def lamp_share
        [
          "      if scatter_density >= 0.0 && hit_spread > 0.0",
          "        hit_weight = scatter_density * abs(dot(hit_normal, ray_direction)) * hit_spread",
          "        throughput = throughput * (hit_weight / (hit_weight + closest * closest))",
          "      end"
        ]
      end
      private_class_method :lamp_share

      # Mirrors the clamp of Renderer.trace.
      def clamped_light(clamp)
        [
          "if diffuse_surfaces > 1 || (diffuse_surfaces == 1 && scatter_density < 0.0)",
          "  #{limit("found", clamp)}",
          "end",
          "radiance += found"
        ]
      end
      private_class_method :clamped_light

      def limit(light, brightest)
        "#{light} = #{light} * min(1.0, #{float(brightest)} / max(max(#{light}.x, max(#{light}.y, #{light}.z)), 0.000001))"
      end
      private_class_method :limit

      # The area over which all lamps together would shine as bright as this one.
      def spread(lamps, object)
        lamps.shapes.include?(object) ? format("%.9e", lamps.power / object.material.emission.length / lamps.odds) : "0.0"
      end
      private_class_method :spread

      # Hashes the pixel, sample, bounce, and purpose of a random number without
      # trigonometry, whose correlated values draw lines across the image. Up to the first
      # bounce, the numbers of the samples of a pixel are spread evenly over their range
      # instead, which leaves less noise. They start anew after some samples, because 32-bit
      # floats lose digits.
      def random(indent, name, purpose)
        step = STEPS[purpose]
        return hash(indent, name, purpose, "sample") unless step

        spread = [*hash(indent, name, purpose, "sample_block"), "#{indent}#{name} = fract(#{name} + sample_step * #{float(step)})"]
        return spread unless purpose.between?(2, 3) || purpose >= 6

        ["#{indent}if depth == 0", *spread.map { |line| "  #{line}" }, "#{indent}else", *hash(indent, name, purpose, "sample").map { |line| "  #{line}" }, "#{indent}end"]
      end
      private_class_method :random

      def hash(indent, name, purpose, sample)
        [
          "#{name}_a = fract((frag_coord.x + #{float(purpose * 101)}) * 0.1031)",
          "#{name}_b = fract((frag_coord.y + depth * 113.0) * 0.1031)",
          "#{name}_c = fract((#{sample} + uniforms.seed + 0.0) * 0.1031)",
          "#{name}_d = #{name}_a * (#{name}_c + 31.32) + #{name}_b * (#{name}_b + 31.32) + #{name}_c * (#{name}_a + 31.32)",
          "#{name} = fract((#{name}_a + #{name}_b + #{name}_d * 2.0) * (#{name}_c + #{name}_d))"
        ].map { |line| indent + line }
      end
      private_class_method :hash

      # Tells what ends a path from what only glows where a texture says so.
      def light?(material) = material.emission.is_a?(Vec3) && (material.kind == :light || material.emission.dot(material.emission).positive?)
      private_class_method :light?

      # Mirrors Material#scatter.
      def scatter_direction(metal, glass, lamp_light)
        diffuse = [
          "ray_direction = hit_normal + scatter",
          "if dot(ray_direction, ray_direction) < 0.0000000001",
          "  ray_direction = hit_normal",
          "end",
          "ray_direction = normalize(ray_direction)",
          *lamp_light
        ]
        return diffuse.map { |line| "      #{line}" } unless metal || glass

        branches = []
        if metal
          branches << ["hit_fuzz >= 0.0", [
            "ray_direction = reflect(normalize(ray_direction), hit_normal) + scatter * hit_fuzz",
            "if dot(ray_direction, hit_normal) <= 0.0",
            "  depth = uniforms.max_depth",
            "end"
          ]]
        end
        if glass
          branches << ["hit_index > 0.0", [
            "incoming = normalize(ray_direction)",
            "cosine = min(dot(incoming, hit_normal) * -1.0, 1.0)",
            "sine = sqrt(max(1.0 - cosine * cosine, 0.0))",
            "reflectance = (1.0 - refraction_ratio) / (1.0 + refraction_ratio)",
            "reflectance = reflectance * reflectance",
            "reflectance = reflectance + (1.0 - reflectance) * pow(max(1.0 - cosine, 0.0), 5.0)",
            "if refraction_ratio * sine > 1.0 || reflectance > scatter_turn",
            "  ray_direction = reflect(incoming, hit_normal)",
            "else",
            "  perpendicular = (incoming + hit_normal * cosine) * refraction_ratio",
            "  ray_direction = perpendicular - hit_normal * sqrt(abs(1.0 - dot(perpendicular, perpendicular)))",
            "end"
          ]]
        end
        lines = branches.each_with_index.flat_map do |(condition, body), index|
          ["#{index.zero? ? "if" : "elsif"} #{condition}", *body.map { |line| "  #{line}" }]
        end
        [*lines, "else", *diffuse.map { |line| "  #{line}" }, "end"].map { |line| "      #{line}" }
      end
      private_class_method :scatter_direction

      def camera_uniforms(camera)
        view = { view_origin: camera.origin, view_corner: camera.lower_left, view_across: camera.horizontal, view_upward: camera.vertical }
        camera.lens_radius.zero? ? view : view.merge(lens_right: camera.right, lens_up: camera.up)
      end

      def lens(camera, view)
        return ["  ray_origin = origin"] if camera.lens_radius.zero?

        [
          *random("  ", "lens_turn", 4),
          *random("  ", "lens_area", 5),
          "  lens_angle = lens_turn * #{float(2 * Math::PI)}",
          "  lens_offset = sqrt(lens_area) * #{float(camera.lens_radius)}",
          "  ray_origin = origin + #{view[:lens_right]} * (cos(lens_angle) * lens_offset) + #{view[:lens_up]} * (sin(lens_angle) * lens_offset)"
        ]
      end
      private_class_method :lens

      def vector(value) = "vec3(#{value.to_a.map { |component| float(component) }.join(', ')})"
      private_class_method :vector

      def image_uniforms(images) = images.each_with_index.to_h { |image, index| [:"image_#{index}", image] }

      # Keeps the digits of very small and very large numbers.
      def exact(value) = format("vec3(%.8e, %.8e, %.8e)", *value.to_a)
      private_class_method :exact

      def float(value)
        value = Float(value)
        # Nine decimals leave one digit of the squared radius of a sphere that is a tenth of a millimeter wide.
        format(value.abs.between?(Float::MIN, 0.001) ? "%.8e" : "%.9f", value)
      end
      private_class_method :float
    end

    module RlslC
      module_function

      def render(scene, width:, height:, spp:, max_depth:, seed:, clamp: nil)
        begin
          require "rlsl"
        rescue LoadError => error
          raise UnsupportedError, "RLSL is required for the :rlsl_c engine: #{error.message}"
        end

        camera = scene.camera.for_size(width, height)
        view = ShaderCodegen.camera_uniforms(camera)
        constants, fragment, images = ShaderCodegen.sources(scene, camera: camera, clamp: clamp, moving: true)
        if (images.any? || fragment.include?("NOISE_")) && Gem::Version.new(RLSL::VERSION) < Gem::Version.new("1.1.0")
          raise UnsupportedError, "the :rlsl_c engine requires RLSL 1.1.0 or newer for image and noise textures"
        end

        images = ShaderCodegen.image_uniforms(images)
        pixels = "\0".b * (width * height * 4)
        shader(constants, fragment, view.keys, images.keys).render(pixels, width, height, spp: spp, max_depth: max_depth, seed: seed % ShaderCodegen::SEEDS, **view.transform_values(&:to_a), **images)
        Tessel::Image.from_rgba(width, height, pixels)
      end

      # Keeps the last shader, because a preview renders the same scene again for every sample.
      def shader(*source)
        last_source, last_shader = @last
        return last_shader if last_source == source

        constants, fragment, view, images = source
        builder = RLSL::ShaderBuilder.new(:caustics_scene)
        builder.uniforms { int :spp; int :max_depth; int :seed; view.each { |name| vec3 name }; images.each { |name| sampler2D name } }
        builder.helpers_source(constants.join("\n")) if constants.any?
        # RLSL drops the fraction of a color level, which made images a little darker than those of the Ruby engine.
        # It also writes blue first, while images start with red.
        builder.fragment_source("#{fragment}.zyx * #{(255.999 / 255).round(9)}")
        builder.compile_and_load.tap { |shader| @last = [source, shader] }
      rescue RLSL::CompilationError => error
        raise UnsupportedError, "the :rlsl_c engine cannot compile the scene, but the :ruby engine needs no compiler: #{error.message}"
      end
      private_class_method :shader
    end

    module Metal
      # The slots that Metaco has for textures.
      MAX_IMAGES = 16

      module_function

      def render(scene, width:, height:, spp:, max_depth:, seed:, clamp: nil)
        begin
          require "metaco"
          require "rlsl"
          raise UnsupportedError, "the :metal engine requires Metaco 0.3.0 or newer" unless Metaco.respond_to?(:read_pixels)

          camera = scene.camera.for_size(width, height)
          view = ShaderCodegen.camera_uniforms(camera)
          constants, fragment, images = ShaderCodegen.sources(scene, camera: camera, clamp: clamp, moving: true)
          if [constants, images].any?(&:any?) && Gem::Version.new(RLSL::VERSION) < Gem::Version.new("1.1.0")
            raise UnsupportedError, "the :metal engine requires RLSL 1.1.0 or newer for meshes and textures"
          end
          raise UnsupportedError, "the :metal engine supports at most #{MAX_IMAGES} images, but the scene has #{images.length}" if images.length > MAX_IMAGES

          # Older versions of Metaco cannot hide the window.
          if Metaco.method(:init).arity.zero?
            Metaco.init
            handle = Metaco.window_create(width, height, "Caustics")
          else
            Metaco.init(activate: false)
            handle = Metaco.window_create(width, height, "Caustics", visible: false)
          end
          raise UnsupportedError, "Metal is not available" unless Metaco.metal_compute_available?(handle)

          images = ShaderCodegen.image_uniforms(images)
          textures = images.transform_values { |image| Metaco.texture_create(handle, image.width, image.height, image.bytes) }
          shader(constants, fragment, view.keys, images.keys).render_metal(handle, width, height, { spp: spp, max_depth: max_depth, seed: seed % ShaderCodegen::SEEDS, **view.transform_values(&:to_a) }, textures: textures)
          Tessel::Image.from_rgba(width, height, Metaco.read_pixels(handle, source: :compute))
        rescue LoadError => error
          raise UnsupportedError, "Metaco and RLSL are required for the :metal engine: #{error.message}"
        ensure
          Metaco.window_destroy(handle) if handle
        end
      end

      # Keeps the last shader, as RlslC does.
      def shader(*source)
        last_source, last_shader = @last
        return last_shader if last_source == source

        constants, fragment, view, images = source
        builder = RLSL::ShaderBuilder.new(:caustics_metal_scene)
        builder.uniforms { int :spp; int :max_depth; int :seed; view.each { |name| vec3 name }; images.each { |name| sampler2D name } }
        builder.helpers_source(constants.join("\n")) if constants.any?
        builder.fragment_source(fragment)
        builder.build_metal_shader.tap { |shader| @last = [source, shader] }
      end
      private_class_method :shader
    end
  end

  module_function

  # The arrow keys turn the camera of the scene, which keeps the last view.
  def preview(scene, width:, height:, spp: 16, max_depth: 8, seed: 42, backend: :auto, output: nil, engine: :ruby, workers: 1)
    require "rbgl"
    spp = Integer(spp)
    raise ArgumentError, "preview spp must be positive" unless spp.positive?

    window = RBGL::GUI::Window.new(width: width, height: height, title: "caustics", backend: backend)
    accumulator = Accumulator.new(width, height)
    image = Tessel::Image.new(width, height)
    paused = false
    until window.should_close?
      events = Array(window.poll_events_raw)
      events.each do |event|
        next unless event[:type] == :key_press

        key = event[:key]&.to_sym
        character = event[:char]
        if key == :close || key == :escape || character == "\u0003"
          window.close
        elsif key == :space || character == " "
          paused = !paused
        elsif ["+", "="].include?(character) || %i[plus equal keypad_plus].include?(key)
          spp += 1
        elsif character == "-" || %i[minus keypad_minus].include?(key)
          spp = [spp - 1, 1].max
        elsif %w[s S].include?(character) || key == :s
          image.write(output) if output
        elsif %i[left right up down].include?(key)
          camera = scene.camera
          scene.camera = { left: -> { camera.around(-10) }, right: -> { camera.around(10) }, up: -> { camera.raised(10) }, down: -> { camera.raised(-10) } }.fetch(key).call
          accumulator = Accumulator.new(width, height)
        end
      end
      break if window.should_close?
      unless paused || accumulator.samples >= spp
        image = accumulator.add(render(scene, width: width, height: height, spp: 1, max_depth: max_depth, seed: seed + accumulator.samples, engine: engine, workers: workers))
        window.set_pixels(image.bytes)
      end
      sleep(0.01) if paused || accumulator.samples >= spp
    end
    image.write(output) if output
    image
  ensure
    window&.close
  end

  def render(scene, width:, height:, spp: 1, max_depth: 8, engine: :ruby, workers: 1, seed: 42, clamp: nil, denoise: false, progress: nil)
    workers = Integer(workers)
    seed = Integer(seed)
    raise ArgumentError, "workers must be positive" unless workers.positive?
    raise ArgumentError, "dimensions, spp and max_depth must be positive" unless [width, height, spp, max_depth].all? { |value| value.is_a?(Integer) && value.positive? }
    clamp &&= Float(clamp)
    raise ArgumentError, "clamp must be positive and finite" unless clamp.nil? || (clamp.positive? && clamp.finite?)
    raise ArgumentError, "progress must respond to call" if progress && !progress.respond_to?(:call)
    raise ArgumentError, "denoise needs at least 2 samples per pixel" if denoise && spp < 2
    raise UnsupportedError, "denoise needs the :ruby engine; with a faster engine, raise spp instead" if denoise && engine.to_sym != :ruby
    case engine.to_sym
    when :ruby then Engines::Parallel.render(scene, width: width, height: height, spp: spp, max_depth: max_depth, workers: workers, seed: seed, clamp: clamp, denoise: denoise, progress: progress)
    when :rlsl_c then Engines::RlslC.render(scene, width: width, height: height, spp: spp, max_depth: max_depth, seed: seed, clamp: clamp)
    when :metal then Engines::Metal.render(scene, width: width, height: height, spp: spp, max_depth: max_depth, seed: seed, clamp: clamp)
    else raise ArgumentError, "unknown engine: #{engine}; use ruby, rlsl_c, or metal"
    end
  end

  def benchmark(scene, engines: [:ruby], width: 64, height: 36, spp: 1, max_depth: 4)
    engines.to_h do |engine|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      render(scene, width: width, height: height, spp: spp, max_depth: max_depth, engine: engine)
      [engine, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started]
    end
  end

  def vec(value)
    Vec3.from(value)
  end
  private_class_method :vec
end

require_relative "caustics/hdr_texture"
