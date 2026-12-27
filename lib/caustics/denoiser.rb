# frozen_string_literal: true

module Caustics
  # Averages neighbors that show the same surface and differ no more than their noise explains.
  # This is the edge-avoiding a-trous filter of SVGF (Schied et al. 2017) for a single image.
  class Denoiser
    # What the samples of one pixel found.
    class Record
      FIELDS = 11
      # Every field is a 32-bit float.
      SIZE = FIELDS * 4
      # The distance of the sky.
      FAR = 1e6

      def initialize
        @sum = @squares = @distance = 0.0
        @samples = 0
        @albedo = @normal = Vec3.new
        @waiting = true
      end

      def travel(ray, hit)
        @distance += hit.t * ray.direction.length if @waiting
      end

      # Notes light that a surface adds of its own.
      def glow(light)
        @albedo += light if @waiting
      end

      # Notes the color of a surface without its light. The sky has no normal.
      def see(color, normal = nil)
        return unless @waiting

        @waiting = false
        @albedo += color
        normal ? @normal += normal : @distance += FAR
      end

      def add(light)
        brightness = (light.x + light.y + light.z) / 3
        @sum += brightness
        @squares += brightness * brightness
        @samples += 1
        @waiting = true
      end

      def pack(color)
        variance = [@squares / @samples - (@sum / @samples)**2, 0.0].max / (@samples - 1)
        [*color.to_a, *(@albedo / @samples).to_a, *(@normal / @samples).to_a, @distance / @samples, variance].pack("e*")
      end
    end

    # The distances between the averaged pixels double from pass to pass.
    PASSES = 3
    KERNEL = [0.375, 0.25, 0.0625].freeze
    # How much two pixels may differ: their light in standard deviations, and their surfaces.
    LIGHT, NORMAL, COLOR, DISTANCE = 3.0, 0.4, 0.25, 0.02
    # Keeps black surfaces from dividing by zero.
    DARKEST = 0.01
    private_constant :PASSES, :KERNEL, :LIGHT, :NORMAL, :COLOR, :DISTANCE, :DARKEST

    def initialize(data, width, height, workers: 1)
      @width, @height, @workers = width, height, [workers, height].min
      @red, @green, @blue, *surface, @variance = data.unpack("e*").each_slice(Record::FIELDS).to_a.transpose
      @surface = surface
    end

    # Returns the colors of the image. The filter works on the light without the color of the
    # surfaces, so textures stay sharp.
    def pixels
      albedos = @surface.first(3)
      light = [@red, @green, @blue].zip(albedos).map { |values, albedo| values.zip(albedo).map { |value, share| value / (share + DARKEST) } }
      variance = @variance.zip(*albedos).map { |value, red, green, blue| value / ((red + green + blue) / 3 + DARKEST)**2 }
      PASSES.times { |pass| *light, variance = smooth(light, variance, 1 << pass) }
      light.zip(albedos).map { |values, albedo| values.zip(albedo).map { |value, share| value * (share + DARKEST) } }
           .transpose.map { |color| Vec3.new(*color) }
    end

    private

    def smooth(light, variance, step)
      spread = blur(variance)
      return smooth_rows(0...@height, light, variance, spread, step) if @workers == 1

      children = Array.new(@workers) do |index|
        rows = (@height * index / @workers)...(@height * (index + 1) / @workers)
        reader, writer = IO.pipe(binmode: true)
        pid = Process.fork do
          reader.close
          writer.write(smooth_rows(rows, light, variance, spread, step).flatten(1).pack("E*"))
          writer.close
          exit! 0
        rescue StandardError
          exit! 1
        end
        writer.close
        [reader, pid, rows.size * @width]
      end
      parts = children.map do |reader, _pid, pixels|
        data = reader.read
        raise Error, "denoise worker failed" unless data.bytesize == pixels * 4 * 8

        data.unpack("E*").each_slice(pixels).to_a
      end
      parts.transpose.map { |channel| channel.flatten(1) }
    ensure
      children&.each do |reader, pid, _pixels|
        reader.close
        Process.waitpid(pid)
      end
    end

    # Returns the red, green, and blue light and the variance of the pixels in some rows.
    def smooth_rows(rows, light, variance, spread, step)
      red, green, blue = light
      albedo_red, albedo_green, albedo_blue, normal_x, normal_y, normal_z, distances = @surface
      results = Array.new(4) { [] }
      taps = [*-2..2].product([*-2..2]).reject { |down, across| down.zero? && across.zero? }
      normal_scale = 1.0 / (NORMAL * NORMAL)
      color_scale = 1.0 / (COLOR * COLOR)
      pixel = rows.begin * @width
      rows.each do |y|
        @width.times do |x|
          r, g, b = red[pixel], green[pixel], blue[pixel]
          brightness = (r + g + b) / 3
          light_scale = 1.0 / (LIGHT * Math.sqrt(spread[pixel]) + 1e-3)
          distance = distances[pixel]
          distance_scale = 1.0 / (DISTANCE * step * distance + 1e-3)
          ar, ag, ab = albedo_red[pixel], albedo_green[pixel], albedo_blue[pixel]
          nx, ny, nz = normal_x[pixel], normal_y[pixel], normal_z[pixel]
          total = KERNEL[0] * KERNEL[0]
          sum_red, sum_green, sum_blue, sum_variance = r * total, g * total, b * total, variance[pixel] * total * total
          taps.each do |down, across|
            row, column = y + down * step, x + across * step
            next if row.negative? || row >= @height || column.negative? || column >= @width

            other = row * @width + column
            dx, dy, dz = normal_x[other] - nx, normal_y[other] - ny, normal_z[other] - nz
            dr, dg, db = albedo_red[other] - ar, albedo_green[other] - ag, albedo_blue[other] - ab
            difference = (dx * dx + dy * dy + dz * dz) * normal_scale + (dr * dr + dg * dg + db * db) * color_scale +
                         (distances[other] - distance).abs * distance_scale
            next if difference > 8

            r, g, b = red[other], green[other], blue[other]
            difference += ((r + g + b) / 3 - brightness).abs * light_scale
            next if difference > 8

            weight = KERNEL[down.abs] * KERNEL[across.abs] * Math.exp(-difference)
            total += weight
            sum_red += r * weight
            sum_green += g * weight
            sum_blue += b * weight
            sum_variance += variance[other] * weight * weight
          end
          results[0] << sum_red / total
          results[1] << sum_green / total
          results[2] << sum_blue / total
          results[3] << sum_variance / (total * total)
          pixel += 1
        end
      end
      results
    end

    # The variance of a few samples is noisy itself.
    def blur(variance)
      rows = variance.each_slice(@width).map { |row| blur_line(row) }
      rows.transpose.map { |column| blur_line(column) }.transpose.flatten(1)
    end

    def blur_line(values)
      [values.first, *values, values.last].each_cons(3).map { |before, value, after| (before + value * 2 + after) / 4 }
    end
  end
end
