//! `greed.hash`: SHA-256 digests, for checking a download or telling
//! whether some text changed, random bytes for one-time codes, and ES256
//! signatures (web push signs its requests with one).

use std::fmt::Write;
use std::io::Read;
use std::path::Path;

use mlua::{IntoLuaMulti, Lua, Table};
use sha2::{Digest, Sha256};

type LuaResult<T> = mlua::Result<T>;

pub(crate) fn hex(digest: &[u8]) -> String {
    digest.iter().fold(String::new(), |mut out, byte| {
        let _ = write!(out, "{byte:02x}");
        out
    })
}

/// The file's digest, read in pieces so a big one isn't held whole.
fn file_digest(path: &Path) -> std::io::Result<String> {
    let mut hasher = Sha256::new();
    std::io::copy(&mut std::fs::File::open(path)?, &mut hasher)?;
    Ok(hex(&hasher.finalize()))
}

/// `count` bytes from the system's random source, as lowercase hex.
pub(crate) fn random_hex(count: usize) -> std::io::Result<String> {
    let mut bytes = vec![0u8; count];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(hex(&bytes))
}

/// Base64url without padding, as JSON web tokens and web push write keys.
fn url64(bytes: &[u8]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
}

/// A new ECDSA P-256 key: its PKCS#8 form and its public point.
fn es256_key() -> Result<(Vec<u8>, Vec<u8>), String> {
    use ring::signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair, KeyPair};
    let random = ring::rand::SystemRandom::new();
    let pkcs8 = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &random)
        .map_err(|_| "no random bytes for a key".to_owned())?;
    let pair = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, pkcs8.as_ref(), &random)
        .map_err(|_| "a key that doesn't read back".to_owned())?;
    Ok((pkcs8.as_ref().to_vec(), pair.public_key().as_ref().to_vec()))
}

/// `data` signed with the PKCS#8 key `private`: r and s, 32 bytes each.
fn es256_sign(private: &[u8], data: &[u8]) -> Result<Vec<u8>, String> {
    use ring::signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair};
    let random = ring::rand::SystemRandom::new();
    let pair = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, private, &random)
        .map_err(|_| "that isn't a key from hash.es256_key".to_owned())?;
    pair.sign(&random, data)
        .map(|signature| signature.as_ref().to_vec())
        .map_err(|_| "can't sign".to_owned())
}

pub(super) fn module(lua: &Lua) -> LuaResult<Table> {
    let hash = lua.create_table()?;
    hash.set(
        "sha256",
        lua.create_function(|_, data: mlua::LuaString| Ok(hex(&Sha256::digest(data.as_bytes()))))?,
    )?;
    hash.set(
        "random",
        lua.create_function(|_, count: usize| {
            if !(1..=1024).contains(&count) {
                return Err(mlua::Error::runtime(format!(
                    "hash.random takes 1 to 1024 bytes, not {count}"
                )));
            }
            random_hex(count).map_err(|err| mlua::Error::runtime(format!("no random bytes: {err}")))
        })?,
    )?;
    hash.set(
        "sha256_file",
        lua.create_function(|lua, path: String| {
            super::secrets::guard(lua, Path::new(&path))?;
            match file_digest(Path::new(&path)) {
                Ok(digest) => digest.into_lua_multi(lua),
                Err(err) => super::fs::failure(lua, format!("can't read {path}: {err}")),
            }
        })?,
    )?;
    hash.set(
        "es256_key",
        lua.create_function(|lua, ()| {
            let (private, public) = es256_key().map_err(mlua::Error::runtime)?;
            let key = lua.create_table()?;
            key.set("private", url64(&private))?;
            key.set("public", url64(&public))?;
            Ok(key)
        })?,
    )?;
    hash.set(
        "es256_sign",
        lua.create_function(|_, (private, data): (String, mlua::LuaString)| {
            use base64::Engine;
            let private = base64::engine::general_purpose::URL_SAFE_NO_PAD
                .decode(private.trim())
                .map_err(|_| mlua::Error::runtime("that isn't a key from hash.es256_key"))?;
            es256_sign(&private, &data.as_bytes())
                .map(|signature| url64(&signature))
                .map_err(mlua::Error::runtime)
        })?,
    )?;
    Ok(hash)
}

#[cfg(test)]
mod tests {
    use super::{Digest, Sha256, es256_key, es256_sign, hex};

    #[test]
    fn es256_signatures_verify_with_the_public_key() {
        use ring::signature::{ECDSA_P256_SHA256_FIXED, UnparsedPublicKey};
        let (private, public) = es256_key().unwrap();
        assert_eq!(public.len(), 65, "an uncompressed point");
        let signature = es256_sign(&private, b"header.claims").unwrap();
        assert_eq!(signature.len(), 64);
        let key = UnparsedPublicKey::new(&ECDSA_P256_SHA256_FIXED, &public);
        assert!(key.verify(b"header.claims", &signature).is_ok());
        assert!(key.verify(b"something else", &signature).is_err());
        assert!(es256_sign(b"not a key", b"x").is_err());
    }

    #[test]
    fn digests_are_lowercase_hex() {
        assert_eq!(
            hex(&Sha256::digest(b"abc")),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }
}
