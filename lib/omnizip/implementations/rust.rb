# frozen_string_literal: true

module Omnizip
  module Implementations
    # Rust-accelerated codec backend (TODO.ref-parity/62).
    #
    # Loads the omnizip-ffi cdylib through the ffi gem (the only
    # binding layer; Fiddle is slower and Ractor-unsafe). The
    # in-gem native extensions reach the same engine through the
    # direct C ABI. When the cdylib is unavailable the gem
    # transparently stays on the pure-Ruby path; nothing about the
    # fallback is an error.
    #
    # Library resolution order:
    #   1. ENV['OMNIZIP_FFI_DYLIB'] (explicit path)
    #   2. ../target/release/ inside a sibling omnizip-rs checkout
    #
    # Tier policy (see Omnizip::Backends): Rust is the authority —
    # validated against the reference C/C++ implementations and
    # determinism-contracted — so `auto` routes BOTH directions
    # through Rust whenever the library loads, with Ruby-core
    # fallback on any Rust error.
    module Rust
      autoload :Library, "omnizip/implementations/rust/library"
      autoload :FfiLibrary, "omnizip/implementations/rust/ffi_library"
      autoload :Archive, "omnizip/implementations/rust/archive"
      autoload :Msi, "omnizip/implementations/rust/msi"
      autoload :Par2, "omnizip/implementations/rust/par2"
      autoload :Rar4Writer, "omnizip/implementations/rust/rar4_writer"
      autoload :Rar5Writer, "omnizip/implementations/rust/rar5_writer"
    end
  end
end
