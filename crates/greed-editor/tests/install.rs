//! `greed ssh` putting greed on another machine when things go wrong: what
//! is there is broken, or the copy doesn't get there whole.

mod common;

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Output;

use common::{GREED, World};

/// Another machine: `ssh` in place of the real one, running what it's given
/// here with a home of its own, and a greed of another version on its PATH.
struct There<'a> {
    world: &'a World,
    ssh: PathBuf,
    path: String,
}

fn program(path: &Path, text: &str) {
    std::fs::write(path, text).unwrap();
    std::fs::set_permissions(path, PermissionsExt::from_mode(0o755)).unwrap();
}

const VERSION: &str = env!("CARGO_PKG_VERSION");

/// A stand-in for greed at `path`: it says `version` and `build` for
/// `--version`, and `word` for anything else.
fn greed_that_says(path: &Path, version: &str, build: &str, word: &str) {
    program(
        path,
        &format!(
            "#!/bin/sh\n[ \"$1\" = --version ] && echo 'greed {version} (build {build})' || echo {word}\n"
        ),
    );
}

impl<'a> There<'a> {
    fn new(world: &'a World) -> Self {
        let bin = world.root.join("other-greed");
        std::fs::create_dir_all(&bin).unwrap();
        program(&bin.join("greed"), "#!/bin/sh\necho greed 0.0.1\n");
        let path = std::env::var("PATH").unwrap_or_default();
        let there = There {
            world,
            ssh: world.root.join("ssh"),
            path: format!("{}:{path}", bin.display()),
        };
        there.reached_by("exec sh -s");
        there
    }

    /// Connections run `line`, which gets what's sent as its input.
    fn reached_by(&self, line: &str) {
        let home = self.world.root.join("remote-home");
        program(
            &self.ssh,
            &format!(
                "#!/bin/sh\nexport HOME={}\nexport PATH='{}'\n{line}\n",
                home.display(),
                self.path
            ),
        );
    }

    /// `greed ssh somehost ctl help`, with `env` added.
    fn connect(&self, env: &[(&str, &Path)]) -> Output {
        let mut command = std::process::Command::new(GREED);
        command
            .args(["ssh", "somehost", "ctl", "help"])
            .stdin(std::process::Stdio::null());
        self.world.env(&mut command);
        command.env("GREED_SSH", &self.ssh);
        command.envs(env.iter().copied());
        command.output().unwrap()
    }

    /// The folder greeds are put in there.
    fn server(&self) -> PathBuf {
        self.world
            .root
            .join("remote-home/.local/share/greed/server")
    }

    /// Puts a released greed of this version there: another build, that
    /// says "released".
    fn has_released(&self) {
        let protocol = greed_core::control::PROTOCOL;
        let folder = self.server().join(format!("{VERSION}-p{protocol}"));
        std::fs::create_dir_all(&folder).unwrap();
        greed_that_says(&folder.join("greed"), VERSION, "000000000000", "released");
    }

    /// The files in the folders greed is put in there.
    fn files(&self) -> Vec<PathBuf> {
        let folders = std::fs::read_dir(self.server())
            .into_iter()
            .flatten()
            .flatten();
        folders
            .flat_map(|folder| std::fs::read_dir(folder.path()).unwrap().flatten())
            .map(|file| file.path())
            .collect()
    }

    /// The greed put there.
    fn greed(&self) -> Option<PathBuf> {
        self.files()
            .into_iter()
            .find(|file| file.ends_with("greed"))
    }
}

/// What the greed that ran there said.
fn ran(out: &Output) -> String {
    String::from_utf8_lossy(&out.stdout).trim().to_owned()
}

fn errors(out: &Output) -> String {
    String::from_utf8_lossy(&out.stderr).into_owned()
}

#[test]
fn a_greed_there_that_isnt_whole_is_put_there_again() {
    let Some(world) = World::new("install-broken") else {
        return;
    };
    let there = There::new(&world);
    let first = there.connect(&[]);
    let greed = there
        .greed()
        .unwrap_or_else(|| panic!("{}", errors(&first)));
    let whole = std::fs::metadata(GREED).unwrap().len();
    // Empty, which a shell runs without a word, and cut off.
    for size in [0, 1 << 20] {
        let file = std::fs::File::options().write(true).open(&greed).unwrap();
        file.set_len(size).unwrap();
        drop(file);
        let out = there.connect(&[]);
        assert_eq!(
            std::fs::metadata(&greed).unwrap().len(),
            whole,
            "after {size} bytes: {}",
            errors(&out)
        );
    }
    let out = there.connect(&[]);
    assert!(!errors(&out).contains("putting"), "{}", errors(&out));
}

#[test]
fn a_copy_that_doesnt_get_there_whole_isnt_used() {
    let Some(world) = World::new("install-cut") else {
        return;
    };
    let there = There::new(&world);
    // The connection ends some way into the copy. dd passes on what it reads
    // at once, as ssh does.
    there.reached_by("dd bs=4096 count=700 2>/dev/null | sh -s");
    let out = there.connect(&[]);
    assert!(!out.status.success(), "{}", errors(&out));
    assert_eq!(there.files(), [] as [PathBuf; 0], "{}", errors(&out));
    // The next one starts over.
    there.reached_by("exec sh -s");
    let out = there.connect(&[]);
    assert!(there.greed().is_some(), "{}", errors(&out));
}

#[test]
fn an_empty_or_missing_greed_to_copy_is_an_error_and_puts_nothing_there() {
    let Some(world) = World::new("install-empty") else {
        return;
    };
    let there = There::new(&world);
    let empty = world.root.join("empty");
    std::fs::write(&empty, "").unwrap();
    for source in [empty, world.root.join("missing")] {
        let out = there.connect(&[("GREED_REMOTE_BINARY", &source)]);
        assert!(!out.status.success(), "{}", errors(&out));
        assert!(
            errors(&out).contains(&source.display().to_string()),
            "{}",
            errors(&out)
        );
        assert_eq!(there.files(), [] as [PathBuf; 0], "{}", errors(&out));
    }
}

#[test]
fn a_greed_there_that_ends_without_a_word_is_named() {
    let Some(world) = World::new("install-silent") else {
        return;
    };
    let there = There::new(&world);
    let project = world.project("here", &[]);
    let silent = world.root.join("silent-greed");
    program(&silent, "#!/bin/sh\nexit 3\n");
    let out = world.terminal(
        &project,
        "ssh somehost",
        &[
            ("GREED_SSH", there.ssh.to_str().unwrap()),
            ("GREED_REMOTE", silent.to_str().unwrap()),
        ],
        &[],
    );
    let said = out.split_whitespace().collect::<Vec<_>>().join(" ");
    let expected = format!(
        "{} on somehost ended without an answer (exit status: 3)",
        silent.display()
    );
    assert!(said.contains(&expected), "{out}");
}

/// Serves `files`, by name, over HTTP until the test ends: where it is.
fn served(files: Vec<(String, Vec<u8>)>) -> String {
    use std::io::{BufRead, BufReader, Write};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut asked = String::new();
            let mut lines = BufReader::new(stream.try_clone().unwrap());
            lines.read_line(&mut asked).unwrap();
            let mut header = String::new();
            while lines.read_line(&mut header).unwrap() > 2 {
                header.clear();
            }
            let name = asked.split(' ').nth(1).unwrap().trim_start_matches('/');
            let found = files.iter().find(|(file, _)| file == name);
            let (status, body) =
                found.map_or(("404 Not Found", &[][..]), |(_, body)| ("200 OK", body));
            let _ = write!(
                stream,
                "HTTP/1.1 {status}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n",
                body.len()
            );
            let _ = stream.write_all(body);
        }
    });
    url
}

/// The build `greed --version` names.
fn build() -> String {
    let out = std::process::Command::new(GREED)
        .arg("--version")
        .output()
        .unwrap();
    let said = String::from_utf8(out.stdout).unwrap();
    let (_, rest) = said.split_once("(build ").unwrap();
    rest.split_once(')').unwrap().0.to_owned()
}

#[test]
fn a_greed_given_is_put_there_beside_one_of_the_version_and_again_only_once_it_changed() {
    let Some(world) = World::new("install-given") else {
        return;
    };
    let there = There::new(&world);
    there.has_released();
    let given = world.root.join("given");
    for word in ["first", "second"] {
        greed_that_says(&given, "0.0.7", "aaaaaaaaaaaa", word);
        let out = there.connect(&[("GREED_REMOTE_BINARY", &given)]);
        assert_eq!(ran(&out), word, "{}", errors(&out));
        assert!(errors(&out).contains("putting "), "{}", errors(&out));
        let again = there.connect(&[("GREED_REMOTE_BINARY", &given)]);
        assert_eq!(ran(&again), word, "{}", errors(&again));
        assert!(!errors(&again).contains("putting "), "{}", errors(&again));
    }
}

#[test]
fn another_system_gets_this_build_downloaded_and_a_checksum_that_differs_is_refused() {
    let Some(world) = World::new("install-build") else {
        return;
    };
    let there = There::new(&world);
    // Linux on the processor this machine doesn't have.
    let arch = if cfg!(target_arch = "aarch64") && cfg!(target_os = "linux") {
        "x86_64"
    } else {
        "aarch64"
    };
    program(
        &world.root.join("other-greed/uname"),
        &format!("#!/bin/sh\ncase $1 in -s) echo Linux;; *) echo {arch};; esac\n"),
    );
    let build = build();
    let name = format!("greed-{build}-linux-{arch}");
    let packed = world.root.join("packed");
    let bin = packed.join(&name).join("bin");
    std::fs::create_dir_all(&bin).unwrap();
    greed_that_says(&bin.join("greed"), VERSION, &build, "downloaded");
    let tar = std::process::Command::new("tar")
        .arg("-C")
        .arg(&packed)
        .args(["-czf", "-", &name])
        .output()
        .unwrap();
    let archive = format!("{name}.tar.gz");
    let sum = {
        use sha2::Digest;
        format!("{:x}", sha2::Sha256::digest(&tar.stdout))
    };
    // This version's greed of another build is there, for when it can't be had.
    there.has_released();
    let served_with = |sum: &str| {
        served(vec![
            (archive.clone(), tar.stdout.clone()),
            (
                format!("{archive}.sha256"),
                format!("{sum}  {archive}\n").into_bytes(),
            ),
        ])
    };

    let wrong = served_with(&"0".repeat(64));
    let out = there.connect(&[("GREED_BUILDS_URL", Path::new(&wrong))]);
    assert_eq!(ran(&out), "released", "{}", errors(&out));
    assert!(
        errors(&out).contains("doesn't match its checksum"),
        "{}",
        errors(&out)
    );

    let right = served_with(&sum);
    // It isn't looked for again right after it couldn't be had.
    let out = there.connect(&[("GREED_BUILDS_URL", Path::new(&right))]);
    assert_eq!(ran(&out), "released", "{}", errors(&out));
    std::fs::remove_dir_all(world.root.join("cache")).unwrap();
    let out = there.connect(&[("GREED_BUILDS_URL", Path::new(&right))]);
    assert_eq!(ran(&out), "downloaded", "{}", errors(&out));
    let again = there.connect(&[]);
    assert_eq!(
        ran(&again),
        "downloaded",
        "there already: {}",
        errors(&again)
    );
    assert!(!errors(&again).contains("putting "), "{}", errors(&again));
}
