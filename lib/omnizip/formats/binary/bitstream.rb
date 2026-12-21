# frozen_string_literal: true

module Omnizip
  module Formats
    module Binary
      # Bitstream provides bit-level I/O operations for reading compressed data
      class Bitstream
        attr_reader :io_system, :handle, :buffer_size, :bit_order, :bits_left

        # Initialize a new bitstream
        #
        # @param io_system [System::IOSystem] I/O system for reading data
        # @param handle [System::FileHandle, System::MemoryHandle] Handle to read from
        # @param buffer_size [Integer] Size of the input buffer
        # @param bit_order [Symbol] Bit order (:lsb or :msb)
        # @param salvage [Boolean] Salvage mode - return 0 on EOF instead of raising
        def initialize(io_system, handle,
  buffer_size = Omnizip::Formats.default_buffer_size, bit_order: :lsb, salvage: false)
          @io_system = io_system
          @handle = handle
          @buffer_size = buffer_size
          @bit_order = bit_order
          @salvage = salvage
          @buffer = ""
          @buffer_pos = 0
          @bit_buffer = 0
          @bits_left = 0
          @input_end = false # Track EOF state (matches libmspack's input_end flag)

          # For MSB mode, we need to know the bit width of the buffer
          # Ruby integers are arbitrary precision, so we use 32 bits as standard
          @bitbuf_width = 32

          # Cache ENV lookups once at initialization
          @debug_bitstream = ENV.fetch("DEBUG_BITSTREAM", nil)
        end

        # Read specified number of bits from the stream
        #
        # @param num_bits [Integer] Number of bits to read (1-32)
        # @return [Integer] Bits read as an integer
        # @raise [DecompressionError] if unable to read required bits
        def read_bits(num_bits)
          if num_bits < 1 || num_bits > 32
            raise ArgumentError,
                  "Can only read 1-32 bits at a time"
          end

          if @bit_order == :msb
            read_bits_msb(num_bits)
          else
            read_bits_lsb(num_bits)
          end
        end

        private

        # Read 2 bytes as a little-endian 16-bit word for MSB mode
        # This is a shared helper for read_bits_msb and peek_bits
        #
        # @return [Integer] 16-bit word, or nil if at EOF and not in salvage mode
        def read_msb_word
          byte0 = read_byte
          if byte0.nil? && (@salvage || @input_end)
            byte0 = 0
          end

          byte1 = read_byte
          if byte1.nil?
            byte1 = 0
          end

          byte0 | (byte1 << 8)
        end

        # Read bits in LSB-first order
        #
        # Per libmspack: EOF handling allows padding to avoid bitstream overrun.
        # First EOF: pad with zeros (2 bytes worth). Second EOF: raise error.
        def read_bits_lsb(num_bits)
          # Ensure we have enough bits in the buffer
          while @bits_left < num_bits
            byte = read_byte
            # First EOF: pad with zeros (matches libmspack read_input behavior)
            # On second EOF, read_byte will raise DecompressionError
            # In salvage mode, pad indefinitely; otherwise pad on first EOF
            byte = 0 if byte.nil?

            # DEBUG
            if @debug_bitstream
              warn "DEBUG LSB read_byte: buffer_pos=#{@buffer_pos} byte=#{byte} (#{byte.to_s(2).rjust(
                8, '0'
              )}) bits_left=#{@bits_left}"
            end

            # INJECT_BITS (LSB): append to the right
            @bit_buffer |= (byte << @bits_left)
            @bits_left += 8
          end

          # PEEK_BITS (LSB): extract from the right
          result = @bit_buffer & ((1 << num_bits) - 1)
          # REMOVE_BITS (LSB): shift right
          @bit_buffer >>= num_bits
          @bits_left -= num_bits

          # DEBUG
          warn "DEBUG LSB read_bits(#{num_bits}): result=#{result} buffer=#{@bit_buffer.to_s(16)} bits_left=#{@bits_left}" if @debug_bitstream

          result
        end

        # Read bits in MSB-first order (libmspack LZX/Quantum style)
        #
        # Per libmspack readbits.h: Reads 2 bytes at a time (little-endian 16-bit word).
        # EOF handling: First EOF pads with zeros, second EOF raises error.
        def read_bits_msb(num_bits)
          # Ensure we have enough bits in the buffer
          while @bits_left < num_bits
            word = read_msb_word

            # DEBUG
            warn "DEBUG MSB read_bytes: word=0x#{word.to_s(16)} bits_left=#{@bits_left}" if @debug_bitstream

            # INJECT_BITS (MSB): inject at the left side
            @bit_buffer |= (word << (@bitbuf_width - 16 - @bits_left))
            @bits_left += 16
          end

          # PEEK_BITS (MSB): extract from the left
          result = @bit_buffer >> (@bitbuf_width - num_bits)

          # REMOVE_BITS (MSB): shift left
          @bit_buffer = (@bit_buffer << num_bits) & ((1 << @bitbuf_width) - 1)
          @bits_left -= num_bits

          # DEBUG
          warn "DEBUG MSB read_bits(#{num_bits}) result=#{result} (0x#{result.to_s(16)}) buffer=0x#{@bit_buffer.to_s(16)} bits_left=#{@bits_left}" if @debug_bitstream

          result
        end

        public

        # Read a single byte from the input
        #
        # Per libmspack readbits.h: On first EOF, we pad with zeros.
        # On second EOF, we raise an error (unless salvage mode).
        #
        # @return [Integer, nil] Byte value or nil to signal EOF padding needed
        # @raise [DecompressionError] on second EOF attempt (unless salvage mode)
        def read_byte
          if @buffer_pos >= @buffer.bytesize
            @buffer = @io_system.read(@handle, @buffer_size)
            @buffer_pos = 0

            if @buffer.empty?
              # Hit EOF - check if this is first or second EOF
              if @input_end
                # Second EOF: raise error unless salvage mode
                unless @salvage
                  raise DecompressionError, "Unexpected end of input stream"
                end

                # In salvage mode, keep returning nil
              else
                # First EOF: signal to pad with zeros (return nil)
                @input_end = true
              end
              return nil
            end
          end

          byte = @buffer.getbyte(@buffer_pos)
          @buffer_pos += 1
          byte
        end

        # Ensure at least num_bits are available in the bit buffer.
        # Reads from input if needed. Used for alignment operations.
        #
        # @param num_bits [Integer] Minimum number of bits required
        # @return [void]
        def ensure_bits(num_bits)
          if @bit_order == :msb
            while @bits_left < num_bits
              word = read_msb_word
              @bit_buffer |= (word << (@bitbuf_width - 16 - @bits_left))
              @bits_left += 16
            end
          else
            while @bits_left < num_bits
              byte = read_byte
              byte = 0 if byte.nil?
              @bit_buffer |= (byte << @bits_left)
              @bits_left += 8
            end
          end
        end

        # Align to the next byte boundary
        #
        # @return [void]
        def byte_align
          discard_bits = @bits_left % 8
          if @bit_order == :msb
            # MSB mode: valid bits are at the left (high) end, shift left to discard
            @bit_buffer = (@bit_buffer << discard_bits) & ((1 << @bitbuf_width) - 1)
          else
            @bit_buffer >>= discard_bits
          end
          @bits_left -= discard_bits
        end

        # Flush the bit buffer entirely (discard all remaining bits).
        # Per libmspack lzxd.c: used when transitioning to raw byte reading
        # for uncompressed blocks. Sets bits_left=0 and bit_buffer=0.
        #
        # @return [void]
        def flush_bit_buffer
          @bit_buffer = 0
          @bits_left = 0
        end

        # Drop buffered bits up to the next 16-bit word boundary.
        # Per libmspack lzxd.c: LZX frames are padded to 16-bit word
        # boundaries (the bitstream reads 16-bit words, not bytes). Only
        # bits already buffered are dropped: the last frame of a folder
        # ends the compressed stream, and refilling here would read past
        # the input after a complete decode.
        #
        # @return [void]
        def align_to_word!
          discard_bits = @bits_left % 16
          if @bit_order == :msb
            @bit_buffer = (@bit_buffer << discard_bits) & ((1 << @bitbuf_width) - 1)
          else
            @bit_buffer >>= discard_bits
          end
          @bits_left -= discard_bits
        end

        # Read a raw byte directly from the input, bypassing the bit buffer.
        # Per libmspack lzxd.c: uncompressed block headers and data are read
        # directly from the input pointer (i_ptr), not through the bitstream.
        # Call flush_bit_buffer first to discard any residual bits.
        #
        # @return [Integer] Byte value (0 on EOF)
        def read_raw_byte
          read_byte || 0
        end

        # Peek at bits without consuming them
        #
        # @param num_bits [Integer] Number of bits to peek at
        # @return [Integer] Bits as an integer
        def peek_bits(num_bits)
          if num_bits < 1 || num_bits > 32
            raise ArgumentError,
                  "Can only peek 1-32 bits at a time"
          end

          if @bit_order == :msb
            # Ensure we have enough bits
            while @bits_left < num_bits
              # Peek is a non-consuming look-ahead: at EOF the bits past
              # the end are zero-padded implicitly (the buffer is zero
              # below the valid bits), and the code being looked up may
              # not need them. Calling read_byte again after the first
              # EOF would raise on the "second EOF" even though the
              # remaining valid bits already determine the symbol
              # (microsoft#44 — last aligned-offset symbol of a folder).
              break if @input_end

              # Read 2 bytes at a time (little-endian), like libmspack
              byte0 = read_byte
              if byte0.nil?
                # At EOF: break and work with remaining bits
                break
              end

              byte1 = read_byte
              byte1 = 0 if byte1.nil?

              # Combine as little-endian 16-bit value
              word = byte0 | (byte1 << 8)

              # INJECT_BITS (MSB): inject at the left side
              @bit_buffer |= (word << (@bitbuf_width - 16 - @bits_left))
              @bits_left += 16
            end

            # PEEK_BITS (MSB): extract from the left
            # If we have fewer than num_bits available, result may be incorrect
            # but this matches EOF handling behavior
            @bit_buffer >> (@bitbuf_width - num_bits)
          else
            # Ensure we have enough bits (LSB mode)
            while @bits_left < num_bits
              byte = read_byte
              if byte.nil?
                # At EOF: pad remaining bits with zeros and continue
                # This matches libmspack behavior where peek can use partial bits
                # The missing high bits are implicitly 0
                break
              end

              @bit_buffer |= (byte << @bits_left)
              @bits_left += 8
            end

            # Extract num_bits from bit_buffer
            # If we have fewer than num_bits, the high bits will be 0
            @bit_buffer & ((1 << num_bits) - 1)
          end
        end

        # Skip specified number of bits
        #
        # @param num_bits [Integer] Number of bits to skip
        # @return [void]
        def skip_bits(num_bits)
          read_bits(num_bits)
          nil
        end

        # Read bits in big-endian (MSB first) order
        #
        # @param num_bits [Integer] Number of bits to read
        # @return [Integer] Bits as an integer
        def read_bits_be(num_bits)
          result = 0
          full_bytes = num_bits / 8
          remaining_bits = num_bits % 8

          # Read full bytes first (more efficient than bit-by-bit)
          full_bytes.times do
            result = (result << 8) | read_bits(8)
          end

          # Read remaining bits
          if remaining_bits.positive?
            result = (result << remaining_bits) | read_bits(remaining_bits)
          end

          result
        end

        # Read a 16-bit little-endian value
        #
        # @return [Integer] 16-bit value
        def read_uint16_le
          read_bits(16)
        end

        # Read a 32-bit little-endian value
        #
        # @return [Integer] 32-bit value
        def read_uint32_le
          low = read_bits(16)
          high = read_bits(16)
          (high << 16) | low
        end

        # Reset the bitstream state
        #
        # @return [void]
        def reset
          @buffer = ""
          @buffer_pos = 0
          @bit_buffer = 0
          @bits_left = 0
          @io_system.seek(@handle, 0, Constants::SEEK_START)
        end
      end
    end
  end
end
