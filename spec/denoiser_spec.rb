# frozen_string_literal: true

require "spec_helper"

RSpec.describe Caustics::Denoiser do
  def vec(...) = Caustics::Vec3.new(...)

  let(:random) { Random.new(5) }

  # The values of a pixel: its light, the color, normal, and distance of its surface, and the variance of its light.
  def pixels(count, **options)
    Array.new(count) do
      values = { light: Array.new(3) { random.rand(0.2..0.8) }, color: [0.5, 0.6, 0.7], normal: [0, 0, 1], distance: 4.0, variance: 0.01 }
      options.each { |name, option| values[name] = option.respond_to?(:call) ? option.call : option }
      values.values.flatten
    end
  end

  # The edge-avoiding filter of SVGF: three passes over 5x5 neighbors, whose distances double. A neighbor counts less if its
  # surface differs by 0.4 in the normal, 0.25 in the color, or 2% of the distance, or its light by three standard deviations.
  def smooth(pixels, width)
    kernel = [1, 4, 6, 4, 1].map { |value| value / 16.0 }
    at = ->(x, y) { y * width + x if x.between?(0, width - 1) && y.between?(0, pixels.length / width - 1) }
    light = pixels.map { |pixel| pixel.first(3).zip(pixel[3, 3]).map { |value, color| value / (color + 0.01) } }
    variance = pixels.map { |pixel| pixel[10] / (pixel[3, 3].sum / 3 + 0.01)**2 }
    [1, 2, 4].each do |step|
      blurred = pixels.each_index.map do |index|
        y, x = index.divmod(width)
        height = pixels.length / width
        [-1, 0, 1].product([-1, 0, 1]).sum { |down, across| variance[at.call((x + across).clamp(0, width - 1), (y + down).clamp(0, height - 1))] * (2 - down.abs) * (2 - across.abs) / 16.0 }
      end
      light, variance = pixels.each_index.map do |index|
        y, x = index.divmod(width)
        weights = [*-2..2].product([*-2..2]).filter_map do |down, across|
          other = at.call(x + across * step, y + down * step) or next
          normal, color = [6, 3].map { |start| pixels[index][start, 3].zip(pixels[other][start, 3]).sum { |one, two| (one - two)**2 } }
          surface = normal / 0.4**2 + color / 0.25**2 + (pixels[index][9] - pixels[other][9]).abs / (0.02 * step * pixels[index][9] + 0.001)
          difference = surface + (light[index].sum - light[other].sum).abs / 3 / (3 * Math.sqrt(blurred[index]) + 0.001)
          [other, kernel[down + 2] * kernel[across + 2] * Math.exp(-difference)] if difference <= 8
        end
        total = weights.sum(&:last)
        [Array.new(3) { |channel| weights.sum { |other, weight| light[other][channel] * weight } / total }, weights.sum { |other, weight| variance[other] * weight**2 } / total**2]
      end.transpose
    end
    light.zip(pixels).map { |values, pixel| values.zip(pixel[3, 3]).map { |value, color| value * (color + 0.01) } }
  end

  it "averages neighbors that show the same surface and differ no more than their noise" do
    vary = {
      variance: -> { random.rand(0.0..0.05) }, color: -> { Array.new(3) { random.rand(0.3..0.6) } }, normal: -> { vec(random.rand(-0.5..0.5), random.rand(-0.5..0.5), 1).normalize.to_a }, distance: -> { random.rand(3.8..4.2) }
    }
    # Without noise nothing changes by much, and with a lot of it every neighbor counts.
    [{}, { variance: 1e9 }, { variance: 0.0 }, *vary.map { |name, value| { name => value } }, vary, { distance: -> { [2.0, 1e6].sample(random: random) }, color: [0, 0, 0] }].each do |options|
      [[7, 5], [1, 6], [12, 1], [3, 3]].each do |width, height|
        values = pixels(width * height, **options)
        # The numbers travel as 32-bit floats.
        packed = values.flatten.pack("e*")
        stored = packed.unpack("e*").each_slice(11).to_a
        found = [1, 3].map { |workers| described_class.new(packed, width, height, workers: workers).pixels.map(&:to_a) }
        expect(found.last).to eq(found.first)
        expect(found.first.flatten.zip(smooth(stored, width).flatten).map { |value, wanted| (value - wanted).abs / (wanted.abs + 1e-3) }.max).to be < 1e-6
      end
    end
  end

  it "sums up what the samples of a pixel find" do
    record = described_class::Record.new
    hit = ->(distance) { Caustics::Hit.new(t: distance) }
    ray = Caustics::Ray.new(vec, vec(0, 0, 2))
    # The first sample passes glass that glows, and what comes after the first surface does not count.
    record.travel(ray, hit.call(1.5))
    record.glow(vec(0.1, 0, 0))
    record.travel(ray, hit.call(2))
    record.see(vec(0.3, 0.6, 0.9), vec(0, 1, 0))
    record.travel(ray, hit.call(50))
    record.glow(vec(5, 5, 5))
    record.see(vec(9, 9, 9), vec(1, 0, 0))
    record.add(vec(0.2, 0.4, 0.9))
    # The second one finds another surface, and the third one the sky.
    record.travel(ray, hit.call(4))
    record.see(vec(0.6, 0, 0), vec(0, 0, 1))
    record.add(vec(0.1, 0.1, 0.1))
    record.see(vec(0.5, 0.6, 0.3))
    record.add(vec(1, 1, 1))
    brightness = [0.5, 0.1, 1.0]
    mean = brightness.sum / 3
    variance = brightness.sum { |value| (value - mean)**2 } / 3 / 2
    expected = [0.7, 0.8, 0.9, 1.5 / 3, 1.2 / 3, 1.2 / 3, 0, 1 / 3.0, 1 / 3.0, (7 + 8 + 1e6) / 3, variance]
    expect(record.pack(vec(0.7, 0.8, 0.9)).unpack("e*")).to match(expected.map { |value| be_within(1e-6 + value * 1e-6).of(value) })
  end

  it "keeps mirrors and glass out of the way of what they show" do
    # What a mirror or glass shows has edges, which the filter keeps as if it saw them itself.
    images = lambda do |material|
      scene = Caustics::Scene.build do
        background sky: false
        camera from: [0, 0, 3], to: [0, 0, 0], fov: 40
        plane point: [0, 0, 0], normal: [0, 0, 1], material: material if material
        [[-9, 0, 0.9], [0, 9, 0.1]].each { |left, right, light| quad a: [left, -9, material&.kind == :metal ? 6 : -6], b: [right, -9, material&.kind == :metal ? 6 : -6], c: [right, 9, material&.kind == :metal ? 6 : -6], d: [left, 9, material&.kind == :metal ? 6 : -6], material: diffuse_light([light] * 3) }
      end
      [false, true].map { |denoise| Caustics.render(scene, width: 8, height: 4, spp: 2, denoise: denoise).bytes.bytes.each_slice(4).map(&:first) }
    end
    helper = Caustics::Scene.new
    [nil, helper.metal([1, 1, 1]), helper.metal([1, 1, 1], fuzz: 0.001), helper.dielectric(1.0)].each do |material|
      plain, denoised = images.call(material)
      expect(plain.uniq.length).to eq(2)
      expect(plain.zip(denoised).map { |one, other| (one - other).abs }.max).to be <= 1
    end
  end

  it "fails when a worker fails" do
    denoiser = described_class.new(pixels(12).flatten.pack("e*"), 4, 3, workers: 2)
    allow(denoiser).to receive(:smooth_rows).and_raise("broken")

    expect { denoiser.pixels }.to raise_error(Caustics::Error, "denoise worker failed")
  end
end
