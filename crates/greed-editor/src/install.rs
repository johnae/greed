//! Putting greed on the other machine for `greed ssh`, so nothing has to be
//! installed there first, and so both ends run the same build. Greeds go in
//! `~/.local/share/greed/server`, each in a folder of its own. In order:
//!
//! 1. `$GREED_REMOTE_BINARY`, a greed built for that machine, in a folder
//!    named by what's in it;
//! 2. this very build, there already (put there before, or on its PATH);
//! 3. this greed itself, when the other machine runs the same system and
//!    it runs there (a static build always does);
//! 4. this build for that machine's system, downloaded: every build of
//!    `main` is kept for a while (see `.github/workflows/nix.yml`);
//! 5. a greed of the same version there, or that version's release. That's
//!    another build unless this greed is the release, and [`Ready::note`]
//!    says so.
//!
//! A build goes in `VERSION-pPROTOCOL-BUILD`, of which the last few are
//! kept, and a release in `VERSION-pPROTOCOL`. What's downloaded is checked
//! against its checksum and kept in the cache.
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

/// Where builds of `main` are downloaded from, by their build.
const BUILDS: &str = "https://github.com/johnae/greed/releases/download/builds";

/// The greed `greed ssh` runs on the other machine.
pub struct Ready {
    pub greed: String,
    /// What to say when it isn't this build: which it is and why.
    pub note: Option<String>,
}

impl Ready {
    /// This build, or the one you named.
    pub fn as_asked(greed: String) -> Self {
        Self { greed, note: None }
    }
}

/// The greed to run on `host`: this build if there's any way to get it
/// there, else a greed of this version (see the top of this file).
pub fn ensure(host: &str) -> Result<Ready, Error> {
    if let Some(given) = std::env::var_os("GREED_REMOTE_BINARY") {
        return ensure_given(host, Path::new(&given)).map(Ready::as_asked);
    }
    let found = probe(host, &Wanted::this_build())?;
    let server = &found.server;
    if let Some(path) = found.build {
        // Put there before helpers went along: this build has them beside it.
        if !found.build_missing.is_empty()
            && let Ok(me) = std::env::current_exe()
            && this_system().as_deref() == Some(found.system.as_str())
        {
            upload_helpers(host, &me, folder_of(&path), &found.build_missing);
        }
        return Ok(Ready::as_asked(path));
    }
    let system = found.system;
    let folder = format!("{server}/{}", build_folder());
    // This build there, if it went (`uploaded`) and runs; else why not is said.
    let placed = |uploaded: Result<bool, Error>, doesnt_run: &str| match uploaded {
        Ok(true) => {
            prune(host, server);
            Ok(Some(Ready::as_asked(format!("{folder}/greed"))))
        }
        Ok(false) => {
            crate::client::say(doesnt_run);
            Ok(None)
        }
        // One of this version is there to use instead.
        Err(err) if found.version.is_some() => {
            crate::client::say(&err.to_string());
            Ok(None)
        }
        Err(err) => Err(err),
    };
    if this_system().as_deref() == Some(system.as_str()) {
        crate::client::say(&format!(
            "putting this greed (build {BUILD}) on {host} ({system})"
        ));
        let doesnt_run = format!("this greed doesn't run on {host}; getting a static build");
        if let Some(ready) = placed(upload_this(host, &folder), &doesnt_run)? {
            return Ok(ready);
        }
    }
    if let Some(greed) = fetched_build(&system) {
        crate::client::say(&format!("putting greed build {BUILD} on {host} ({system})"));
        let doesnt_run = format!("build {BUILD} doesn't run on {host}");
        if let Some(ready) = placed(upload(host, &greed, &folder), &doesnt_run)? {
            return Ok(ready);
        }
    }
    if let Some(path) = found.version {
        if !found.version_missing.is_empty() {
            match fetched(host, &system) {
                Ok(greed) => upload_helpers(host, &greed, folder_of(&path), &found.version_missing),
                Err(err) => {
                    crate::client::say(&format!(
                        "couldn't get what goes beside greed on {host}: {err}"
                    ));
                }
            }
        }
        return Ok(another_build(host, &system, path));
    }
    let folder = format!("{server}/{}", folder_name());
    crate::client::say(&format!(
        "putting greed {VERSION} on {host} ({system}), once for this version"
    ));
    let greed = fetched(host, &system)?;
    if !upload(host, &greed, &folder)? {
        return Err(format!("{} doesn't run on {host}", greed.display()).into());
    }
    let greed = format!("{folder}/greed");
    // The release may well be this build.
    if probe(host, &Wanted::this_build())?.build.is_some() {
        return Ok(Ready::as_asked(greed));
    }
    Ok(another_build(host, &system, greed))
}

/// `greed` on `host`, of this version but not this build, and a word on it.
fn another_build(host: &str, system: &str, greed: String) -> Ready {
    let note = format!(
        "{host} runs another build of greed {VERSION} than yours ({BUILD}): there's none of yours \
         for {system} to download. GREED_REMOTE_BINARY names one to put there"
    );
    Ready {
        greed,
        note: Some(note),
    }
}

/// The greed `given` with `$GREED_REMOTE_BINARY`, put on `host` unless
/// that very file was before.
fn ensure_given(host: &str, given: &Path) -> Result<String, Error> {
    let folder = given_folder(given)
        .map_err(|err| format!("couldn't put {} on {host}: {err}", given.display()))?;
    let found = probe(host, &Wanted::given(folder.clone()))?;
    if let Some(path) = found.build {
        if !found.build_missing.is_empty() {
            upload_helpers(host, given, folder_of(&path), &found.build_missing);
        }
        return Ok(path);
    }
    crate::client::say(&format!(
        "putting {} on {host} ({})",
        given.display(),
        found.system
    ));
    let folder = format!("{}/{folder}", found.server);
    if !upload(host, given, &folder)? {
        return Err(format!("{} doesn't run on {host}", given.display()).into());
    }
    prune(host, &found.server);
    Ok(format!("{folder}/greed"))
}

/// The folder the greed `given` goes in on the other machine: named by its
/// contents, so another one, or the same path built again, gets there too.
fn given_folder(given: &Path) -> std::io::Result<String> {
    let mut hash = Sha256::new();
    std::io::copy(&mut std::fs::File::open(given)?, &mut hash)?;
    let hash = format!("{:x}", hash.finalize());
    Ok(format!("{}-given-{}", folder_name(), &hash[..12]))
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
    /// The folder greeds are put in there.
    server: String,
    /// The greed [`Wanted`] there, if it is.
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

/// The greed looked for on the other machine.
struct Wanted {
    /// The folder it goes in.
    folder: String,
    /// What it prints for `--version`, the start of it.
    says: String,
    /// Whether one in the version's folder or on the PATH that says so is
    /// as good.
    anywhere: bool,
}

impl Wanted {
    fn this_build() -> Self {
        Self {
            folder: build_folder(),
            says: format!("greed {VERSION} (build {BUILD})"),
            anywhere: true,
        }
    }

    /// The one named, in the folder [`given_folder`] says: which build it
    /// is only shows once it runs.
    fn given(folder: String) -> Self {
        Self {
            folder,
            says: "greed ".to_owned(),
            anywhere: false,
        }
    }
}

/// Asks `host` for its system, its home, the greed `wanted` and a greed of
/// this version: in the folders they're put in, or on its PATH. One in a
/// folder counts once it says it's greed: a file that isn't whole may be
/// there, and a shell runs an empty one without a word.
fn probe(host: &str, wanted: &Wanted) -> Result<Found, Error> {
    let Wanted { folder, says, .. } = wanted;
    let version = folder_name();
    let anywhere = if wanted.anywhere { "1" } else { "" };
    let helpers = HELPERS.join(" ");
    let line = format!(
        "uname -s; uname -m; echo \"$HOME\"; \
         s=\"$HOME/.local/share/greed/server\"; \
         says() {{ \"$1\" --version 2>/dev/null; }}; \
         lacks() {{ case \"$1\" in \"$s\"/*) for h in {helpers}; do \
         [ -x \"${{1%/*}}/$h\" ] && [ -s \"${{1%/*}}/$h\" ] || printf '%s ' \"$h\"; done;; esac; echo; }}; \
         w=\"$s/{folder}/greed\"; r=\"$s/{version}/greed\"; p=$(command -v greed); \
         rv=$(says \"$r\"); pv=; [ -n \"$p\" ] && pv=$(says \"$p\"); b=; v=; \
         case \"$(says \"$w\")\" in '{says}'*) b=$w;; esac; \
         if [ -z \"$b\" ] && [ -n \"{anywhere}\" ]; then \
         case \"$rv\" in '{says}'*) b=$r;; *) case \"$pv\" in '{says}'*) b=$p;; esac;; esac; fi; \
         case \"$rv\" in 'greed '*) v=$r;; *) case \"$pv\" in 'greed {VERSION} ('*) v=$p;; esac;; esac; \
         echo \"$b\"; echo \"$v\"; lacks \"$b\"; lacks \"$v\""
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
        server: format!("{home}/.local/share/greed/server"),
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

/// The folder what's downloaded for other machines is kept in.
fn downloads() -> Option<PathBuf> {
    crate::runtime::cache_dir().map(|cache| cache.join("remote"))
}

/// The release's static build for `system`: the one downloaded before, or
/// downloaded now into the cache.
fn fetched(host: &str, system: &str) -> Result<PathBuf, Error> {
    let cached = downloads()
        .ok_or("there's no cache folder to download greed into")?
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

/// How long not finding this build to download counts, before looking
/// again: a commit just pushed takes a while to be built.
const MISSING_FOR: Duration = Duration::from_secs(10 * 60);

/// This build for `system`: the one downloaded before, or downloaded now
/// into the cache. None when there isn't one, as for a build with changes
/// of your own, or it can't be had.
fn fetched_build(system: &str) -> Option<PathBuf> {
    let folder = downloads()?.join(build_folder());
    let cached = folder.join(system).join("greed");
    if is_whole(&cached) {
        return Some(cached);
    }
    let missing = folder.join(format!("{system}.missing"));
    let looked = std::fs::metadata(&missing)
        .and_then(|file| file.modified())
        .ok()
        .and_then(|at| at.elapsed().ok());
    if looked.is_some_and(|ago| ago < MISSING_FOR) {
        return None;
    }
    crate::client::say(&format!("looking for greed build {BUILD} for {system}"));
    match download_build(system, &cached) {
        Ok(()) => Some(cached),
        Err(err) => {
            if !matches!(
                err.downcast_ref::<ureq::Error>(),
                Some(ureq::Error::StatusCode(404))
            ) {
                crate::client::say(&format!("couldn't download it: {err}"));
            }
            let _ = std::fs::create_dir_all(&folder);
            let _ = std::fs::write(&missing, "");
            None
        }
    }
}

/// Downloads this build for `system` to `to`, checked against the checksum
/// beside it.
fn download_build(system: &str, to: &Path) -> Result<(), Error> {
    let name = format!("greed-{BUILD}-{system}");
    let base = std::env::var("GREED_BUILDS_URL").unwrap_or_else(|_| BUILDS.to_owned());
    let sums = String::from_utf8(get(&format!("{base}/{name}.tar.gz.sha256"))?)?;
    crate::client::say(&format!("downloading greed build {BUILD} for {system}"));
    checked(&base, &name, &sums, to)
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
    checked(&base, &name, &sums, to)
}

/// Downloads `base/NAME.tar.gz`, which `sums` (as `sha256sum` writes them)
/// has the checksum of, and unpacks the greed in it to `to`.
fn checked(base: &str, name: &str, sums: &str, to: &Path) -> Result<(), Error> {
    let archive = format!("{name}.tar.gz");
    let want = sums
        .lines()
        .find_map(|line| {
            let (sum, file) = line.split_once(char::is_whitespace)?;
            (file.trim() == archive).then(|| sum.to_owned())
        })
        .ok_or_else(|| format!("there's no checksum for {archive}"))?;
    let bytes = get(&format!("{base}/{archive}"))?;
    if format!("{:x}", Sha256::digest(&bytes)) != want {
        return Err(format!("{archive} doesn't match its checksum").into());
    }
    let folder = to.parent().ok_or("no folder to unpack into")?;
    // Another greed may be getting it too, so each unpacks in its own.
    let unpacking = folder.with_extension(format!("{}.part", std::process::id()));
    let placed = unpack(&bytes, name, &unpacking).and_then(|()| place(&unpacking, folder));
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
/// Without a network it gives up soon: a machine nearby can still be there.
fn get(url: &str) -> Result<Vec<u8>, Error> {
    let mut response = ureq::get(url)
        .config()
        .timeout_connect(Some(Duration::from_secs(10)))
        .build()
        .call()?;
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
