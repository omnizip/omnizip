# frozen_string_literal: true

module Omnizip
  module Formats
    module InstallShield
      # ChunkedStream adapts InstallShield's length-prefixed chunk framing to
      # Omnizip::Formats's block decompressors.
      #
      # InstallShield stores compressed files as a sequence of two-byte
      # little-endian length prefixes followed by that many bytes of compressed
      # data. MSZIP chunks are independent DEFLATE streams, so this adapter
      # re-inserts the MSZIP "CK" frame marker before each chunk; the resulting
      # handle can be fed directly to Decompressors::MSZIP. LZX chunks are
      # concatenated without a marker and fed to Decompressors::LZX, which reads
      # a single continuous bitstream.
      class ChunkedStream
        CHUNK_PREFIX = "CK".b.freeze

        # Marker some InstallShield writers append after the final chunk
        END_OF_CHUNK = "\x00\x00\xFF\xFF".b.freeze

        # Initialize the stream
        #
        # @param reader [VolumeReader] Reader positioned at the file data
        # @param compressed_size [Integer] Total compressed bytes, including prefixes
        # @param prefix [Boolean] Prepend a CK marker to every chunk (MSZIP mode)
        def initialize(reader, compressed_size, prefix: true)
          @reader = reader
          @remaining = compressed_size
          @prefix = prefix
          @buffer = "".b
          @eof = false
        end

        # Read bytes from the framed stream
        #
        # @param bytes [Integer] Maximum number of bytes to return
        # @return [String] Binary data ("" at end of stream)
        def read(bytes)
          return "".b if bytes.nil? || bytes <= 0

          fill if @buffer.empty? && !@eof
          return "".b if @buffer.empty?

          result = @buffer.byteslice(0, bytes)
          @buffer = @buffer.byteslice(result.bytesize, @buffer.bytesize) || "".b
          result
        end

        # Whether every compressed byte has been consumed
        #
        # @return [Boolean]
        def exhausted?
          @eof && @buffer.empty?
        end

        private

        # Read the next framed chunk into the buffer
        def fill
          return if @eof

          if @remaining.zero?
            @eof = true
            return
          end
          if @remaining < prefix_size
            raise ParseError, "InstallShield compressed stream ends inside a chunk length"
          end

          length_bytes = @reader.read_exact(prefix_size)
          @remaining -= prefix_size
          length = length_bytes.unpack1("v")

          if length.zero?
            consume_end_marker
            return
          end
          if length > @remaining
            raise ParseError,
                  "InstallShield chunk length #{length} exceeds the remaining " \
                  "compressed size #{@remaining}"
          end

          data = @reader.read_exact(length)
          @remaining -= length

          @buffer << CHUNK_PREFIX if @prefix
          @buffer << data
        end

        # Consume the optional trailing end-of-chunk marker
        def consume_end_marker
          if @remaining < prefix_size
            raise ParseError, "InstallShield end-of-chunk marker is truncated"
          end

          marker = @reader.read_exact(prefix_size)
          @remaining -= prefix_size

          if marker == END_OF_CHUNK.byteslice(2, 2) && @remaining.zero?
            @eof = true
            return
          end

          raise ParseError,
                "InstallShield compressed stream contains an invalid end marker"
        end

        # Size of the little-endian chunk length prefix
        def prefix_size
          Constants::INSTALLSHIELD_CHUNK_PREFIX_SIZE
        end
      end
    end
  end
end
