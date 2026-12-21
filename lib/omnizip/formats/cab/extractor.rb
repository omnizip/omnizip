# frozen_string_literal: true

require "fileutils"

module Omnizip
  module Formats
    module CAB
      # Extractor handles the extraction of files from cabinets
      class Extractor
        attr_reader :io_system, :decompressor

        # Initialize a new extractor
        #
        # @param io_system [System::IOSystem] I/O system
        # @param decompressor [CAB::Decompressor] Parent decompressor
        def initialize(io_system, decompressor)
          @io_system = io_system
          @decompressor = decompressor

          # State reuse for multi-file extraction (like libmspack self->d)
          @current_folder = nil
          @current_decomp = nil
          @current_input = nil
          @current_offset = 0

          # Cache ENV lookups once at initialization
          @debug_block = ENV.fetch("DEBUG_BLOCK", nil)
        end

        # Extract a single file from the cabinet
        #
        # @param file [Models::File] File to extract
        # @param output_path [String] Where to write the file
        # @param options [Hash] Extraction options
        # @option options [Boolean] :salvage Enable salvage mode
        # @return [Integer] Number of bytes extracted
        def extract_file(file, output_path, **options)
          # Native engine fast path: a cabinet parsed by the Rust engine
          # (Omnizip::Formats::NativeBridge) carries its native cabinet object;
          # content comes straight out of the engine with no Ruby codec
          # decode at all.
          if (native = file.folder&.data_cab&.native_cabinet)
            begin
              content = native.extract(file.native_index)
            rescue ::RuntimeError => e
              # Engine decode errors surface as the gem's own error so
              # salvage flows behave exactly like the Ruby extractors.
              raise DecompressionError, e.message
            end
            output_dir = ::File.dirname(output_path)
            FileUtils.mkdir_p(output_dir) unless ::File.directory?(output_dir)
            ::File.binwrite(output_path, content)
            return content.bytesize
          end

          salvage = options[:salvage] || @decompressor.salvage
          folder = file.folder
          filelen = validate_file_for_extraction(file, folder, salvage)

          # Check for merge requirements
          if folder.needs_prev_merge?
            raise DecompressionError,
                  "File requires previous cabinet, cabinet set is incomplete"
          end

          validate_file_in_folder(folder, file.offset, filelen, salvage)

          # Create output directory if needed
          output_dir = ::File.dirname(output_path)
          FileUtils.mkdir_p(output_dir) unless ::File.directory?(output_dir)

          setup_decompressor_for_folder(folder, salvage, file.offset)
          skip_to_file_offset(file.offset, salvage, file.filename)

          # Extract actual file (libmspack lines 1137-1141)
          output_fh = @io_system.open(output_path, Constants::MODE_WRITE)

          begin
            write_file_data(output_fh, filelen)
          rescue DecompressionError
            handle_extraction_error(output_fh, output_path, file.filename,
                                    salvage, filelen)
          ensure
            output_fh.close
          end

          filelen
        end

        # Reset extraction state
        #
        # Called unconditionally after every extract_all, and in salvage mode to
        # recover from errors. Any field cleared here must also be checked by
        # #idle?, which reports the same state.
        def reset_state
          @current_input&.close
          @current_input = nil
          @current_decomp&.free # Free decompressor buffers to prevent memory leaks
          @current_decomp = nil
          @current_folder = nil
          @current_offset = 0
        end

        # Whether the extractor has no folder currently open for extraction
        #
        # Mirrors the fields #reset_state clears; keep the two in step.
        #
        # @return [Boolean] true when no input, decompressor, folder or stream
        #   offset is held
        def idle?
          @current_input.nil? && @current_decomp.nil? && @current_folder.nil? &&
            @current_offset.zero?
        end

        # Extract all files from a cabinet
        #
        # @param cabinet [Models::Cabinet] Cabinet to extract from
        # @param output_dir [String] Directory to extract to
        # @param options [Hash] Extraction options
        # @option options [Boolean] :preserve_paths Preserve directory structure (default: true)
        # @option options [Boolean] :set_timestamps Set file modification times (default: true)
        # @option options [Proc] :progress Progress callback
        # @option options [Boolean] :salvage Skip files that fail to extract (default: false)
        # @return [Integer] Number of files extracted
        def extract_all(cabinet, output_dir, **options)
          preserve_paths = options.fetch(:preserve_paths, true)
          set_timestamps = options.fetch(:set_timestamps, true)
          progress = options[:progress]
          salvage = options[:salvage] || false

          # Create output directory
          FileUtils.mkdir_p(output_dir) unless ::File.directory?(output_dir)

          # Native engine bulk path: one folder decode for the whole
          # cabinet. The per-file fast path re-decodes the file's folder
          # on every call — quadratic on multi-file folders (a 40 MB
          # installer cabinet: 31 s per-file, ~1.5 s in one pass).
          native = cabinet.native_cabinet
          if native && cabinet.files.all? { |f| !f.native_index.nil? }
            contents = native.extract_all.to_h
            count = 0
            failed_count = 0
            cabinet.files.each do |file|
              output_path = if preserve_paths
                              ::File.join(output_dir, file.filename)
                            else
                              ::File.join(output_dir,
                                          ::File.basename(file.filename))
                            end

              begin
                content = contents[file.native_index]
                raise DecompressionError, "missing in engine output" unless content

                dir = ::File.dirname(output_path)
                FileUtils.mkdir_p(dir) unless ::File.directory?(dir)
                ::File.binwrite(output_path, content)
              rescue DecompressionError => e
                if salvage
                  warn "Salvage: skipping #{file.filename}: #{e.message}"
                  failed_count += 1
                  next
                else
                  raise
                end
              end

              if set_timestamps && file.modification_time
                ::File.utime(file.modification_time, file.modification_time,
                             output_path)
              end
              set_file_attributes(output_path, file)

              count += 1
              progress&.call(file, count, cabinet.files.size)
            end
            warn "Salvage: #{failed_count} file(s) skipped due to extraction errors" if failed_count.positive?
            return count
          end

          count = 0
          failed_count = 0
          cabinet.files.each do |file|
            # Determine output path
            output_path = if preserve_paths
                            ::File.join(output_dir, file.filename)
                          else
                            ::File.join(output_dir,
                                        ::File.basename(file.filename))
                          end

            # Extract file (skip if salvage mode and extraction fails)
            begin
              extract_file(file, output_path, **options)
            rescue DecompressionError => e
              if salvage
                warn "Salvage: skipping #{file.filename}: #{e.message}"
                failed_count += 1
                next
              else
                raise
              end
            end

            # Set timestamp if requested
            if set_timestamps && file.modification_time
              ::File.utime(file.modification_time, file.modification_time,
                           output_path)
            end

            # Set file permissions based on attributes
            set_file_attributes(output_path, file)

            count += 1
            progress&.call(file, count, cabinet.files.size)
          end

          warn "Salvage: #{failed_count} file(s) skipped due to extraction errors" if failed_count.positive?

          count
        ensure
          # Clean up resources to prevent memory leaks
          reset_state
        end

        private

        # Validate file for extraction
        #
        # @param file [Models::File] File to validate
        # @param folder [Models::Folder] Folder containing the file
        # @param salvage [Boolean] Salvage mode flag
        # @return [Integer] Validated file length
        def validate_file_for_extraction(file, folder, salvage)
          raise ArgumentError, "File has no folder" unless folder

          if file.offset > Constants::LENGTH_MAX
            raise DecompressionError,
                  "File offset beyond 2GB limit"
          end

          filelen = file.length
          if filelen > (Constants::LENGTH_MAX - file.offset)
            unless salvage
              raise DecompressionError,
                    "File length exceeds 2GB limit"
            end

            filelen = Constants::LENGTH_MAX - file.offset
          end

          filelen
        end

        # Validate file fits within folder
        #
        # @param folder [Models::Folder] Folder to check
        # @param file_offset [Integer] File offset
        # @param filelen [Integer] File length
        # @param salvage [Boolean] Salvage mode flag
        def validate_file_in_folder(folder, file_offset, filelen, salvage)
          return if salvage

          max_len = folder.num_blocks * Constants::BLOCK_MAX
          return unless file_offset > max_len || filelen > (max_len - file_offset)

          raise DecompressionError, "File extends beyond folder data"
        end

        # Setup decompressor for folder
        #
        # @param folder [Models::Folder] Folder to setup for
        # @param salvage [Boolean] Salvage mode flag
        # @param file_offset [Integer] File offset for reset condition check
        def setup_decompressor_for_folder(folder, salvage, file_offset)
          if @debug_block
            warn "DEBUG extract_file: Checking reset condition"
            warn "  @current_folder == folder: #{@current_folder == folder}"
            warn "  @current_offset (#{@current_offset}) > file_offset (#{file_offset})"
            warn "  @current_decomp.nil?: #{@current_decomp.nil?}"
          end

          if @current_folder != folder || @current_offset > file_offset || !@current_decomp
            if @debug_block
              warn "DEBUG extract_file: RESETTING state (creating new BlockReader)"
            end

            # Reset state
            @current_input&.close
            @current_input = nil
            @current_decomp = nil

            # Create new input (libmspack lines 1092-1095)
            @current_input = BlockReader.new(@io_system, folder.data,
                                             folder.num_blocks, salvage)
            @current_folder = folder
            @current_offset = 0

            # Create decompressor ONCE and reuse it
            @current_decomp = @decompressor.create_decompressor(folder,
                                                                @current_input, nil)

            # Per libmspack cabd.c: set output_length from the folder's total
            # uncompressed size (max file.offset + file.length across all files
            # in the folder). This allows the LZX decompressor to reduce the
            # last frame's size so it doesn't read past the end of the stream.
            if @current_decomp.is_a?(Decompressors::LZX)
              cab = folder.data&.cabinet
              if cab&.files
                folder_files = cab.files.select { |f| f.folder == folder }
                max_end = folder_files.map { |f| f.offset + f.length }.max
                @current_decomp.set_output_length(max_end) if max_end&.positive?
              end
            end
          elsif @debug_block
            warn "DEBUG extract_file: NOT resetting (reusing existing BlockReader)"
          end
        end

        # Skip to file offset
        #
        # @param file_offset [Integer] Target offset
        # @param salvage [Boolean] Salvage mode flag
        # @param filename [String] Filename for error messages
        def skip_to_file_offset(file_offset, salvage, filename)
          return unless file_offset > @current_offset

          skip_bytes = file_offset - @current_offset
          null_output = System::MemoryHandle.new("", Constants::MODE_WRITE)

          begin
            @current_decomp.decompress_to(null_output, skip_bytes)
          rescue DecompressionError
            if salvage
              warn "Salvage: unable to skip to file #{filename}, resetting state"
              reset_state
            else
              raise
            end
          end
          @current_offset += skip_bytes
        end

        # Write file data using decompressor
        #
        # @param output_fh [System::FileHandle] Output file handle
        # @param filelen [Integer] Number of bytes to write
        def write_file_data(output_fh, filelen)
          unless @current_decomp
            raise DecompressionError,
                  "Decompressor not available (state was reset)"
          end

          @current_decomp.decompress_to(output_fh, filelen)
          @current_offset += filelen
        end

        # Handle extraction error
        #
        # @param output_fh [System::FileHandle] Output file handle
        # @param output_path [String] Output file path
        # @param filename [String] Filename for error messages
        # @param salvage [Boolean] Salvage mode flag
        # @raise [DecompressionError] If not in salvage mode
        def handle_extraction_error(output_fh, output_path, filename, salvage,
  _filelen)
          output_fh.close
          if salvage
            ::File.write(output_path, "", mode: "wb")
            warn "Salvage: created empty file for #{filename} due to decompression error"
            reset_state
          else
            raise
          end
        end

        # Set file attributes based on CAB attributes
        #
        # @param path [String] File path
        # @param file [Models::File] CAB file
        def set_file_attributes(path, file)
          # On Unix systems, set read-only if appropriate
          return unless ::File.exist?(path)

          if file.readonly?
            # Make file read-only
            ::File.chmod(0o444, path)
          elsif file.executable?
            # Make file executable
            ::File.chmod(0o755, path)
          else
            # Default permissions
            ::File.chmod(0o644, path)
          end
        rescue StandardError
          # Ignore errors setting attributes
          nil
        end

        # BlockReader wraps cabinet file handles and reads CFDATA blocks
        # Handles multi-part cabinets by following the FolderData chain
        class BlockReader
          attr_reader :io_system, :current_data, :num_blocks, :salvage,
                      :current_block

          def initialize(io_system, folder_data, num_blocks, salvage)
            @io_system = io_system
            @current_data = folder_data
            @num_blocks = num_blocks
            @salvage = salvage
            @current_block = 0
            @buffer = ""
            @buffer_pos = 0
            @cab_handle = nil

            # Cache ENV lookups once at initialization
            @debug_block = ENV.fetch("DEBUG_BLOCK", nil)

            # Open first cabinet and seek to data offset
            open_current_cabinet
          end

          def read(bytes)
            # Early return if we've already exhausted all blocks and buffer
            if @current_block >= @num_blocks && @buffer_pos >= @buffer.bytesize
              if @debug_block
                warn "DEBUG BlockReader.read(#{bytes}): Already exhausted, returning empty"
              end
              return +""
            end

            result = +""

            if @debug_block
              warn "DEBUG BlockReader.read(#{bytes}): buffer_size=#{@buffer.bytesize} buffer_pos=#{@buffer_pos} block=#{@current_block}/#{@num_blocks}"
            end

            while result.bytesize < bytes
              # Read more data if buffer is empty
              if (@buffer_pos >= @buffer.bytesize) && !read_next_block
                if @debug_block
                  warn "DEBUG BlockReader.read: EXHAUSTED at result.bytesize=#{result.bytesize} (wanted #{bytes})"
                end
                break
              end

              # Copy from buffer
              available = @buffer.bytesize - @buffer_pos
              to_copy = [available, bytes - result.bytesize].min

              result << @buffer[@buffer_pos, to_copy]
              @buffer_pos += to_copy
            end

            if @debug_block
              warn "DEBUG BlockReader.read: returning #{result.bytesize} bytes"
            end

            result
          end

          def seek(_offset, _whence)
            # Not implemented for block reader
            0
          end

          def tell
            0
          end

          def close
            @cab_handle&.close
            @cab_handle = nil
          end

          private

          def read_next_block
            if @debug_block
              warn "DEBUG read_next_block: current_block=#{@current_block} num_blocks=#{@num_blocks}"
            end

            if @current_block >= @num_blocks
              if @debug_block
                warn "DEBUG read_next_block: EXHAUSTED (current_block >= num_blocks)"
              end
              return false
            end

            # Read blocks, potentially spanning multiple cabinets
            accumulated_data = +""

            loop do
              # Read CFDATA header
              if @debug_block
                handle_pos = @cab_handle.tell
                warn "DEBUG read_next_block: About to read CFDATA header at position #{handle_pos}"
              end

              header_data = @cab_handle.read(Constants::CFDATA_SIZE)

              if @debug_block
                warn "DEBUG read_next_block: Read #{header_data.bytesize} bytes (expected #{Constants::CFDATA_SIZE})"
              end

              if header_data.bytesize != Constants::CFDATA_SIZE
                if @debug_block
                  warn "DEBUG read_next_block: FAILED - header read returned #{header_data.bytesize} bytes"
                end
                return false
              end

              cfdata = Binary::CFData.read(header_data)

              # Skip reserved block data if present
              if @current_data.cabinet.block_resv.positive?
                @cab_handle.seek(@current_data.cabinet.block_resv, Constants::SEEK_CUR)
              end

              # Validate block sizes
              unless @salvage
                total_size = accumulated_data.bytesize + cfdata.compressed_size
                if total_size > Constants::INPUT_MAX
                  raise DecompressionError,
                        "Compressed block size exceeds maximum"
                end

                if cfdata.uncompressed_size > Constants::BLOCK_MAX
                  raise DecompressionError,
                        "Uncompressed block size exceeds maximum"
                end
              end

              # Read compressed data
              if @debug_block
                warn "DEBUG read_next_block: About to read #{cfdata.compressed_size} bytes of compressed data"
              end

              compressed_data = @cab_handle.read(cfdata.compressed_size)

              if @debug_block
                warn "DEBUG read_next_block: Read #{compressed_data.bytesize} bytes of compressed data (expected #{cfdata.compressed_size})"
              end

              if compressed_data.bytesize != cfdata.compressed_size
                if @debug_block
                  warn "DEBUG read_next_block: FAILED - compressed data read returned #{compressed_data.bytesize} bytes"
                end
                return false
              end

              # Verify checksum if present and not in salvage mode
              if cfdata.checksum.positive? && !@salvage
                # Calculate checksum of data
                data_cksum = calculate_checksum(compressed_data)
                # Calculate checksum of header fields (4 bytes starting at offset 4)
                header_cksum = calculate_checksum(header_data[4, 4], data_cksum)

                if header_cksum != cfdata.checksum
                  raise ChecksumError,
                        "Block checksum mismatch"
                end
              end

              # Accumulate data
              accumulated_data << compressed_data

              # If uncompressed_size is 0, this block continues in the next cabinet
              break unless cfdata.uncompressed_size.zero?

              # Move to next cabinet in the chain
              unless advance_to_next_cabinet
                raise DecompressionError,
                      "Block continues but no next cabinet available"
              end
              # Continue reading the next part of the block

              # This is the final part of the block
            end

            # Store in buffer
            @buffer = accumulated_data
            @buffer_pos = 0
            @current_block += 1

            true
          end

          def open_current_cabinet
            if @debug_block
              warn "DEBUG open_current_cabinet: filename=#{@current_data.cabinet.filename} offset=#{@current_data.offset}"
            end

            @cab_handle&.close
            @cab_handle = @io_system.open(@current_data.cabinet.filename, Constants::MODE_READ)
            @cab_handle.seek(@current_data.offset, Constants::SEEK_START)

            if @debug_block
              actual_pos = @cab_handle.tell
              warn "DEBUG open_current_cabinet: seeked to position #{actual_pos} (expected #{@current_data.offset})"
            end
          end

          def advance_to_next_cabinet
            # Move to next data segment
            @current_data = @current_data.next_data
            return false unless @current_data

            # Open new cabinet file
            open_current_cabinet
            true
          end

          public

          def calculate_checksum(data, initial = 0)
            Checksum.calculate(data, initial)
          end
        end
      end
    end
  end
end
