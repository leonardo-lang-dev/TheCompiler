# Leonardo

Leonardo is a functional programming language with a Python-like syntax,
for programs that run across a cluster. You write ordinary sequential code;
the runtime decides which node runs each call. There are no services or
microservices to write by hand.

This repository holds what you need to **use** Leonardo:

| Folder | What it is |
|---|---|
| [`releases/`](releases/) | each release's notes, checksums and signature; the packages themselves are attached to the matching [GitHub Release](../../releases) |
| [`sdk/`](sdk/) | the standard library, in Leonardo source |
| [`tests/`](tests/) | the standard library's tests (`sdk_*.leo`) |
| [`examples/`](examples/) | example programs: web servers, a REST cluster, a job queue, an AI chat assistant, a Bazel monorepo with Docker images |
| [`packages/`](packages/) | client packages: PostgreSQL, S3, Firestore, Pub/Sub, Secret Manager |
| [`bazel/`](bazel/) | Bazel rules that build Leonardo programs with an installed release |
| [`docs/`](docs/) | the language specification and grammar, quickstart, SDK guide, CLI reference, memory model, and a guide for AI assistants (`llm-guide.md`) |
| [`editor/vscode-leonardo/`](editor/vscode-leonardo/) | the VS Code extension; the language server ships in the packages |

The compiler and the runtime are distributed as binaries, for Linux x86-64
and Windows x64; their source is not public.

## Getting started

1. Download the package for your system from the latest
   [release](../../releases), and check it (see
   [`releases/README.md`](releases/README.md)).
2. Unpack it and follow its `README.md`.
3. Read [`docs/quickstart.md`](docs/quickstart.md), then try the
   [`examples/`](examples/).

## License

- The compiler, the standard library and the tools:
  [Leonardo Community License](LICENSE).
- The runtime binaries: [Leonardo Runtime License](LICENSE-runtime).
- Third-party code in the binaries: `THIRD-PARTY.txt` and `licenses/` in
  each package.

## Author

Leonardo is written by **Gennaro Buccini** —
[LinkedIn](https://www.linkedin.com/in/genbuc/).

Security issues: see [SECURITY.md](SECURITY.md). Other contributions: see
[CONTRIBUTING.md](CONTRIBUTING.md).
