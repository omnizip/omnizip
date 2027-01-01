# Domain Glossary

Names for the concepts that keep coming up in omnizip. Use these
words in code, docs, and reviews; when a term sharpens, update it
here.

## Archive access

- **Archive facade** — `Omnizip::Archive`: the format-neutral entry
  point. `create` yields a Builder (add_file/add_directory/add_data),
  `open` yields a ReaderSession (entries/read/extract/extract_all).
- **ArchiveHandler** — per-format adapter registered in the handler
  registry (create/extract_to/list/read_entry) plus its extension
  route. The facade and the convenience layer dispatch through
  handlers, never through format classes directly.
- **Extension route** — mapping from a file extension to a format
  symbol. Writable routes (`ARCHIVE_FORMAT_EXTENSIONS`) may create
  archives; read routes (`READ_ARCHIVE_FORMAT_EXTENSIONS`) only
  extract/list/read. `.rar` is a writable route (its handler
  creates unrar-verified STORE archives); `.cpio`, `.iso` remain
  read-only routes.

## Reading and decode

- **Reader invariant — always usable** — every Reader
  (`Formats::Zip`, `Formats::SevenZip`, `Formats::Rar`) parses on
  first use; calling `#open` first is never required, only eager.

- **Native decode** — decompression implemented in Ruby inside
  omnizip. RAR native decode is **CRC-gated**: the stored header CRC
  must match the decoded bytes or the result is discarded.
- **External fallback** — delegating to an external tool (the unrar
  command) when native decode cannot be trusted. RAR extraction
  spills the archive once per archive path (the **extraction spill
  cache**) and copies entries out of it.

## Writing and interop

- **Interop-verified** — output accepted by the official tool for
  the format (unrar for RAR, 7zz for 7z/ISO, unzip for ZIP), checked
  with `test` plus a byte-identical extraction round-trip.
- **Omnizip-internal codec** — a compression stream only omnizip can
  decode (RAR methods above :store). Archives carrying them must be
  labeled honestly; official tools fail loudly, never silently.
- **STORE** — the uncompressed method; the interoperability floor
  for every archive writer in this library.

## Seams

- **Compat seam** — `Omnizip::Zip` (aliased into the global `Zip`
  namespace by `omnizip/rubyzip_compat`): a rubyzip-compatible
  layer for library consumers migrating off rubyzip. Internal code
  must use the native `Formats::Zip` tree instead; the Metadata
  subsystem is its one deliberate in-house consumer (in-place
  central-directory editing).
- **Bridge** — an adapter that carries a file-based implementation
  across to a non-file interface, spilling through a temporary file
  (the RAR3/RAR5 legacy readers, `Buffer::SevenZipBridge`).
- **Primary parser** — the one parser per format family verified
  against real archives (e.g. `Formats::Rar::Reader`). Legacy
  interfaces are adapters over primary parsers, never parallel
  implementations.

## Runtime state

- **Context** — `Omnizip::Context` (`Omnizip.context`): the per-Ractor
  container for all mutable library state — registries, lazy caches,
  configuration, native probe results, FFI handles. Each Ractor has its
  own Context (threads within a Ractor share it); a Context is never
  shared across Ractors. Use it instead of class or module instance
  variables for any mutable library state.
- **Global read-only data** — constants, frozen lookup tables and class
  definitions, shared by every Ractor. A value may cross a Ractor
  boundary only when it is shareable (frozen).

## In memory

- **Buffer** — `Omnizip::Buffer`: in-memory archive create/read for
  ZIP (stream-based) and 7z (through the bridge). Format detection
  compares binary magic literals.

## Streaming and bounded memory

- **Streaming file API** — `Omnizip::Streaming`: bounded-memory
  file-to-file and directory operations (`compress_file`,
  `compress_directory`, `decompress_file`, `extract_archive`), plus the
  `streaming: true` opt-in on the convenience methods and the
  `*_streaming` convenience aliases.
- **Stream writer tier** — the engine's `ZipStreamWriter` and
  `TarStreamWriter`, bound in `formats_native`; entry bodies are copied
  in fixed chunks and never retained. Memory contract: entry metadata
  plus the 64 KiB copy buffer.
- **Streaming extraction tier** — `extraction_native`'s binding of the
  engine's `extract_to_dir_with_options`; streams TAR, compressed TAR
  wrappers, single-file gzip/bzip2/zstd/xz and ZIP to a directory under
  the engine's security policy and a fixed copy buffer (`buffer_size`).
- **Pipe spill** — pipe input is copied to a temp file in fixed chunks;
  `Omnizip::Pipe::StreamCompressor` / `StreamDecompressor` never read the
  whole stream into Ruby memory. 7z, TAR and ZIP are supported; TAR and
  compressed/single-file streams decompress through the streaming
  extraction tier, ZIP entries stream incrementally in pure Ruby.
- **One-shot fallback** — paths without an incremental engine API in
  0.21.169: 7z write (archive materialized in memory after a disk spill),
  7z solid-folder read (folder decoded as a unit), TAR.XZ and
  non-incremental ZIP entry methods (bounded buffered inside the engine),
  and the pure-Ruby writers/readers used when the native extensions are
  unavailable. Their limits are documented in the README.
