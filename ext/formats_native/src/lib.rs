//! Magnus binding: archive format readers as a native Ruby extension.
//! `require "omnizip/formats/formats_native"` defines `Omnizip::Formats::Native` with the CAB
//! `Cabinet` class plus `Chm`, `Lit`, `Hlp` and `InstallShield` classes
//! and KWAJ / SZDD / OAB module functions.

use magnus::{function, method, prelude::*, wrap, Error, RArray, RHash, RString, Ruby};
use omnizip::cab::modifier::Modifier;
use omnizip::cab::repairer;
use omnizip::cab::structures::CompressionMethod;
use omnizip::cab::writer::{CabWriter, WriterCompression};
use omnizip::cab::Cabinet;
use omnizip::chm::writer::{ChmSection, ChmWriter};
use omnizip::chm::Chm;
use omnizip::format_support::detect::{detect_format, FormatKind};
use omnizip::format_support::validator::{ValidationLevel, Validator};
use omnizip::hlp::writer::{QuickHelpWriter, SystemFileOptions, WinHelpWriter};
use omnizip::hlp::{Hlp, WinHelpVersion};
use omnizip::installshield::{self, Compression as InstallShieldCompression, InstallShieldCabinet};
use omnizip::kwaj::{KwajCompression, KwajOptions};
use omnizip::lit::writer::LitWriter;
use omnizip::lit::Lit;
use omnizip::szdd::SzddFormat;
use omnizip::{kwaj, oab, szdd};
use omnizip::archive_core::{ArchiveWriter, NewEntry, WriteOptions};
use omnizip::sevenzip::writer::{SevenZipMethod, SevenZipWriter};
use omnizip::tar::TarStreamWriter;
use omnizip::zip::{ZipMethod, ZipStreamWriter};
use std::cell::RefCell;
use std::fs::File;
use std::path::Path;

// `ruby/internal/intern/load.h`: marks the extension being initialized
// Ractor-safe, so its classes and methods are callable from non-main
// Ractors. Every function bound below works on caller-owned buffers and
// keeps no shared state, so the flag is accurate. Must be called inside
// the extension's init function.
//
// SAFETY: the call only flips the loader's flag for this extension.
unsafe extern "C" {
    fn rb_ext_ractor_safe(flag: bool);
}

/// A parsed cabinet wrapped for Ruby.
#[wrap(class = "Omnizip::Formats::Native::Cabinet", free_immediately)]
struct RCabinet(Cabinet);

fn format_name(format: FormatKind) -> &'static str {
    match format {
        FormatKind::Cab => "cab",
        FormatKind::Chm => "chm",
        FormatKind::Hlp => "hlp",
        FormatKind::Kwaj => "kwaj",
        FormatKind::Szdd => "szdd",
        FormatKind::Lit => "lit",
        FormatKind::Oab => "oab",
        FormatKind::InstallShield => "install_shield",
        _ => "unknown",
    }
}

fn method_name(method: CompressionMethod) -> &'static str {
    match method {
        CompressionMethod::None => "none",
        CompressionMethod::MsZip => "mszip",
        CompressionMethod::Quantum => "quantum",
        CompressionMethod::Lzx => "lzx",
        CompressionMethod::Unknown(_) => "unknown",
    }
}

fn error(err: impl std::fmt::Display) -> Error {
    let ruby = Ruby::get().expect("Ruby VM available in extension calls");
    Error::new(ruby.exception_runtime_error(), err.to_string())
}

fn detect(data: RString) -> Option<&'static str> {
    let data = data.to_bytes();
    match detect_format(&data) {
        FormatKind::Cab
        | FormatKind::Chm
        | FormatKind::Hlp
        | FormatKind::Kwaj
        | FormatKind::Szdd
        | FormatKind::Lit
        | FormatKind::Oab
        | FormatKind::InstallShield => Some(format_name(detect_format(&data))),
        _ => None,
    }
}

fn parse(data: RString) -> Result<RCabinet, Error> {
    let data = data.to_bytes();
    Cabinet::parse(data.to_vec()).map(RCabinet).map_err(error)
}

fn search(data: RString) -> Result<RArray, Error> {
    let data = data.to_bytes();
    let ruby = Ruby::get().expect("Ruby VM available in extension calls");
    let array = ruby.ary_new();
    for cabinet in Cabinet::search(&data) {
        array.push(RCabinet(cabinet))?;
    }
    Ok(array)
}

impl RCabinet {
    /// Raw header fields for model bridging.
    fn set_id(&self) -> u16 {
        self.0.set_id
    }

    fn cabinet_index(&self) -> u16 {
        self.0.cabinet_index
    }

    fn cabinet_size(&self) -> u32 {
        self.0.cabinet_size
    }

    fn data_resv(&self) -> u16 {
        self.0.data_resv
    }

    /// `CFHEADER.flags` (reserve-present / prev / next cabinet bits) —
    /// the engine parses it at offset 30 but does not carry it on the
    /// Cabinet struct, so read it from the retained raw bytes.
    fn flags(&self) -> u16 {
        self.0
            .data
            .get(30..32)
            .map(|b| u16::from_le_bytes(b.try_into().expect("2 bytes")))
            .unwrap_or(0)
    }

    fn folders(&self) -> Result<RArray, Error> {
        let ruby = Ruby::get().expect("Ruby VM available in extension calls");
        let array = ruby.ary_new();
        for folder in &self.0.folders {
            let hash = ruby.hash_new();
            hash.aset("method", method_name(folder.method))?;
            hash.aset("blocks", folder.data_blocks)?;
            hash.aset("level", folder.level)?;
            hash.aset("type_compress", folder.type_compress)?;
            hash.aset("data_start", folder.data_start)?;
            array.push(hash)?;
        }
        Ok(array)
    }

    fn files(&self) -> Result<RArray, Error> {
        let ruby = Ruby::get().expect("Ruby VM available in extension calls");
        let array = ruby.ary_new();
        for file in &self.0.files {
            let hash = ruby.hash_new();
            hash.aset("name", file.name.clone())?;
            hash.aset("size", file.size)?;
            hash.aset("offset", file.folder_offset)?;
            hash.aset("folder_index", file.folder_index)?;
            hash.aset("folder", file.folder)?;
            hash.aset("attribs", file.attributes)?;
            hash.aset("date", file.date)?;
            hash.aset("time", file.time)?;
            array.push(hash)?;
        }
        Ok(array)
    }

    fn extract(&self, index: i64) -> Result<RString, Error> {
        let index =
            usize::try_from(index).map_err(|_| error(format!("negative file index {index}")))?;
        let content = self.0.extract_file(index).map_err(error)?;
        Ok(Ruby::get()
            .expect("Ruby VM available in extension calls")
            .str_from_slice(&content))
    }

    /// One folder decode for the whole cabinet: `[index, bytes]`
    /// pairs in record order (the per-file `extract` re-decodes the
    /// file's folder on every call — quadratic on multi-file folders).
    fn extract_all(&self) -> Result<RArray, Error> {
        let ruby = Ruby::get().expect("Ruby VM available in extension calls");
        let contents = self.0.extract_all().map_err(error)?;
        let array = ruby.ary_new();
        for (index, content) in contents {
            let pair = ruby.ary_new();
            pair.push(i64::try_from(index).unwrap_or(i64::MAX))?;
            pair.push(ruby.str_from_slice(&content))?;
            array.push(pair)?;
        }
        Ok(array)
    }

    fn extract_by_name(&self, name: String) -> Result<Option<RString>, Error> {
        match self.0.files.iter().position(|f| f.name == name) {
            Some(index) => {
                let content = self.0.extract_file(index).map_err(error)?;
                Ok(Some(
                    Ruby::get()
                        .expect("Ruby VM available in extension calls")
                        .str_from_slice(&content),
                ))
            }
            None => Ok(None),
        }
    }

    fn append(&self, other: &RCabinet) -> Result<RCabinet, Error> {
        self.0
            .clone()
            .append(other.0.clone())
            .map(RCabinet)
            .map_err(error)
    }

    fn prepend(&self, other: &RCabinet) -> Result<RCabinet, Error> {
        self.0
            .clone()
            .prepend(other.0.clone())
            .map(RCabinet)
            .map_err(error)
    }
}

// ---------------------------------------------------------------------------
// Validation, repair, modification — the Rust tools behind the Ruby
// Validator, Repairer and Modifier classes.
// ---------------------------------------------------------------------------

fn format_symbol(format: FormatKind) -> &'static str {
    match format {
        FormatKind::Cab => "cab",
        FormatKind::Chm => "chm",
        FormatKind::Hlp => "hlp",
        FormatKind::Kwaj => "kwaj",
        FormatKind::Szdd => "szdd",
        FormatKind::Lit => "lit",
        FormatKind::Oab => "oab",
        FormatKind::InstallShield => "installshield",
        _ => "unknown",
    }
}

fn validation_level_name(level: ValidationLevel) -> &'static str {
    match level {
        ValidationLevel::Quick => "quick",
        ValidationLevel::Standard => "standard",
        ValidationLevel::Thorough => "thorough",
    }
}

fn string_array(values: &[String]) -> Result<RArray, Error> {
    let ruby = ruby();
    let array = ruby.ary_new();
    for value in values {
        array.push(value.as_str())?;
    }
    Ok(array)
}

/// Validate archive bytes at `level` ("quick" / "standard" / "thorough"),
/// returning `{valid, format, level, errors, warnings}`.
fn validate(data: RString, level: String) -> Result<RHash, Error> {
    let level = match level.as_str() {
        "quick" => ValidationLevel::Quick,
        "standard" => ValidationLevel::Standard,
        "thorough" => ValidationLevel::Thorough,
        other => return Err(error(format!("unknown validation level `{other}`"))),
    };
    let report = Validator::with_level(data.to_bytes().to_vec(), level).validate();
    let hash = ruby().hash_new();
    hash.aset("valid", report.valid)?;
    hash.aset("level", validation_level_name(report.level))?;
    match report.format {
        Some(format) => hash.aset("format", format_symbol(format))?,
        None => hash.aset("format", ruby().qnil())?,
    }
    hash.aset("errors", string_array(&report.errors)?)?;
    hash.aset("warnings", string_array(&report.warnings)?)?;
    Ok(hash)
}

fn repair_stats_hash(stats: &repairer::RepairStats) -> Result<RHash, Error> {
    let hash = ruby().hash_new();
    hash.aset("recovered", stats.recovered)?;
    hash.aset("failed", stats.failed)?;
    hash.aset("partial", stats.partial)?;
    Ok(hash)
}

/// Salvage recoverable files from a possibly corrupted CAB:
/// `{stats: {recovered, failed, partial}, files: [[name, content], ...]}`.
fn salvage_cab(data: RString) -> Result<RHash, Error> {
    let report = repairer::salvage_cab(&data.to_bytes());
    let ruby = ruby();
    let hash = ruby.hash_new();
    hash.aset("stats", repair_stats_hash(&report.stats)?)?;
    let files = ruby.ary_new();
    for (name, content) in &report.files {
        let pair = ruby.ary_new();
        pair.push(name.as_str())?;
        pair.push(bytes_string(content))?;
        files.push(pair)?;
    }
    hash.aset("files", files)?;
    Ok(hash)
}

/// Repair a CAB by salvaging whole files and rebuilding an MSZIP cabinet:
/// `{success, stats, recovered_files, output, error}`.
fn repair_cab(data: RString, skip_corrupted: bool) -> Result<RHash, Error> {
    let report = repairer::repair_cab(&data.to_bytes(), skip_corrupted);
    let hash = ruby().hash_new();
    hash.aset("success", report.success)?;
    hash.aset("stats", repair_stats_hash(&report.stats)?)?;
    hash.aset("recovered_files", string_array(&report.recovered_files)?)?;
    match &report.repaired_bytes {
        Some(bytes) => hash.aset("output", bytes_string(bytes))?,
        None => hash.aset("output", ruby().qnil())?,
    }
    match &report.error {
        Some(message) => hash.aset("error", message.as_str())?,
        None => hash.aset("error", ruby().qnil())?,
    }
    Ok(hash)
}

/// Queues modifications against CAB bytes and rebuilds the cabinet
/// (the Rust twin of `Omnizip::Formats::Modifier`).
#[wrap(class = "Omnizip::Formats::Native::Modifier", free_immediately)]
struct RModifier(RefCell<Modifier>);

impl RModifier {
    fn new(data: RString) -> Self {
        Self(RefCell::new(Modifier::new(data.to_bytes().to_vec())))
    }

    fn add_file(&self, name: String, data: RString) {
        self.0.borrow_mut().add_file(name, data.to_bytes().to_vec());
    }

    fn update_file(&self, name: String, data: RString) {
        self.0
            .borrow_mut()
            .update_file(name, data.to_bytes().to_vec());
    }

    fn remove_file(&self, name: String) {
        self.0.borrow_mut().remove_file(name);
    }

    fn rename_file(&self, old_name: String, new_name: String) {
        self.0.borrow_mut().rename_file(old_name, new_name);
    }

    fn save(&self) -> Result<RHash, Error> {
        let report = self.0.borrow().save();
        let hash = ruby().hash_new();
        hash.aset("success", report.success)?;
        hash.aset("added", report.added)?;
        hash.aset("updated", report.updated)?;
        hash.aset("removed", report.removed)?;
        hash.aset("renamed", report.renamed)?;
        if report.success {
            hash.aset("output", bytes_string(&report.output))?;
        } else {
            hash.aset("output", ruby().qnil())?;
        }
        match &report.error {
            Some(message) => hash.aset("error", message.as_str())?,
            None => hash.aset("error", ruby().qnil())?,
        }
        Ok(hash)
    }
}

// ---------------------------------------------------------------------------
// Writers — the Rust twins of the Ruby format compressors.
// ---------------------------------------------------------------------------

/// CAB writer (single folder, single cabinet).
#[wrap(class = "Omnizip::Formats::Native::CabWriter", free_immediately)]
struct RCabWriter(RefCell<CabWriter>);

impl RCabWriter {
    fn new() -> Self {
        Self(RefCell::new(CabWriter::new()))
    }

    fn set_compression(&self, compression: String) -> Result<(), Error> {
        let value = match compression.as_str() {
            "none" => WriterCompression::None,
            "mszip" => WriterCompression::MsZip,
            "lzx" => WriterCompression::Lzx,
            "quantum" => WriterCompression::Quantum,
            other => return Err(error(format!("unknown CAB compression `{other}`"))),
        };
        self.0.borrow_mut().set_compression(value);
        Ok(())
    }

    fn set_set_id(&self, set_id: u16) {
        self.0.borrow_mut().set_set_id(set_id);
    }

    fn set_cabinet_index(&self, cabinet_index: u16) {
        self.0.borrow_mut().set_cabinet_index(cabinet_index);
    }

    fn add_file(&self, name: String, data: RString) {
        self.0.borrow_mut().add_file(name, data.to_bytes().to_vec());
    }

    fn add_file_with_metadata(
        &self,
        name: String,
        data: RString,
        attributes: u16,
        date: u16,
        time: u16,
    ) {
        self.0.borrow_mut().add_file_with_metadata(
            name,
            data.to_bytes().to_vec(),
            attributes,
            date,
            time,
        );
    }

    fn build(&self) -> Result<RString, Error> {
        let bytes = self.0.borrow().build().map_err(error)?;
        Ok(bytes_string(&bytes))
    }
}

/// CHM writer.
#[wrap(class = "Omnizip::Formats::Native::ChmWriter", free_immediately)]
struct RChmWriter(RefCell<ChmWriter>);

impl RChmWriter {
    fn new() -> Self {
        Self(RefCell::new(ChmWriter::new()))
    }

    fn set_timestamp(&self, timestamp: u32) {
        self.0.borrow_mut().set_timestamp(timestamp);
    }

    fn set_language_id(&self, language_id: u32) {
        self.0.borrow_mut().set_language_id(language_id);
    }

    fn set_window_bits(&self, window_bits: u32) {
        self.0.borrow_mut().set_window_bits(window_bits);
    }

    fn add_file(&self, name: String, data: RString) {
        self.0.borrow_mut().add_file(name, data.to_bytes().to_vec());
    }

    fn add_file_with_section(
        &self,
        name: String,
        data: RString,
        section: String,
    ) -> Result<(), Error> {
        let section = match section.as_str() {
            "compressed" => ChmSection::Compressed,
            "uncompressed" => ChmSection::Uncompressed,
            other => return Err(error(format!("unknown CHM section `{other}`"))),
        };
        self.0
            .borrow_mut()
            .add_file_with_section(name, data.to_bytes().to_vec(), section);
        Ok(())
    }

    fn build(&self) -> Result<RString, Error> {
        let bytes = self.0.borrow().build().map_err(error)?;
        Ok(bytes_string(&bytes))
    }
}

/// LIT writer.
#[wrap(class = "Omnizip::Formats::Native::LitWriter", free_immediately)]
struct RLitWriter(RefCell<LitWriter>);

impl RLitWriter {
    fn new() -> Self {
        Self(RefCell::new(LitWriter::new()))
    }

    fn set_version(&self, version: u32) {
        self.0.borrow_mut().set_version(version);
    }

    fn set_language_id(&self, language_id: u32) {
        self.0.borrow_mut().set_language_id(language_id);
    }

    fn set_creator_id(&self, creator_id: u32) {
        self.0.borrow_mut().set_creator_id(creator_id);
    }

    fn set_timestamp(&self, timestamp: u32) {
        self.0.borrow_mut().set_timestamp(timestamp);
    }

    fn set_header_guid(&self, guid: RString) -> Result<(), Error> {
        let bytes = guid.to_bytes();
        let array: [u8; 16] = bytes
            .as_ref()
            .try_into()
            .map_err(|_| error(format!("header GUID must be 16 bytes, got {}", bytes.len())))?;
        self.0.borrow_mut().set_header_guid(array);
        Ok(())
    }

    fn add_file(&self, lit_path: String, data: RString) {
        self.0
            .borrow_mut()
            .add_file(lit_path, data.to_bytes().to_vec());
    }

    fn build(&self) -> Result<RString, Error> {
        let bytes = self.0.borrow().build().map_err(error)?;
        Ok(bytes_string(&bytes))
    }
}

/// QuickHelp (`.HLP`) writer.
#[wrap(class = "Omnizip::Formats::Native::QuickHelpWriter", free_immediately)]
struct RQuickHelpWriter(RefCell<QuickHelpWriter>);

impl RQuickHelpWriter {
    fn new() -> Self {
        Self(RefCell::new(QuickHelpWriter::new()))
    }

    fn set_version(&self, version: u16) {
        self.0.borrow_mut().set_version(version);
    }

    fn set_database_name(&self, name: String) {
        self.0.borrow_mut().set_database_name(name);
    }

    fn set_control_character(&self, value: i64) -> Result<(), Error> {
        let control = u8::try_from(value)
            .map_err(|_| error(format!("control character out of range: {value}")))?;
        self.0.borrow_mut().set_control_character(control);
        Ok(())
    }

    fn set_case_sensitive(&self, case_sensitive: bool) {
        self.0.borrow_mut().set_case_sensitive(case_sensitive);
    }

    fn add_topic(&self, context: String, data: RString) {
        self.0
            .borrow_mut()
            .add_topic(context, data.to_bytes().to_vec());
    }

    fn add_topic_with_compression(&self, context: String, data: RString, compress: bool) {
        self.0
            .borrow_mut()
            .add_topic_with_compression(context, data.to_bytes().to_vec(), compress);
    }

    fn build(&self) -> Result<RString, Error> {
        let bytes = self.0.borrow().build().map_err(error)?;
        Ok(bytes_string(&bytes))
    }
}

/// WinHelp 3.x/4.x writer.
#[wrap(class = "Omnizip::Formats::Native::WinHelpWriter", free_immediately)]
struct RWinHelpWriter(RefCell<WinHelpWriter>);

impl RWinHelpWriter {
    fn new() -> Self {
        Self(RefCell::new(WinHelpWriter::new()))
    }

    fn set_version(&self, version: String) -> Result<(), Error> {
        let value = match version.as_str() {
            "winhelp3" | "v3" => WinHelpVersion::V3,
            "winhelp4" | "v4" => WinHelpVersion::V4,
            other => return Err(error(format!("unknown WinHelp version `{other}`"))),
        };
        self.0.borrow_mut().set_version(value);
        Ok(())
    }

    fn add_internal_file(&self, name: String, data: RString) {
        self.0
            .borrow_mut()
            .add_internal_file(name, data.to_bytes().to_vec());
    }

    fn add_system_file(
        &self,
        title: Option<String>,
        copyright: Option<String>,
        contents: Option<String>,
    ) {
        let mut options = SystemFileOptions::new();
        if let Some(title) = title {
            options = options.title(title);
        }
        if let Some(copyright) = copyright {
            options = options.copyright(copyright);
        }
        if let Some(contents) = contents {
            options = options.contents(contents);
        }
        self.0.borrow_mut().add_system_file(options);
    }

    fn add_topic_file(&self, topics: Vec<String>, compress: bool) {
        self.0
            .borrow_mut()
            .add_topic_file_with_compression(topics, compress);
    }

    fn build(&self) -> Result<RString, Error> {
        let bytes = self.0.borrow().build().map_err(error)?;
        Ok(bytes_string(&bytes))
    }
}

fn szdd_compress(
    data: RString,
    format: String,
    missing_char: Option<i64>,
) -> Result<RString, Error> {
    let format = match format.as_str() {
        "normal" => SzddFormat::Normal,
        "qbasic" => SzddFormat::QBasic,
        other => return Err(error(format!("unknown SZDD format `{other}`"))),
    };
    let missing = match missing_char {
        Some(value) => Some(
            u8::try_from(value)
                .map_err(|_| error(format!("missing_char out of range: {value}")))?,
        ),
        None => None,
    };
    let bytes = szdd::compress(&data.to_bytes(), format, missing).map_err(error)?;
    Ok(bytes_string(&bytes))
}

fn kwaj_compress(
    data: RString,
    compression: String,
    include_length: bool,
    filename: Option<String>,
    extra_data: Option<RString>,
) -> Result<RString, Error> {
    let compression = match compression.as_str() {
        "none" => KwajCompression::None,
        "xor" => KwajCompression::Xor,
        "szdd" => KwajCompression::Szdd,
        other => return Err(error(format!("unsupported KWAJ compression `{other}`"))),
    };
    let options = KwajOptions {
        compression,
        include_length,
        filename,
        extra_data: extra_data.map(|value| value.to_bytes().to_vec()),
    };
    let bytes = kwaj::compress(&data.to_bytes(), &options).map_err(error)?;
    Ok(bytes_string(&bytes))
}

fn oab_compress_full(data: RString, block_size: i64) -> Result<RString, Error> {
    let block_size = usize::try_from(block_size)
        .map_err(|_| error(format!("OAB block size out of range: {block_size}")))?;
    let bytes = oab::compress_full(&data.to_bytes(), block_size).map_err(error)?;
    Ok(bytes_string(&bytes))
}

fn oab_compress_incremental(
    target: RString,
    base: RString,
    block_size: i64,
) -> Result<RString, Error> {
    let block_size = usize::try_from(block_size)
        .map_err(|_| error(format!("OAB block size out of range: {block_size}")))?;
    let bytes = oab::compress_incremental(&target.to_bytes(), &base.to_bytes(), block_size)
        .map_err(error)?;
    Ok(bytes_string(&bytes))
}


// ---------------------------------------------------------------------------
// Bounded-memory streaming writers (engine 0.21.169 TarStreamWriter /
// ZipStreamWriter) and the deterministic 7z writer.
// ---------------------------------------------------------------------------

fn entry_options(mtime: i64, mode: i64) -> WriteOptions {
    let mut options = WriteOptions::deterministic();
    if mtime > 0 {
        options.mtime = mtime as u64;
    }
    if mode > 0 {
        options.file_mode = (mode as u32) & 0o7777;
    }
    options
}

fn read_size(path: &Path) -> Result<u64, Error> {
    let meta = std::fs::metadata(path).map_err(error)?;
    if meta.is_dir() {
        return Err(error(format!("source path is a directory: {}", path.display())));
    }
    Ok(meta.len())
}

/// Native `ZipStreamWriter`: streams entry bodies from source files
/// straight into a seekable ZIP sink (fixed 64 KiB copy buffer, no entry
/// body retained in memory).
#[wrap(class = "Omnizip::Formats::Native::ZipStreamWriter", free_immediately)]
struct RZipStreamWriter(RefCell<Option<ZipStreamWriter<File>>>);

impl RZipStreamWriter {
    fn create(path: String, compression: String) -> Result<Self, Error> {
        let writer = ZipStreamWriter::create(Path::new(&path)).map_err(error)?;
        let writer = match compression.as_str() {
            "" | "deflate" => writer,
            "store" | "none" => writer.with_method(ZipMethod::Store),
            other => {
                return Err(error(format!(
                    "unsupported ZIP streaming method `{other}` (store or deflate)"
                )));
            }
        };
        Ok(Self(RefCell::new(Some(writer))))
    }

    fn add_file(&self, name: String, source_path: String, mtime: i64, mode: i64) -> Result<(), Error> {
        let path = Path::new(&source_path);
        let size = read_size(path)?;
        let mut file = File::open(path).map_err(error)?;
        let options = entry_options(mtime, mode);
        let entry = NewEntry::file(name, &options);
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("ZIP stream writer has been closed"))?;
        writer
            .add_file_stream(&entry, size, &mut file, &options)
            .map_err(error)
    }

    fn add_data(&self, name: String, data: RString, mtime: i64) -> Result<(), Error> {
        let options = entry_options(mtime, 0);
        let entry = NewEntry::file(name, &options);
        let bytes = data.to_bytes();
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("ZIP stream writer has been closed"))?;
        writer
            .add_file(&entry, bytes.as_ref(), &options)
            .map_err(error)
    }

    fn add_directory(&self, name: String, mtime: i64, mode: i64) -> Result<(), Error> {
        let mut options = entry_options(mtime, mode);
        if mode > 0 {
            options.dir_mode = (mode as u32) & 0o7777;
        }
        let entry = NewEntry::directory(name, &options);
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("ZIP stream writer has been closed"))?;
        writer.add_directory(&entry, &options).map_err(error)
    }

    fn finish(&self) -> Result<(), Error> {
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("ZIP stream writer has been closed"))?;
        writer.finish().map_err(error)
    }
}

/// Native `TarStreamWriter`: writes each header/body/padding directly to
/// the output file (memory independent of archive size).
#[wrap(class = "Omnizip::Formats::Native::TarStreamWriter", free_immediately)]
struct RTarStreamWriter(RefCell<Option<TarStreamWriter<File>>>);

impl RTarStreamWriter {
    fn create(path: String) -> Result<Self, Error> {
        let writer = TarStreamWriter::create(Path::new(&path)).map_err(error)?;
        Ok(Self(RefCell::new(Some(writer))))
    }

    fn add_file(&self, name: String, source_path: String, mtime: i64, mode: i64) -> Result<(), Error> {
        let path = Path::new(&source_path);
        let size = read_size(path)?;
        let mut file = File::open(path).map_err(error)?;
        let options = entry_options(mtime, mode);
        let entry = NewEntry::file(name, &options);
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("TAR stream writer has been closed"))?;
        writer
            .add_file_stream(&entry, size, &mut file, &options)
            .map_err(error)
    }

    fn add_data(&self, name: String, data: RString, mtime: i64) -> Result<(), Error> {
        let options = entry_options(mtime, 0);
        let entry = NewEntry::file(name, &options);
        let bytes = data.to_bytes();
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("TAR stream writer has been closed"))?;
        writer
            .add_file(&entry, bytes.as_ref(), &options)
            .map_err(error)
    }

    fn add_directory(&self, name: String, mtime: i64, mode: i64) -> Result<(), Error> {
        let mut options = entry_options(mtime, mode);
        if mode > 0 {
            options.dir_mode = (mode as u32) & 0o7777;
        }
        let entry = NewEntry::directory(name, &options);
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("TAR stream writer has been closed"))?;
        writer.add_directory(&entry, &options).map_err(error)
    }

    fn finish(&self) -> Result<(), Error> {
        let mut guard = self.0.borrow_mut();
        let writer = guard
            .as_mut()
            .ok_or_else(|| error("TAR stream writer has been closed"))?;
        writer.finish().map_err(error)
    }
}

/// Native deterministic 7z writer (engine `SevenZipWriter`). The engine
/// materializes the archive in memory, so this is the documented
/// one-shot fallback for 7z output; callers spill inputs on disk first.
#[wrap(class = "Omnizip::Formats::Native::SevenZipWriter", free_immediately)]
struct RSevenZipWriter {
    inner: RefCell<SevenZipWriter>,
    output_path: String,
    method: SevenZipMethod,
    finished: RefCell<bool>,
}

impl RSevenZipWriter {
    fn create(output_path: String, method: String) -> Result<Self, Error> {
        let parsed = match method.as_str() {
            "" | "lzma2" | "lzma" => SevenZipMethod::Lzma2,
            "copy" | "store" | "none" => SevenZipMethod::Copy,
            "deflate" => SevenZipMethod::Deflate,
            "bzip2" => SevenZipMethod::Bzip2,
            "ppmd" | "ppmd7" => SevenZipMethod::Ppmd,
            other => {
                return Err(error(format!("unsupported 7z streaming method `{other}`")));
            }
        };
        let mut writer = SevenZipWriter::new(parsed);
        writer = writer.with_solid(false);
        Ok(Self {
            inner: RefCell::new(writer),
            output_path,
            method: parsed,
            finished: RefCell::new(false),
        })
    }

    fn ensure_open(&self) -> Result<(), Error> {
        if *self.finished.borrow() {
            return Err(error("7z writer has already finished"));
        }
        Ok(())
    }

    fn add_file(&self, name: String, source_path: String, mtime: i64, mode: i64) -> Result<(), Error> {
        self.ensure_open()?;
        let data = std::fs::read(Path::new(&source_path)).map_err(error)?;
        let options = entry_options(mtime, mode);
        let entry = NewEntry::file(name, &options);
        self.inner
            .borrow_mut()
            .add_file(&entry, &data, &options)
            .map_err(error)
    }

    fn add_data(&self, name: String, data: RString, mtime: i64, _mode: i64) -> Result<(), Error> {
        self.ensure_open()?;
        let options = entry_options(mtime, 0);
        let entry = NewEntry::file(name, &options);
        let bytes = data.to_bytes();
        self.inner
            .borrow_mut()
            .add_file(&entry, bytes.as_ref(), &options)
            .map_err(error)
    }

    fn add_directory(&self, name: String, mtime: i64, mode: i64) -> Result<(), Error> {
        self.ensure_open()?;
        let mut options = entry_options(mtime, mode);
        if mode > 0 {
            options.dir_mode = (mode as u32) & 0o7777;
        }
        let entry = NewEntry::directory(name, &options);
        self.inner
            .borrow_mut()
            .add_directory(&entry, &options)
            .map_err(error)
    }

    fn finish(&self) -> Result<i64, Error> {
        self.ensure_open()?;
        let options = WriteOptions::deterministic();
        let bytes = self
            .inner
            .borrow_mut()
            .finish_bytes(&options)
            .map_err(error)?;
        std::fs::write(Path::new(&self.output_path), &bytes).map_err(error)?;
        *self.finished.borrow_mut() = true;
        Ok(bytes.len() as i64)
    }

    fn method(&self) -> &'static str {
        match self.method {
            SevenZipMethod::Copy => "copy",
            SevenZipMethod::Deflate => "deflate",
            SevenZipMethod::Bzip2 => "bzip2",
            SevenZipMethod::Lzma2 => "lzma2",
            SevenZipMethod::Ppmd => "ppmd",
        }
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // SAFETY: see the declaration above — runs inside this extension's init.
    unsafe { rb_ext_ractor_safe(true) };

    // Idempotent: when the Ruby omnizip gem has already defined the
    // namespace, the native surface lands under it as
    // Omnizip::Formats::Native.
    let parent = ruby.define_module("Omnizip")?;
    let parent = parent.define_module("Formats")?;
    let module = parent.define_module("Native")?;
    module.define_module_function("detect", function!(detect, 1))?;
    module.define_module_function("parse", function!(parse, 1))?;
    module.define_module_function("search", function!(search, 1))?;

    let cabinet = module.define_class("Cabinet", ruby.class_object())?;
    cabinet.define_method("set_id", method!(RCabinet::set_id, 0))?;
    cabinet.define_method("cabinet_index", method!(RCabinet::cabinet_index, 0))?;
    cabinet.define_method("cabinet_size", method!(RCabinet::cabinet_size, 0))?;
    cabinet.define_method("data_resv", method!(RCabinet::data_resv, 0))?;
    cabinet.define_method("flags", method!(RCabinet::flags, 0))?;
    cabinet.define_method("folders", method!(RCabinet::folders, 0))?;
    cabinet.define_method("files", method!(RCabinet::files, 0))?;
    cabinet.define_method("extract", method!(RCabinet::extract, 1))?;
    cabinet.define_method("extract_all", method!(RCabinet::extract_all, 0))?;
    cabinet.define_method("extract_by_name", method!(RCabinet::extract_by_name, 1))?;
    cabinet.define_method("append", method!(RCabinet::append, 1))?;
    cabinet.define_method("prepend", method!(RCabinet::prepend, 1))?;

    module.define_module_function("kwaj_parse", function!(kwaj_parse, 1))?;
    module.define_module_function("kwaj_extract", function!(kwaj_extract, 1))?;
    module.define_module_function("szdd_parse", function!(szdd_parse, 1))?;
    module.define_module_function("szdd_extract", function!(szdd_extract, 1))?;
    module.define_module_function("oab_decompress_full", function!(oab_decompress_full, 1))?;
    module.define_module_function(
        "oab_decompress_incremental",
        function!(oab_decompress_incremental, 2),
    )?;

    let chm = module.define_class("Chm", ruby.class_object())?;
    chm.define_singleton_method("parse", function!(chm_parse, 1))?;
    chm.define_method("version", method!(RChm::version, 0))?;
    chm.define_method("timestamp", method!(RChm::timestamp, 0))?;
    chm.define_method("language", method!(RChm::language, 0))?;
    chm.define_method("length", method!(RChm::length, 0))?;
    chm.define_method("dir_offset", method!(RChm::dir_offset, 0))?;
    chm.define_method("chunk_size", method!(RChm::chunk_size, 0))?;
    chm.define_method("density", method!(RChm::density, 0))?;
    chm.define_method("depth", method!(RChm::depth, 0))?;
    chm.define_method("index_root", method!(RChm::index_root, 0))?;
    chm.define_method("first_pmgl", method!(RChm::first_pmgl, 0))?;
    chm.define_method("last_pmgl", method!(RChm::last_pmgl, 0))?;
    chm.define_method("num_chunks", method!(RChm::num_chunks, 0))?;
    chm.define_method("sec0_offset", method!(RChm::sec0_offset, 0))?;
    chm.define_method("files", method!(RChm::files, 0))?;
    chm.define_method("system_files", method!(RChm::system_files, 0))?;
    chm.define_method("extract", method!(RChm::extract, 1))?;
    chm.define_method("extract_all", method!(RChm::extract_all, 0))?;

    let lit = module.define_class("Lit", ruby.class_object())?;
    lit.define_singleton_method("parse", function!(lit_parse, 1))?;
    lit.define_method("version", method!(RLit::version, 0))?;
    lit.define_method("header_guid", method!(RLit::header_guid, 0))?;
    lit.define_method("content_offset", method!(RLit::content_offset, 0))?;
    lit.define_method("drm_level", method!(RLit::drm_level, 0))?;
    lit.define_method(
        "directory_num_chunks",
        method!(RLit::directory_num_chunks, 0),
    )?;
    lit.define_method(
        "directory_chunk_size",
        method!(RLit::directory_chunk_size, 0),
    )?;
    lit.define_method("directory_entries", method!(RLit::directory_entries, 0))?;
    lit.define_method("files", method!(RLit::files, 1))?;
    lit.define_method("sections", method!(RLit::sections, 0))?;
    lit.define_method("manifest", method!(RLit::manifest, 0))?;
    lit.define_method("extract", method!(RLit::extract, 1))?;
    lit.define_method("section_data", method!(RLit::section_data, 1))?;

    let hlp = module.define_class("Hlp", ruby.class_object())?;
    hlp.define_singleton_method("parse", function!(hlp_parse, 1))?;
    hlp.define_method("format_name", method!(RHlp::format_name, 0))?;
    hlp.define_method("files", method!(RHlp::files, 0))?;
    hlp.define_method("extract", method!(RHlp::extract, 1))?;
    hlp.define_method("extract_all", method!(RHlp::extract_all, 0))?;
    hlp.define_method("topic_count", method!(RHlp::topic_count, 0))?;
    hlp.define_method("topic_text", method!(RHlp::topic_text, 1))?;
    hlp.define_method("quickhelp_info", method!(RHlp::quickhelp_info, 0))?;
    hlp.define_method("winhelp_info", method!(RHlp::winhelp_info, 0))?;

    let is = module.define_class("InstallShield", ruby.class_object())?;
    is.define_singleton_method("open", function!(installshield_open, 1))?;
    is.define_singleton_method("parse", function!(installshield_parse, 1))?;
    is.define_method("version", method!(RInstallShield::version, 0))?;
    is.define_method("volume_info", method!(RInstallShield::volume_info, 0))?;
    is.define_method(
        "cab_descriptor_offset",
        method!(RInstallShield::cab_descriptor_offset, 0),
    )?;
    is.define_method(
        "cab_descriptor_size",
        method!(RInstallShield::cab_descriptor_size, 0),
    )?;
    is.define_method("raw_file_count", method!(RInstallShield::raw_file_count, 0))?;
    is.define_method("file_count", method!(RInstallShield::file_count, 0))?;
    is.define_method("total_size", method!(RInstallShield::total_size, 0))?;
    is.define_method("major_version", method!(RInstallShield::major_version, 0))?;
    is.define_method(
        "component_file_groups",
        method!(RInstallShield::component_file_groups, 0),
    )?;
    is.define_method("directories", method!(RInstallShield::directories, 0))?;
    is.define_method("components", method!(RInstallShield::components, 0))?;
    is.define_method("file_groups", method!(RInstallShield::file_groups, 0))?;
    is.define_method("volume_count", method!(RInstallShield::volume_count, 0))?;
    is.define_method("files", method!(RInstallShield::files, 0))?;
    is.define_method("extract_file", method!(RInstallShield::extract_file, 2))?;
    is.define_method(
        "extract_file_with",
        method!(RInstallShield::extract_file_with, 3),
    )?;
    is.define_method("extract_all", method!(RInstallShield::extract_all, 1))?;
    is.define_method(
        "extract_all_with",
        method!(RInstallShield::extract_all_with, 2),
    )?;
    is.define_method("test_file", method!(RInstallShield::test_file, 1))?;
    is.define_method("test_file_with", method!(RInstallShield::test_file_with, 2))?;
    is.define_method("test_all", method!(RInstallShield::test_all, 0))?;

    module.define_module_function("validate", function!(validate, 2))?;
    module.define_module_function("salvage_cab", function!(salvage_cab, 1))?;
    module.define_module_function("repair_cab", function!(repair_cab, 2))?;

    let zip_stream = module.define_class("ZipStreamWriter", ruby.class_object())?;
    zip_stream.define_singleton_method("create", function!(RZipStreamWriter::create, 2))?;
    zip_stream.define_method("add_file", method!(RZipStreamWriter::add_file, 4))?;
    zip_stream.define_method("add_data", method!(RZipStreamWriter::add_data, 3))?;
    zip_stream.define_method("add_directory", method!(RZipStreamWriter::add_directory, 3))?;
    zip_stream.define_method("finish", method!(RZipStreamWriter::finish, 0))?;

    let tar_stream = module.define_class("TarStreamWriter", ruby.class_object())?;
    tar_stream.define_singleton_method("create", function!(RTarStreamWriter::create, 1))?;
    tar_stream.define_method("add_file", method!(RTarStreamWriter::add_file, 4))?;
    tar_stream.define_method("add_data", method!(RTarStreamWriter::add_data, 3))?;
    tar_stream.define_method("add_directory", method!(RTarStreamWriter::add_directory, 3))?;
    tar_stream.define_method("finish", method!(RTarStreamWriter::finish, 0))?;

    let seven_zip_stream = module.define_class("SevenZipWriter", ruby.class_object())?;
    seven_zip_stream.define_singleton_method(
        "create",
        function!(RSevenZipWriter::create, 2),
    )?;
    seven_zip_stream.define_method("add_file", method!(RSevenZipWriter::add_file, 4))?;
    seven_zip_stream.define_method("add_data", method!(RSevenZipWriter::add_data, 4))?;
    seven_zip_stream.define_method("add_directory", method!(RSevenZipWriter::add_directory, 3))?;
    seven_zip_stream.define_method("finish", method!(RSevenZipWriter::finish, 0))?;
    seven_zip_stream.define_method("method", method!(RSevenZipWriter::method, 0))?;

    let modifier = module.define_class("Modifier", ruby.class_object())?;
    modifier.define_singleton_method("new", function!(RModifier::new, 1))?;
    modifier.define_method("add_file", method!(RModifier::add_file, 2))?;
    modifier.define_method("update_file", method!(RModifier::update_file, 2))?;
    modifier.define_method("remove_file", method!(RModifier::remove_file, 1))?;
    modifier.define_method("rename_file", method!(RModifier::rename_file, 2))?;
    modifier.define_method("save", method!(RModifier::save, 0))?;

    let cab_writer = module.define_class("CabWriter", ruby.class_object())?;
    cab_writer.define_singleton_method("new", function!(RCabWriter::new, 0))?;
    cab_writer.define_method("set_compression", method!(RCabWriter::set_compression, 1))?;
    cab_writer.define_method("set_set_id", method!(RCabWriter::set_set_id, 1))?;
    cab_writer.define_method(
        "set_cabinet_index",
        method!(RCabWriter::set_cabinet_index, 1),
    )?;
    cab_writer.define_method("add_file", method!(RCabWriter::add_file, 2))?;
    cab_writer.define_method(
        "add_file_with_metadata",
        method!(RCabWriter::add_file_with_metadata, 5),
    )?;
    cab_writer.define_method("build", method!(RCabWriter::build, 0))?;

    let chm_writer = module.define_class("ChmWriter", ruby.class_object())?;
    chm_writer.define_singleton_method("new", function!(RChmWriter::new, 0))?;
    chm_writer.define_method("set_timestamp", method!(RChmWriter::set_timestamp, 1))?;
    chm_writer.define_method("set_language_id", method!(RChmWriter::set_language_id, 1))?;
    chm_writer.define_method("set_window_bits", method!(RChmWriter::set_window_bits, 1))?;
    chm_writer.define_method("add_file", method!(RChmWriter::add_file, 2))?;
    chm_writer.define_method(
        "add_file_with_section",
        method!(RChmWriter::add_file_with_section, 3),
    )?;
    chm_writer.define_method("build", method!(RChmWriter::build, 0))?;

    let lit_writer = module.define_class("LitWriter", ruby.class_object())?;
    lit_writer.define_singleton_method("new", function!(RLitWriter::new, 0))?;
    lit_writer.define_method("set_version", method!(RLitWriter::set_version, 1))?;
    lit_writer.define_method("set_language_id", method!(RLitWriter::set_language_id, 1))?;
    lit_writer.define_method("set_creator_id", method!(RLitWriter::set_creator_id, 1))?;
    lit_writer.define_method("set_timestamp", method!(RLitWriter::set_timestamp, 1))?;
    lit_writer.define_method("set_header_guid", method!(RLitWriter::set_header_guid, 1))?;
    lit_writer.define_method("add_file", method!(RLitWriter::add_file, 2))?;
    lit_writer.define_method("build", method!(RLitWriter::build, 0))?;

    let quickhelp_writer = module.define_class("QuickHelpWriter", ruby.class_object())?;
    quickhelp_writer.define_singleton_method("new", function!(RQuickHelpWriter::new, 0))?;
    quickhelp_writer.define_method("set_version", method!(RQuickHelpWriter::set_version, 1))?;
    quickhelp_writer.define_method(
        "set_database_name",
        method!(RQuickHelpWriter::set_database_name, 1),
    )?;
    quickhelp_writer.define_method(
        "set_control_character",
        method!(RQuickHelpWriter::set_control_character, 1),
    )?;
    quickhelp_writer.define_method(
        "set_case_sensitive",
        method!(RQuickHelpWriter::set_case_sensitive, 1),
    )?;
    quickhelp_writer.define_method("add_topic", method!(RQuickHelpWriter::add_topic, 2))?;
    quickhelp_writer.define_method(
        "add_topic_with_compression",
        method!(RQuickHelpWriter::add_topic_with_compression, 3),
    )?;
    quickhelp_writer.define_method("build", method!(RQuickHelpWriter::build, 0))?;

    let winhelp_writer = module.define_class("WinHelpWriter", ruby.class_object())?;
    winhelp_writer.define_singleton_method("new", function!(RWinHelpWriter::new, 0))?;
    winhelp_writer.define_method("set_version", method!(RWinHelpWriter::set_version, 1))?;
    winhelp_writer.define_method(
        "add_internal_file",
        method!(RWinHelpWriter::add_internal_file, 2),
    )?;
    winhelp_writer.define_method(
        "add_system_file",
        method!(RWinHelpWriter::add_system_file, 3),
    )?;
    winhelp_writer.define_method("add_topic_file", method!(RWinHelpWriter::add_topic_file, 2))?;
    winhelp_writer.define_method("build", method!(RWinHelpWriter::build, 0))?;

    module.define_module_function("szdd_compress", function!(szdd_compress, 3))?;
    module.define_module_function("kwaj_compress", function!(kwaj_compress, 5))?;
    module.define_module_function("oab_compress_full", function!(oab_compress_full, 2))?;
    module.define_module_function(
        "oab_compress_incremental",
        function!(oab_compress_incremental, 3),
    )?;
    Ok(())
}

fn ruby() -> Ruby {
    Ruby::get().expect("Ruby VM available in extension calls")
}

fn bytes_string(data: &[u8]) -> RString {
    ruby().str_from_slice(data)
}

fn index_from(value: i64) -> Result<usize, Error> {
    usize::try_from(value).map_err(|_| error(format!("negative index {value}")))
}

fn failure_array(failures: Vec<omnizip::installshield::FileFailure>) -> Result<RArray, Error> {
    let array = ruby().ary_new();
    for failure in failures {
        let hash = ruby().hash_new();
        hash.aset("index", failure.file_index)?;
        hash.aset("error", failure.error.to_string())?;
        array.push(hash)?;
    }
    Ok(array)
}

// ---------------------------------------------------------------------------
// CHM
// ---------------------------------------------------------------------------

/// A parsed CHM (ITSF) archive.
#[wrap(class = "Omnizip::Formats::Native::Chm", free_immediately)]
struct RChm(Chm);

fn chm_parse(data: RString) -> Result<RChm, Error> {
    Chm::parse(data.to_bytes().to_vec())
        .map(RChm)
        .map_err(error)
}

fn chm_file_array(entries: &[omnizip::chm::ChmFile]) -> Result<RArray, Error> {
    let array = ruby().ary_new();
    for file in entries {
        let hash = ruby().hash_new();
        hash.aset("name", file.filename.clone())?;
        hash.aset("size", file.length)?;
        hash.aset("section", file.section)?;
        hash.aset("offset", file.offset)?;
        array.push(hash)?;
    }
    Ok(array)
}

impl RChm {
    fn version(&self) -> u32 {
        self.0.version
    }

    fn timestamp(&self) -> u32 {
        self.0.timestamp
    }

    fn language(&self) -> u32 {
        self.0.language
    }

    fn length(&self) -> u64 {
        self.0.length
    }

    fn dir_offset(&self) -> usize {
        self.0.dir_offset
    }

    fn chunk_size(&self) -> usize {
        self.0.chunk_size
    }

    fn density(&self) -> u32 {
        self.0.density
    }

    fn depth(&self) -> u32 {
        self.0.depth
    }

    fn index_root(&self) -> i32 {
        self.0.index_root
    }

    fn first_pmgl(&self) -> u32 {
        self.0.first_pmgl
    }

    fn last_pmgl(&self) -> u32 {
        self.0.last_pmgl
    }

    fn num_chunks(&self) -> u32 {
        self.0.num_chunks
    }

    fn sec0_offset(&self) -> usize {
        self.0.sec0_offset
    }

    fn files(&self) -> Result<RArray, Error> {
        chm_file_array(&self.0.files)
    }

    fn system_files(&self) -> Result<RArray, Error> {
        chm_file_array(&self.0.system_files)
    }

    fn extract(&self, name: String) -> Result<Option<RString>, Error> {
        match self.0.find(&name) {
            Some(index) => {
                let content = self.0.extract_file(index).map_err(error)?;
                Ok(Some(bytes_string(&content)))
            }
            None => Ok(None),
        }
    }

    fn extract_all(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for (name, data) in self.0.extract_all().map_err(error)? {
            let pair = ruby().ary_new();
            pair.push(name)?;
            pair.push(bytes_string(&data))?;
            array.push(pair)?;
        }
        Ok(array)
    }
}

// ---------------------------------------------------------------------------
// LIT
// ---------------------------------------------------------------------------

/// A parsed LIT (Microsoft Reader) archive.
#[wrap(class = "Omnizip::Formats::Native::Lit", free_immediately)]
struct RLit(Lit);

fn lit_parse(data: RString) -> Result<RLit, Error> {
    Lit::parse(data.to_bytes().to_vec())
        .map(RLit)
        .map_err(error)
}

impl RLit {
    fn version(&self) -> u32 {
        self.0.version
    }

    fn header_guid(&self) -> RString {
        bytes_string(&self.0.header_guid)
    }

    fn content_offset(&self) -> u64 {
        self.0.content_offset
    }

    fn drm_level(&self) -> u32 {
        self.0.drm_level
    }

    fn directory_num_chunks(&self) -> u32 {
        self.0.directory.as_ref().map_or(0, |d| d.num_chunks)
    }

    fn directory_chunk_size(&self) -> u32 {
        self.0.directory.as_ref().map_or(0, |d| d.chunk_size)
    }

    fn directory_entries(&self) -> Result<Option<RArray>, Error> {
        let Some(directory) = &self.0.directory else {
            return Ok(None);
        };
        let array = ruby().ary_new();
        for entry in &directory.entries {
            let hash = ruby().hash_new();
            hash.aset("name", entry.name.clone())?;
            hash.aset("section", entry.section)?;
            hash.aset("offset", entry.offset)?;
            hash.aset("size", entry.size)?;
            array.push(hash)?;
        }
        Ok(Some(array))
    }

    fn files(&self, use_manifest: bool) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for file in self.0.list_files(use_manifest) {
            let hash = ruby().hash_new();
            hash.aset("internal_name", file.internal_name)?;
            hash.aset("original_name", file.original_name)?;
            hash.aset("content_type", file.content_type)?;
            hash.aset("section", file.section)?;
            hash.aset("offset", file.offset)?;
            hash.aset("size", file.size)?;
            array.push(hash)?;
        }
        Ok(array)
    }

    fn sections(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for section in self.0.sections.iter().flatten() {
            let hash = ruby().hash_new();
            hash.aset("id", section.id)?;
            hash.aset("name", section.name.clone())?;
            hash.aset("encrypted", section.encrypted)?;
            hash.aset("compressed", section.compressed)?;
            hash.aset("transforms", section.transforms.clone())?;
            hash.aset("window_size", section.window_size)?;
            hash.aset("uncompressed_length", section.uncompressed_length)?;
            hash.aset("compressed_length", section.compressed_length)?;
            hash.aset("reset_interval", section.reset_interval)?;
            hash.aset("reset_table", section.reset_table.clone())?;
            array.push(hash)?;
        }
        Ok(array)
    }

    fn manifest(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        if let Some(manifest) = &self.0.manifest {
            for mapping in &manifest.mappings {
                let hash = ruby().hash_new();
                hash.aset("internal_name", mapping.internal_name.clone())?;
                hash.aset("original_name", mapping.original_name.clone())?;
                hash.aset("content_type", mapping.content_type.clone())?;
                array.push(hash)?;
            }
        }
        Ok(array)
    }

    fn extract(&self, name: String) -> Result<RString, Error> {
        let content = self.0.extract_file(&name).map_err(error)?;
        Ok(bytes_string(&content))
    }

    fn section_data(&self, section_id: i64) -> Result<RString, Error> {
        let id = index_from(section_id)?;
        let content = self.0.section_data(id).map_err(error)?;
        Ok(bytes_string(&content))
    }
}

// ---------------------------------------------------------------------------
// HLP
// ---------------------------------------------------------------------------

/// A parsed HLP file (QuickHelp or WinHelp).
#[wrap(class = "Omnizip::Formats::Native::Hlp", free_immediately)]
struct RHlp(Hlp);

fn hlp_parse(data: RString) -> Result<RHlp, Error> {
    Hlp::parse(data.to_bytes().to_vec())
        .map(RHlp)
        .map_err(error)
}

impl RHlp {
    fn format_name(&self) -> &'static str {
        match &self.0 {
            Hlp::QuickHelp(_) => "quickhelp",
            Hlp::WinHelp(w) => match w.version {
                WinHelpVersion::V3 => "winhelp3",
                WinHelpVersion::V4 => "winhelp4",
            },
        }
    }

    fn files(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        if let Hlp::WinHelp(w) = &self.0 {
            for file in &w.internal_files {
                let hash = ruby().hash_new();
                hash.aset("name", file.filename.clone())?;
                hash.aset("size", file.file_size)?;
                array.push(hash)?;
            }
        }
        Ok(array)
    }

    fn extract(&self, name: String) -> Result<Option<RString>, Error> {
        match &self.0 {
            Hlp::WinHelp(w) => Ok(w.extract_file(&name).as_deref().map(bytes_string)),
            Hlp::QuickHelp(_) => Ok(None),
        }
    }

    fn extract_all(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        if let Hlp::WinHelp(w) = &self.0 {
            for (name, data) in w.extract_all() {
                let pair = ruby().ary_new();
                pair.push(name)?;
                pair.push(bytes_string(&data))?;
                array.push(pair)?;
            }
        }
        Ok(array)
    }

    fn topic_count(&self) -> usize {
        match &self.0 {
            Hlp::QuickHelp(q) => q.topics.len(),
            Hlp::WinHelp(_) => 0,
        }
    }

    fn quickhelp_info(&self) -> Result<Option<RHash>, Error> {
        let Hlp::QuickHelp(q) = &self.0 else {
            return Ok(None);
        };
        let ruby = ruby();
        let hash = ruby.hash_new();
        hash.aset("version", q.version)?;
        hash.aset("attributes", q.attributes)?;
        hash.aset("control_character", q.control_character)?;
        hash.aset("topic_count", q.topic_count)?;
        hash.aset("context_count", q.context_count)?;
        hash.aset("display_width", q.display_width)?;
        hash.aset("predefined_ctx_count", q.predefined_ctx_count)?;
        hash.aset("database_name", q.database_name.clone())?;
        hash.aset("topic_index_offset", q.topic_index_offset)?;
        hash.aset("context_strings_offset", q.context_strings_offset)?;
        hash.aset("context_map_offset", q.context_map_offset)?;
        hash.aset("keywords_offset", q.keywords_offset)?;
        hash.aset("huffman_tree_offset", q.huffman_tree_offset)?;
        hash.aset("topic_text_offset", q.topic_text_offset)?;
        hash.aset("database_size", q.database_size)?;
        let topics = ruby.ary_new();
        for topic in &q.topics {
            let item = ruby.hash_new();
            item.aset("index", topic.index)?;
            item.aset("offset", topic.offset)?;
            item.aset("size", topic.size)?;
            topics.push(item)?;
        }
        hash.aset("topics", topics)?;
        let contexts = ruby.ary_new();
        for context in &q.contexts {
            contexts.push(context.clone())?;
        }
        hash.aset("contexts", contexts)?;
        let context_map = ruby.ary_new();
        for &value in &q.context_map {
            context_map.push(value)?;
        }
        hash.aset("context_map", context_map)?;
        let keywords = ruby.ary_new();
        for keyword in &q.keywords {
            keywords.push(keyword.clone())?;
        }
        hash.aset("keywords", keywords)?;
        let tree = ruby.ary_new();
        for &value in &q.huffman_tree {
            tree.push(value)?;
        }
        hash.aset("huffman_tree", tree)?;
        Ok(Some(hash))
    }

    fn winhelp_info(&self) -> Result<Option<RHash>, Error> {
        let Hlp::WinHelp(w) = &self.0 else {
            return Ok(None);
        };
        let ruby = ruby();
        let hash = ruby.hash_new();
        let version = match w.version {
            WinHelpVersion::V3 => "winhelp3",
            WinHelpVersion::V4 => "winhelp4",
        };
        hash.aset("version", version)?;
        hash.aset("magic", w.magic)?;
        hash.aset("directory_offset", w.directory_offset)?;
        hash.aset("free_list_offset", w.free_list_offset)?;
        hash.aset("file_size", w.file_size)?;
        let files = ruby.ary_new();
        for file in &w.internal_files {
            let item = ruby.hash_new();
            item.aset("name", file.filename.clone())?;
            item.aset("size", file.file_size)?;
            match file.starting_block {
                Some(value) => item.aset("starting_block", value)?,
                None => item.aset("starting_block", ruby.qnil())?,
            }
            match file.file_offset {
                Some(value) => item.aset("file_offset", value)?,
                None => item.aset("file_offset", ruby.qnil())?,
            }
            files.push(item)?;
        }
        hash.aset("files", files)?;
        Ok(Some(hash))
    }

    fn topic_text(&self, index: i64) -> Result<String, Error> {
        match &self.0 {
            Hlp::QuickHelp(q) => {
                let index = index_from(index)?;
                q.extract_topic_text(index).map_err(error)
            }
            Hlp::WinHelp(_) => Err(error("WinHelp files have no QuickHelp topics")),
        }
    }
}

// ---------------------------------------------------------------------------
// InstallShield
// ---------------------------------------------------------------------------

/// A parsed InstallShield cabinet-set header.
#[wrap(class = "Omnizip::Formats::Native::InstallShield", free_immediately)]
struct RInstallShield(InstallShieldCabinet);

fn installshield_open(path: String) -> Result<RInstallShield, Error> {
    installshield::parse_header_file(Path::new(&path))
        .map(RInstallShield)
        .map_err(error)
}

fn installshield_parse(data: RString) -> Result<RInstallShield, Error> {
    installshield::parse_header_data(&data.to_bytes(), None)
        .map(RInstallShield)
        .map_err(error)
}

fn is_compression(value: &str) -> Result<Option<InstallShieldCompression>, Error> {
    if value.is_empty() {
        return Ok(None);
    }
    InstallShieldCompression::coerce(value)
        .map(Some)
        .map_err(error)
}

impl RInstallShield {
    fn version(&self) -> u32 {
        self.0.version
    }

    fn volume_info(&self) -> u32 {
        self.0.volume_info
    }

    fn cab_descriptor_offset(&self) -> u32 {
        self.0.cab_descriptor_offset
    }

    fn cab_descriptor_size(&self) -> u32 {
        self.0.cab_descriptor_size
    }

    fn raw_file_count(&self) -> usize {
        self.0.raw_file_count
    }

    fn file_count(&self) -> usize {
        self.0.file_count()
    }

    fn total_size(&self) -> u64 {
        self.0.total_size()
    }

    fn major_version(&self) -> u32 {
        self.0.major_version
    }

    fn directories(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for name in &self.0.directories {
            array.push(name.clone())?;
        }
        Ok(array)
    }

    fn components(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for component in &self.0.components {
            array.push(component.name.clone())?;
        }
        Ok(array)
    }

    fn component_file_groups(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for component in &self.0.components {
            let groups = ruby().ary_new();
            for name in &component.file_group_names {
                groups.push(name.clone())?;
            }
            array.push(groups)?;
        }
        Ok(array)
    }

    fn file_groups(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for group in &self.0.file_groups {
            let hash = ruby().hash_new();
            hash.aset("name", group.name.clone())?;
            hash.aset("first_file", group.first_file)?;
            hash.aset("last_file", group.last_file)?;
            array.push(hash)?;
        }
        Ok(array)
    }

    fn volume_count(&self) -> usize {
        self.0.volume_count()
    }

    fn files(&self) -> Result<RArray, Error> {
        let array = ruby().ary_new();
        for file in &self.0.files {
            let hash = ruby().hash_new();
            hash.aset("index", file.index)?;
            hash.aset("name", file.name.clone())?;
            hash.aset("directory", file.directory.clone())?;
            hash.aset("filename", file.filename.clone())?;
            hash.aset("flags", file.flags)?;
            hash.aset("flags_description", file.flags_description())?;
            hash.aset("expanded_size", file.expanded_size)?;
            hash.aset("compressed_size", file.compressed_size)?;
            hash.aset("data_offset", file.data_offset)?;
            hash.aset("volume", file.volume)?;
            hash.aset("link_flags", file.link_flags)?;
            hash.aset("link_previous", file.link_previous)?;
            hash.aset("link_next", file.link_next)?;
            hash.aset("name_offset", file.name_offset)?;
            hash.aset("directory_index", file.directory_index)?;
            hash.aset("md5", bytes_string(&file.md5))?;
            hash.aset("compression", file.compression_name())?;
            array.push(hash)?;
        }
        Ok(array)
    }

    fn extract_file(&self, index: i64, output_path: String) -> Result<u64, Error> {
        let index = index_from(index)?;
        self.0
            .extract_file(index, Path::new(&output_path), None)
            .map_err(error)
    }

    fn extract_file_with(
        &self,
        index: i64,
        output_path: String,
        compression: String,
    ) -> Result<u64, Error> {
        let index = index_from(index)?;
        let compression = is_compression(&compression)?;
        self.0
            .extract_file(index, Path::new(&output_path), compression)
            .map_err(error)
    }

    fn extract_all(&self, output_dir: String) -> Result<RArray, Error> {
        let stats = self
            .0
            .extract_all(Path::new(&output_dir), None)
            .map_err(error)?;
        let array = ruby().ary_new();
        array.push(stats.extracted)?;
        array.push(stats.failed)?;
        array.push(failure_array(stats.failures)?)?;
        Ok(array)
    }

    fn extract_all_with(&self, output_dir: String, compression: String) -> Result<RArray, Error> {
        let compression = is_compression(&compression)?;
        let stats = self
            .0
            .extract_all(Path::new(&output_dir), compression)
            .map_err(error)?;
        let array = ruby().ary_new();
        array.push(stats.extracted)?;
        array.push(stats.failed)?;
        array.push(failure_array(stats.failures)?)?;
        Ok(array)
    }

    fn test_file(&self, index: i64) -> Result<u64, Error> {
        let index = index_from(index)?;
        self.0.test_file(index, None).map_err(error)
    }

    fn test_file_with(&self, index: i64, compression: String) -> Result<u64, Error> {
        let index = index_from(index)?;
        let compression = is_compression(&compression)?;
        self.0.test_file(index, compression).map_err(error)
    }

    fn test_all(&self) -> Result<RArray, Error> {
        let stats = self.0.test_all().map_err(error)?;
        let array = ruby().ary_new();
        array.push(stats.tested)?;
        array.push(stats.failed)?;
        array.push(failure_array(stats.failures)?)?;
        Ok(array)
    }
}

// ---------------------------------------------------------------------------
// KWAJ / SZDD / OAB module functions
// ---------------------------------------------------------------------------

fn kwaj_parse(data: RString) -> Result<RHash, Error> {
    let header = kwaj::parse(&data.to_bytes()).map_err(error)?;
    let hash = ruby().hash_new();
    hash.aset("comp_type", header.comp_type)?;
    hash.aset("compression", header.compression_name())?;
    hash.aset("data_offset", header.data_offset)?;
    hash.aset("headers", header.headers)?;
    hash.aset("length", header.length)?;
    hash.aset("filename", header.filename)?;
    match &header.extra {
        Some(extra) => hash.aset("extra", bytes_string(extra))?,
        None => hash.aset("extra", ruby().qnil())?,
    }
    hash.aset("extra_length", header.extra_length)?;
    Ok(hash)
}

fn kwaj_extract(data: RString) -> Result<RString, Error> {
    let (_, out) = kwaj::decompress(&data.to_bytes()).map_err(error)?;
    Ok(bytes_string(&out))
}

fn szdd_parse(data: RString) -> Result<RHash, Error> {
    let header = szdd::parse(&data.to_bytes()).map_err(error)?;
    let format = match header.format {
        SzddFormat::Normal => "normal",
        SzddFormat::QBasic => "qbasic",
    };
    let hash = ruby().hash_new();
    hash.aset("format", format)?;
    hash.aset("length", header.length)?;
    hash.aset("missing_char", header.missing_char)?;
    hash.aset("data_offset", header.data_offset())?;
    Ok(hash)
}

fn szdd_extract(data: RString) -> Result<RString, Error> {
    let (_, out) = szdd::decompress(&data.to_bytes()).map_err(error)?;
    Ok(bytes_string(&out))
}

fn oab_decompress_full(data: RString) -> Result<RString, Error> {
    let out = oab::decompress_full(&data.to_bytes()).map_err(error)?;
    Ok(bytes_string(&out))
}

fn oab_decompress_incremental(patch: RString, base: RString) -> Result<RString, Error> {
    let out = oab::decompress_incremental(&patch.to_bytes(), &base.to_bytes()).map_err(error)?;
    Ok(bytes_string(&out))
}

// Registration is extended in init() below.
