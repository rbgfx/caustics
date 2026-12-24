# frozen_string_literal: true

module Caustics
  # A picture in the Radiance format (.hdr), which can be brighter than 1. The alpha byte of its
  # image is the exponent that the other three share.
  class HdrTexture < ImageTexture
    HEADER = /\A#\?[^\n]*\n(?:[^\n]+\n)*\n-Y (\d+) \+X (\d+)\n/n
    private_constant :HEADER

    def self.file?(path) = File.binread(path, 2) == "#?"

    def self.read(path)
      data = File.binread(path)
      header = data.match(HEADER)
      raise UnsupportedError, "cannot read #{path}: only Radiance files with -Y +X rows are supported" unless header
      raise UnsupportedError, "cannot read #{path}: Radiance files with XYZ colors are not supported" if header[0].include?("32-bit_rle_xyze")

      height, width = header.captures.map(&:to_i)
      raise ArgumentError, "invalid Radiance file: #{path}" unless width.positive? && height.positive?

      Tessel::Image.from_rgba(width, height, pixels(data, header.end(0), width, height))
    rescue EOFError
      raise ArgumentError, "invalid Radiance file: #{path}"
    end

    def self.pixels(data, start, width, height)
      packed = width.between?(8, 32_767) && data.byteslice(start, 4) == [2, 2, width].pack("CCn")
      unless packed
        raise EOFError if data.bytesize - start < width * height * 4

        return data.byteslice(start, width * height * 4)
      end

      place = start
      rows = Array.new(height) do
        raise EOFError unless data.byteslice(place, 4) == [2, 2, width].pack("CCn")

        place += 4
        channels = Array.new(4) do
          channel, place = unpack(data, place, width)
          channel.bytes
        end
        channels.transpose.flatten.pack("C*")
      end
      rows.join
    end
    private_class_method :pixels

    # Returns one channel of a row, and the place after it. A length above 128 repeats a byte.
    def self.unpack(data, place, width)
      channel = "".b
      while channel.bytesize < width
        length = data.getbyte(place) || raise(EOFError)
        if length > 128
          channel << (data.byteslice(place + 1, 1) * (length - 128))
          place += 2
        else
          raise EOFError if length.zero?

          channel << data.byteslice(place + 1, length)
          place += 1 + length
        end
        raise EOFError if place > data.bytesize
      end
      raise EOFError if channel.bytesize > width

      [channel, place]
    end
    private_class_method :unpack

    private

    def pixel(x, y)
      red, green, blue, exponent = bytes(x, y)
      scale = Math.ldexp(1.0, exponent - 136)
      Vec3.new(red * scale * @tint.x, green * scale * @tint.y, blue * scale * @tint.z)
    end
  end
end
