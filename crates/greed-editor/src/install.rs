//! Putting greed on the other machine for `greed ssh`, so nothing has to be
//! installed there first. Each version goes in a folder of its own,
//! `~/.local/share/greed/server/VERSION-pPROTOCOL`, and the first `greed
//! ssh` to a machine without it copies one there over the same ssh. The
//! binary comes from, in order:
//!
//! 1. `$GREED_REMOTE_BINARY`, a greed built for that machine;
//! 2. this greed itself, when the other machine runs the same system and
//!    it runs there (a static build always does);
//! 3. the release's static build for that machine, from the cache or
//!    downloaded into it, checked against the release's checksums.
//!
//! This greed itself goes in a folder of its own build,
//! `VERSION-pPROTOCOL-BUILD`, so a rebuild of the same version (while working
//! on greed) gets there too, rather than the first copy staying; only the
//! last few builds are kept. A greed on the other machine's PATH of the
//! same version is used when this one can't be put there, and of the same
//! build always.
//!
//! The programs Greed runs beside itself ([`HELPERS`], like `greed-mail`)
//! go along into the same folder, from beside whichever greed is put there,
//! where Greed finds them.

use std::io::{BufRead, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use greed_core::control::PROTOCOL;
use sha2::{Digest, Sha256};

use crate::runtime::BUILD;
use crate::session::remote;

type Error = Box<dyn std::error::Error>;

const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Where releases are downloaded from.
const RELEASES: &str = "https://github.com/johnae/greed/releases/download";

/// The greed to run on `host`: this build, there already or put there now
/// when the other machine runs the same system; else a greed of this
/// version, there already or the release's put there now.
pub fn ensure(host: &str) -> Result<String, Error> {
    let found = probe(host)?;
    if let Some(path) = found.build {
        // Put there before helpers went along: this build has them beside it.
        if !found.build_missing.is_empty()
            && let Ok(me) = std::env::current_exe()
        {
            upload_helpers(host, &me, folder_of(&path), &found.build_missing);
        }
        return Ok(path);
    }
    let system = found.system;
    let server = format!("{}/.local/share/greed/server", found.home);
    let given = std::env::var_os("GREED_REMOTE_BINARY");
    if given.is_none() && this_system().as_deref() == Some(system.as_str()) {
        let folder = format!("{server}/{}", build_folder());
        crate::client::say(&format!(
            "putting this greed (build {BUILD}) on {host} ({system})"
        ));
        match upload_this(host, &folder) {
            Ok(true) => {
                prune(host, &server);
                return Ok(format!("{folder}/greed"));
            }
            Ok(false) => crate::client::say(&format!(
                "this greed doesn't run on {host}; getting the static build"
            )),
            // One of this version is there to use instead.
            Err(err) if found.version.is_some() => crate::client::say(&err.to_string()),
            Err(err) => return Err(err),
        }
    }
    if let Some(path) = found.version {
        if !found.version_missing.is_empty() {
            let source = match &given {
                Some(given) => Ok(PathBuf::from(given)),
                None => fetched(host, &system),
            };
            match source {
                Ok(greed) => upload_helpers(host, &greed, folder_of(&path), &found.version_missing),
                Err(err) => {
                    crate::client::say(&format!(
                        "couldn't get what goes beside greed on {host}: {err}"
                    ));
                }
            }
        }
        return Ok(path);
    }
    let folder = format!("{server}/{}", folder_name());
    crate::client::say(&format!(
        "putting greed {VERSION} on {host} ({system}), once for this version"
    ));
    let greed = match given {
        Some(given) => PathBuf::from(given),
        None => fetched(host, &system)?,
    };
    if !upload(host, &greed, &folder)? {
        return Err(format!("{} doesn't run on {host}", greed.display()).into());
    }
    Ok(format!("{folder}/greed"))
}

/// The folder this version goes in on the other machine. The protocol is
/// in it too, so builds between releases that speak another one don't
/// share a folder.
fn folder_name() -> String {
    format!("{VERSION}-p{PROTOCOL}")
}

/// The folder this very build goes in on the other machine, when it's put
/// there itself: a rebuild of the same version gets a folder of its own.
fn build_folder() -> String {
    format!("{}-{BUILD}", folder_name())
}

/// How many builds of this version are kept on the other machine, the
/// newest; each rebuild put there would otherwise stay.
const BUILDS_KEPT: usize = 3;

/// Removes all but the newest few builds of this version from `server` on
/// `host`. A session running an older one goes on: the program it runs
/// stays until it ends.
fn prune(host: &str, server: &str) {
    let line = format!(
        "cd \"{server}\" && ls -1dt {}-*/ 2>/dev/null | tail -n +{} | while read -r d; do rm -rf \"$d\"; done",
        folder_name(),
        BUILDS_KEPT + 1
    );
    if let Ok((mut child, input, _)) = remote(host, &line) {
        drop(input);
        let _ = child.wait();
    }
}

/// What `probe` found on the other machine.
struct Found {
    /// Its system as releases name it, e.g. "linux-x86_64".
    system: String,
    home: String,
    /// This very build of greed there, if it is.
    build: Option<String>,
    /// A greed of this version there, if there is one.
    version: Option<String>,
    /// The helpers missing beside each, when it's one Greed put there: one
    /// put there before they went along. One on the PATH has what its
    /// install gave it.
    build_missing: Vec<String>,
    version_missing: Vec<String>,
}

/// The folder of the program at `path`.
fn folder_of(path: &str) -> &str {
    path.rsplit_once('/').map_or(".", |(folder, _)| folder)
}

/// Asks `host` for its system, its home, this build of greed and a greed of
/// this version: in the folders they're put in, or on its PATH. One in a
/// folder counts once it says it's greed: a file that isn't whole may be
/// there, and a shell runs an empty one without a word.
fn probe(host: &str) -> Result<Found, Error> {
    let folder = folder_name();
    let built = build_folder();
    let helpers = HELPERS.join(" ");
    // The helpers missing in the server folder `dir`, if the greed there is
    // the one used, as the variable `is` says.
    let missing = |dir: &str, is: &str| {
        format!(
            "if [ ${is} ]; then for h in {helpers}; do \
             [ -x \"$s/{dir}/$h\" ] && [ -s \"$s/{dir}/$h\" ] || printf '%s ' \"$h\"; done; fi; echo"
        )
    };
    let line = format!(
        "uname -s; uname -m; echo \"$HOME\"; \
         s=\"$HOME/.local/share/greed/server\"; v=$(greed --version 2>/dev/null); b=; r=; \
         case \"$(\"$s/{built}/greed\" --version 2>/dev/null)\" in \
         'greed {VERSION} (build {BUILD})'*) b=1;; esac; \
         case \"$(\"$s/{folder}/greed\" --version 2>/dev/null)\" in 'greed '*) r=1;; esac; \
         if [ $b ]; then echo \"$s/{built}/greed\"; \
         elif [ \"${{v%%)*}})\" = 'greed {VERSION} (build {BUILD})' ]; then command -v greed; \
         else echo; fi; \
         if [ $r ]; then echo \"$s/{folder}/greed\"; \
         elif [ \"${{v%% (*}}\" = 'greed {VERSION}' ]; then command -v greed; \
         else echo; fi; {}; {}",
        missing(&built, "b"),
        missing(&folder, "r")
    );
    let (mut child, input, mut output) = remote(host, &line)?;
    drop(input);
    let mut lines = Vec::new();
    for _ in 0..7 {
        let mut line = String::new();
        output.read_line(&mut line)?;
        lines.push(line.trim().to_owned());
    }
    let _ = child.wait();
    let [
        os,
        arch,
        home,
        exact,
        version,
        build_missing,
        version_missing,
    ] = <[String; 7]>::try_from(lines).map_err(|_| "no answer")?;
    let names =
        |line: String| -> Vec<String> { line.split_whitespace().map(str::to_owned).collect() };
    if home.is_empty() {
        return Err(format!("{host} didn't say where its home is").into());
    }
    Ok(Found {
        system: system_name(&os, &arch).ok_or_else(|| {
            format!("there's no greed for {host}'s system ({os} {arch}); set GREED_REMOTE to one")
        })?,
        home,
        build: Some(exact).filter(|g| !g.is_empty()),
        version: Some(version).filter(|g| !g.is_empty()),
        build_missing: names(build_missing),
        version_missing: names(version_missing),
    })
}

/// A system as `uname -s` and `uname -m` say it, as releases name it.
fn system_name(os: &str, arch: &str) -> Option<String> {
    let arch = match arch {
        "x86_64" | "amd64" => "x86_64",
        "aarch64" | "arm64" => "aarch64",
        _ => return None,
    };
    match os {
        "Linux" => Some(format!("linux-{arch}")),
        "Darwin" => Some("macos-universal".to_owned()),
        _ => None,
    }
}

/// This machine's system, as releases name it.
fn this_system() -> Option<String> {
    let os = match std::env::consts::OS {
        "linux" => "Linux",
        "macos" => "Darwin",
        _ => return None,
    };
    system_name(os, std::env::consts::ARCH)
}

/// Puts this greed on `host`, which runs the same system, as
/// `folder/greed`, and says whether it runs there: a static build always
/// does, one linked against glibc where the glibc is new enough.
fn upload_this(host: &str, folder: &str) -> Result<bool, Error> {
    match std::env::current_exe() {
        Ok(me) if me.is_file() => upload(host, &me, folder),
        // Gone when greed was replaced since it started.
        _ => Ok(false),
    }
}

/// The release's static build for `system`: the one downloaded before, or
/// downloaded now into the cache.
fn fetched(host: &str, system: &str) -> Result<PathBuf, Error> {
    let cached = crate::runtime::cache_dir()
        .ok_or("there's no cache folder to download greed into")?
        .join("remote")
        .join(folder_name())
        .join(system)
        .join("greed");
    if !is_whole(&cached) {
        download(system, &cached).map_err(|err| {
            format!(
                "couldn't get greed {VERSION} for {host} ({system}): {err}. \
                 Set GREED_REMOTE_BINARY to a greed built for it (nix build .#static), \
                 or install one there and set GREED_REMOTE"
            )
        })?;
    }
    Ok(cached)
}

/// The programs that ship beside `greed` and that Greed runs from beside
/// itself: they go wherever a greed is put.
pub const HELPERS: &[&str] = &[
    "greed-mail",
    "greed-matrix",
    "greed-mattermost",
    "greed-iroh",
];

/// The helpers there are beside `greed`, with their names.
fn helpers_beside(greed: &Path) -> Vec<(&'static str, PathBuf)> {
    HELPERS
        .iter()
        .map(|name| (*name, greed.with_file_name(name)))
        .filter(|(_, path)| path.is_file())
        .collect()
}

/// Whether there's a program at `path` with something in it. Greed only
/// puts whole ones in its cache, so that's enough to tell.
fn is_whole(path: &Path) -> bool {
    std::fs::metadata(path).is_ok_and(|file| file.is_file() && file.len() > 0)
}

/// Copies `binary` to `folder` on `host` as `greed` and, if it runs there,
/// the helpers beside it; says whether it runs. A helper that doesn't go
/// only means its part of Greed doesn't work there, which it says when it's
/// used.
fn upload(host: &str, binary: &Path, folder: &str) -> Result<bool, Error> {
    let runs = copy(host, binary, folder, "greed", true)
        .map_err(|err| format!("couldn't put {} on {host}: {err}", binary.display()))?;
    if runs {
        upload_helpers(host, binary, folder, HELPERS);
    }
    Ok(runs)
}

/// Copies the helpers named in `wanted` from beside `greed` to `folder` on
/// `host`, those there are.
fn upload_helpers(host: &str, greed: &Path, folder: &str, wanted: &[impl AsRef<str>]) {
    for (name, helper) in helpers_beside(greed) {
        if !wanted.iter().any(|w| w.as_ref() == name) {
            continue;
        }
        if let Err(err) = copy(host, &helper, folder, name, false) {
            crate::client::say(&format!("couldn't put {name} on {host}: {err}"));
        }
    }
}

/// Copies `binary` to `folder/name` on `host`; with `check`, only if it
/// says there that it's greed, and `Ok(false)` if it doesn't. It's written
/// beside, under a name no other copy uses, and renamed into place once all
/// of it is there: a greed starting there meanwhile never runs half of one,
/// and a copy that's cut off leaves nothing.
fn copy(host: &str, binary: &Path, folder: &str, name: &str, check: bool) -> Result<bool, Error> {
    // Before connecting: the other end takes no input for an empty file.
    let mut file = std::fs::File::open(binary)?;
    let size = file.metadata()?.len();
    if size == 0 {
        return Err("it's empty".into());
    }
    let check = if check {
        "case \"$(\"$p\" --version)\" in 'greed '*) ;; *) echo no; exit;; esac; "
    } else {
        ""
    };
    // PIPE too: with the connection gone, saying so would end some shells
    // before they remove it.
    let line = format!(
        "p=\"{folder}/{name}.$$.part\"; trap 'rm -f \"$p\"' EXIT; trap 'exit 1' HUP INT TERM PIPE; \
         mkdir -p \"{folder}\" && cat > \"$p\" || exit 1; \
         [ $(wc -c < \"$p\") -eq {size} ] || {{ echo cut; exit; }}; \
         chmod +x \"$p\" || exit 1; {check}mv \"$p\" \"{folder}/{name}\" && echo copied"
    );
    let (mut child, mut input, mut output) = remote(host, &line)?;
    // One that ended before reading it all says why itself.
    let sent = sending(&mut file, &mut input, &format!("putting {name} on {host}"));
    drop(input);
    let mut said = String::new();
    output.read_to_string(&mut said)?;
    let status = child.wait()?;
    match said.trim() {
        "copied" => Ok(true),
        "no" => Ok(false),
        "cut" => Err(match sent {
            Ok(()) => "only part of it got there".into(),
            Err(err) => format!("only part of it got there: {err}").into(),
        }),
        _ => {
            sent?;
            Err(format!("it ended before it was there ({status})").into())
        }
    }
}

/// How often [`sending`] says how far it got.
const PROGRESS_EVERY: Duration = Duration::from_millis(250);

/// Copies `file` to `to`, showing in a window how far it got as `what`
/// (see [`crate::client::show`]): uploads are big and ssh can be slow.
fn sending(file: &mut std::fs::File, to: &mut impl Write, what: &str) -> std::io::Result<()> {
    const MB: u64 = 1 << 20;
    let total = file.metadata()?.len();
    let mut buffer = vec![0; 256 * 1024];
    let mut sent = 0u64;
    let mut said = Instant::now();
    crate::client::show(&format!("{what}: 0 of {} MB", total / MB));
    loop {
        let n = file.read(&mut buffer)?;
        if n == 0 {
            return Ok(());
        }
        to.write_all(&buffer[..n])?;
        sent += n as u64;
        if said.elapsed() >= PROGRESS_EVERY {
            said = Instant::now();
            crate::client::show(&format!("{what}: {} of {} MB", sent / MB, total / MB));
        }
    }
}

/// Downloads the release's static build for `system` to `to`, checked
/// against the release's checksums.
fn download(system: &str, to: &Path) -> Result<(), Error> {
    crate::client::say(&format!("downloading greed {VERSION} for {system}"));
    let name = if system.starts_with("linux") {
        format!("greed-{VERSION}-{system}-tui-only-static")
    } else {
        format!("greed-{VERSION}-{system}")
    };
    let base = format!("{RELEASES}/v{VERSION}");
    let sums = String::from_utf8(get(&format!("{base}/SHA256SUMS"))?)?;
    let archive = format!("{name}.tar.gz");
    let want = sums
        .lines()
        .find_map(|line| {
            let (sum, file) = line.split_once(char::is_whitespace)?;
            (file.trim() == archive).then(|| sum.to_owned())
        })
        .ok_or_else(|| format!("the release has no {archive}"))?;
    let bytes = get(&format!("{base}/{archive}"))?;
    if format!("{:x}", Sha256::digest(&bytes)) != want {
        return Err(format!("{archive} doesn't match its checksum").into());
    }
    let folder = to.parent().ok_or("no folder to unpack into")?;
    // Another greed may be getting it too, so each unpacks in its own.
    let unpacking = folder.with_extension(format!("{}.part", std::process::id()));
    let placed = unpack(&bytes, &name, &unpacking).and_then(|()| place(&unpacking, folder));
    // Still there if that failed, or another greed got it first.
    let _ = std::fs::remove_dir_all(&unpacking);
    placed
}

/// Unpacks the programs in the release archive `bytes`, whose top folder is
/// `name`, into the folder `to`.
fn unpack(bytes: &[u8], name: &str, to: &Path) -> Result<(), Error> {
    std::fs::create_dir_all(to)?;
    let mut tar = Command::new("tar")
        .arg("-C")
        .arg(to)
        .args([
            "-xzf",
            "-",
            "--strip-components=2",
            // greed, and the helpers beside it in releases that have them.
            &format!("{name}/bin"),
        ])
        .stdin(Stdio::piped())
        .spawn()?;
    std::io::Write::write_all(tar.stdin.as_mut().ok_or("tar has no input")?, bytes)?;
    drop(tar.stdin.take());
    if !tar.wait()?.success() {
        return Err(format!("couldn't unpack {name}.tar.gz").into());
    }
    if !is_whole(&to.join("greed")) {
        return Err(format!("{name}.tar.gz has no greed in it").into());
    }
    Ok(())
}

/// Renames the folder `unpacked` to `folder`, in place of one there without
/// a whole greed. One with it stays: another greed got it meanwhile and may
/// be copying it.
fn place(unpacked: &Path, folder: &Path) -> Result<(), Error> {
    if std::fs::rename(unpacked, folder).is_err() && !is_whole(&folder.join("greed")) {
        let _ = std::fs::remove_dir_all(folder);
        std::fs::rename(unpacked, folder)?;
    }
    Ok(())
}

/// The body of a GET of `url`, following GitHub's redirect to its storage.
fn get(url: &str) -> Result<Vec<u8>, Error> {
    let mut response = ureq::get(url).call()?;
    Ok(response
        .body_mut()
        .with_config()
        .limit(200 * 1024 * 1024)
        .read_to_vec()?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sending_a_file_passes_on_all_of_it_in_pieces() {
        let path = std::env::temp_dir().join(format!("greed-sending-{}", std::process::id()));
        let bytes: Vec<u8> = (0..600_000u32).map(|n| (n % 251) as u8).collect();
        std::fs::write(&path, &bytes).unwrap();
        let mut sent = Vec::new();
        sending(
            &mut std::fs::File::open(&path).unwrap(),
            &mut sent,
            "putting it",
        )
        .unwrap();
        std::fs::remove_file(&path).unwrap();
        assert!(
            sent == bytes,
            "{} of {} bytes, in order",
            sent.len(),
            bytes.len()
        );
    }

    #[test]
    fn the_helpers_beside_a_greed_go_with_it_those_there_are() {
        let dir = std::env::temp_dir().join(format!("greed-helpers-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let greed = dir.join("greed");
        std::fs::write(&greed, "").unwrap();
        assert!(helpers_beside(&greed).is_empty(), "none there yet");
        std::fs::write(dir.join("greed-mail"), "").unwrap();
        std::fs::write(dir.join("something-else"), "").unwrap();
        assert_eq!(
            helpers_beside(&greed),
            [("greed-mail", dir.join("greed-mail"))]
        );
        std::fs::remove_dir_all(dir).unwrap();
        assert_eq!(
            folder_of("/home/me/.local/share/greed/server/0.3/greed"),
            "/home/me/.local/share/greed/server/0.3"
        );
    }

    #[test]
    fn systems_are_named_as_releases_name_them() {
        assert_eq!(
            system_name("Linux", "x86_64").as_deref(),
            Some("linux-x86_64")
        );
        assert_eq!(
            system_name("Linux", "arm64").as_deref(),
            Some("linux-aarch64")
        );
        assert_eq!(
            system_name("Darwin", "arm64").as_deref(),
            Some("macos-universal")
        );
        assert_eq!(system_name("FreeBSD", "amd64"), None);
        assert_eq!(system_name("Linux", "riscv64"), None);
    }
}
