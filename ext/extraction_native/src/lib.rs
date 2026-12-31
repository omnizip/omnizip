//! Magnus binding: the extraction engine as a native Ruby
//! extension. Loading the extension defines `Omnizip::Extraction::Native`:
//! detect an archive's format, extract one level (`extract`), or
//! recursively expand archives inside archives (`extract_recursive`), each
//! returning an array of `[path, binary content]` pairs.

use magnus::{function, prelude::*, Error, RArray, RString, Ruby};
use omnizip::extraction::walker::ExtractedFile;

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
    Ok(())
}
