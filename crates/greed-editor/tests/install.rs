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

    /// The files in the folders greed is put in there.
    fn files(&self) -> Vec<PathBuf> {
        let server = self
            .world
            .root
            .join("remote-home/.local/share/greed/server");
        let folders = std::fs::read_dir(server).into_iter().flatten().flatten();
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
