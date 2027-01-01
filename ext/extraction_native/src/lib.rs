//! Magnus binding: the extraction engine as a native Ruby
//! extension. Loading the extension defines `Omnizip::Extraction::Native`:
//! detect an archive's format, extract one level (`extract`), or
//! recursively expand archives inside archives (`extract_recursive`), each
//! returning an array of `[path, binary content]` pairs.

use magnus::{function, prelude::*, Error, RArray, RHash, RString, Ruby};
use omnizip::extraction::walker::ExtractedFile;
use omnizip::extraction::{
    extract_to_dir_with_options, StreamExtractOptions, StreamFormat,
};

// `ruby/internal/intern/load.h`: marks the extension being initialized
// Ractor-safe, so its methods are callable from non-main Ractors. The
// walker works on caller-owned buffers and keeps no shared state, so
// the flag is accurate. Must be called inside the extension's init.
//
// SAFETY: the call only flips the loader's flag for this extension.
unsafe extern "C" {
    fn rb_ext_ractor_safe(flag: bool);
}

fn error(err: impl std::fmt::Display) -> Error {
    let ruby = Ruby::get().expect("Ruby VM available in extension calls");
    Error::new(ruby.exception_runtime_error(), err.to_string())
}

fn pairs(ruby: &Ruby, out: Vec<ExtractedFile>) -> Result<RArray, Error> {
    let array = ruby.ary_new();
    for ExtractedFile { path, content } in out {
        let pair = ruby.ary_new();
        pair.push(path)?;
        pair.push(ruby.str_from_slice(&content))?;
        array.push(pair)?;
    }
    Ok(array)
}

/// The archive format of `data` (e.g. `"zip"`), or `nil`.
fn detect(data: RString) -> Option<&'static str> {
    let data = data.to_bytes();
    omnizip::extraction::detect_bytes(&data)
}

/// Extract `data` (whose file name is `source_name`) once, returning
/// `[path, content]` pairs.
fn extract(data: RString, source_name: String) -> Result<RArray, Error> {
    let data = data.to_bytes();
    let ruby = Ruby::get().expect("Ruby VM available in extension calls");
    let mut out = Vec::new();
    omnizip::extraction::walker::extract_once(&data, &source_name, 0, &mut out).map_err(error)?;
    pairs(&ruby, out)
}

/// Recursively extract `data` (whose file name is `source_name`),
/// expanding nested archives in place under their own paths.
fn extract_recursive(data: RString, source_name: String) -> Result<RArray, Error> {
    let data = data.to_bytes();
    let ruby = Ruby::get().expect("Ruby VM available in extension calls");
    let out = omnizip::extraction::walker::extract_recursive(&data, &source_name).map_err(error)?;
    pairs(&ruby, out)
}

/// Recursively extract, then keep only the files named in `names` or
/// matching the glob `filter` (explicit names win over the filter; both
/// force recursion, the Ruby `Archive#extract` selection rules).
fn extract_selected(
    data: RString,
    source_name: String,
    names: Option<Vec<String>>,
    filter: Option<String>,
) -> Result<RArray, Error> {
    let data = data.to_bytes();
    let ruby = Ruby::get().expect("Ruby VM available in extension calls");
    let out = omnizip::extraction::extract_selected(
        &data,
        &source_name,
        names.as_deref(),
        filter.as_deref(),
    )
    .map_err(error)?;
    pairs(&ruby, out)
}


/// Streaming extraction to a directory through the engine's bounded-memory
/// `extract_to_dir_with_options` API (TAR, compressed TAR wrappers,
/// single-file gzip/bzip2/zstd/xz and ZIP).
///
/// Option arguments: `buffer_size` <= 0 keeps the engine default (64 KiB);
/// each limit < 0 keeps the engine's default policy, 0 disables that
/// limit, and a positive value caps it.
fn stream_extract_to_dir(
    archive: String,
    output_dir: String,
    buffer_size: i64,
    max_total_size: i64,
    max_entry_size: i64,
    max_entry_count: i64,
    max_ratio: i64,
) -> Result<RHash, Error> {
    let mut options = StreamExtractOptions::new();
    if buffer_size > 0 {
        options = options.with_buffer_size(usize::try_from(buffer_size).unwrap_or(usize::MAX));
    }
    let mut policy = options.policy.clone();
    if max_total_size >= 0 {
        policy.max_total_size = (max_total_size > 0)
            .then(|| u64::try_from(max_total_size).unwrap_or(u64::MAX));
    }
    if max_entry_size >= 0 {
        policy.max_entry_size =
            (max_entry_size > 0).then(|| u64::try_from(max_entry_size).unwrap_or(u64::MAX));
    }
    if max_entry_count >= 0 {
        policy.max_entry_count =
            (max_entry_count > 0).then(|| u64::try_from(max_entry_count).unwrap_or(u64::MAX));
    }
    if max_ratio >= 0 {
        policy.max_ratio = (max_ratio > 0).then(|| u64::try_from(max_ratio).unwrap_or(u64::MAX));
    }
    options = options.with_policy(policy);

    let stats = extract_to_dir_with_options(&archive, &output_dir, &options).map_err(error)?;
    let hash = Ruby::get()
        .expect("Ruby VM available in extension calls")
        .hash_new();
    hash.aset("format", stream_format_name(stats.format))?;
    hash.aset("entries", stats.entries)?;
    hash.aset("files", stats.files)?;
    hash.aset("directories", stats.directories)?;
    hash.aset("symlinks", stats.symlinks)?;
    hash.aset("hard_links", stats.hard_links)?;
    hash.aset("skipped", stats.skipped)?;
    hash.aset("bytes_written", stats.bytes_written)?;
    Ok(hash)
}

fn stream_format_name(format: StreamFormat) -> &'static str {
    match format {
        StreamFormat::Tar => "tar",
        StreamFormat::TarGz => "tar_gz",
        StreamFormat::TarBz2 => "tar_bz2",
        StreamFormat::TarZst => "tar_zst",
        StreamFormat::TarXz => "tar_xz",
        StreamFormat::Gzip => "gzip",
        StreamFormat::Bzip2 => "bzip2",
        StreamFormat::Zstd => "zstd",
        StreamFormat::Xz => "xz",
        StreamFormat::Zip => "zip",
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // SAFETY: see the declaration above — runs inside this extension's init.
    unsafe { rb_ext_ractor_safe(true) };

    // Idempotent: when the Ruby omnizip gem has already defined the
    // namespace, the native surface lands under it as
    // Omnizip::Extraction::Native.
    let parent = ruby.define_module("Omnizip")?;
    let parent = parent.define_module("Extraction")?;
    let module = parent.define_module("Native")?;
    module.define_module_function("detect", function!(detect, 1))?;
    module.define_module_function("extract", function!(extract, 2))?;
    module.define_module_function("extract_recursive", function!(extract_recursive, 2))?;
    module.define_module_function("extract_selected", function!(extract_selected, 4))?;
    module.define_module_function(
        "stream_extract_to_dir",
        function!(stream_extract_to_dir, 7),
    )?;
    Ok(())
}
