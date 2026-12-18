//! The system's SQLite, called directly. It comes with macOS, so no package comes with it.

use anyhow::{anyhow, Result};
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::path::Path;
use std::ptr;

const OK: c_int = 0;
const ROW: c_int = 100;
const DONE: c_int = 101;
const OPEN_READONLY: c_int = 0x0000_0001;
/// SQLite is to copy what it is given.
const TRANSIENT: isize = -1;

#[link(name = "sqlite3")]
unsafe extern "C" {
    fn sqlite3_open_v2(name: *const c_char, db: *mut *mut c_void, flags: c_int, vfs: *const c_char) -> c_int;
    fn sqlite3_close_v2(db: *mut c_void) -> c_int;
    fn sqlite3_busy_timeout(db: *mut c_void, ms: c_int) -> c_int;
    fn sqlite3_errmsg(db: *mut c_void) -> *const c_char;
    fn sqlite3_prepare_v2(db: *mut c_void, sql: *const c_char, len: c_int, stmt: *mut *mut c_void, tail: *mut *const c_char) -> c_int;
    fn sqlite3_finalize(stmt: *mut c_void) -> c_int;
    fn sqlite3_reset(stmt: *mut c_void) -> c_int;
    fn sqlite3_clear_bindings(stmt: *mut c_void) -> c_int;
    fn sqlite3_step(stmt: *mut c_void) -> c_int;
    fn sqlite3_bind_int64(stmt: *mut c_void, at: c_int, value: i64) -> c_int;
    fn sqlite3_bind_text(stmt: *mut c_void, at: c_int, text: *const c_char, len: c_int, destructor: isize) -> c_int;
    fn sqlite3_bind_blob(stmt: *mut c_void, at: c_int, bytes: *const c_void, len: c_int, destructor: isize) -> c_int;
    fn sqlite3_bind_null(stmt: *mut c_void, at: c_int) -> c_int;
    fn sqlite3_column_text(stmt: *mut c_void, at: c_int) -> *const u8;
    fn sqlite3_column_bytes(stmt: *mut c_void, at: c_int) -> c_int;
}

/// A value going into a statement.
#[derive(Clone, Copy, Debug)]
pub enum Sql<'a> {
    Int(i64),
    Text(&'a str),
    Blob(&'a [u8]),
    Null,
}

impl From<i64> for Sql<'_> {
    fn from(value: i64) -> Self {
        Sql::Int(value)
    }
}

impl<'a> From<&'a str> for Sql<'a> {
    fn from(value: &'a str) -> Self {
        Sql::Text(value)
    }
}

impl<'a> From<&'a [u8]> for Sql<'a> {
    fn from(value: &'a [u8]) -> Self {
        Sql::Blob(value)
    }
}

impl From<Option<i64>> for Sql<'_> {
    fn from(value: Option<i64>) -> Self {
        value.map_or(Sql::Null, Sql::Int)
    }
}

impl<'a> From<Option<&'a str>> for Sql<'a> {
    fn from(value: Option<&'a str>) -> Self {
        value.map_or(Sql::Null, Sql::Text)
    }
}

pub struct Db {
    raw: *mut c_void,
}

impl Db {

    pub fn open_read_only(path: &Path) -> Result<Db> {
        Db::open_with(path, OPEN_READONLY)
    }

    fn open_with(path: &Path, flags: c_int) -> Result<Db> {
        let name = CString::new(path.to_string_lossy().as_bytes())?;
        let mut raw = ptr::null_mut();
        // SAFETY: the name lives through the call, and SQLite hands back a handle even on failure.
        let code = unsafe { sqlite3_open_v2(name.as_ptr(), &mut raw, flags, ptr::null()) };
        let db = Db { raw };
        if code != OK {
            return Err(anyhow!("cannot open {}: {}", path.display(), db.error()));
        }
        // SAFETY: the handle is open.
        unsafe { sqlite3_busy_timeout(db.raw, 5_000) };
        Ok(db)
    }

    fn error(&self) -> String {
        if self.raw.is_null() {
            return "out of memory".to_string();
        }
        // SAFETY: the handle is valid, and the text is copied before anything else runs on it.
        unsafe { CStr::from_ptr(sqlite3_errmsg(self.raw)) }.to_string_lossy().into_owned()
    }

    pub fn prepare(&self, sql: &str) -> Result<Stmt<'_>> {
        let text = CString::new(sql)?;
        let mut raw = ptr::null_mut();
        // SAFETY: the handle and the text are valid; the length covers the text and its end.
        let code = unsafe { sqlite3_prepare_v2(self.raw, text.as_ptr(), -1, &mut raw, ptr::null_mut()) };
        if code != OK {
            return Err(anyhow!("{}: {}", self.error(), sql.chars().take(120).collect::<String>()));
        }
        Ok(Stmt { raw, db: self })
    }

}

impl Drop for Db {
    fn drop(&mut self) {
        // SAFETY: statements borrow this, so none is left.
        unsafe { sqlite3_close_v2(self.raw) };
    }
}

/// A prepared statement. Start it with values, then read its rows one by one.
pub struct Stmt<'a> {
    raw: *mut c_void,
    db: &'a Db,
}

impl Stmt<'_> {
    pub fn start(&mut self, params: &[Sql]) -> Result<()> {
        // SAFETY: the statement is valid; SQLite copies what is bound.
        unsafe {
            sqlite3_reset(self.raw);
            sqlite3_clear_bindings(self.raw);
            for (i, param) in params.iter().enumerate() {
                let at = i as c_int + 1;
                let code = match param {
                    Sql::Int(value) => sqlite3_bind_int64(self.raw, at, *value),
                    Sql::Text(text) => sqlite3_bind_text(self.raw, at, text.as_ptr().cast(), text.len() as c_int, TRANSIENT),
                    Sql::Blob(bytes) => sqlite3_bind_blob(self.raw, at, bytes.as_ptr().cast(), bytes.len() as c_int, TRANSIENT),
                    Sql::Null => sqlite3_bind_null(self.raw, at),
                };
                if code != OK {
                    return Err(anyhow!("{}", self.db.error()));
                }
            }
        }
        Ok(())
    }

    /// On to the next row. False when there are no more.
    pub fn next(&mut self) -> Result<bool> {
        // SAFETY: the statement is valid.
        match unsafe { sqlite3_step(self.raw) } {
            ROW => Ok(true),
            DONE => Ok(false),
            _ => Err(anyhow!("{}", self.db.error())),
        }
    }

    pub fn text(&self, at: usize) -> Option<String> {
        // SAFETY: on a row; the bytes stay valid until the next step, and are copied here.
        unsafe {
            let bytes = sqlite3_column_text(self.raw, at as c_int);
            if bytes.is_null() {
                return None;
            }
            let len = sqlite3_column_bytes(self.raw, at as c_int) as usize;
            Some(String::from_utf8_lossy(std::slice::from_raw_parts(bytes, len)).into_owned())
        }
    }

}

impl Drop for Stmt<'_> {
    fn drop(&mut self) {
        // SAFETY: the statement is valid and not used after this.
        unsafe { sqlite3_finalize(self.raw) };
    }
}
