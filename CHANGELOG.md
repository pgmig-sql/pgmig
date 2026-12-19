# Changelog

## [v0.35](https://github.com/pgmig-sql/pgmig/compare/v0.34...v0.35) — 2026-12-19

- Check declared requirements and catalog dependencies before removal.
  Drop objects with RESTRICT and preserve once history on drop.
- Retire automatic replay of legacy wsd records while keeping their contents.
- Add transaction-scoped lock planning, conflict diagnostics and a catalog
  fingerprint for physical-clone rehearsals.

## [v0.34](https://github.com/pgmig-sql/pgmig/compare/v0.33...v0.34) — 2026-12-19

- Added `pgmig.pkg_log.external_files` to record SQL files loaded from disk
  for an embedded package. Each operation starts with an empty array.
- Added `pgmig.pkg_log_external_files(code, files)` for callers to record
  those paths after `pkg_op_after` in the installation transaction.
- Added tests for the first core installation, repeated installations of the
  same version and the history of local overrides and additions.
- Excluded generated `gitinfo.json` from version control.

## [v0.33](https://github.com/pgmig-sql/pgmig/compare/v0.32...v0.33) — 2019-12-20

- Replaced drop and erase scripts with a package `cleanup` function.
- Added helpers for schema and function lookup, package search paths and
  version comparison.

## [v0.32](https://github.com/pgmig-sql/pgmig/compare/v0.30...v0.32) — 2019-12-18

- Added package variables and separate helpers for reading and registering
  protected scripts.
- Split version lookup from version checks and updated the SQL test protocol.

## [v0.30](https://github.com/pgmig-sql/pgmig/compare/v0.1...v0.30) — 2019-12-08

- Moved the SQL package from Poma to pgmig.
- Introduced the `init`, `drop` and `erase` operations and recorded package
  versions and repositories in the operation log.

## [v0.1](https://github.com/pgmig-sql/pgmig/tree/v0.1) — 2018-05-28

- Initial Poma release with package registration and operation history.
