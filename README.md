# pgmig SQL package

This repository contains the PostgreSQL schema, package hooks and SQL test
helpers for [pgmig](https://github.com/pgmig/pgmig).

With this package embedded in the CLI or checked out under `sql/pgmig`, run
`pgmig init pgmig` to install or update the schema. Run `pgmig test pgmig`
to execute the SQL tests.

## Which files came from disk?

`pgmig.pkg` lists installed packages. Each `init` creates a row in
`pgmig.pkg_log`, even when the package version stays the same. To see when
a local change was loaded, query the history of that package.

```sql
SELECT id, version, external_files
FROM pgmig.pkg_log
WHERE code = 'mypkg' AND op = 'init'
ORDER BY id;
```

For example, a developer replaces one embedded file, adds a new script
and then removes both local files before the next installation.

| id | version | external_files |
|---:|---------|----------------|
| 1 | v1.0 | `{}` |
| 2 | v1.0 | `{20_pkg.sql,custom/90_patch.sql}` |
| 3 | v1.0 | `{}` |

An empty array means no external files were reported for that operation.
The SQL package stores the paths supplied by the caller. Automatic reporting
requires a CLI that calls `pgmig.pkg_log_external_files`.

## Recording files during installation

For a package with an embedded copy, collect the SQL files successfully
executed from disk, including overrides and additions. Keep paths relative
to the package directory in execution order. Omit skipped scripts and
`gitinfo.json`. Packages available only on disk have no overrides to report.

When the list is nonempty, call the following function immediately after
`pgmig.pkg_op_after` in the same `init` transaction.

```sql
SELECT pgmig.pkg_log_external_files(
  'mypkg', ARRAY['20_pkg.sql', 'custom/90_patch.sql']
);
```

The function sets the list for the operation identified by `pgmig.pkg.id`.
Earlier log entries retain their own lists.

## Writing SQL tests

Put assertions in a `*.test.sql` file. Declare the number of checks and use
a savepoint to isolate changes inside the test transaction.

```sql
SELECT pgmig.assert_count(1);
SAVEPOINT test_begin;

SELECT pgmig.assert_eq('version number', pgmig.version2decimal('v0.34'), 0.34);

ROLLBACK TO SAVEPOINT test_begin;
```

See [package tests](50_pkg.test.sql) and the [changelog](CHANGELOG.md).

## Package upgrades and removal

Call `pkg_acquire(codes, op, extra)` before modifying packages. Pass codes
in installation order, the operation and a JSON array of additional locks
with `id`, `name` and `mode` fields. An empty array is valid. A NULL result
indicates success. A conflict returns a diagnostic after rolling back the
attempt. The caller controls retries and sets the local lock timeout.
`pkg_schema_digest()` fingerprints selected catalog and migration metadata
for a physical clone. Table contents are outside that fingerprint.

Check `pkg_check_order(codes, versions, op)` in the same transaction.
For each operation call `pkg_op_before` and then `pkg_op_after`. Only the
first core installation skips the before hook. List providers first and
remove packages in reverse order. The default removal path checks external
dependencies and drops objects with RESTRICT. A custom `cleanup(boolean)`
owns the cleanup and receives true for erase. Core erase includes all of
`pers`. Use `init pgmig` for core upgrades.

The old `pkg_references` routine targeted the fixed schema `wsd`. Upgrades
retain active and inactive rows in `pkg_default_protected`,
`pkg_fkey_protected` and `pkg_fkey_required_by` for manual reconciliation.
Check each entry against the intended schema and migrate persistent changes
in a new once script. Removal is blocked while related records remain.
Keep using `pkg_require` to declare dependencies between packages.
